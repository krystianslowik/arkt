import EngineAPI
import EngineAPITestSupport
import Foundation
import Testing
@testable import ShellUI

/// Settings' list of sites as data (#133, #629), on InMemoryEngine: the words, the search and the permission, an open
/// site that keeps what was put back, and the reset.
@MainActor
struct SiteSettingsModelTests {
  private static let guide = "https://fieldguide.example"
  private static let meet = "https://meet.example"
  private static let news = "https://news.example"

  private func engine() -> InMemoryEngine {
    let engine = InMemoryEngine()
    engine.setPermission(.camera, to: .allow, forOrigin: Self.guide)
    engine.setPermission(.microphone, to: .allow, forOrigin: Self.guide)
    engine.setPermission(.location, to: .block, forOrigin: Self.guide)
    engine.setPermission(.camera, to: .allow, forOrigin: Self.meet)
    engine.setPermission(.microphone, to: .allow, forOrigin: Self.meet)
    engine.setPermission(.notifications, to: .allow, forOrigin: Self.meet)
    engine.setPermission(.notifications, to: .block, forOrigin: Self.news)
    return engine
  }

  private func permission(_ kind: SitePermissionKind, _ title: String, _ setting: PermissionSetting,
                          isDefault: Bool = false) -> SitePermission {
    SitePermission(kind: kind, title: title, setting: setting, isDefault: isDefault)
  }

  // MARK: Words

