import Foundation
import Testing
import EngineAPI
@testable import ShellUI

/// The page info panel's content as data (#582, design/extensions `surf-pageinfo`, laid out as the Site Control
/// Center direction A it grows into): which state a page gets, the words, the glyphs and the panel's size.
struct PageInfoModelTests {
  private let tab = TabID()

  private func info(_ connection: PageConnection, host: String = "fieldguide.example",
                    siteData: SiteData? = SiteData(cookies: 14, bytes: 2_400_000),
                    permissions: [SitePermission]? = nil) -> PageInfo {
    PageInfo(tab: tab, origin: "https://\(host)", host: host, connection: connection, siteData: siteData,
             permissions: permissions ?? [
               SitePermission(kind: .location, title: "Location", setting: .ask, isDefault: true),
               SitePermission(kind: .camera, title: "Camera", setting: .block, isDefault: false),
               SitePermission(kind: .notifications, title: "Notifications", setting: .allow, isDefault: false),
             ])
  }

  /// The panel's host reads as the address bar's (#697): a real internationalized host in Unicode, a look-alike in
  /// its encoded form, whichever form the engine gave.
  @Test func theHostFollowsTheSharedDisplayRule() throws {
    #expect(try #require(PageInfoModel(info(.secure, host: "xn--mnchen-3ya.de"))).host == "m\u{00FC}nchen.de")
    #expect(try #require(PageInfoModel(info(.secure, host: "xn--80ak6aa92e.com"))).host == "xn--80ak6aa92e.com")
    #expect(try #require(PageInfoModel(info(.secure, host: "\u{0430}pple.com"))).host == "xn--pple-43d.com")
    let model = try #require(PageInfoModel(info(.secure, host: "xn--mnchen-3ya.de")))
    #expect(model.accessibilityLabel == "Site controls for m\u{00FC}nchen.de")
    #expect(model.origin == "https://xn--mnchen-3ya.de", "the per-site calls keep the engine's origin")
  }

  // MARK: States

  @Test func secureSiteShowsTheHostTheConnectionAndEveryPermission() throws {
    let model = try #require(PageInfoModel(info(.secure), locale: Locale(identifier: "en_US")))
    #expect(model.host == "fieldguide.example")
    #expect(model.connectionText == "Connection is secure")
    #expect(model.connectionSymbol == "lock")
    #expect(model.state == .site)
    #expect(model.rows.map(\.title) == ["Location", "Camera", "Notifications"])
    #expect(model.rows.map(\.setting) == [.ask, .block, .allow])
    #expect(model.siteDataText == "14 cookies, 2.4 MB")
    #expect(model.canResetSite, "two permissions are not at their default")
    #expect(model.accessibilityLabel == "Site controls for fieldguide.example")
  }

  @Test(arguments: [
    (PageConnection.secure, "Connection is secure", "lock", nil, false),
    (.notSecure, "Not secure: this site has no encrypted connection", "exclamationmark.triangle", "Not secure", true),
    (.notFullySecure, "Not fully secure: parts of this page are not encrypted", "exclamationmark.triangle",
     "Not fully secure", true),
    (.certificateError, "Not secure: this site's connection is not private", "exclamationmark.triangle", "Not secure",
     true),
    (.flagged, "Dangerous: this site may try to steal your information", "exclamationmark.triangle", "Dangerous", true),
  ])
  func connectionWordsGlyphAndSpokenState(_ connection: PageConnection, _ text: String, _ symbol: String,
                                          _ spoken: String?, _ warning: Bool) throws {
    let model = try #require(PageInfoModel(info(connection)))
    #expect(model.connectionText == text)
    #expect(model.connectionSymbol == symbol)
    #expect(model.siteDescription == spoken)
    #expect(model.connectionIsWarning == warning, "a warning keeps primary text with a warning glyph, never red")
    #expect(PageInfoModel.pill(for: info(connection))?.symbol == symbol)
    #expect(PageInfoModel.pill(for: info(connection))?.description == spoken)
  }

