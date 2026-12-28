import AppKit
import EngineAPI
import XCTest
@testable import EngineAPITestSupport
@testable import ShellUI

/// Settings > Sites (#133, #629; `design/site-settings`) in the real Settings window on InMemoryEngine: when the pane
/// is offered, the rows and what they open, the search, the keyboard, the reset and the worst cases. No waits:
/// every step is a synchronous call on the main actor.
@MainActor
final class SiteSettingsWindowTests: XCTestCase {
  private var controllers: [SettingsWindowController] = []
  private var suiteName = ""
  private var defaults = UserDefaults.standard
  private static let guide = "https://fieldguide.example"
  private static let meet = "https://meet.example"

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    suiteName = "dev.arkt.tests.siteSettings.\(UUID().uuidString)"
    defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
  }

  override func tearDown() async throws {
    for controller in controllers {
      controller.resetSheet?.dismiss()
      controller.window?.close()
    }
    controllers = []
    UserDefaults().removePersistentDomain(forName: suiteName)
  }

  // MARK: Fixtures

  /// An engine from before #629.
  private final class OlderEngine: EngineSiteSettings {
    func pageInfo(of tab: TabID) -> PageInfo? { nil }
    func sitesWithPermissions() -> [SitePermissions] { [] }
    func setPermission(_ kind: SitePermissionKind, to setting: PermissionSetting, forOrigin origin: String,
                       from tab: TabID) {}
    func resetPermissions(forOrigin origin: String, from tab: TabID) {}
    func pageInfoDidClose(tab: TabID) {}
    func openSiteSettings(forOrigin origin: String, from tab: TabID) {}
  }

  /// An engine that keeps its settings whatever is chosen (a policy decides them).
  private final class FixedEngine: EngineSiteSettings {
    var changesSitesWithoutTab: Bool { true }
    func pageInfo(of tab: TabID) -> PageInfo? { nil }
    func sitesWithPermissions() -> [SitePermissions] {
      let camera = SitePermission(kind: .camera, title: "Camera", setting: .block, isDefault: false)
      return [SitePermissions(origin: "https://fieldguide.example", host: "fieldguide.example", permissions: [camera])]
    }
    func setPermission(_ kind: SitePermissionKind, to setting: PermissionSetting, forOrigin origin: String,
                       from tab: TabID) {}
    func resetPermissions(forOrigin origin: String, from tab: TabID) {}
    func pageInfoDidClose(tab: TabID) {}
    func openSiteSettings(forOrigin origin: String, from tab: TabID) {}
  }

  private func engine() -> InMemoryEngine {
    let engine = InMemoryEngine()
    engine.setPermission(.camera, to: .allow, forOrigin: Self.guide)
    engine.setPermission(.location, to: .block, forOrigin: Self.guide)
    engine.setPermission(.camera, to: .allow, forOrigin: Self.meet)
    engine.setPermission(.notifications, to: .block, forOrigin: "https://news.example")
    return engine
  }

  /// Changes run at once here, unless `later` takes them.
  private func open(_ engine: (any EngineSiteSettings)?, pane: SettingsPane? = .sites,
                    later: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void = { $0() })
    -> SettingsWindowController {
    var services = SettingsServices()
    services.shortcutsMenu = { NSMenu() }
    services.siteSettings = engine
    let controller = SettingsWindowController(settings: AppSettings(defaults: defaults), services: services)
    controller.siteChangesOnNextTurn = later
    controllers.append(controller)
    controller.show(pane: pane)
    return controller
  }

  private func find<T: NSView>(_ name: String, in controller: SettingsWindowController,
                               as type: T.Type = NSView.self) throws -> T {
    let root = try XCTUnwrap(controller.window?.contentView)
    let identifier = SiteSettingsView.identifier(name)
    let found = try XCTUnwrap(Self.view(identifier, in: root), "no view \(identifier)")
    return try XCTUnwrap(found as? T, "\(identifier) is \(Swift.type(of: found))")
  }

  private static func view(_ identifier: String, in root: NSView) -> NSView? {
    if root.accessibilityIdentifier() == identifier { return root }
    for child in root.subviews {
      if let hit = view(identifier, in: child) { return hit }
    }
    return nil
  }

  private func row(_ origin: String, in controller: SettingsWindowController) throws -> SettingsRowView {
    try XCTUnwrap(try find("row.\(origin)", in: controller).enclosingSettingsRow)
  }

  private func press(_ name: String, in controller: SettingsWindowController) throws {
    try find(name, in: controller, as: NSButton.self).performClick(nil)
  }

  private func popUp(_ kind: SitePermissionKind, in controller: SettingsWindowController) throws
    -> SettingsPopUpButton {
    try find("permission.\(kind.rawValue)", in: controller, as: SettingsPopUpButton.self)
  }

  private func setting(_ kind: SitePermissionKind, of origin: String, in engine: InMemoryEngine) -> PermissionSetting? {
    engine.sitesWithPermissions().first { $0.origin == origin }?.permissions.first { $0.kind == kind }?.setting
  }

  // MARK: The pane

  func testSitesStandsBetweenPrivacyAndAdvanced() throws {
    let controller = open(engine())
    XCTAssertEqual(controller.selectedPane, .sites)
    XCTAssertEqual(controller.titleLabel.stringValue, "Sites")
    XCTAssertEqual(controller.panes.suffix(3), [.privacy, .sites, .advanced])
    let window = try XCTUnwrap(controller.window)
    let items = try controller.panes.map { pane in
      try XCTUnwrap(Self.view(AXID.Settings.tab(pane.rawValue), in: XCTUnwrap(window.contentView))
        as? SettingsPaneItemView)
    }
    XCTAssertEqual(items.map(\.frame.width), Array(repeating: 78, count: 8))
    let bar = try XCTUnwrap(items.first?.superview)
    XCTAssertGreaterThanOrEqual(bar.frame.minX, 16, "eight items fit the window")
    XCTAssertLessThanOrEqual(bar.frame.maxX, window.frame.width - 16)
    XCTAssertEqual(items.last?.toolTip, "Advanced (\u{2318}8)")
    try pressCommand("8", in: window)
    XCTAssertEqual(controller.selectedPane, .advanced)
    try pressCommand("7", in: window)
    XCTAssertEqual(controller.selectedPane, .sites)
  }

  /// No engine, or one that cannot change a site without a tab: the window is as it was, whatever was stored.
  func testAnEngineWithoutTheCallsHasNoSitesPane() throws {
    AppSettings(defaults: defaults).lastPane = .sites
    for engine in [nil, OlderEngine()] as [(any EngineSiteSettings)?] {
      let controller = open(engine, pane: nil)
      XCTAssertEqual(controller.selectedPane, .general)
      XCTAssertEqual(controller.panes.count, 7)
      let window = try XCTUnwrap(controller.window), root = try XCTUnwrap(window.contentView)
      XCTAssertNil(Self.view(AXID.Settings.tab("sites"), in: root))
      let last = try XCTUnwrap(Self.view(AXID.Settings.tab("advanced"), in: root) as? SettingsPaneItemView)
      XCTAssertEqual(last.frame.width, 84)
      XCTAssertEqual(last.toolTip, "Advanced (\u{2318}7)")
      controller.show(pane: .sites)
      XCTAssertEqual(controller.selectedPane, .general, "a link to the pane changes nothing")
      controller.show(sitesMatching: "fieldguide.example")
      XCTAssertEqual(controller.selectedPane, .general)
      try pressCommand("7", in: window)
      XCTAssertEqual(controller.selectedPane, .advanced)
      AppSettings(defaults: defaults).lastPane = .sites
    }
  }

  private func pressCommand(_ key: String, in window: NSWindow) throws {
    let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                               windowNumber: window.windowNumber, context: nil, characters: key,
                                               charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0))
    XCTAssertTrue(window.performKeyEquivalent(with: event), "Command-\(key)")
  }

  // MARK: The list

  func testTheListShowsEachSiteWithItsSummary() throws {
    let controller = open(engine())
    let first = try row(Self.guide, in: controller)
    XCTAssertEqual(first.labelText, "fieldguide.example")
    XCTAssertEqual(first.captionText, "Camera allowed, location blocked")
    XCTAssertEqual(try find("filter", in: controller, as: SettingsPopUpButton.self).items,
                   ["All permissions", "Location", "Camera", "Notifications"])
    XCTAssertEqual(controller.primaryActionCount(in: .sites), 0)
    let button = try find("row.\(Self.guide)", in: controller, as: NSButton.self)
    XCTAssertEqual(button.cell?.accessibilityLabel(), "fieldguide.example")
    XCTAssertEqual(button.cell?.accessibilityHelp(), "Shows its permissions")
    XCTAssertFalse(button.isAccessibilityExpanded())
  }

  func testWithoutASiteThereIsOneLineAndNothingToSearch() throws {
    let controller = open(InMemoryEngine())
    let texts = controller.visibleTexts()
    XCTAssertTrue(texts.contains("No site has its own settings yet."))
    for name in ["search", "filter"] { XCTAssertTrue(try find(name, in: controller).isHidden, name) }
  }

  func testSearchKeepsTheWindowAndEscapeClearsItFirst() throws {
    let controller = open(engine())
    let window = try XCTUnwrap(controller.window)
    let height = window.frame.height
    let view = try XCTUnwrap(controller.siteSettingsView)
    window.makeFirstResponder(view.search)
    let editor = try XCTUnwrap(view.search.currentEditor() as? NSTextView)
    editor.insertText("meet", replacementRange: editor.selectedRange())
    XCTAssertEqual(view.model.shownSites.map(\.name), ["meet.example"])
    XCTAssertNil(Self.view(SiteSettingsView.identifier("row.\(Self.guide)"), in: view))
    XCTAssertEqual(window.frame.height, height, "typing does not move the window's edge")
    XCTAssertTrue(view.search.currentEditor() === editor, "the cursor stays in the field")
    editor.insertText("ing", replacementRange: editor.selectedRange())
    XCTAssertTrue(controller.visibleTexts().contains("No results"))

    editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    XCTAssertEqual(view.search.stringValue, "")
    XCTAssertEqual(view.model.shownSites.count, 3)
    XCTAssertTrue(window.isVisible)
    controller.cancelOperation(nil)
    XCTAssertFalse(window.isVisible, "a second Escape closes Settings")
  }

  func testAPermissionNarrowsTheList() throws {
    let controller = open(engine())
    try find("filter", in: controller, as: SettingsPopUpButton.self).select("Camera")
    XCTAssertEqual(controller.siteSettingsView?.model.shownSites.map(\.name), ["fieldguide.example", "meet.example"])
    try find("filter", in: controller, as: SettingsPopUpButton.self).select("All permissions")
    XCTAssertEqual(controller.siteSettingsView?.model.shownSites.count, 3)
  }

  /// The site panel's way in: the pane with one host in the search.
  func testShowMatchingOpensThePaneOnOneSite() throws {
    let controller = open(engine(), pane: .general)
    controller.show(sitesMatching: "meet.example")
    XCTAssertEqual(controller.selectedPane, .sites)
    XCTAssertEqual(controller.siteSettingsView?.search.stringValue, "meet.example")
    XCTAssertEqual(controller.siteSettingsView?.model.shownSites.map(\.name), ["meet.example"])
    controller.window?.close()
    controller.show(pane: .sites)
    XCTAssertEqual(controller.siteSettingsView?.search.stringValue, "", "a new window starts with every site")
  }

  // MARK: An open site

  func testARowOpensInPlaceAndAChoiceAppliesAtOnce() throws {
    let engine = engine()
    let controller = open(engine)
    let window = try XCTUnwrap(controller.window)
    let height = window.frame.height
    try press("row.\(Self.guide)", in: controller)
    XCTAssertGreaterThan(window.frame.height, height, "the window follows")
    let button = try find("row.\(Self.guide)", in: controller, as: NSButton.self)
    XCTAssertTrue(button.isAccessibilityExpanded())
    XCTAssertEqual(button.accessibilityHelp(), "Hides its permissions")
    let camera = try popUp(.camera, in: controller)
    XCTAssertEqual(camera.items, ["Allow", "Ask", "Block"])
    XCTAssertEqual(camera.selectedTitle, "Allow")
    XCTAssertEqual(camera.cell?.accessibilityLabel(), "Camera for fieldguide.example")
    camera.select("Block")
    XCTAssertEqual(setting(.camera, of: Self.guide, in: engine), .block)
    XCTAssertTrue(try popUp(.camera, in: controller) === camera, "the pop-up stays where it is")

    camera.select("Ask")
    XCTAssertNil(setting(.camera, of: Self.guide, in: engine))
    XCTAssertTrue(try popUp(.camera, in: controller) === camera, "it can be taken back")
    try popUp(.location, in: controller).select("Ask")
    XCTAssertFalse(try find("reset", in: controller, as: NSButton.self).isEnabled, "nothing is left to reset")
    try press("row.\(Self.guide)", in: controller)
    XCTAssertNil(Self.view(SiteSettingsView.identifier("row.\(Self.guide)"), in: try XCTUnwrap(window.contentView)))
  }

  func testAChoiceTheEngineRefusesGoesBack() throws {
    let controller = open(FixedEngine())
    try press("row.\(Self.guide)", in: controller)
    let camera = try popUp(.camera, in: controller)
    camera.select("Allow")
    XCTAssertEqual(camera.selectedTitle, "Block")
  }

  func testAChangeInAPageShowsWhenSettingsComesForward() throws {
    let engine = engine()
    let controller = open(engine)
    try press("row.\(Self.guide)", in: controller)
    let camera = try popUp(.camera, in: controller)
    engine.setPermission(.camera, to: .block, forOrigin: Self.guide)
    engine.setPermission(.camera, to: .block, forOrigin: Self.meet)
    controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
    XCTAssertEqual(camera.selectedTitle, "Block")
    XCTAssertTrue(try popUp(.camera, in: controller) === camera)
    XCTAssertEqual(try row(Self.meet, in: controller).captionText, "Camera blocked")
  }

  // MARK: Reset

  func testResetSiteAsksWithFocusOnCancel() throws {
    let engine = engine()
    let controller = open(engine)
    try press("row.\(Self.guide)", in: controller)
    XCTAssertEqual(try find("reset", in: controller, as: NSButton.self).title, "Reset Site...")
    try press("reset", in: controller)
    let sheet = try XCTUnwrap(controller.resetSheet)
    XCTAssertTrue(controller.window?.attachedSheet === sheet.window)
    XCTAssertEqual(sheet.view.titleField.stringValue, "Reset settings for fieldguide.example?")
    XCTAssertEqual(sheet.view.paragraphFields.map(\.stringValue),
                   ["The permissions shown here go back to their defaults. Cookies, site data and any settings for "
                     + "the whole domain stay."])
    XCTAssertEqual(sheet.view.primaryButton.title, "Reset Site")
    XCTAssertEqual(sheet.view.primaryButton.style, .destructive)
    XCTAssertEqual(sheet.view.primaryButton.keyEquivalent, "", "Return resets nothing")
    XCTAssertTrue(sheet.window?.firstResponder === sheet.view.cancelButton)
    try XCTUnwrap(sheet.view.cancelButton).performClick(nil)
    XCTAssertEqual(engine.sitesWithPermissions().count, 3)
    XCTAssertNil(controller.resetSheet)

    try press("reset", in: controller)
    try XCTUnwrap(controller.resetSheet).view.primaryButton.performClick(nil)
    XCTAssertEqual(engine.sitesWithPermissions().map(\.host), ["meet.example", "news.example"])
    XCTAssertEqual(controller.siteSettingsView?.model.shownSites.count, 2)
  }

  /// Two ports of one host are two sites: the row, VoiceOver and the question name the port, and only one is reset.
  func testTwoPortsOfOneHostAreToldApart() throws {
    let engine = InMemoryEngine()
    let plain = "http://localhost:3000", secure = "https://localhost:8080"
    for origin in [plain, secure] { engine.setPermission(.camera, to: .allow, forOrigin: origin) }
    let controller = open(engine)
    for origin in [plain, secure] {
      XCTAssertEqual(try row(origin, in: controller).labelText, origin)
      XCTAssertEqual(try find("row.\(origin)", in: controller, as: NSButton.self).cell?.accessibilityLabel(), origin)
    }
    try press("row.\(secure)", in: controller)
    XCTAssertEqual(try popUp(.camera, in: controller).cell?.accessibilityLabel(), "Camera for \(secure)")
    try press("reset", in: controller)
    let sheet = try XCTUnwrap(controller.resetSheet)
    XCTAssertEqual(sheet.view.titleField.stringValue, "Reset settings for \(secure)?")
    sheet.view.primaryButton.performClick(nil)
    XCTAssertEqual(engine.sitesWithPermissions().map(\.origin), [plain])
  }

  /// A long name without https keeps "http://" before the dots and its port, in the row and in the question.
  func testALongNameKeepsItsSchemeAndPort() throws {
    let origin = "http://bank.example." + String(repeating: "long-label.", count: 12) + "other.example:8443"
    let engine = InMemoryEngine()
    engine.setPermission(.camera, to: .allow, forOrigin: origin)
    let controller = open(engine)
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    let shown = try row(origin, in: controller).shownLabel
    XCTAssertTrue(shown.hasPrefix("http://\u{2026}long-label."), shown)
    XCTAssertTrue(shown.hasSuffix(".other.example:8443"), shown)
    try press("row.\(origin)", in: controller)
    try press("reset", in: controller)
    let title = try XCTUnwrap(controller.resetSheet).view.titleField.stringValue
    XCTAssertTrue(title.hasPrefix("Reset settings for http://\u{2026}long-label."), title)
    XCTAssertTrue(title.hasSuffix(".other.example:8443?"), title)
  }

  /// A site with nothing but permissions the list has no row for: it says so, and Reset Site takes it off the list.
  func testOtherPermissionsHaveALineAndCanBeReset() throws {
    let engine = InMemoryEngine()
    engine.setOtherPermissions(forOrigin: Self.guide)
    let controller = open(engine)
    XCTAssertEqual(try row(Self.guide, in: controller).captionText, "Other permissions")
    try press("row.\(Self.guide)", in: controller)
    let details = try XCTUnwrap(controller.siteSettingsView?.openDetails)
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    let line = try XCTUnwrap(details.othersRow)
    XCTAssertEqual(line.labelText, "Other permissions")
    XCTAssertLessThanOrEqual(line.frame.maxY, details.resetButton.frame.minY)
    XCTAssertLessThanOrEqual(details.resetButton.frame.maxY, details.reloadLabel.frame.minY)
    XCTAssertLessThanOrEqual(details.reloadLabel.frame.maxY, details.bounds.height)
    XCTAssertTrue(details.resetButton.isEnabled)
    try press("reset", in: controller)
    try XCTUnwrap(controller.resetSheet).view.primaryButton.performClick(nil)
    XCTAssertTrue(engine.sitesWithPermissions().isEmpty)
    XCTAssertTrue(controller.visibleTexts().contains("No site has its own settings yet."))
  }

  /// The engine keeps the site after a reset (a setting for the whole domain): nothing claims that it was reset.
  func testAResetThatChangesNothingSaysSo() throws {
    let controller = open(FixedEngine())
    let view = try XCTUnwrap(controller.siteSettingsView)
    var said: [String] = []
    view.announce = { said.append($0) }
    try press("row.\(Self.guide)", in: controller)
    let label = try XCTUnwrap(view.openDetails).keptLabel
    XCTAssertTrue(label.isHidden)
    try press("reset", in: controller)
    try XCTUnwrap(controller.resetSheet).view.primaryButton.performClick(nil)
    XCTAssertFalse(label.isHidden)
    view.layoutSubtreeIfNeeded()
    XCTAssertGreaterThanOrEqual(label.frame.width, label.intrinsicContentSize.width, "the whole line fits")
    XCTAssertEqual(said, ["fieldguide.example: A wider setting still applies, such as one for the whole domain."])
  }

  /// A menu's run loop: the engine is asked and read only after it, and the pop-up shows the choice meanwhile.
  func testAChoiceReachesTheEngineAfterTheMenu() throws {
    let engine = engine()
    var waiting: [@MainActor () -> Void] = []
    let controller = open(engine, later: { waiting.append($0) })
    try press("row.\(Self.guide)", in: controller)
    let camera = try popUp(.camera, in: controller)
    camera.select("Block")
    XCTAssertEqual(setting(.camera, of: Self.guide, in: engine), .allow)
    XCTAssertEqual(camera.selectedTitle, "Block")
    XCTAssertEqual(waiting.count, 1)
    waiting.forEach { $0() }
    XCTAssertEqual(setting(.camera, of: Self.guide, in: engine), .block)
    XCTAssertEqual(camera.selectedTitle, "Block")
  }

  /// A name that starts like a bank and belongs to someone else: its end stays in sight, and VoiceOver hears it all.
  func testALongNameKeepsItsEnd() throws {
    let host = "bank.example." + String(repeating: "long-label.", count: 12) + "other.example"
    let engine = InMemoryEngine()
    engine.setPermission(.camera, to: .allow, forOrigin: "https://\(host)")
    let controller = open(engine)
    let button = try find("row.https://\(host)", in: controller, as: NSButton.self)
    XCTAssertEqual(button.cell?.accessibilityLabel(), host)
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    let shown = try row("https://\(host)", in: controller).shownLabel
    XCTAssertTrue(shown.hasPrefix("\u{2026}long-label."), shown)
    XCTAssertTrue(shown.hasSuffix("long-label.other.example"), shown)

    try press("row.https://\(host)", in: controller)
    try press("reset", in: controller)
    let title = try XCTUnwrap(controller.resetSheet).view.titleField.stringValue
    XCTAssertLessThan(title.count, 110)
    XCTAssertTrue(title.hasPrefix("Reset settings for \u{2026}"), title)
    XCTAssertTrue(title.hasSuffix("long-label.other.example?"), title)
    XCTAssertFalse(title.contains("bank.example"), title)
  }

  /// One name without a dot loses its end, in the row and in the question: what is left never reads as another site.
  /// The text fits, so AppKit cuts nothing more and shows no expansion tip.
  func testAVeryLongSingleNameNeverShowsItsEnd() throws {
    let name = String(repeating: "a-very-long-machine-name-", count: 5) + "google"
    let engine = InMemoryEngine()
    let origins = ["https://\(name)", "http://\(name)1", "https://\(name)2:8443", "http://\(name)3:8443"]
    for origin in origins { engine.setPermission(.camera, to: .allow, forOrigin: origin) }
    let controller = open(engine)
    for origin in origins {
      controller.window?.contentView?.layoutSubtreeIfNeeded()
      let row = try row(origin, in: controller)
      let start = origin.hasPrefix("http://") ? "http://a-very" : "a-very"
      let end = origin.hasSuffix(":8443") ? "\u{2026}:8443" : "\u{2026}"
      XCTAssertTrue(row.shownLabel.hasPrefix(start) && row.shownLabel.hasSuffix(end), row.shownLabel)
      XCTAssertTrue(row.labelFits, row.shownLabel)
      try press("row.\(origin)", in: controller)
      try press("reset", in: controller)
      let sheet = try XCTUnwrap(controller.resetSheet)
      let title = sheet.view.titleField.stringValue
      XCTAssertTrue(title.hasPrefix("Reset settings for \(start)") && title.hasSuffix("\(end)?"), title)
      try XCTUnwrap(sheet.view.cancelButton).performClick(nil)
      try press("row.\(origin)", in: controller)
    }
  }

  // MARK: Paused, and Auto Picture in Picture

  /// Blocked by the engine for a week: the pop-up says "Paused" with no choice marked, a note says why, and Block is a
  /// choice like the others. The focus stays on the pop-up although its row loses the note.
  func testAPausedPermissionSaysSoUntilTheUserChooses() throws {
    let engine = InMemoryEngine()
    engine.pausePermission(.location, forOrigin: Self.guide)
    let controller = open(engine)
    let window = try XCTUnwrap(controller.window)
    XCTAssertEqual(try row(Self.guide, in: controller).captionText, "Location blocked for a week")
    try press("row.\(Self.guide)", in: controller)
    let location = try popUp(.location, in: controller)
    XCTAssertEqual(location.selectedTitle, "Paused")
    XCTAssertEqual(location.items, ["Allow", "Ask", "Block"])
    XCTAssertEqual(location.cell?.accessibilityHelp(), "Blocked for a week after several unanswered questions")
    let details = try XCTUnwrap(controller.siteSettingsView?.openDetails)
    window.contentView?.layoutSubtreeIfNeeded()
    let line = try XCTUnwrap(details.rows.first), note = try XCTUnwrap(line.note)
    XCTAssertGreaterThanOrEqual(note.frame.width, note.intrinsicContentSize.width, "the whole reason fits")
    XCTAssertTrue(line.bounds.contains(note.frame))
    XCTAssertTrue(details.resetButton.isEnabled)
    XCTAssertTrue(window.makeFirstResponder(location))

    location.select("Block")
    let after = try popUp(.location, in: controller)
    XCTAssertEqual(after.selectedTitle, "Block")
    XCTAssertTrue(window.firstResponder === after)
    XCTAssertNil(controller.siteSettingsView?.openDetails?.rows.first?.note)
    XCTAssertEqual(setting(.location, of: Self.guide, in: engine), .block)
    XCTAssertEqual(engine.sitesWithPermissions().first?.permissions.first?.isDefault, false, "it lasts")
  }

  /// As in the page info panel (#781): a policy's setting shows, with its note, and neither the pop-up nor Reset Site
  /// changes it. The row follows when the policy starts or ends.
  func testAManagedPermissionShowsAndCannotBeChanged() throws {
    let engine = InMemoryEngine()
    engine.setManagedPermission(.location, to: .block, forOrigin: Self.guide)
    let controller = open(engine)
    try press("row.\(Self.guide)", in: controller)
    let location = try popUp(.location, in: controller)
    XCTAssertEqual(location.selectedTitle, "Block")
    XCTAssertFalse(location.isEnabled)
    XCTAssertEqual(location.cell?.accessibilityHelp(), "Set by a policy or an extension")
    XCTAssertEqual(controller.siteSettingsView?.openDetails?.resetButton.isEnabled, false)

    engine.setPermission(.location, to: .allow, forOrigin: Self.guide)
    engine.setManagedPermission(.location, to: nil, forOrigin: Self.guide)
    engine.setPermission(.location, to: .allow, forOrigin: Self.guide)
    controller.siteSettingsView?.refresh()
    XCTAssertTrue(try popUp(.location, in: controller).isEnabled)
    XCTAssertEqual(try popUp(.location, in: controller).selectedTitle, "Allow")
    XCTAssertNil(controller.siteSettingsView?.openDetails?.rows.first?.note)
  }

  /// An engine that reports a policy and a pause: the row shows the policy's setting, not "Paused".
  func testAManagedPermissionIsNotShownAsPaused() {
    let camera = SitePermission(kind: .camera, title: "Camera", setting: .allow, isDefault: false, isManaged: true,
                                isBlockedAfterUnansweredQuestions: true)
    let row = SitePermissionSettingRow(camera, site: "fieldguide.example")
    XCTAssertEqual(row.popUp.selectedTitle, "Allow")
    XCTAssertEqual(row.note?.stringValue, PageInfoModel.managedNote)
    XCTAssertFalse(row.popUp.isEnabled)
  }

  func testAutoPictureInPictureHasASwitchUnderThePermissions() throws {
    let engine = engine()
    engine.defaultAutoPictureInPicture = true
    engine.setAutoPictureInPicture(false, forOrigin: Self.guide)
    let controller = open(engine)
    try press("row.\(Self.guide)", in: controller)
    let details = try XCTUnwrap(controller.siteSettingsView?.openDetails)
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    let line = try XCTUnwrap(details.switchRow)
    XCTAssertEqual(line.frame.minY, details.rows.last?.frame.maxY)
    XCTAssertLessThanOrEqual(line.frame.maxY, details.resetButton.frame.minY)
    let toggle = try find("autoPictureInPicture", in: controller, as: SettingsSwitch.self)
    XCTAssertEqual(toggle.cell?.accessibilityLabel(), "Auto Picture in Picture for fieldguide.example")
    XCTAssertFalse(toggle.isOn)
    toggle.performClick(nil)
    XCTAssertNil(engine.sitesWithPermissions().first?.autoPictureInPicture)
    XCTAssertTrue(try find("autoPictureInPicture", in: controller) === toggle, "it stays until the site closes")
    toggle.performClick(nil)
    XCTAssertEqual(engine.sitesWithPermissions().first?.autoPictureInPicture?.isOn, false)
    try press("reset", in: controller)
    let sheet = try XCTUnwrap(controller.resetSheet)
    XCTAssertEqual(sheet.view.paragraphFields.map(\.stringValue),
                   [PageInfoModel.resetText(hasAutoPictureInPicture: true)], "the words of the site panel")
    sheet.view.primaryButton.performClick(nil)
    XCTAssertFalse(engine.sitesWithPermissions().contains { $0.origin == Self.guide })
    try press("row.\(Self.meet)", in: controller)
    XCTAssertNil(controller.siteSettingsView?.openDetails?.switchRow, "at the default there is no row")
  }

  // MARK: Keyboard

  /// Tab goes through the title row, then the sites with what is open.
  func testTheKeysReachEveryControlInOrder() throws {
    let controller = open(engine())
    try press("row.\(Self.guide)", in: controller)
    let names = ["filter", "search", "row.\(Self.guide)", "permission.location", "permission.camera", "reset",
                 "row.\(Self.meet)", "row.https://news.example"]
    let views = try names.map { try find($0, in: controller) }
    for (index, view) in views.dropLast().enumerated() {
      XCTAssertTrue(view.nextKeyView === views[index + 1], "\(names[index]) leads to \(names[index + 1])")
    }
  }

  func testTheFocusStaysOnTheRowAndMovesOnWhenItsSiteGoes() throws {
    let controller = open(engine())
    let window = try XCTUnwrap(controller.window)
    XCTAssertTrue(window.makeFirstResponder(try find("row.\(Self.guide)", in: controller)))
    try press("row.\(Self.guide)", in: controller)
    XCTAssertTrue(window.firstResponder === (try find("row.\(Self.guide)", in: controller)), "the row it opened")
    XCTAssertTrue(window.makeFirstResponder(try find("reset", in: controller)))
    try press("reset", in: controller)
    try XCTUnwrap(controller.resetSheet).view.primaryButton.performClick(nil)
    XCTAssertTrue(window.firstResponder === (try find("row.\(Self.meet)", in: controller)), "the row in its place")
  }

  // MARK: Worst cases

  func testAVeryLongNameStaysInsideTheRow() throws {
    let long = "https://a-very-long-name-for-a-field-guide-with-many-words-and-one-more-label"
      + String(repeating: ".archive", count: 12) + ".fieldguide.example"
    let engine = InMemoryEngine()
    for kind in SitePermissionKind.allCases {
      let other = InMemoryEngine.options(kind).first { $0 != InMemoryEngine.defaultSetting(kind) }
      engine.setPermission(kind, to: try XCTUnwrap(other), forOrigin: long)
    }
    let controller = open(engine)
    let closed = try row(long, in: controller)
    XCTAssertLessThan(closed.frame.height, 60, "one line for the name and one for the summary")
    try press("row.\(long)", in: controller)
    let opened = try row(long, in: controller)
    XCTAssertGreaterThan(opened.frame.height, closed.frame.height, "the open name wraps")
    let view = try XCTUnwrap(controller.siteSettingsView)
    view.layoutSubtreeIfNeeded()
    func check(_ parent: NSView) {
      for child in parent.subviews where !child.isHidden && !(child is KeyboardFocusRingView) {
        XCTAssertLessThanOrEqual(child.convert(child.bounds, to: view).maxX, view.bounds.width + 0.5, "\(child)")
        if child is NSButton || child is SettingsBlockView { check(child) }
      }
    }
    check(view)
    XCTAssertEqual(view.model.sites.first?.permissions.count, SitePermissionKind.allCases.count)
  }

  func testManySitesScroll() throws {
    let engine = InMemoryEngine()
    for index in 0..<500 {
      engine.setPermission(.camera, to: .block, forOrigin: "https://site\(index).example")
    }
    let start = ContinuousClock.now
    let controller = open(engine)
    let opened = ContinuousClock.now
    controller.siteSettingsView?.setSearch("site49")
    let searched = ContinuousClock.now
    controller.siteSettingsView?.setSearch("")
    print("siteSettings.500: open \(opened - start), search \(searched - opened), "
      + "clear \(ContinuousClock.now - searched)")
    XCTAssertEqual(controller.siteSettingsView?.model.shownSites.count, 500)
    let window = try XCTUnwrap(controller.window)
    let limit = try XCTUnwrap(window.screen ?? NSScreen.main).visibleFrame.height - SettingsMetrics.screenMargin
    XCTAssertLessThanOrEqual(window.frame.height, limit + 0.5)
  }
}