  @Test func theListNamesEachSiteAndWhatItMayDo() {
    let model = SiteSettingsModel(engine: engine())
    #expect(model.sites.map(\.name) == ["fieldguide.example", "meet.example", "news.example"])
    #expect(model.sites.map(\.summary) == ["Camera and microphone allowed, location blocked",
                                          "Camera, microphone and notifications allowed", "Notifications blocked"])
    #expect(model.sites.map(\.letter) == ["F", "M", "N"])
    #expect(model.openOrigin == nil)
  }

  @Test func theSummaryKeepsNamesAndLeavesDefaultsOut() {
    #expect(SiteSettingsModel.summary([
      permission(.usbDevices, "USB devices", .block), permission(.javascript, "JavaScript", .block),
      permission(.popups, "Pop-ups and redirects", .allow), permission(.sound, "Sound", .allow, isDefault: true),
    ]) == "Pop-ups and redirects allowed, USB devices and JavaScript blocked")
    #expect(SiteSettingsModel.summary([permission(.notifications, "Notifications", .ask)])
      == "Notifications set to ask")
    #expect(SiteSettingsModel.summary([permission(.camera, "Camera", .ask, isDefault: true)])
      == "Uses your general settings")
  }

  @Test func twoAddressesOfOneHostAreToldApart() {
    let engine = InMemoryEngine()
    engine.setPermission(.camera, to: .allow, forOrigin: "http://fieldguide.example")
    engine.setPermission(.camera, to: .block, forOrigin: "https://fieldguide.example")
    engine.setPermission(.camera, to: .block, forOrigin: "https://www.alpha.example")
    let model = SiteSettingsModel(engine: engine)
    #expect(Set(model.sites.map(\.name)) == ["http://fieldguide.example", "https://fieldguide.example",
                                             "www.alpha.example"])
    #expect(Set(model.sites.map(\.letter)) == ["F", "A"], "the tile leaves out the scheme and www.")
  }

  /// The engine's host has no port, so the name takes it from the origin.
  @Test func aPortAndAPlainSchemeAreAlwaysNamed() {
    func names(_ origins: String...) -> [String] {
      let engine = InMemoryEngine()
      for origin in origins { engine.setPermission(.camera, to: .allow, forOrigin: origin) }
      #expect(Set(engine.sitesWithPermissions().map(\.host)).isDisjoint(with: ["localhost:3000", "localhost:8080"]))
      return SiteSettingsModel(engine: engine).sites.map(\.name)
    }
    #expect(names("https://localhost:8080", "http://localhost:3000")
      == ["http://localhost:3000", "https://localhost:8080"])
    #expect(names("https://localhost:3000", "https://localhost:8080")
      == ["https://localhost:3000", "https://localhost:8080"])
    #expect(names("https://fieldguide.example:8443") == ["fieldguide.example:8443"])
    #expect(names("http://fieldguide.example") == ["http://fieldguide.example"])
    #expect(names("http://[::1]:3000") == ["http://[::1]:3000"])
  }

  /// A site can be on the list for something without a row of its own.
  @Test func otherPermissionsAreNamedAndReset() {
    let engine = engine()
    engine.setOtherPermissions(forOrigin: "https://alpha.example")
    engine.setOtherPermissions(forOrigin: Self.news)
    let model = SiteSettingsModel(engine: engine)
    #expect(model.sites.first?.summary == "Other permissions")
    #expect(model.sites.first?.canReset == true)
    #expect(model.sites.last?.summary == "Notifications blocked, other permissions")
    model.toggle(Self.news)
    model.set(.notifications, to: .ask, of: Self.news)
    #expect(model.sites.last?.canReset == true, "something is left to reset")
    #expect(model.reset(Self.news))
    #expect(model.reset("https://alpha.example"))
    #expect(model.sites.map(\.name) == ["fieldguide.example", "meet.example"])
  }

  /// The engine blocks a permission for a week: it is on the list, in its own words, and any choice ends it.
  @Test(arguments: PermissionSetting.allCases)
  func aPausedPermissionIsNoChoiceOfTheUser(_ choice: PermissionSetting) {
    let engine = InMemoryEngine()
    engine.setPermission(.camera, to: .block, forOrigin: Self.guide)
    engine.pausePermission(.location, forOrigin: Self.guide)
    let model = SiteSettingsModel(engine: engine)
    #expect(model.sites.first?.summary == "Camera blocked, location blocked for a week")
    #expect(model.sites.first?.canReset == true)
    model.toggle(Self.guide)
    model.set(.location, to: choice, of: Self.guide)
    let location = model.sites.first?.permissions.first { $0.kind == .location }
    #expect(location?.setting == choice)
    #expect(location?.isBlockedAfterUnansweredQuestions == false)
    let words = ["allow": "Location allowed, camera blocked", "ask": "Camera blocked",
                 "block": "Location and camera blocked"]
    #expect(model.sites.first?.summary == words["\(choice)"])
  }

  /// With a stricter general default, a site's own Ask is a choice of the user's, and the pause hides it. It is said
  /// once, as the pause.
  @Test func aPauseOverAChoiceIsSaidOnce() {
    let camera = SitePermission(kind: .camera, title: "Camera", setting: .block, isDefault: false,
                                isBlockedAfterUnansweredQuestions: true)
    #expect(SiteSettingsModel.summary([camera]) == "Camera blocked for a week")
  }

  /// What a policy decides is said as it is, though an engine reports a pause with it.
  @Test func aManagedPermissionIsNotSaidToBePaused() {
    let camera = SitePermission(kind: .camera, title: "Camera", setting: .allow, isDefault: false, isManaged: true,
                                isBlockedAfterUnansweredQuestions: true)
    #expect(SiteSettingsModel.summary([camera]) == "Camera allowed")
  }

  @Test func aPauseAloneCanBeReset() {
    let engine = InMemoryEngine()
    engine.pausePermission(.camera, forOrigin: Self.guide)
    let model = SiteSettingsModel(engine: engine)
    #expect(model.sites.first?.summary == "Camera blocked for a week")
    #expect(model.sites.first?.canReset == true)
    #expect(model.reset(Self.guide))
    #expect(model.isEmpty)
  }

  /// A site with only the switch is on the list; put back, it stays until the site closes.
  @Test func autoPictureInPictureIsListedWhereItDiffers() {
    let engine = InMemoryEngine()
    engine.defaultAutoPictureInPicture = true
    engine.setAutoPictureInPicture(false, forOrigin: Self.guide)
    engine.setPermission(.camera, to: .allow, forOrigin: Self.meet)
    engine.setAutoPictureInPicture(false, forOrigin: Self.meet)
    let model = SiteSettingsModel(engine: engine)
    #expect(model.sites.map(\.summary) == ["Auto Picture in Picture off",
                                             "Camera allowed, Auto Picture in Picture off"])
    model.toggle(Self.guide)
    #expect(model.sites.first?.canReset == true)
    model.setAutoPictureInPicture(true, of: Self.guide)
    #expect(engine.sitesWithPermissions().map(\.origin) == [Self.meet])
    #expect(model.sites.first?.autoPictureInPicture == SiteSwitch(isOn: true, isDefault: true), "it can be taken back")
    #expect(model.sites.first?.canReset == false)
    model.setAutoPictureInPicture(false, of: Self.guide)
    #expect(model.sites.first?.autoPictureInPicture == SiteSwitch(isOn: false, isDefault: false))
    model.setAutoPictureInPicture(true, of: Self.guide)
    model.toggle(Self.guide)
    #expect(model.sites.map(\.origin) == [Self.meet])
    #expect(model.reset(Self.meet), "the reset takes both")
    #expect(model.isEmpty)
  }

  /// The list writes a host as the address bar does (#697): a look-alike in its encoded form.
  @Test func aHostFollowsTheSharedDisplayRule() {
    let engine = InMemoryEngine()
    engine.setPermission(.camera, to: .allow, forOrigin: "https://xn--mnchen-3ya.de")
    engine.setPermission(.camera, to: .allow, forOrigin: "https://xn--80ak6aa92e.com")
    let model = SiteSettingsModel(engine: engine)
    #expect(Set(model.sites.map(\.name)) == ["m\u{00FC}nchen.de", "xn--80ak6aa92e.com"])
    model.query = "m\u{00FC}nchen"
    #expect(model.shownSites.map(\.origin) == ["https://xn--mnchen-3ya.de"])
    model.query = "xn--mnchen"
    #expect(model.shownSites.count == 1, "the engine's form is found too")
  }

  // MARK: Search and permission

  @Test func searchAndPermissionNarrowTheListTogether() {
    let model = SiteSettingsModel(engine: engine())
    #expect(model.filters.map(\.title) == ["Location", "Camera", "Microphone", "Notifications"])
    model.setFilter(.notifications)
    #expect(model.shownSites.map(\.name) == ["meet.example", "news.example"])
    model.query = " NEWS "
    #expect(model.shownSites.map(\.name) == ["news.example"])
    model.query = "nothing"
    #expect(model.shownSites.isEmpty)
    #expect(!model.isEmpty, "the sites are only hidden")
    model.query = "   "
    model.setFilter(nil)
    #expect(model.shownSites.count == 3)
  }

  @Test func aPermissionNoSiteHasAnyMoreIsNoFilter() {
    let model = SiteSettingsModel(engine: engine())
    model.setFilter(.location)
    model.reset(Self.guide)
    #expect(model.filter == nil)
    #expect(model.shownSites.map(\.name) == ["meet.example", "news.example"])
  }

  // MARK: The open site

  @Test func oneSiteIsOpenAtATime() {
    let model = SiteSettingsModel(engine: engine())
    model.toggle(Self.guide)
    #expect(model.openOrigin == Self.guide)
    model.toggle(Self.meet)
    #expect(model.openOrigin == Self.meet)
    model.toggle(Self.meet)
    #expect(model.openOrigin == nil)
  }

  @Test func aChangeReachesTheEngineAtOnce() {
    let engine = engine()
    let model = SiteSettingsModel(engine: engine)
    model.toggle(Self.guide)
    model.set(.camera, to: .block, of: Self.guide)
    #expect(engine.sitesWithPermissions().first?.permissions.first { $0.kind == .camera }?.setting == .block)
    #expect(model.sites.first?.summary == "Microphone allowed, location and camera blocked")
  }

  /// What was put back belongs to the site that was open then: the next one leaves with its last setting.
  @Test func aPermissionPutBackDoesNotHoldTheNextSite() {
    let engine = engine()
    let model = SiteSettingsModel(engine: engine)
    model.toggle(Self.guide)
    model.set(.camera, to: .ask, of: Self.guide)
    model.toggle(Self.news)
    engine.setPermission(.notifications, to: .ask, forOrigin: Self.news)
    model.refresh()
    #expect(model.sites.map(\.origin) == [Self.guide, Self.meet])
    #expect(model.openOrigin == nil)
  }

  /// A permission put back to the default stays in the open site, in its place, so the choice can be taken back.
  @Test func aPermissionPutBackStaysUntilTheSiteCloses() {
    let engine = engine()
    let model = SiteSettingsModel(engine: engine)
    model.toggle(Self.guide)
    let kinds = model.sites.first?.permissions.map(\.kind)
    model.set(.camera, to: .ask, of: Self.guide)
    #expect(engine.sitesWithPermissions().first?.permissions.map(\.kind) == [.location, .microphone])
    #expect(model.sites.first?.permissions.map(\.kind) == kinds, "no row moves")
    #expect(model.sites.first?.permissions.first { $0.kind == .camera }?.setting == .ask)
    model.set(.camera, to: .allow, of: Self.guide)
    #expect(engine.sitesWithPermissions().first?.permissions.count == 3, "and back again")
    model.set(.camera, to: .ask, of: Self.guide)
    model.toggle(Self.guide)
    #expect(model.sites.first?.permissions.map(\.kind) == [.location, .microphone])
  }

  @Test func aSiteWithEverythingPutBackStaysInItsPlaceUntilItCloses() {
    let engine = engine()
    let model = SiteSettingsModel(engine: engine)
    model.toggle(Self.news)
    model.set(.notifications, to: .ask, of: Self.news)
    #expect(engine.sitesWithPermissions().count == 2)
    #expect(model.sites.map(\.name) == ["fieldguide.example", "meet.example", "news.example"])
    #expect(model.sites.last?.canReset == false)
    model.toggle(Self.guide)
    #expect(model.sites.map(\.name) == ["fieldguide.example", "meet.example"])
  }

  @Test func theFirstSiteWithEverythingPutBackStaysFirst() {
    let engine = InMemoryEngine()
    engine.setPermission(.camera, to: .allow, forOrigin: Self.guide)
    engine.setPermission(.camera, to: .allow, forOrigin: Self.meet)
    let model = SiteSettingsModel(engine: engine)
    model.toggle(Self.guide)
    model.set(.camera, to: .ask, of: Self.guide)
    #expect(model.sites.map(\.name) == ["fieldguide.example", "meet.example"])
  }

  /// The site before the open one goes away meanwhile: the open one stays after the next one before it.
  @Test func aSiteWithEverythingPutBackKeepsItsPlaceWhenItsNeighborGoes() {
    let engine = engine()
    let model = SiteSettingsModel(engine: engine)
    model.toggle(Self.news)
    model.set(.notifications, to: .ask, of: Self.news)
    engine.resetPermissions(forOrigin: Self.meet)
    model.refresh()
    #expect(model.sites.map(\.name) == ["fieldguide.example", "news.example"])
  }

  /// Put back to Ask, then Allow, which the engine does not take: the row says Ask.
  @Test func aChoiceTheEngineDoesNotTakeLeavesTheDefault() {
    let engine = StubbornEngine()
    let model = SiteSettingsModel(engine: engine)
    model.toggle(Self.guide)
    model.set(.camera, to: .ask, of: Self.guide)
    #expect(model.sites.first?.permissions.first?.setting == .ask)
    engine.takesChanges = false
    model.set(.camera, to: .allow, of: Self.guide)
    #expect(model.sites.first?.permissions.first?.setting == .ask)
  }

  /// A page's own panel changes a site while Settings is open.
  @Test func changesFromElsewhereAreReadOnRefresh() {
    let engine = engine()
    let model = SiteSettingsModel(engine: engine)
    model.toggle(Self.guide)
    engine.setPermission(.sound, to: .block, forOrigin: Self.guide)
    engine.setPermission(.camera, to: .ask, forOrigin: Self.guide)
    engine.setPermission(.camera, to: .allow, forOrigin: "https://alpha.example")
    model.refresh()
    #expect(model.sites.map(\.name).first == "alpha.example")
    #expect(model.sites[1].permissions.map(\.kind) == [.location, .microphone, .sound], "what is new comes last")
    #expect(model.openOrigin == Self.guide)
    engine.resetPermissions(forOrigin: Self.guide)
    model.refresh()
    #expect(model.openOrigin == nil, "the open site was reset elsewhere")
    #expect(!model.sites.contains { $0.origin == Self.guide })
  }

  // MARK: Reset

  @Test func resetTakesOneSiteOffTheList() {
    let engine = engine()
    let model = SiteSettingsModel(engine: engine)
    model.toggle(Self.guide)
    model.set(.camera, to: .ask, of: Self.guide)
    model.reset(Self.guide)
    #expect(model.sites.map(\.name) == ["meet.example", "news.example"])
    #expect(model.openOrigin == nil)
    #expect(engine.sitesWithPermissions().count == 2)
  }

  /// A setting for the whole domain survives the site's reset: the site stays, open, and says so until it closes.
  @Test func aResetThatLeavesTheSiteSaysSo() {
    let engine = StubbornEngine()
    engine.takesChanges = false
    let model = SiteSettingsModel(engine: engine)
    model.toggle(Self.guide)
    #expect(!model.reset(Self.guide))
    #expect(model.openOrigin == Self.guide)
    #expect(model.sites.map(\.isKept) == [true])
    model.toggle(Self.guide)
    #expect(model.sites.map(\.isKept) == [false])
    engine.takesChanges = true
    #expect(model.reset(Self.guide))
    #expect(model.isEmpty)
  }

  /// Cookies stay, and a choice that arrives after its site closed still reaches the engine.
  @Test func resetKeepsSiteDataAndALateChoiceStillCounts() {
    let engine = engine()
    engine.setSiteData(SiteData(cookies: 14, bytes: 2_400_000), forOrigin: Self.guide)
    let tab = engine.createTab(url: URL(string: "\(Self.guide)/"))
    let model = SiteSettingsModel(engine: engine)
    model.reset(Self.guide)
    #expect(engine.pageInfo(of: tab)?.siteData?.cookies == 14)
    model.toggle(Self.meet)
    model.set(.notifications, to: .ask, of: Self.news)
    #expect(model.sites.map(\.name) == ["meet.example"])
    #expect(model.openOrigin == Self.meet)
  }
}

/// One site whose camera is blocked, by an engine that can stop taking changes.
@MainActor
private final class StubbornEngine: EngineSiteSettings {
  var takesChanges = true
  private var camera: PermissionSetting? = .block

  var changesSitesWithoutTab: Bool { true }
  func pageInfo(of tab: TabID) -> PageInfo? { nil }
  func sitesWithPermissions() -> [SitePermissions] {
    guard let camera else { return [] }
    return [SitePermissions(origin: "https://fieldguide.example", host: "fieldguide.example", permissions: [
      SitePermission(kind: .camera, title: "Camera", setting: camera, isDefault: false),
    ])]
  }
  func setPermission(_ kind: SitePermissionKind, to setting: PermissionSetting, forOrigin origin: String) {
    if takesChanges { camera = setting == .ask ? nil : setting }
  }
  func resetPermissions(forOrigin origin: String) { if takesChanges { camera = nil } }
  func setPermission(_ kind: SitePermissionKind, to setting: PermissionSetting, forOrigin origin: String,
                     from tab: TabID) {}
  func resetPermissions(forOrigin origin: String, from tab: TabID) {}
  func pageInfoDidClose(tab: TabID) {}
  func openSiteSettings(forOrigin origin: String, from tab: TabID) {}
}
