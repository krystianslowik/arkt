import AppKit
import EngineAPI
import EngineAPITestSupport
import XCTest
import CoreBridge
import SidebarModel
@testable import ShellUI

/// Who gets a shortcut first (#441) in Settings and in a window whose page reports its keys.
@MainActor
final class ShortcutPriorityWindowTests: XCTestCase {
  private let reload = ShortcutActionID("page.reload"), newTab = ShortcutActionID("newTab")
  private let sidebar = ShortcutActionID("toggleSidebarVisibility")
  private let titles = ["Arkt first", "Website first", "Press twice for Arkt"]
  private var suite = ""
  private var savedMenu: NSMenu?
  private var close: [() -> Void] = []

  /// Counts the menu's action.
  private final class Runs: NSObject {
    var count = 0
    var onRun: (() -> Void)?
    @objc func run(_ sender: Any?) {
      count += 1
      onRun?()
    }
  }

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    suite = "dev.arkt.tests.priorityWindow.\(UUID().uuidString)"
    savedMenu = NSApp.mainMenu
  }

  override func tearDown() async throws {
    close.forEach { $0() }
    close = []
    NSApp.mainMenu = savedMenu
    UserDefaults().removePersistentDomain(forName: suite)
  }

  private func model(of menu: NSMenu) throws -> ShortcutEditorModel {
    let model = ShortcutEditorModel(catalog: ShortcutCatalog.definitions(from: menu),
                                    defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
    ShortcutCatalog.bind(model: model, to: menu)
    close.append { ShortcutCatalog.unbind(from: menu) }
    return model
  }

  private func settings(_ appearance: NSAppearance.Name? = nil) throws
    -> (SettingsWindowController, ShortcutEditorModel) {
    let menu = MainMenu.make(commands: AppCommands()).menu
    let model = try model(of: menu)
    var services = SettingsServices()
    services.shortcutsMenu = { menu }
    services.shortcutEditor = model
    let controller = SettingsWindowController(
      settings: AppSettings(defaults: try XCTUnwrap(UserDefaults(suiteName: suite))), services: services)
    close.append { controller.window?.close() }
    controller.window?.appearance = appearance.flatMap(NSAppearance.init(named:))
    controller.show(pane: .shortcuts)
    return (controller, model)
  }

  private func view<T: NSView>(_ identifier: String, in controller: SettingsWindowController, as type: T.Type) -> T? {
    func find(_ view: NSView) -> T? {
      if view.accessibilityIdentifier() == identifier, let found = view as? T { return found }
      return view.subviews.lazy.compactMap(find).first
    }
    return controller.window?.contentView.flatMap(find)
  }

  private func popUp(_ id: ShortcutActionID, in controller: SettingsWindowController) -> SettingsPopUpButton? {
    view("settings.shortcuts.priority.\(id.rawValue)", in: controller, as: SettingsPopUpButton.self)
  }

  private func recorder(_ id: ShortcutActionID, in controller: SettingsWindowController) throws -> NSButton {
    try XCTUnwrap(view("settings.shortcuts.record.\(id.rawValue)", in: controller, as: NSButton.self))
  }

  private func choose(_ title: String, for id: ShortcutActionID, in controller: SettingsWindowController) throws {
    let item = try XCTUnwrap(recorder(id, in: controller).menu?.item(withTitle: title))
    NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item)
  }

  // MARK: Settings

  func testOnlyAChangedRowHasThePopUp() throws {
    let (controller, model) = try settings()
    XCTAssertNil(popUp(reload, in: controller), "untouched rows stay as they are")
    XCTAssertFalse(try XCTUnwrap(controller.shortcutResetAll).isEnabled)
    try choose("Press twice for Arkt", for: reload, in: controller)
    let shown = try XCTUnwrap(popUp(reload, in: controller))
    XCTAssertEqual(shown.items, titles)
    XCTAssertEqual(shown.selectedTitle, "Press twice for Arkt")
    XCTAssertEqual(shown.accessibilityLabel(), "Priority for Reload This Page")
    XCTAssertTrue(try XCTUnwrap(controller.shortcutResetAll).isEnabled, "a choice alone can be reset")

    shown.select("Arkt first")
    XCTAssertEqual(model.priority(for: reload), .arkt)
    XCTAssertEqual(try recorder(reload, in: controller).menu?.item(withTitle: "Arkt first")?.state, .on)
    shown.select("Website first")
    XCTAssertFalse(model.hasChanges)
    XCTAssertNil(popUp(reload, in: controller), "back at its default")
  }

  /// A changed row of New Tab says why it has no choice; its context menu does too.
  func testAFixedCommandShowsTheReasonInsteadOfAChoice() throws {
    let (controller, model) = try settings()
    model.setBinding(ShortcutBinding(key: "j", modifiers: [.control, .option]), for: newTab)
    XCTAssertNil(popUp(newTab, in: controller))
    let recorder = try recorder(newTab, in: controller)
    XCTAssertEqual(recorder.enclosingSettingsRow?.captionText, "Always Arkt first, so no page can take it.")
    let shown = try XCTUnwrap(recorder.menu).items.filter { !$0.isHidden && titles.contains($0.title) }
    XCTAssertEqual(shown.map(\.title), ["Arkt first"])
    XCTAssertEqual(shown.first?.isEnabled, false)
    XCTAssertEqual(shown.first?.subtitle, "Always Arkt first, so no page can take it.")
  }

  func testWebsiteFirstIsOffForAKeyWithoutCommand() throws {
    let (controller, model) = try settings()
    model.setBinding(ShortcutBinding(key: "j", modifiers: [.control, .option]), for: sidebar)
    let shown = try XCTUnwrap(popUp(sidebar, in: controller))
    shown.select("Website first")
    XCTAssertEqual(model.priority(for: sidebar), .arkt)
    XCTAssertEqual(shown.selectedTitle, "Arkt first")
    XCTAssertEqual(shown.unavailable, ["Website first": "Needs a shortcut with Command."])
    XCTAssertEqual(try recorder(sidebar, in: controller).menu?.item(withTitle: "Website first")?.isEnabled, false)
    shown.select("Press twice for Arkt")
    XCTAssertEqual(model.priority(for: sidebar), .pressTwice)
  }

  /// A choice rebuilds the rows; the keyboard must not fall back to the window.
  func testTheKeyboardStaysInTheRow() throws {
    let (controller, model) = try settings()
    let window = try XCTUnwrap(controller.window)
    model.setPriority(.arkt, for: reload)
    let shown = try XCTUnwrap(popUp(reload, in: controller))
    XCTAssertTrue(window.makeFirstResponder(shown))
    shown.select("Press twice for Arkt")
    XCTAssertTrue(window.firstResponder === shown)
    shown.select("Website first")
    XCTAssertTrue(window.firstResponder === (try recorder(reload, in: controller)), "the pop-up is gone")
  }

  func testEditTheShortcutOpensItsRow() throws {
    let (controller, _) = try settings()
    controller.show(pane: .general)
    controller.show(shortcut: reload)
    XCTAssertEqual(controller.selectedPane, .shortcuts)
    XCTAssertTrue(controller.window?.firstResponder === (try recorder(reload, in: controller)))
  }

  // MARK: A page's keys

  private func key(_ text: String, _ flags: NSEvent.ModifierFlags, code: UInt16, at time: TimeInterval = 0,
                   isRepeat: Bool = false, in window: NSWindow) throws -> NSEvent {
    try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: time,
                                   windowNumber: window.windowNumber, context: nil, characters: text,
                                   charactersIgnoringModifiers: text, isARepeat: isRepeat, keyCode: code))
  }

  /// A window, its page, and a main menu with Reload on `flags`-J.
  private func page(_ flags: NSEvent.ModifierFlags) throws
    -> (harness: EngineHarnessWindow, tab: TabID, model: ShortcutEditorModel, runs: Runs, event: NSEvent) {
    let engine = InMemoryEngine()
    engine.reportsPageKeys = true
    let harness = EngineHarnessWindow(try EngineWorld.make().sidebar, engine: engine)
    close.append { harness.controller.close() }
    let runs = Runs(), menu = ShortcutMenu(), top = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
    let sub = NSMenu(title: "View")
    let item = NSMenuItem(title: "Reload", action: #selector(Runs.run(_:)), keyEquivalent: "j")
    item.keyEquivalentModifierMask = flags
    item.target = runs
    sub.addItem(item)
    top.submenu = sub
    menu.addItem(top)
    let model = ShortcutEditorModel(
      catalog: [ShortcutDefinition(id: reload, title: "Reload",
                                   defaultBinding: ShortcutBinding(key: "j", modifiers: flags))],
      defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
    model.pagesReturnAllKeys = true
    ShortcutCatalog.bind(model: model, to: menu)
    close.append { [runs] in
      ShortcutCatalog.unbind(from: menu)
      runs.count = 0                                            // keeps the item's weak target alive until here
    }
    NSApp.mainMenu = menu
    let window = try XCTUnwrap(harness.controller.window)
    let view = try XCTUnwrap(engine.contentView(for: try XCTUnwrap(harness.controller.currentTab)))
    XCTAssertTrue(window.makeFirstResponder(view))                // "press twice" counts for a page only
    return (harness, try XCTUnwrap(harness.controller.currentTab), model, runs,
            try key("j", flags, code: 38, in: window))
  }

  /// Both windows ask the user's choice before they hand a key to the page.
  func testBothWindowsFollowTheChoice() throws {
    let page = try page(.command)
    let little = LittleArktWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400))
    close.append { little.close() }
    little.pageHasKeyboard = { true }                           // a bare window has no page
    // Both windows share what ran when, so the second one's presses come later, as they do for a user.
    for (start, window) in [(0, try XCTUnwrap(page.harness.controller.window)), (10, little)] as [(Double, NSWindow)] {
      page.runs.count = 0
      page.model.setPriority(nil, for: reload)
      XCTAssertFalse(window.performKeyEquivalent(with: try key("j", .command, code: 38, at: start + 1, in: window)))
      page.model.setPriority(.arkt, for: reload)
      XCTAssertTrue(window.performKeyEquivalent(with: try key("j", .command, code: 38, at: start + 2, in: window)))
      XCTAssertEqual(page.runs.count, 1)
      page.model.setPriority(.pressTwice, for: reload)
      XCTAssertFalse(window.performKeyEquivalent(with: try key("j", .command, code: 38, at: start + 3, in: window)))
      XCTAssertEqual(page.runs.count, 1, "the page's turn")
      XCTAssertTrue(window.performKeyEquivalent(with: try key("j", .command, code: 38, at: start + 3.5, in: window)))
      XCTAssertEqual(page.runs.count, 2)
    }
  }

  /// A command can wait in a run loop (Quit while Arkt saves), and the window gets the next key meanwhile.
  func testAKeyDuringACommandReachesTheWindow() throws {
    let page = try page(.command)
    page.model.setPriority(.arkt, for: reload)
    let little = LittleArktWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400))
    close.append { little.close() }
    for window in [try XCTUnwrap(page.harness.controller.window), little] {
      page.runs.count = 0
      let other = try key("k", .command, code: 40, at: 1.5, in: window)
      let again = try key("j", .command, code: 38, at: 1.6, in: window)
      page.runs.onRun = { [runs = page.runs] in
        runs.onRun = nil
        XCTAssertFalse(window.performKeyEquivalent(with: other))
        XCTAssertTrue(window.performKeyEquivalent(with: again))
      }
      XCTAssertTrue(window.performKeyEquivalent(with: try key("j", .command, code: 38, at: 1, in: window)))
      XCTAssertEqual(page.runs.count, 2)
    }
  }

  /// "Runs at once when unused": also without Command, where the engine does not ask the menu itself.
  func testAnUnusedKeyWithoutCommandRunsTheCommand() throws {
    let page = try page([.control, .option])
    page.harness.engine.pressPageKey(page.event, in: page.tab, used: false)
    XCTAssertEqual(page.runs.count, 0, "no choice, nothing new")
    page.model.setPriority(.pressTwice, for: reload)
    page.harness.engine.pressPageKey(page.event, in: page.tab, used: true)
    XCTAssertEqual(page.runs.count, 0, "the page used it")
    page.harness.engine.pressPageKey(page.event, in: page.tab, used: false)
    XCTAssertEqual(page.runs.count, 1)
  }

  /// "Press twice" runs the command once, whether the page leaves the first press before the second one or after it;
  /// with Command the engine asks the menu, without it the window's host.
  func testPressTwiceRunsTheCommandOnce() throws {
    XCTAssertTrue(MainMenu.make(commands: AppCommands()).menu is ShortcutMenu, "the app's menu counts them")
    for flags: NSEvent.ModifierFlags in [.command, [.control, .option]] {
      let page = try page(flags), window = try XCTUnwrap(page.harness.controller.window)
      page.model.setPriority(.pressTwice, for: reload)
      func press(at time: TimeInterval) throws -> (event: NSEvent, isTaken: Bool) {
        let event = try key("j", flags, code: 38, at: time, in: window)
        return (event, window.performKeyEquivalent(with: event))
      }
      let left = try press(at: 1)
      XCTAssertFalse(left.isTaken)
      page.harness.engine.pressPageKey(left.event, in: page.tab, used: false)
      XCTAssertEqual(page.runs.count, 1, "the page left it")
      XCTAssertTrue(try press(at: 1.5).isTaken, "not the page's either")
      XCTAssertEqual(page.runs.count, 1, "on, and not off again")

      let slow = try press(at: 5)
      XCTAssertFalse(slow.isTaken)
      XCTAssertTrue(try press(at: 5.5).isTaken)
      XCTAssertEqual(page.runs.count, 2)
      page.harness.engine.pressPageKey(slow.event, in: page.tab, used: false)
      XCTAssertEqual(page.runs.count, 2, "the page's answer came late")

      let used = try press(at: 9)
      page.harness.engine.pressPageKey(used.event, in: page.tab, used: true)
      XCTAssertEqual(page.runs.count, 2)
      XCTAssertTrue(try press(at: 9.5).isTaken)
      XCTAssertEqual(page.runs.count, 3)
    }
  }

  func testAUsedKeyOffersToEditTheShortcut() throws {
    let page = try page(.command)
    var edited: [ShortcutActionID] = []
    page.harness.engine.pressPageKey(page.event, in: page.tab, used: true)
    XCTAssertNil(page.harness.controller.toasts.current, "nothing to open")
    page.harness.controller.onEditShortcut = { edited.append($0) }
    page.harness.engine.pressPageKey(page.event, in: page.tab, used: true)
    XCTAssertEqual(page.harness.controller.toasts.current?.text, "This page used Command-J")
    page.harness.controller.toasts.performAction()
    XCTAssertEqual(edited, [reload])
    page.harness.engine.pressPageKey(page.event, in: page.tab, used: true)
    XCTAssertNil(page.harness.controller.toasts.current, "once per command")
  }

  /// Outside a page there is nobody to leave the first press to.
  func testPressTwiceIsOnePressWithoutAPageEvenHeld() throws {
    let page = try page(.command), window = try XCTUnwrap(page.harness.controller.window)
    page.model.setPriority(.pressTwice, for: reload)
    XCTAssertTrue(window.makeFirstResponder(nil))
    XCTAssertTrue(window.performKeyEquivalent(with: try key("j", .command, code: 38, at: 1, in: window)))
    XCTAssertEqual(page.runs.count, 1)
    let held = try key("j", .command, code: 38, at: 1.2, isRepeat: true, in: window)
    XCTAssertTrue(window.performKeyEquivalent(with: held))
    XCTAssertEqual(page.runs.count, 2, "a held key repeats as any menu key")
  }

  /// A first press left to a page is not forgotten when the keyboard leaves it, through the window or around it.
  func testASecondPressOutsideThePageDoesNotRunItAgain() throws {
    for throughMenu in [false, true] {
      for isLate in [false, true] {
        let page = try page(.command), window = try XCTUnwrap(page.harness.controller.window)
        let other = NSWindow()                                  // as the command bar: no page, no router
        other.isReleasedWhenClosed = false
        page.model.setPriority(.pressTwice, for: reload)
        let start: TimeInterval = (throughMenu ? 20 : 10) + (isLate ? 5 : 0)
        let first = try key("j", .command, code: 38, at: start, in: window)
        XCTAssertFalse(window.performKeyEquivalent(with: first))
        if !isLate { page.harness.engine.pressPageKey(first, in: page.tab, used: false) }
        XCTAssertTrue(window.makeFirstResponder(nil))
        let second = try key("j", .command, code: 38, at: start + 0.5, in: throughMenu ? other : window)
        XCTAssertTrue(throughMenu ? try XCTUnwrap(NSApp.mainMenu).performKeyEquivalent(with: second)
                                  : window.performKeyEquivalent(with: second))
        if isLate { page.harness.engine.pressPageKey(first, in: page.tab, used: false) }
        XCTAssertEqual(page.runs.count, 1, "menu \(throughMenu), late \(isLate)")
      }
    }
  }

  func testAKeyHeldAcrossTheWayOutOfThePageDoesNotRunIt() throws {
    for throughMenu in [false, true] {
      let page = try page(.command), window = try XCTUnwrap(page.harness.controller.window)
      let other = NSWindow()
      other.isReleasedWhenClosed = false
      page.model.setPriority(.pressTwice, for: reload)
      XCTAssertFalse(window.performKeyEquivalent(with: try key("j", .command, code: 38, at: 30, in: window)))
      XCTAssertTrue(window.makeFirstResponder(nil))
      let held = try key("j", .command, code: 38, at: 30.4, isRepeat: true, in: throughMenu ? other : window)
      XCTAssertTrue(throughMenu ? try XCTUnwrap(NSApp.mainMenu).performKeyEquivalent(with: held)
                                : window.performKeyEquivalent(with: held))
      XCTAssertEqual(page.runs.count, 0, "menu \(throughMenu)")
      // A new press elsewhere is one press again, and may be held.
      for (time, isRepeat) in [(40, false), (40.4, true)] {
        let event = try key("j", .command, code: 38, at: time, isRepeat: isRepeat, in: throughMenu ? other : window)
        XCTAssertTrue(throughMenu ? try XCTUnwrap(NSApp.mainMenu).performKeyEquivalent(with: event)
                                  : window.performKeyEquivalent(with: event))
      }
      XCTAssertEqual(page.runs.count, 2, "menu \(throughMenu)")
    }
  }

  /// The window's own owners of Command-E and of the full screen key come before any choice.
  func testCommandEAndTheFullScreenKeyComeBeforeAChoice() throws {
    let runs = Runs(), menu = ShortcutMenu(), top = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
    let sub = NSMenu(title: "View")
    var catalog: [ShortcutDefinition] = []
    for (id, key, flags) in [(reload, "e", NSEvent.ModifierFlags.command), (sidebar, "f", [])] {
      let item = NSMenuItem(title: key, action: #selector(Runs.run(_:)), keyEquivalent: key)
      item.keyEquivalentModifierMask = flags
      item.target = runs
      sub.addItem(item)
      catalog.append(ShortcutDefinition(id: id, title: key,
                                        defaultBinding: ShortcutBinding(key: key, modifiers: flags)))
    }
    top.submenu = sub
    menu.addItem(top)
    let model = ShortcutEditorModel(catalog: catalog, defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
    model.pagesReturnAllKeys = true
    ShortcutCatalog.bind(model: model, to: menu)
    close.append { ShortcutCatalog.unbind(from: menu); runs.count = 0 }
    NSApp.mainMenu = menu
    model.setPriority(.arkt, for: reload)
    model.setPriority(.arkt, for: sidebar)
    XCTAssertEqual(model.priorities.count, 2)
    let window = ShellWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400))
    close.append { window.close() }
    var taken = 0, toggles = 0
    window.keyEquivalentHandler = { event in
      guard event.keyCode == 14 else { return false }
      taken += 1
      return true
    }
    window.toggleFullScreenByKey = { _ in toggles += 1 }
    XCTAssertTrue(window.performKeyEquivalent(with: try key("e", .command, code: 14, in: window)))
    XCTAssertTrue(window.performKeyEquivalent(with: try key("f", .function, code: 3, in: window)))
    XCTAssertEqual([taken, toggles, runs.count], [1, 1, 0])
  }

  func testALittleArktWindowKnowsWhetherItsPageHasTheKeyboard() throws {
    let engine = InMemoryEngine(), world = try EngineWorld.make()
    let set = ShellWindowSet(engine: engine,
                             sidebar: ModelSidebarSource(sidebar: world.sidebar, now: { EngineWorld.now }),
                             hostLookup: { [engine] in engine.host(of: $0) })
    set.littleArktReduceMotion = { true }
    let little = set.openLittleArkt(url: try XCTUnwrap(URL(string: "https://fieldguide.example/")))
    let window = try XCTUnwrap(little.window as? LittleArktWindow)
    close.append { window.close() }
    window.makeFirstResponder(nil)
    XCTAssertFalse(window.pageHasKeyboard())
    let view = try XCTUnwrap(engine.contentView(for: try XCTUnwrap(little.shownTab)))
    XCTAssertTrue(window.makeFirstResponder(view))
    XCTAssertTrue(window.pageHasKeyboard())
  }

  // MARK: Hidden second keys

  func testAChoiceCoversTheHiddenSecondKey() throws {
    let menu = MainMenu.make(commands: AppCommands()).menu
    let model = try model(of: menu)
    let f12 = String(UnicodeScalar(UInt32(NSF12FunctionKey))!)
    let cases: [(String, String, NSEvent.ModifierFlags, UInt16)] = [
      ("page.zoomIn", "=", .command, 24), ("nextSidebarTab", "}", [.command, .shift], 30),
      ("previousSidebarTab", "{", [.command, .shift], 33), ("page.devTools", f12, [], 111),
    ]
    let window = NSWindow()
    window.isReleasedWhenClosed = false
    for (name, text, flags, code) in cases {
      let id = ShortcutActionID(name), event = try key(text, flags, code: code, in: window)
      XCTAssertNil(ShortcutCatalog.chosenPriority(for: event, in: menu), name)
      model.setPriority(.pressTwice, for: id)
      let chosen = ShortcutCatalog.chosenPriority(for: event, in: menu)
      XCTAssertEqual(chosen?.id, id, name)
      XCTAssertEqual(chosen?.priority, .pressTwice, name)
    }
    // F12 has no Command: an engine that does not report such keys could not give it back.
    let devTools = ShortcutActionID("page.devTools"), event = try key(f12, [], code: 111, in: window)
    model.setBinding(ShortcutBinding(key: "j", modifiers: .command), for: devTools)    // Website first is a choice now
    model.setPriority(.website, for: devTools)
    XCTAssertEqual(ShortcutCatalog.chosenPriority(for: event, in: menu)?.priority, .arkt)
    model.pagesReturnAllKeys = true
    XCTAssertEqual(ShortcutCatalog.chosenPriority(for: event, in: menu)?.priority, .website)
  }

  // MARK: Pictures

  /// Opt-in: a changed row with the choice, one with the reason, and the footer, light and dark.
  func testPictures() throws {
    guard let path = ProcessInfo.processInfo.environment["ARKT_PRIORITY_SHOTS_DIR"], !path.isEmpty else {
      throw XCTSkip("set ARKT_PRIORITY_SHOTS_DIR to export the shortcut rows")
    }
    let folder = URL(filePath: path)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for (flavor, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
      let (controller, model) = try settings(appearance)
      let window = try XCTUnwrap(controller.window)
      model.setPriority(.pressTwice, for: reload)
      model.setBinding(ShortcutBinding(key: "j", modifiers: [.control, .option]), for: sidebar)
      model.setBinding(ShortcutBinding(key: "y", modifiers: [.control, .option]), for: newTab)
      window.contentView?.layoutSubtreeIfNeeded()
      let pane = try XCTUnwrap(controller.paneContainer.subviews.first)
      let parts: [(String, NSView)] = [
        ("choice", try XCTUnwrap(popUp(reload, in: controller))),
        ("sidebar", try XCTUnwrap(popUp(sidebar, in: controller))),
        ("reason", try recorder(newTab, in: controller)), ("footer", try XCTUnwrap(controller.shortcutResetAll)),
      ]
      for (name, view) in parts {
        let middle = view.convert(view.bounds, to: pane).midY
        let rect = NSRect(x: 0, y: middle - 110, width: pane.bounds.width, height: 220).intersection(pane.bounds)
        let bitmap = try XCTUnwrap(pane.bitmapImageRepForCachingDisplay(in: rect))
        pane.effectiveAppearance.performAsCurrentDrawingAppearance {
          NSGraphicsContext.saveGraphicsState()
          NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
          window.backgroundColor.setFill()
          NSRect(origin: .zero, size: bitmap.size).fill()
          NSGraphicsContext.restoreGraphicsState()
        }
        pane.cacheDisplay(in: rect, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
          .write(to: folder.appending(path: "\(name)-\(flavor).png"))
      }
      window.close()
    }
  }
}
