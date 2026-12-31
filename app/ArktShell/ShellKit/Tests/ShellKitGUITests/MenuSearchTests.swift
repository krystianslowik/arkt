import AppKit
import Carbon.HIToolbox
import EngineAPITestSupport
import XCTest
@_spi(Smoke) @testable import ShellUI

/// Menu commands in the command bar of a real window (#561, BH-114). First the safety points: Return runs nothing that
/// nobody selected, Copy and Select All are the page's, and a private window keeps nothing.
@MainActor
final class MenuSearchTests: XCTestCase {
  /// Stands for the page: it has the keyboard before the bar opens.
  final class Page: NSView, NSMenuItemValidation {
    var ran: [String] = []
    var usable = true
    var barWasOpen: (() -> Bool)?
    override var acceptsFirstResponder: Bool { true }
    func validateMenuItem(_ item: NSMenuItem) -> Bool { usable }
    @objc func copy(_ sender: Any?) { note("copy", sender) }
    override func selectAll(_ sender: Any?) { note("selectAll", sender) }
    private func note(_ name: String, _ sender: Any?) {
      XCTAssertTrue(sender is NSMenuItem)
      XCTAssertEqual(barWasOpen?(), false, "the bar closes first")
      ran.append(name)
    }
  }

  var shell: ShellWindowController!
  var page: Page!
  var bar: CommandBarController { shell.commandBar }

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    try open(ShellWindowController(engine: InMemoryEngine(), sidebar: StubSidebar.sample()))
  }

  override func tearDown() async throws {
    shell.close()
    shell = nil
    page = nil
  }

  private func open(_ controller: ShellWindowController) throws {
    shell = controller
    let menu = MainMenu.make(commands: AppCommands()).menu
    shell.menuProvider = { menu }
    bar.clipboardURLProvider = { URL(string: "https://clipboard.example") }
    let window = try XCTUnwrap(shell.window)
    window.setFrame(NSRect(x: 100, y: 100, width: 1280, height: 800), display: true)
    shell.showWindow(nil)
    page = Page(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
    page.barWasOpen = { [unowned self] in bar.isVisible }
    window.contentView?.addSubview(page)
    XCTAssertTrue(window.makeFirstResponder(page))
  }

  private func press(_ code: Int, _ characters: String, _ flags: NSEvent.ModifierFlags = []) throws {
    bar.panel.sendEvent(try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: bar.panel.windowNumber,
      context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
      keyCode: UInt16(code))))
  }

  private var selected: Int { bar.barView.table.selectedRow }

  // MARK: Safety

  func testReturnRunsNothingInTheEmptyMenuSearch() throws {
    bar.settings.noteCommandUsed(ShortcutActionID("copy"))
    var opened = 0
    bar.onOpen = { _, _ in opened += 1 }
    bar.onSearch = bar.onOpen
    bar.onSwitch = { _ in opened += 1 }
    shell.searchMenus(nil)
    let copy = try XCTUnwrap(bar.results.first)
    XCTAssertEqual(copy.title, "Copy")
    for step in ["just opened", "after the text was deleted", "after a Space change"] {
      XCTAssertEqual(selected, -1, step)
      try press(kVK_Return, "\r")
      try press(kVK_Return, "\r", .option)
      XCTAssertEqual(page.ran, [], step)
      XCTAssertEqual(opened, 0, step)
      XCTAssertTrue(bar.isVisible, step)
      if step == "just opened" {
        bar.setQueryForTesting("copy")
        XCTAssertEqual(selected, 0)
        bar.setQueryForTesting("")
      } else {
        bar.refreshSuggestions()
      }
    }
    XCTAssertFalse(bar.results.contains { $0.kind.name == "pasteAndGo" })
  }

  func testAfterCmdTReturnSearchesThoughACommandMatches() throws {
    var opened: [URL] = []
    bar.onSearch = { url, _ in opened.append(url) }
    shell.newTab(nil)
    bar.setQueryForTesting("select all")
    XCTAssertEqual(bar.results.map(\.kind.name).suffix(2), ["command", "search"])
    XCTAssertEqual(bar.results[selected].kind.name, "search")
    try press(kVK_Return, "\r")
    XCTAssertEqual(opened.count, 1)
    XCTAssertEqual(page.ran, [])
    shell.newTab(nil)
    bar.setQueryForTesting("select all")
    try press(kVK_UpArrow, "\u{F700}", [.function, .numericPad])
    try press(kVK_Return, "\r")
    XCTAssertEqual(page.ran, ["selectAll"], "Up goes to the command")
  }

  func testCopyAndSelectAllActOnThePage() throws {
    for (text, name) in [("copy", "copy"), ("select all", "selectAll")] {
      page.ran = []
      shell.searchMenus(nil)
      bar.setQueryForTesting(text)
      try press(kVK_Return, "\r")
      XCTAssertEqual(page.ran, [name])
      XCTAssertFalse(bar.isVisible)
    }
    XCTAssertEqual(bar.settings.recentCommands.map(\.rawValue), ["selectAll", "copy"])
  }

  func testACommandThatCannotBeUsedAnyMoreDoesNothing() throws {
    shell.searchMenus(nil)
    bar.setQueryForTesting("copy")
    XCTAssertEqual(bar.results[selected].title, "Copy")
    page.usable = false
    try press(kVK_Return, "\r")
    XCTAssertEqual(page.ran, [])
    XCTAssertEqual(bar.settings.recentCommands, [])
    shell.searchMenus(nil)
    bar.setQueryForTesting("copy")
    XCTAssertFalse(bar.results.contains { $0.title == "Copy" }, "one that cannot be used is not shown")
  }

  func testAPrivateWindowKeepsNothing() throws {
    let windows = ShellWindowSet(engine: InMemoryEngine(), sidebar: StubSidebar.sample())
    let privateWindow = windows.openWindow(kind: .incognito)
    shell.close()
    try open(privateWindow)
    XCTAssertTrue(shell.isPrivateWindow)
    shell.searchMenus(nil)
    bar.setQueryForTesting("copy")
    try press(kVK_Return, "\r")
    XCTAssertEqual(page.ran, ["copy"])
    XCTAssertEqual(windows.commandBarSettings.recentCommands, [])
  }

  // MARK: When the commands are asked for (#1032)

  /// Answers every action of the menu and says which items were checked.
  private final class Everything: NSView, NSMenuItemValidation {
    var actions: Set<Selector> = []
    var asked: [String] = []
    override var acceptsFirstResponder: Bool { true }
    override func responds(to selector: Selector!) -> Bool {
      actions.contains(selector) || super.responds(to: selector)
    }
    func validateMenuItem(_ item: NSMenuItem) -> Bool { asked.append(item.title); return true }
  }

  /// The target of one item: usable only while the bar does not have the keyboard, like Undo for a page.
  private final class BeforeTheBar: NSObject, NSMenuItemValidation {
    let barHasTheKeyboard: () -> Bool
    init(_ barHasTheKeyboard: @escaping () -> Bool) { self.barHasTheKeyboard = barHasTheKeyboard }
    override func responds(to selector: Selector!) -> Bool { true }
    func validateMenuItem(_ item: NSMenuItem) -> Bool { !barHasTheKeyboard() }
  }

  /// The visible items of the menu, submenus included.
  private func menuItems() -> [NSMenuItem] {
    func items(_ menu: NSMenu) -> [NSMenuItem] {
      menu.items.filter { !$0.isHidden }.flatMap { item in item.submenu.map(items) ?? [item] }
    }
    return shell.menuProvider().map(items) ?? []
  }

  private func menuItem(_ title: String) throws -> NSMenuItem {
    try XCTUnwrap(menuItems().first { $0.title == title }, title)
  }

  private static let followTheKeyboard = ["Undo", "Redo", "Cut", "Copy", "Paste", "Select All", "Jump to Selection",
                                          "Reopen Closed Tab", "Show Preview"]

  private func shows(_ title: String) -> Bool { bar.results.contains { $0.isCommand && $0.title == title } }

  /// The commands cost several times the rest of a show, so a show that lists none does not ask for them.
  func testCmdTAndCmdLDoNotAskForTheCommandsUntilTheListNeedsThem() {
    var asked = 0
    let provider = bar.commandsProvider
    bar.commandsProvider = { asked += 1; return provider() }
    let page = URL(string: "https://example.com/page")
    for mode in [CommandBarController.Mode.newTab, .currentTab(page), .newSplitPane] {
      asked = 0
      bar.show(mode)
      XCTAssertEqual(asked, 0, "\(mode): just opened")
      bar.setQueryForTesting("c")
      bar.setQueryForTesting("c ")
      bar.refreshSuggestions()
      XCTAssertEqual(asked, 0, "\(mode): one character lists none")
      bar.setQueryForTesting("co")
      XCTAssertTrue(shows("Copy"))
      bar.setQueryForTesting("cop")
      bar.setQueryForTesting("")
      bar.setQueryForTesting("copy")
      XCTAssertEqual(asked, 1, "\(mode): once per show")
      bar.hide()
    }
    asked = 0
    shell.searchMenus(nil)
    XCTAssertEqual(asked, 1, "the menu search lists the last used at once")
    bar.hide()
    bar.show(.newTab)
    shell.searchMenus(nil)
    XCTAssertEqual(asked, 2, "and so does a bar that turns into it")
  }

  /// The wiring of the window: a show checks only the items whose answer follows the keyboard.
  func testAShowChecksOnlyWhatFollowsTheKeyboard() throws {
    let everything = Everything(frame: .zero)
    everything.actions = Set(menuItems().compactMap(\.action))
    for item in menuItems() { item.target = everything }
    shell.window?.contentView?.addSubview(everything)
    XCTAssertEqual(shell.window?.makeFirstResponder(everything), true)
    everything.asked = []
    bar.show(.newTab)
    XCTAssertEqual(everything.asked.sorted(), Self.followTheKeyboard.sorted(), "each once, and nothing else")
    // The first list checks what can be renamed, and the names that match. The app's two that refresh are here too.
    everything.asked = []
    let always = menuItems().filter { item in
      item.action.map { MenuCommands.renamingActions.contains($0)
        || ["clearArchive:", "importFromArc:"].contains(NSStringFromSelector($0)) } ?? false
    }.map(\.title)
    bar.setQueryForTesting("zoom")
    XCTAssertEqual(Set(everything.asked), Set(always + ["Zoom", "Zoom In", "Zoom Out"]))
    XCTAssertEqual(everything.asked.count, Set(everything.asked).count, "each once")
    everything.asked = []
    bar.setQueryForTesting("zoom i")
    bar.setQueryForTesting("zoom")
    XCTAssertEqual(everything.asked, [], "not again in this show")
    bar.setQueryForTesting("copy")
    XCTAssertFalse(everything.asked.contains("Copy"), "not again for what follows the keyboard")
    XCTAssertTrue(everything.asked.contains("Copy URL"))
  }

  /// Asked after the bar took the keyboard, these would answer for the bar's own field.
  func testWhatFollowsTheKeyboardIsAskedBeforeTheBarHasIt() throws {
    let target = BeforeTheBar { [unowned self] in bar.panel.isPresented }
    for title in Self.followTheKeyboard { try menuItem(title).target = target }
    bar.show(.newTab)
    for title in Self.followTheKeyboard {
      bar.setQueryForTesting(title)
      XCTAssertTrue(shows(title), title)
    }
  }

  /// An open bar that turns into the menu search has the keyboard already: the answers from before it opened stay.
  func testABarTurnedIntoTheMenuSearchKeepsWhatFollowsTheKeyboard() throws {
    let target = BeforeTheBar { [unowned self] in bar.panel.isPresented }
    for title in Self.followTheKeyboard { try menuItem(title).target = target }
    for typed in ["", "co"] {
      bar.show(.newTab)
      bar.setQueryForTesting(typed)
      shell.searchMenus(nil)
      XCTAssertTrue(bar.searchesMenus)
      for title in Self.followTheKeyboard {
        bar.setQueryForTesting(title)
        XCTAssertTrue(shows(title), "\(title) after \"\(typed)\"")
      }
      bar.hide()
    }
  }

  /// Read late, the rest is what holds when the list shows it: state, title and key.
  func testTheRestIsWhatHoldsWhenTheListShowsIt() throws {
    bar.show(.newTab)
    let sidebar = try menuItem("Hide Sidebar")
    shell.toggleSidebarVisibility(nil)
    sidebar.keyEquivalent = "k"
    bar.setQueryForTesting("sidebar")
    XCTAssertTrue(shows("Show Sidebar"))
    XCTAssertFalse(shows("Hide Sidebar"))
    XCTAssertEqual(bar.results.first { $0.title == "Show Sidebar" }?.shortcut, "\u{2318}K")
    bar.hide()
    shell.toggleSidebarVisibility(nil)
    bar.show(.newTab)
    bar.setQueryForTesting("sidebar")
    XCTAssertTrue(shows("Hide Sidebar"), "the next show reads again")
  }

  /// Whatever has the focus, the rows are those of a bar that has every command checked before it opens.
  func testTheRowsAreThoseOfACompleteList() throws {
    let window = try XCTUnwrap(shell.window)
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
    window.contentView?.addSubview(field)
    let outline = try XCTUnwrap(shell.sidebarController.currentPage?.outlineController.outlineView)
    let (keyboard, names, check) = (bar.keyboardCommandsProvider, bar.commandsProvider, bar.commandCheck)
    let states: [(String, () -> Void)] = [
      ("a page", { window.makeFirstResponder(self.page) }),
      ("a page that takes nothing", { self.page.usable = false }),
      ("a field with an edit", {
        window.makeFirstResponder(field)
        field.currentEditor()?.insertText("typed")
      }),
      ("a sidebar row", { window.makeFirstResponder(outline) }),
      ("nothing", { window.makeFirstResponder(nil) }),
      ("the toolbar shown", { self.shell.toggleToolbar(nil) }),
      ("the sidebar hidden", { self.shell.toggleSidebarVisibility(nil) }),
    ]
    // Copy and Cut cannot be used in every state; the last is the name the sidebar's item has only when hidden.
    for id in ["copy", "cut", "toggleToolbar", "newTab", "zoomIn"] { bar.settings.noteCommandUsed(ShortcutActionID(id)) }
    let titles = menuItems().map(\.title) + ["Show Sidebar", "Hide Toolbar", "Unpin Tab", "Exit Full Screen"]
    let words = Set(titles.flatMap { $0.lowercased().split(separator: " ").map(String.init) })
    let queries = Set(words.flatMap { [String($0.prefix(1)), String($0.prefix(2)), String($0.prefix(3)), $0] }
      + titles.map { $0.lowercased() } + ["", "tab new", "sp vi", "no such command"]).sorted()
    func rows() -> [[CommandBarResults.Result]] {
      queries.map { query in
        bar.setQueryForTesting(query)
        return bar.results.filter(\.isCommand)
      }
    }
    var listed = Set<String>()
    for (name, prepare) in states {
      prepare()
      for open in [{ self.bar.show(.newTab) }, { self.bar.toggleMenuSearch() }] {
        (bar.keyboardCommandsProvider, bar.commandsProvider, bar.commandCheck) = (keyboard, names, check)
        open()
        let found = rows()
        bar.hide()
        // Not before: it renames the items.
        let whole = MenuCommands.available(in: shell.menuProvider(), from: window.firstResponder)
        XCTAssertGreaterThan(whole.count, 20, name)
        (bar.keyboardCommandsProvider, bar.commandsProvider, bar.commandCheck) = ({ [] }, { whole }, { $0 })
        open()
        let expected = rows()
        bar.hide()
        for (query, (found, expected)) in zip(queries, zip(found, expected)) {
          XCTAssertEqual(found, expected, "\(name): \"\(query)\"")
        }
        listed.formUnion(found.joined().map(\.title))
      }
    }
    XCTAssertTrue(listed.isSuperset(of: ["Show Sidebar", "Hide Sidebar", "Copy", "New Tab"]), "\(listed.sorted())")
  }

  /// A command whose check renames or hides it has to be in the list of those, or it is found by its old name.
  func testOnlyTheListedCommandsAreRenamedByTheirCheck() throws {
    let window = try XCTUnwrap(shell.window)
    let tabs = bar.openTabsProvider().map(\.node)
    let states: [(String, () -> Void)] = [
      ("just opened", {}),
      ("a tab", { self.shell.activate(node: tabs[0]) }),
      ("another tab", { self.shell.activate(node: tabs[tabs.count - 1]) }),
      ("a split", { self.shell.addSplitPane(nil) }),
      ("the sidebar hidden", { self.shell.toggleSidebarVisibility(nil) }),
      ("the toolbar", { self.shell.toggleToolbar(nil) }),
      ("the pinned section", { self.shell.togglePinnedSection(nil) }),
    ]
    // Hidden until the View menu was open once.
    let video = #selector(ShellWindowController.togglePictureInPicture(_:) as (ShellWindowController) -> (Any?) -> Void)
    let view = try XCTUnwrap(menuItem("Zoom In").menu)
    try XCTUnwrap(view.items.first { $0.action == video }).isHidden = false
    var renamed = Set<String>()
    for (name, prepare) in states {
      prepare()
      let items = menuItems().filter { !Self.followTheKeyboard.contains($0.title) }
      let titles = items.map(\.title)
      for item in items { item.title += " (old)" }
      _ = MenuCommands.available(in: shell.menuProvider(), from: window.firstResponder)
      for (item, title) in zip(items, titles) {
        if item.title == title + " (old)", !item.isHidden { item.title = title; continue }
        guard let action = item.action else { continue }
        renamed.insert(NSStringFromSelector(action))
        XCTAssertTrue(MenuCommands.renamingActions.contains(action), "\(name): \(item.title)")
      }
    }
    XCTAssertTrue(renamed.isSuperset(of: ["toggleSidebarVisibility:", "toggleToolbar:", "togglePictureInPicture:",
                                          "pinCurrentTab:", "togglePinnedSection:", "convertSplitOrientation:"]),
                  "\(renamed.sorted())")
  }

  // MARK: Search Menus...

  func testTheMenuSearchSaysSoAndCmdTKeepsItsWords() {
    shell.searchMenus(nil)
    XCTAssertEqual(bar.barView.field.placeholderAttributedString?.string, "Search menus or enter address")
    XCTAssertEqual(bar.barView.accessibilityLabel(), "Command bar, menu commands first")
    shell.searchMenus(nil)
    XCTAssertFalse(bar.isVisible, "chosen again, it closes")
    shell.newTab(nil)
    XCTAssertEqual(bar.barView.field.placeholderAttributedString?.string, "Search or enter address")
    XCTAssertEqual(bar.barView.accessibilityLabel(), "Command bar")
  }

  func testChosenOnAnOpenBarItKeepsTypedTextAndWhereAPageOpens() throws {
    bar.show(.currentTab(URL(string: "https://example.com/page")))
    shell.searchMenus(nil)
    XCTAssertEqual(bar.barView.field.stringValue, "", "the untouched address goes")
    XCTAssertEqual(selected, -1)
    XCTAssertFalse(bar.reloadArmed)
    bar.hide()

    var targets: [CommandBarController.OpenTarget] = []
    bar.onOpen = { _, target in targets.append(target) }
    bar.show(.currentTab(URL(string: "https://example.com/page")))
    bar.setQueryForTesting("copy")
    shell.searchMenus(nil)
    XCTAssertEqual(bar.barView.field.stringValue, "copy")
    XCTAssertEqual(bar.results[0].title, "Copy")
    XCTAssertEqual(selected, 0)
    bar.setQueryForTesting("example.org")
    try press(kVK_Return, "\r")
    XCTAssertEqual(targets, [.currentTab])
  }

  func testArrowsAndTabFromNothingSelected() throws {
    bar.settings.noteCommandUsed(ShortcutActionID("copy"))
    for (code, characters, flags, row) in [
      (kVK_DownArrow, "\u{F701}", NSEvent.ModifierFlags.function, 0), (kVK_UpArrow, "\u{F700}", .function, Int.max),
      (kVK_Tab, "\t", [], 0), (kVK_Tab, "\u{19}", .shift, -1),
    ] {
      shell.searchMenus(nil)
      try press(code, characters, flags)
      XCTAssertEqual(selected, min(row, bar.results.count - 1))
      bar.hide()
    }
  }

  func testTheRowShowsItsKeyAlsoWhenSelected() throws {
    shell.searchMenus(nil)
    bar.setQueryForTesting("copy")
    bar.panel.displayIfNeeded()
    let cell = try XCTUnwrap(bar.barView.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? CommandBarCellView)
    XCTAssertEqual(cell.subtitle.stringValue, "Edit")
    XCTAssertEqual(cell.trailingText.stringValue, "\u{2318}C")
    XCTAssertFalse(cell.returnKey.isHidden)
    cell.isRowSelected = false
    XCTAssertEqual(cell.trailingText.stringValue, "\u{2318}C")
    XCTAssertTrue(cell.returnKey.isHidden)
  }

  // MARK: Holding a key

  /// A keyboard of its own: the hold's 300 ms pass when `elapse` says so.
  private final class Keyboard {
    let holds: KeyHolds
    var down: Set<UInt16> = []
    /// The press is at 10 s; when the system last saw each kind of input.
    static let press: TimeInterval = 10
    var clock = press + 0.3
    var lastInput: [CGEventType: TimeInterval] = [:]
    /// What the system says is down now; an event can still be waiting.
    var now: NSEvent.ModifierFlags = []
    private var waiting: [@MainActor () -> Void] = []

    @MainActor init(_ shell: ShellWindowController) {
      holds = KeyHolds { [weak shell] in shell }
      holds.schedule = { [unowned self] delay, work in
        XCTAssertEqual(delay, .milliseconds(300))
        waiting.append(work)
      }
      holds.isKeyDown = { [unowned self] in down.contains($0) }
      holds.isMouseButtonDown = { false }
      holds.currentModifiers = { [unowned self] in now }
      holds.uptime = { [unowned self] in clock }
      holds.secondsSinceLast = { [unowned self] in
        clock - (lastInput[$0] ?? ($0 == .flagsChanged ? Self.press + 0.001 : 0))
      }
      holds.enabled = [.command, .control]
    }

    @MainActor func elapse() {
      let due = waiting
      waiting = []
      due.forEach { $0() }
    }

    @MainActor func modifiers(_ flags: NSEvent.ModifierFlags) throws {
      now = flags
      _ = holds.handle(try event(.flagsChanged, "", flags, 55))
    }

    @MainActor func press(_ code: Int, _ characters: String, _ flags: NSEvent.ModifierFlags, repeats: Bool = false)
      throws -> NSEvent? {
      down.insert(UInt16(code))
      return holds.handle(try event(.keyDown, characters, flags, code, repeats))
    }

    /// `flags`: the modifiers still down, which a real key-up carries.
    @MainActor func release(_ code: Int, _ flags: NSEvent.ModifierFlags = []) throws {
      down.remove(UInt16(code))
      _ = holds.handle(try event(.keyUp, "", flags, code))
    }

    @MainActor private func event(_ type: NSEvent.EventType, _ characters: String, _ flags: NSEvent.ModifierFlags,
                                  _ code: Int, _ repeats: Bool = false) throws -> NSEvent {
      try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: Self.press,
                                     windowNumber: 0, context: nil, characters: characters,
                                     charactersIgnoringModifiers: characters, isARepeat: repeats, keyCode: UInt16(code)))
    }
  }

  private func keyboard() -> Keyboard {
    let keyboard = Keyboard(shell)
    addTeardownBlock { @MainActor in keyboard.holds.enabled = [] }
    return keyboard
  }

  private func click(in window: NSWindow?, _ flags: NSEvent.ModifierFlags = .control) throws -> NSEvent {
    try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 5, y: 5), modifierFlags: flags,
                                     timestamp: 0, windowNumber: try XCTUnwrap(window).windowNumber, context: nil,
                                     eventNumber: 0, clickCount: 1, pressure: 1))
  }

  func testNothingListensWhileBothHoldsAreOff() {
    let windows = ShellWindowSet(engine: InMemoryEngine(), sidebar: StubSidebar.sample())
    let settings = AppSettings.ephemeral()
    windows.applyKeyHolds(settings)
    XCTAssertFalse(windows.keyHolds.isListening)
    settings.searchesMenusOnControlHold = true
    windows.applyKeyHolds(settings)
    XCTAssertEqual(windows.keyHolds.enabled, [.control])
    XCTAssertTrue(windows.keyHolds.isListening)
    settings.resetToDefaults()
    windows.applyKeyHolds(settings)
    XCTAssertFalse(windows.keyHolds.isListening)
  }

  func testAKeyHeldAloneOpensItsBarAndLettingGoLeavesItOpen() throws {
    let keys = keyboard()
    for (flag, searchesMenus) in [(NSEvent.ModifierFlags.command, false), (.control, true)] {
      try keys.modifiers(flag)
      XCTAssertFalse(bar.isVisible)
      keys.elapse()
      XCTAssertTrue(bar.isVisible)
      XCTAssertEqual(bar.searchesMenus, searchesMenus)
      XCTAssertEqual(bar.mode, .newTab)
      try keys.modifiers([])
      XCTAssertTrue(bar.isVisible)
      try keys.modifiers(flag)
      keys.elapse()
      XCTAssertTrue(bar.isVisible, "no hold while the bar is open")
      try keys.modifiers([])
      bar.hide()
    }
    keys.holds.enabled = [.control]
    try keys.modifiers(.command)
    keys.elapse()
    XCTAssertFalse(bar.isVisible, "Command's switch is off")
  }

  func testAnythingElseCancelsUntilEveryKeyIsUp() throws {
    let keys = keyboard()
    let scroll = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 4, wheel2: 0,
                                       wheel3: 0).flatMap { NSEvent(cgEvent: $0) })
    let cases: [(String, () throws -> Void)] = [
      ("a key", { _ = try keys.press(kVK_ANSI_C, "c", .command) }),
      ("a second modifier", { try keys.modifiers([.command, .shift]); try keys.modifiers(.command) }),
      ("a click", { _ = keys.holds.handle(try self.click(in: self.shell.window, .command)) }),
      ("scrolling", { _ = keys.holds.handle(scroll) }),
      ("a menu", { NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: NSMenu()) }),
      ("a key macOS keeps, such as Command-Tab's", { keys.lastInput[.keyDown] = 10.1 }),
      ("a tap and a second press, seen after a stall", { keys.lastInput[.flagsChanged] = 10.2; keys.clock = 11 }),
      ("letting go, the event still waiting", { keys.now = [] }),
      ("Shift, the event still waiting", { keys.now = [.command, .shift] }),
      ("letting go", { try keys.modifiers([]) }),
    ]
    for (name, cancel) in cases {
      try keys.modifiers(.command)
      try cancel()
      keys.elapse()
      XCTAssertFalse(bar.isVisible, name)
      NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: NSMenu())
      keys.lastInput = [:]
      keys.clock = Keyboard.press + 0.3
      try keys.modifiers([])
      if name == "a key" {
        try keys.modifiers(.command)
        keys.elapse()
        XCTAssertFalse(bar.isVisible, "C is still down")
        try keys.modifiers([])
        try keys.release(kVK_ANSI_C)
      }
      try keys.modifiers(.command)
      keys.elapse()
      XCTAssertTrue(bar.isVisible, "every key was up again after \(name)")
      try keys.modifiers([])
      bar.hide()
    }
  }

  func testUntilControlIsLetGoTypingIsText() throws {
    let keys = keyboard()
    try keys.modifiers(.control)
    keys.elapse()
    for (code, character) in [(kVK_ANSI_N, "n"), (kVK_ANSI_P, "p"), (kVK_ANSI_1, "1"), (kVK_Space, " ")] {
      let event = try XCTUnwrap(try keys.press(code, character, .control))
      XCTAssertFalse(event.modifierFlags.contains(.control))
      XCTAssertEqual(event.characters, character)
      XCTAssertEqual(event.windowNumber, bar.panel.windowNumber)
    }
    for code in [kVK_Return, kVK_Escape, kVK_Delete, kVK_DownArrow] {
      let event = try XCTUnwrap(try keys.press(code, "", .control))
      XCTAssertFalse(event.modifierFlags.contains(.control))
    }
    XCTAssertTrue(bar.isVisible)
    try keys.modifiers([])
    try keys.modifiers(.control)
    let later = try XCTUnwrap(try keys.press(kVK_ANSI_N, "n", .control))
    XCTAssertTrue(later.modifierFlags.contains(.control), "let go once: Ctrl-N moves the selection")
  }

  func testAReleaseThatNeverArrivedLeavesTheBarAlone() throws {
    let keys = keyboard()
    for flag in [NSEvent.ModifierFlags.control, .command] {
      try keys.modifiers(flag)
      keys.elapse()
      let letter = try XCTUnwrap(try keys.press(kVK_ANSI_A, "a", []))
      XCTAssertEqual(letter.windowNumber, 0, "the event goes on as it came")
      XCTAssertNotNil(keys.holds.handle(try click(in: bar.panel, [])))
      XCTAssertTrue(bar.isVisible)
      try keys.release(kVK_ANSI_A)
      bar.hide()
    }
  }

  func testComingBackWithKeysDownWaitsForAllToGoUp() throws {
    let keys = keyboard()
    keys.now = [.command, .shift]
    NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
    try keys.modifiers(.command)
    keys.elapse()
    XCTAssertFalse(bar.isVisible)
    try keys.modifiers([])
    try keys.modifiers(.command)
    keys.elapse()
    XCTAssertTrue(bar.isVisible)
  }

  func testASlowShortcutClosesTheBarAndGoesToTheWindow() throws {
    let keys = keyboard()
    let window = try XCTUnwrap(shell.window)
    for (hold, code, characters, flags) in [
      (NSEvent.ModifierFlags.control, kVK_Tab, "\t", NSEvent.ModifierFlags.control),
      (.control, kVK_ANSI_Equal, "+", [.control, .shift]), (.command, kVK_ANSI_C, "c", .command),
      (.command, kVK_ANSI_V, "v", .command),           // only the hold opened the bar: the page gets the paste
    ] {
      try keys.modifiers(hold)
      keys.elapse()
      XCTAssertTrue(bar.isVisible)
      let event = try XCTUnwrap(try keys.press(code, characters, flags))
      XCTAssertFalse(bar.isVisible)
      XCTAssertEqual(event.windowNumber, window.windowNumber)
      XCTAssertEqual(event.modifierFlags.intersection([.command, .control, .shift]), flags)
      try keys.release(code)
      try keys.modifiers([])
    }
    try keys.modifiers(.control)
    keys.elapse()
    XCTAssertNotNil(keys.holds.handle(try click(in: window)))
    XCTAssertFalse(bar.isVisible)
    try keys.modifiers([])
    try keys.modifiers(.control)
    keys.elapse()
    XCTAssertNil(keys.holds.handle(try click(in: bar.panel)), "a click on the bar that just closed runs no row")
    XCTAssertFalse(bar.isVisible)
  }

  func testASlowCmdTOrCmdLLeavesTheBarOpenOnce() throws {
    let keys = keyboard()
    for (code, character) in [(kVK_ANSI_T, "t"), (kVK_ANSI_L, "l")] {
      try keys.modifiers(.command)
      keys.elapse()
      XCTAssertNil(try keys.press(code, character, .command))
      XCTAssertNil(try keys.press(code, character, .command, repeats: true))
      XCTAssertTrue(bar.isVisible)
      if case .currentTab = bar.mode { XCTAssertEqual(character, "l") } else { XCTAssertEqual(character, "t") }
      try keys.release(code, .command)
      for (code, character, flags) in [
        (kVK_ANSI_V, "v", NSEvent.ModifierFlags.command), (kVK_ANSI_C, "c", .command), (kVK_ANSI_X, "x", .command),
        (kVK_ANSI_A, "a", .command), (kVK_ANSI_Z, "z", .command), (kVK_ANSI_Z, "z", [.command, .shift]),
      ] {
        let event = try XCTUnwrap(try keys.press(code, character, flags))
        XCTAssertEqual(event.windowNumber, 0, "not sent on to the page: the bar has the keyboard")
        XCTAssertTrue(bar.isVisible)
        try keys.release(code, .command)
      }
      XCTAssertNotNil(keys.holds.handle(try click(in: bar.panel, .command)))
      XCTAssertTrue(bar.isVisible, "an ordinary bar now")
      XCTAssertNotNil(try keys.press(code, character, .command), "pressed again, the menu gets it and closes the bar")
      try keys.release(code, .command)
      try keys.modifiers([])
      bar.hide()
    }
  }

  func testASlowNewTabOnAShiftedKeyIsRecognized() throws {
    let menu = try XCTUnwrap(shell.menuProvider())
    let item = try XCTUnwrap(MenuCommands.item(for: ShortcutCommands.newTab, in: menu))
    item.keyEquivalent = "="
    item.keyEquivalentModifierMask = [.command, .shift]
    let keys = keyboard()
    try keys.modifiers(.command)
    keys.elapse()
    try keys.modifiers([.command, .shift])
    XCTAssertNil(try keys.press(kVK_ANSI_Equal, "+", [.command, .shift]))
    XCTAssertTrue(bar.isVisible)
  }
}
