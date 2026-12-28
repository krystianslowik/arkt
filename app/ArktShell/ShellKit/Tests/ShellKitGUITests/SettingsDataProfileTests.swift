import AppKit
import CoreBridge
import EngineAPI
@testable import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// Settings > Extensions, its shortcuts and Sites with several profiles (#610): the Profile row, what it changes, and a
/// profile that is not open. Work has its own extension, site and shortcut; Old is not open.
@MainActor
final class SettingsDataProfileTests: XCTestCase {
  private var controllers: [SettingsWindowController] = []
  private var suiteName = ""
  private var defaults = UserDefaults.standard
  private let engine = InMemoryEngine()
  private let work = EngineProfileID("work"), old = EngineProfileID("old")
  private var all: [HistoryProfile] = []
  private var front = EngineProfileID.default
  private var withoutSpace: Set<EngineProfileID> = []
  private var opened: [String] = []
  private var shownWindow: EngineWindowID?
  private var changed: (@MainActor () -> Void)?

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    suiteName = "dev.arkt.tests.settingsProfiles.\(UUID().uuidString)"
    defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    all = [HistoryProfile(id: .default, name: "Default"), HistoryProfile(id: work, name: "Work"),
           HistoryProfile(id: old, name: "Old")]
    engine.offersProfiles = true
    engine.openProfiles.insert(work)
    fill(.default, extension: "Notes", site: "https://home.example", key: .n)
    fill(work, extension: "Mail", site: "https://office.example", key: .m)
  }

  override func tearDown() async throws {
    for controller in controllers {
      controller.closeExtensionSheets()
      controller.window?.close()
    }
    controllers = []
    UserDefaults().removePersistentDomain(forName: suiteName)
  }

  private func fill(_ profile: EngineProfileID, extension name: String, site: String, key: ExtensionShortcut.Letter) {
    let id = name.lowercased()
    engine.inProfile(profile) {
      engine.setInstalledExtensions([InstalledExtensionInfo(id: id, name: name, version: "1.0")])
      engine.setExtensionCommands([
        ExtensionCommand(id: ExtensionCommandID(extensionID: id, name: "open"), extensionName: name,
                         description: "Open \(name)",
                         shortcut: ExtensionShortcut(key: .letter(key), modifiers: [.control, .shift])),
      ])
      engine.setPermission(.camera, to: .block, forOrigin: site)
    }
  }

  private func make(offers: Bool = true) -> SettingsWindowController {
    let menu = NSMenu()
    var services = SettingsServices()
    services.shortcutsMenu = { menu }
    services.shortcutEditor = ShortcutEditorModel(catalog: ShortcutCatalog.definitions(from: menu), defaults: defaults)
    services.isSystemShortcut = { _ in false }
    services.extensions = engine
    services.siteSettings = engine
    services.passwordPage = { EngineWorld.url("passwords") }
    services.openInBrowser = { [weak self] _ in self?.opened.append("browser") }
    services.openWebStore = { [weak self] in self?.opened.append("front") }
    services.dataProfiles = SettingsDataProfiles(
      all: { [unowned self] in offers ? all : [all[0]] }, front: { [unowned self] in front },
      isOpen: { [engine] in engine.isProfileOpen($0) }, open: { [engine] in await engine.openProfile($0) },
      extensions: { [engine] in engine.extensions(of: $0) }, siteSettings: { [engine] in engine.siteSettings(of: $0) },
      hasSpace: { [unowned self] in !withoutSpace.contains($0) },
      openPage: { [weak self] _, profile in self?.opened.append(profile.rawValue) },
      showSpace: { [weak self] profile in
        self?.opened.append("space \(profile.rawValue)")
        return self?.shownWindow
      },
      observe: { [unowned self] handler in
        changed = handler
        return SidebarObservation { [weak self] in self?.changed = nil }
      })
    let controller = SettingsWindowController(settings: AppSettings(defaults: defaults), services: services)
    controllers.append(controller)
    return controller
  }

  private func picker(_ pane: SettingsPane, in controller: SettingsWindowController) -> SettingsPopUpButton? {
    guard let root = controller.window?.contentView else { return nil }
    return SettingsWindowController.view(AXID.Settings.control(pane.rawValue, "profile"), in: root)
      as? SettingsPopUpButton
  }

  // MARK: One profile

  func testWithOneProfileThereIsNoRowAndEverythingIsDefaults() {
    let controller = make(offers: false)
    front = work
    for pane in [SettingsPane.extensions, .shortcuts, .sites] {
      controller.show(pane: pane)
      XCTAssertNil(picker(pane, in: controller), pane.rawValue)
    }
    XCTAssertTrue(controller.shownExtensions === engine)
    XCTAssertTrue(controller.shownSiteSettings === engine)
    controller.openWebStore()
    XCTAssertEqual(opened, ["front"])
  }

  // MARK: Choosing

  func testItStartsAtTheProfileInFront() {
    front = work
    let controller = make()
    controller.show(pane: .extensions)
    XCTAssertEqual(picker(.extensions, in: controller)?.selectedTitle, "Work")
    XCTAssertEqual(controller.shownExtensionIDs, ["mail"])
    controller.window?.close()
    front = .default
    controller.show(pane: .extensions)
    XCTAssertEqual(controller.shownExtensionIDs, ["notes"], "and again at each opening")
  }

  func testTheChoiceHoldsForAllThreePlaces() async {
    let controller = make()
    controller.show(pane: .extensions)
    XCTAssertEqual(controller.shownExtensionIDs, ["notes"])
    picker(.extensions, in: controller)?.select("Work")
    // The choice is made once the menu is closed: the main run loop's next turn.
    await fulfillment(of: [nextRunLoopTurn()])
    XCTAssertEqual(controller.shownExtensionIDs, ["mail"])
    controller.show(pane: .shortcuts)
    XCTAssertEqual(picker(.shortcuts, in: controller)?.selectedTitle, "Work")
    XCTAssertEqual(controller.visibleExtensionShortcutTitles, ["Open Mail"])
    controller.show(pane: .sites)
    XCTAssertEqual(picker(.sites, in: controller)?.selectedTitle, "Work")
    let texts = controller.visibleTexts()
    XCTAssertTrue(texts.contains { $0.contains("office.example") } && !texts.contains { $0.contains("home.example") })
  }

  private func nextRunLoopTurn() -> XCTestExpectation {
    let turn = expectation(description: "a turn of the run loop")
    RunLoop.main.perform(inModes: [.default]) { turn.fulfill() }
    return turn
  }

  func testAChangeGoesToTheChosenProfileOnly() {
    let controller = make()
    controller.show(pane: .extensions)
    controller.chooseProfile(work)
    controller.shownExtensions?.setExtensionPinned("mail", pinned: true)
    XCTAssertEqual(engine.extensions(of: work)?.pinnedExtensionIDs, ["mail"])
    XCTAssertEqual(engine.pinnedExtensionIDs, [])
    engine.inProfile(work) { engine.setInstalledExtensions([]) }
    XCTAssertEqual(controller.shownExtensionIDs, [], "its changes are followed")
    engine.setInstalledExtensions([InstalledExtensionInfo(id: "x", name: "X", version: "1")])
    XCTAssertEqual(controller.shownExtensionIDs, [], "those of Default are not")
  }

  func testManageExtensionOpensOnTheWindowsProfile() {
    let controller = make()
    controller.show(extensionID: "mail", profile: work)
    XCTAssertEqual(picker(.extensions, in: controller)?.selectedTitle, "Work")
    XCTAssertEqual(controller.expandedExtensionID, "mail")
    controller.show(extensionID: "notes", profile: .default)
    XCTAssertEqual(controller.expandedExtensionID, "notes", "also while Settings is open")
  }

  /// A key an extension of any open profile has is asked about, whichever profile the rows show.
  func testAnAppShortcutAsksTheExtensionsOfEveryOpenProfile() throws {
    let controller = make()
    controller.show(pane: .shortcuts)
    let editor = try XCTUnwrap(controller.services.shortcutEditor)
    let model = try XCTUnwrap(controller.extensionOwnersModel)
    let key = try XCTUnwrap(model.bindings(for: .init(key: .letter(.m), modifiers: [.control, .shift])).first)
    XCTAssertEqual(editor.extensionOwners?(key).map(\.title), ["Open Mail (Mail) in Work"])
    XCTAssertEqual(editor.releaseExtensionOwners?(key), true)
    XCTAssertNil(engine.extensions(of: work)?.extensionCommands.first?.shortcut)
  }

  // MARK: A page of the profile

  func testTheWebStoreOpensInTheChosenProfile() {
    let controller = make()
    controller.show(pane: .extensions, profile: work)
    controller.openWebStore()
    XCTAssertEqual(opened, ["work"])
  }

  func testWithoutASpaceTheWebStoreCannotOpen() {
    withoutSpace = [work]
    let controller = make()
    controller.show(pane: .extensions, profile: work)
    XCTAssertTrue(controller.visibleTexts().contains("No Space uses the Work profile yet."))
    engine.inProfile(work) { engine.setInstalledExtensions([]) }
    XCTAssertTrue(controller.visibleTexts().contains("No Space uses the Work profile yet."), "also in the empty state")
  }

  // MARK: Not open, deleted

  /// The engine opens the options and the report page in its last active window: that has to be one of the profile.
  func testOptionsAndReportAbuseBringASpaceOfTheProfileToTheFront() throws {
    engine.inProfile(work) { engine.setInstalledExtensions([Self.fromStore]) }
    shownWindow = engine.createWindow(host: StubWindowHost(), profile: work)
    let controller = make()
    controller.show(extensionID: "mail", profile: work)
    try press("options.mail", in: controller)
    XCTAssertEqual(opened, ["space \(work.rawValue)"])
    XCTAssertEqual(engine.inProfile(work) { engine.openedOptionsPages }, ["mail"])
    XCTAssertEqual(engine.openedOptionsPages, [])

    try press("remove.mail", in: controller)
    let sheet = try XCTUnwrap(controller.extensionRemoveSheet)
    XCTAssertEqual(sheet.sheet.view.checkbox?.isEnabled, true)
    sheet.onFinish?(true)
    XCTAssertEqual(opened.count, 2)
    XCTAssertEqual(engine.inProfile(work) { engine.uninstalledExtensions },
                   [ExtensionUninstall(extensionID: "mail", reportAbuse: true, window: shownWindow)])
    sheet.dismiss()
  }

  func testRemovingWithoutAReportShowsNoSpace() throws {
    engine.inProfile(work) { engine.setInstalledExtensions([Self.fromStore]) }
    let controller = make()
    controller.show(extensionID: "mail", profile: work)
    try press("remove.mail", in: controller)
    let sheet = try XCTUnwrap(controller.extensionRemoveSheet)
    sheet.onFinish?(false)
    XCTAssertEqual(opened, [])
    XCTAssertEqual(engine.extensions(of: work)?.installedExtensions, [])
    sheet.dismiss()
  }

  func testWithoutASpaceOptionsAndReportAbuseSayWhy() throws {
    engine.inProfile(work) { engine.setInstalledExtensions([Self.fromStore]) }
    withoutSpace = [work]
    let reason = "No Space uses the Work profile yet."
    let controller = make()
    controller.show(extensionID: "mail", profile: work)
    let options = try button("options.mail", in: controller)
    XCTAssertFalse(options.isEnabled)
    XCTAssertEqual(options.toolTip, reason)
    controller.show(pane: .spaces)
    withoutSpace = []
    controller.show(pane: .extensions)
    XCTAssertTrue(try button("options.mail", in: controller).isEnabled, "a Space took the profile")
    withoutSpace = [work]
    controller.openExtensionOptions("mail")
    XCTAssertEqual(engine.inProfile(work) { engine.openedOptionsPages }, [])

    try press("remove.mail", in: controller)
    let sheet = try XCTUnwrap(controller.extensionRemoveSheet)
    XCTAssertEqual(sheet.sheet.view.checkbox?.isEnabled, false)
    XCTAssertEqual(sheet.sheet.view.checkbox?.toolTip, reason)
    XCTAssertEqual(ExtensionRemoveSheet.content(
      for: ExtensionAction(id: "mail", name: "Mail", canReportAbuse: true), reasonForNoReport: reason).paragraphs,
                   [.init(reason)])
    sheet.onFinish?(true)                             // the last Space went while the question was open
    XCTAssertEqual(engine.inProfile(work) { engine.uninstalledExtensions.map(\.reportAbuse) }, [false])
    XCTAssertEqual(opened, [])
    sheet.dismiss()
  }

  private static let fromStore = InstalledExtensionInfo(id: "mail", name: "Mail", version: "1.0", origin: .webStore,
                                                        hasOptionsPage: true)

  private func button(_ name: String, in controller: SettingsWindowController) throws -> NSButton {
    let root = try XCTUnwrap(controller.window?.contentView)
    return try XCTUnwrap(SettingsWindowController.view(AXID.Settings.control("extensions", name), in: root) as? NSButton)
  }

  private func press(_ name: String, in controller: SettingsWindowController) throws {
    try button(name, in: controller).performClick(nil)
  }

  func testAProfileThatIsNotOpenIsOpenedAndShown() async {
    engine.heldProfiles = [old]
    let controller = make()
    controller.show(pane: .extensions, profile: old)
    XCTAssertTrue(controller.visibleTexts().contains("Opening the Old profile..."))
    XCTAssertNil(controller.shownExtensions, "nothing acts on another profile meanwhile")
    await suspendUntil("it is asked for") { engine.waitingOpens(of: old) == 1 }
    engine.finishOpening(old)
    await suspendUntil("it is shown") { controller.visibleTexts().contains("No extensions yet") }
  }

  func testAProfileThatDoesNotOpenSaysSo() async {
    engine.failingProfiles = [old]
    let controller = make()
    controller.show(pane: .extensions, profile: old)
    await suspendUntil("the note") {
      controller.visibleTexts().contains("The Old profile didn\u{2019}t open.")
    }
    XCTAssertEqual(picker(.extensions, in: controller)?.selectedTitle, "Old", "another one can be chosen")
  }

  /// Each of the three places has the button; the profile that opens this time shows, and the keyboard stays here.
  func testAProfileThatDidNotOpenCanBeTriedAgain() async throws {
    engine.failingProfiles = [old]
    let controller = make()
    var spoken: [String] = []
    controller.onAnnounce = { spoken.append($0) }
    controller.show(pane: .extensions, profile: old)
    await suspendUntil("the note") { controller.visibleTexts().contains("The Old profile didn\u{2019}t open.") }
    for pane in [SettingsPane.sites, .shortcuts, .extensions] {
      controller.show(pane: pane)
      let button = try XCTUnwrap(retry(pane, in: controller), pane.rawValue)
      XCTAssertEqual(button.title, "Try Again")
      controller.window?.makeFirstResponder(button)
      engine.heldProfiles = [old]
      button.performClick(nil)
      XCTAssertNil(retry(pane, in: controller), "one try at a time")
      XCTAssertTrue(controller.visibleTexts().contains("Opening the Old profile..."), pane.rawValue)
      XCTAssertTrue(controller.window?.firstResponder === picker(pane, in: controller), pane.rawValue)
      await suspendUntil("it is asked for") { engine.waitingOpens(of: old) == 1 }
      engine.finishOpening(old, succeeds: false)
      await suspendUntil("the note again") { retry(pane, in: controller) != nil }
    }
    XCTAssertEqual(spoken, Array(repeating: "The Old profile didn\u{2019}t open.", count: 4))
    engine.failingProfiles = []
    engine.heldProfiles = []
    retry(.extensions, in: controller)?.performClick(nil)
    await suspendUntil("it is shown") { controller.visibleTexts().contains("No extensions yet") }
    XCTAssertNil(retry(.sites, in: controller))
  }

  private func retry(_ pane: SettingsPane, in controller: SettingsWindowController) -> ArchivePillButton? {
    guard let root = controller.window?.contentView else { return nil }
    return SettingsWindowController.view(AXID.Settings.control(pane.rawValue, "retryProfile"), in: root)
      as? ArchivePillButton
  }

  // MARK: The password page

  private static let passwords = "s list in a tab. macOS asks before a password is shown."

  /// It names the profile in front, and follows when another window was used in between.
  func testThePasswordPageNamesTheProfileItOpensIn() throws {
    front = work
    let controller = make()
    controller.show(pane: .privacy)
    XCTAssertTrue(controller.visibleTexts().contains("Opens the Work profile\u{2019}" + Self.passwords))
    front = .default
    controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
    XCTAssertTrue(controller.visibleTexts().contains("Opens the Default profile\u{2019}" + Self.passwords))
    all[0] = HistoryProfile(id: .default, name: "Personal")
    changed?()
    XCTAssertTrue(controller.visibleTexts().contains("Opens the Personal profile\u{2019}" + Self.passwords))
    let root = try XCTUnwrap(controller.window?.contentView)
    let button = SettingsWindowController.view(AXID.Settings.control("privacy", "savedPasswords"), in: root)
    try XCTUnwrap(button as? ArchivePillButton).performClick(nil)
    XCTAssertEqual(opened, ["default"])
  }

  func testWithOneProfileThePasswordPageNamesNone() throws {
    let controller = make(offers: false)
    controller.show(pane: .privacy)
    XCTAssertTrue(controller.visibleTexts().contains(
      "Opens the list in a tab. macOS asks before a password is shown."))
    let root = try XCTUnwrap(controller.window?.contentView)
    let button = SettingsWindowController.view(AXID.Settings.control("privacy", "savedPasswords"), in: root)
    try XCTUnwrap(button as? ArchivePillButton).performClick(nil)
    XCTAssertEqual(opened, ["browser"])
  }

  func testADeletedProfileGivesWayToDefault() async {
    let controller = make()
    controller.show(pane: .extensions, profile: work)
    let isGone = await engine.deleteProfile(work)
    XCTAssertTrue(isGone)
    all.removeAll { $0.id == work }
    changed?()
    XCTAssertEqual(picker(.extensions, in: controller)?.selectedTitle, "Default")
    XCTAssertEqual(controller.shownExtensionIDs, ["notes"])
  }
}