  @Test func privateWindowIsReadOnly() throws {
    let model = try #require(PageInfoModel(info(.secure), isReadOnly: true))
    #expect(model.isReadOnly)
    #expect(!model.canResetSite, "nothing can be reset")
    #expect(model.readOnlyNote == "Site settings can't be changed in this window.")
    #expect(try #require(PageInfoModel(info(.secure))).readOnlyNote == nil)
    #expect(model.contentHeight == (try #require(PageInfoModel(info(.secure)))).contentHeight
            + PageInfoMetrics.readOnlyNoteHeight)
  }

  // MARK: Turned off in macOS (#786)

  /// macOS denied Arkt location access: the location row says so under its title, keeps the stored setting in its
  /// pop-up, and VoiceOver hears both. The other rows are as they were.
  @Test func locationDeniedInMacOSAddsTheNoteToItsRowOnly() throws {
    let model = try #require(PageInfoModel(info(.secure), deniedInMacOS: [.location: .appAccess]))
    let location = try #require(model.rows.first { $0.kind == .location })
    #expect(location.systemNote == "Turned off in macOS")
    #expect(location.setting == .ask, "the pop-up keeps the stored setting")
    #expect(location.options.map(\.setting) == [.allow, .ask, .block], "the setting can still be changed")
    #expect(location.accessibilityLabel == "Location, turned off in macOS")
    #expect(location.height == PageInfoMetrics.notedRowHeight)
    for row in model.rows where row.kind != .location {
      #expect(row.systemNote == nil)
      #expect(row.accessibilityLabel == row.title)
      #expect(row.height == PageInfoMetrics.rowHeight)
    }
    let plain = try #require(PageInfoModel(info(.secure)))
    #expect(model.contentHeight == plain.contentHeight + PageInfoMetrics.notedRowHeight - PageInfoMetrics.rowHeight)
  }

  /// The note says what macOS does, so it shows whatever the site's stored setting is.
  @Test(arguments: PermissionSetting.allCases)
  func theNoteShowsWhateverTheStoredSetting(_ setting: PermissionSetting) throws {
    let permissions = [SitePermission(kind: .location, title: "Location", setting: setting, isDefault: false)]
    let model = try #require(PageInfoModel(info(.secure, permissions: permissions),
                                           deniedInMacOS: [.location: .appAccess]))
    #expect(model.rows.first?.systemNote == "Turned off in macOS")
    #expect(model.rows.first?.setting == setting)
  }

  /// While macOS has not decided (or allows access), nothing is added: macOS still asks on first use.
  @Test func noNoteUntilMacOSDenies() throws {
    let model = try #require(PageInfoModel(info(.secure)))
    #expect(model.rows.allSatisfy { $0.systemNote == nil })
    #expect(try #require(PageInfoModel(info(.secure), deniedInMacOS: [:])).rows.allSatisfy { $0.systemNote == nil })
  }

  // MARK: Location Services off for the whole Mac (#856)

  /// Location Services is off for the whole Mac: the location row says so in words that differ from Arkt's own
  /// permission being off, keeps the stored setting, and VoiceOver keeps "Location Services" capitalized.
  @Test func locationServicesOffAddsItsOwnNoteToTheLocationRow() throws {
    let model = try #require(PageInfoModel(info(.secure), deniedInMacOS: [.location: .locationServices]))
    let location = try #require(model.rows.first { $0.kind == .location })
    #expect(location.systemNote == "Location Services off")
    #expect(location.systemNote != SystemPermissionBlock.appAccess.note, "the two states read differently")
    #expect(location.setting == .ask, "the pop-up keeps the stored setting")
    #expect(location.options.map(\.setting) == [.allow, .ask, .block], "the setting can still be changed")
    #expect(location.accessibilityLabel == "Location, Location Services off")
    #expect(location.height == PageInfoMetrics.notedRowHeight)
    #expect(model.rows.filter { $0.kind != .location }.allSatisfy { $0.systemNote == nil })
  }

  /// Location Services off wins over Arkt's own state: whatever the app's status, no site gets the location while the
  /// whole Mac has it off.
  @Test func locationServicesOffWinsOverTheAppsOwnState() {
    for access in [SystemPermissionAccess.notDetermined, .allowed, .denied, .restricted] {
      #expect(SystemPermissions.blocks(location: access, locationServicesEnabled: false)
                == [.location: .locationServices], "\(access)")
    }
    #expect(SystemPermissions.blocks(location: .denied, locationServicesEnabled: true) == [.location: .appAccess])
    #expect(SystemPermissions.blocks(location: .allowed, locationServicesEnabled: true).isEmpty)
    #expect(SystemPermissions.blocks(location: .notDetermined, locationServicesEnabled: nil).isEmpty,
            "not read yet: nothing is assumed")
  }

  /// Before the first read of Location Services lands, a denied app shows no note: macOS reports `.denied` for both
  /// causes, so "Turned off in macOS" would flash and then switch to "Location Services off". Once the read lands,
  /// the right note shows. Restricted is never Location Services, so it shows at once.
  @Test func deniedShowsNoNoteUntilTheFirstReadLands() {
    #expect(SystemPermissions.blocks(location: .denied, locationServicesEnabled: nil).isEmpty, "not read yet")
    #expect(SystemPermissions.blocks(location: .denied, locationServicesEnabled: false)
              == [.location: .locationServices])
    #expect(SystemPermissions.blocks(location: .denied, locationServicesEnabled: true) == [.location: .appAccess])
    #expect(SystemPermissions.blocks(location: .restricted, locationServicesEnabled: nil) == [.location: .appAccess])
  }

  /// The macOS state maps to the note only when access was denied or is restricted.
  @Test func systemAccessMapsToDeniedOnlyForDeniedAndRestricted() {
    #expect(SystemPermissionAccess.notDetermined.isDenied == false)
    #expect(SystemPermissionAccess.allowed.isDenied == false)
    #expect(SystemPermissionAccess.denied.isDenied)
    #expect(SystemPermissionAccess.restricted.isDenied)
  }

  @Test func localFileShowsOnlyTheNote() throws {
    let file = PageInfo(tab: tab, origin: "file://", host: "trail-notes.html", connection: .localFile)
    let model = try #require(PageInfoModel(file))
    #expect(model.state == .localFile)
    #expect(model.host == "trail-notes.html")
    #expect(model.connectionText == "Local file on this Mac")
    #expect(model.connectionSymbol == "doc")
    #expect(model.note == "Local files have no site settings.")
    #expect(model.siteDescription == nil, "VoiceOver reads the file name alone")
    #expect(PageInfoModel.pill(for: file)?.symbol == "doc")
    #expect(model.rows.isEmpty)
    #expect(!model.canResetSite)
  }

  @Test func internalPageOpensNothing() {
    let page = PageInfo(tab: tab, origin: "chrome://settings", host: "chrome://settings/", connection: .internalPage)
    #expect(PageInfoModel(page) == nil)
    #expect(PageInfoModel.pill(for: page) == nil)
    #expect(PageInfoModel.pill(for: nil) == nil)
  }

  @Test func resetIsOffWhileEveryPermissionIsAtItsDefault() throws {
    let model = try #require(PageInfoModel(info(.secure, permissions: [
      SitePermission(kind: .location, title: "Location", setting: .ask, isDefault: true),
    ])))
    #expect(!model.canResetSite)
  }

  // MARK: Auto Picture in Picture and Reset Site (#651)

  private func site(_ autoPictureInPicture: SiteSwitch?, host: String = "fieldguide.example") throws -> PageInfoModel {
    var page = info(.secure, host: host, permissions: [
      SitePermission(kind: .location, title: "Location", setting: .ask, isDefault: true),
    ])
    page.autoPictureInPicture = autoPictureInPicture
    return try #require(PageInfoModel(page))
  }

  @Test func autoPictureInPictureIsARowOnlyWhereTheEngineHasIt() throws {
    let without = try site(nil)
    let with = try site(SiteSwitch(isOn: true, isDefault: true))
    #expect(without.autoPictureInPicture == nil)
    #expect(with.autoPictureInPicture == true)
    #expect(try site(SiteSwitch(isOn: false, isDefault: false)).autoPictureInPicture == false)
    #expect(with.contentHeight == without.contentHeight + PageInfoMetrics.rowHeight)
  }

  @Test func aChangedSwitchAloneCanBeReset() throws {
    #expect(try !site(SiteSwitch(isOn: true, isDefault: true)).canResetSite)
    #expect(try site(SiteSwitch(isOn: false, isDefault: false)).canResetSite)
  }

  /// A permission the engine blocks for a week: no choice is marked, macOS's own block comes first, and it can be
  /// reset.
  @Test func aPausedPermissionSaysWhyAndCanBeReset() throws {
    let location = SitePermission(kind: .location, title: "Location", setting: .block, isDefault: true,
                                  isBlockedAfterUnansweredQuestions: true)
    let page = info(.secure, permissions: [location])
    let model = try #require(PageInfoModel(page))
    let row = try #require(model.rows.first)
    #expect(model.canResetSite)
    #expect(row.isPaused && row.note == "Blocked for a week")
    #expect(row.noteHelp == "Blocked for a week after several unanswered questions")
    #expect(row.accessibilityLabel == "Location, blocked for a week after several unanswered questions")
    #expect(row.height == PageInfoMetrics.notedRowHeight)
    #expect(row.options.map(\.title) == ["Allow", "Ask", "Block"])
    let denied = try #require(PageInfoModel(page, deniedInMacOS: [.location: .appAccess])?.rows.first)
    #expect(denied.note == "Turned off in macOS" && denied.noteHelp == nil)
    #expect(denied.accessibilityLabel == "Location, turned off in macOS")
  }

  /// An engine that reports both: the policy decides, so the row is not a paused one.
  @Test func aManagedPermissionIsNeverPaused() throws {
    let camera = SitePermission(kind: .camera, title: "Camera", setting: .allow, isDefault: false, isManaged: true,
                                isBlockedAfterUnansweredQuestions: true)
    let row = try #require(PageInfoModel(info(.secure, permissions: [camera]))?.rows.first)
    #expect(!row.isPaused && row.setting == .allow)
    #expect(row.note == PageInfoModel.managedNote && row.noteHelp == nil)
  }

  @Test func resetQuestionNamesWhatThePanelShows() throws {
    let question = try site(SiteSwitch(isOn: true, isDefault: true)).resetQuestion
    #expect(question.title == "Reset settings for fieldguide.example?")
    #expect(question.paragraphs.map(\.text) == [
      "The permissions and Auto Picture in Picture shown here go back to their defaults. Cookies, site data and "
        + "any settings for the whole domain stay.",
    ])
    #expect(question.primaryTitle == "Reset Site")
    #expect(question.cancelTitle == "Cancel")
    #expect(question.isDestructive)
    #expect(question.defaultButton == .none, "Return resets nothing")
    #expect(try site(nil).resetQuestion.paragraphs.map(\.text) == [
      "The permissions shown here go back to their defaults. Cookies, site data and any settings for the whole domain "
        + "stay.",
    ])
  }

  @Test func resetQuestionKeepsTheDomainOfAVeryLongHost() throws {
    let host = "bank.example." + String(repeating: "trail.", count: 36) + "fieldguide.example"
    let title = try site(nil, host: host).resetQuestion.title
    #expect(title.hasPrefix("Reset settings for \u{2026}trail.trail."))
    #expect(!title.contains("bank"))
    #expect(title.hasSuffix("fieldguide.example?"), "the end of the host says whose site it is")
    #expect(title.count < 110)
    let longest = String(repeating: "abcdefg-", count: 7) + "google"
    #expect(try site(nil, host: "bank.example.payments-and-accounts.\(longest).example").resetQuestion.title
      == "Reset settings for \u{2026}\(longest).example?", "the longest label a domain can have fits")
  }

  // MARK: Words

  @Test(arguments: [
    (SiteData(cookies: 0, bytes: 0), "None"),
    (SiteData(cookies: 1, bytes: 0), "1 cookie"),
    (SiteData(cookies: 0, bytes: 2_400_000), "2.4 MB"),
    (SiteData(cookies: 1_284, bytes: 312_000_000), "1,284 cookies, 312 MB"),
  ])
  func siteDataSummary(_ data: SiteData, _ text: String) throws {
    #expect(PageInfoModel.siteDataText(data, locale: Locale(identifier: "en_US")) == text)
  }

  @Test func siteDataStillCountingShowsNothing() throws {
    #expect(try #require(PageInfoModel(info(.secure, siteData: nil))).siteDataText == "")
  }

  @Test func popUpOffersTheEngineOptionsInItsOrder() {
    let popups = SitePermission(kind: .popups, title: "Pop-ups and redirects", setting: .block, isDefault: true,
                                options: [.allow, .block])
    let row = PageInfoModel.Row(popups)
    #expect(row.options.map(\.title) == ["Allow", "Block"])
    #expect(row.accessibilityLabel == "Pop-ups and redirects")
    #expect(PermissionSetting.allCases.map(PageInfoModel.title(of:)) == ["Allow", "Ask", "Block"])
  }

  @Test func everyPermissionHasAGlyph() {
    for kind in SitePermissionKind.allCases { #expect(!PageInfoModel.symbol(for: kind).isEmpty) }
    #expect(PageInfoModel.symbol(for: .location) == "location")
    #expect(PageInfoModel.symbol(for: .camera) == "video")
    #expect(PageInfoModel.symbol(for: .microphone) == "mic")
    #expect(PageInfoModel.symbol(for: .notifications) == "bell")
  }

  // MARK: Size

  @Test func widthIsTheDesignsAndNarrowsInASmallWindow() {
    #expect(PageInfoMetrics.width == 330)
    #expect(PageInfoModel.panelWidth(available: 1200) == 330)
    #expect(PageInfoModel.panelWidth(available: 300) == 300)
    #expect(PageInfoModel.panelWidth(available: 100) == 260, "never under 260")
  }

  @Test func heightFollowsTheContentUpTo552() {
    #expect(PageInfoModel.panelHeight(content: 300) == 300)
    #expect(PageInfoModel.panelHeight(content: 700) == 552)
  }

  @Test func tenPermissionsFitAndSixteenOverflowTheCap() throws {
    func model(_ count: Int) throws -> PageInfoModel {
      try #require(PageInfoModel(info(.secure, permissions: SitePermissionKind.allCases.prefix(count).map {
        SitePermission(kind: $0, title: "\($0)", setting: .ask, isDefault: true)
      })))
    }
    #expect(try model(10).contentHeight <= PageInfoMetrics.maxHeight)
    #expect(try model(16).contentHeight > PageInfoMetrics.maxHeight)
    let kinds = Array(SitePermissionKind.allCases.prefix(10))
    let model = try #require(PageInfoModel(info(.secure, permissions: kinds.map {
      SitePermission(kind: $0, title: "\($0)", setting: .ask, isDefault: true)
    })))
    #expect(model.rows.count == 10)
  }

  // MARK: Managed settings (#781)

  private func camera(managed: Bool, isDefault: Bool = false) -> SitePermission {
    SitePermission(kind: .camera, title: "Camera", setting: .block, isDefault: isDefault, isManaged: managed)
  }

  @Test func aManagedSettingSaysSoAndKeepsItsValue() throws {
    let model = try #require(PageInfoModel(info(.secure, permissions: [camera(managed: true)])))
    let row = try #require(model.rows.first)
    #expect(row.isManaged)
    #expect(row.setting == .block)
    #expect(row.note == "Set by a policy or an extension")
    #expect(row.accessibilityLabel == "Camera, set by a policy or an extension")
    #expect(row.height == PageInfoMetrics.notedRowHeight)
  }

  /// macOS keeps the permission off whatever the setting is, so its note is the one shown; VoiceOver hears both.
  @Test func theMacOSNoteComesBeforeTheManagedOne() throws {
    let model = try #require(PageInfoModel(info(.secure, permissions: [camera(managed: true)]),
                                           deniedInMacOS: [.camera: .appAccess]))
    #expect(model.rows.first?.note == "Turned off in macOS")
    #expect(model.rows.first?.accessibilityLabel == "Camera, turned off in macOS, set by a policy or an extension")
  }

  /// Reset is offered only for a setting the user can put back.
  @Test func onlyTheUsersOwnSettingsCanBeReset() throws {
    func canReset(_ permissions: [SitePermission]) throws -> Bool {
      try #require(PageInfoModel(info(.secure, permissions: permissions))).canResetSite
    }
    #expect(try !canReset([camera(managed: true)]))
    #expect(try !canReset([camera(managed: true, isDefault: true)]))
    #expect(try canReset([camera(managed: false)]))
    #expect(try canReset([camera(managed: true),
                          SitePermission(kind: .location, title: "Location", setting: .allow, isDefault: false)]))
    // Auto Picture in Picture is the user's own too (#651).
    for isDefault in [true, false] {
      var page = info(.secure, permissions: [camera(managed: true)])
      page.autoPictureInPicture = SiteSwitch(isOn: false, isDefault: isDefault)
      #expect(try #require(PageInfoModel(page)).canResetSite == !isDefault)
    }
  }
}
