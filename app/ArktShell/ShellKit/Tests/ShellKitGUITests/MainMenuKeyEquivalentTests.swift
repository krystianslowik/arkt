import AppKit
import Carbon.HIToolbox
import EngineAPI
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// `CommandBarPanel.sendEvent` takes Cmd-Return and Opt-Return before anything else in the panel (KB-085). That
/// hides no menu action only while no menu item binds those keys, so the real main menu is built and checked.
@MainActor
final class MainMenuKeyEquivalentTests: XCTestCase {
  /// Every item of the real main menu, submenus included.
  private func allItems() -> [NSMenuItem] {
    _ = NSApplication.shared
    var items: [NSMenuItem] = []
    func collect(_ menu: NSMenu) {
      for item in menu.items {
        items.append(item)
        if let submenu = item.submenu { collect(submenu) }
      }
    }
    let menu = MainMenu.make(commands: AppCommands()).menu
    // Nine Spaces, so Ctrl-1 ... Ctrl-9 are in the menu (#387: it lists the main window's Spaces).
    if let spaces = menu.items.first(where: { $0.title == SpacesMenu.menuTitle })?.submenu as? SpacesMenu {
      let entries = (1...9).map { SpacesMenu.Entry(id: SpaceID(), title: "Space \($0)") }
      spaces.entries = { entries }
      spaces.refreshList()
    }
    collect(menu)
    return items
  }

  /// Check for Updates... (#126) is there only in a build with an updater, under About, and can get a shortcut.
  func testCheckForUpdatesIsOnlyInABuildWithAnUpdater() throws {
    _ = NSApplication.shared
    func titles(_ menu: NSMenu) -> [String] { menu.items[0].submenu?.items.prefix(3).map(\.title) ?? [] }
    XCTAssertEqual(titles(MainMenu.make(commands: AppCommands()).menu), ["About Arkt", "", "Settings..."])
    let commands = AppCommands()
    let menu = MainMenu.make(commands: commands, hasUpdates: true).menu
    XCTAssertEqual(titles(menu), ["About Arkt", "Check for Updates...", ""])
    let item = try XCTUnwrap(menu.items[0].submenu?.items[1])
    XCTAssertTrue(item.target === commands)
    XCTAssertEqual(item.keyEquivalent, "")
    XCTAssertTrue(ShortcutCatalog.definitions(from: menu).contains { $0.id == ShortcutActionID("checkForUpdates") })
  }

  /// IDs come from the command, not the title that validation can change; defaults match the actual menu.
  func testEditableDefinitionsIdentifyActualMenuCommands() throws {
    let menu = MainMenu.make(commands: AppCommands()).menu
    let definitions = ShortcutCatalog.definitions(from: menu)
    let sidebar = try XCTUnwrap(definitions.first { $0.id == ShortcutActionID("toggleSidebarVisibility") })
    let tab = try XCTUnwrap(definitions.first { $0.id == ShortcutActionID("newTab") })
    XCTAssertEqual(sidebar.defaultBinding, ShortcutBinding(key: "s", modifiers: .command))
    XCTAssertEqual(tab.defaultBinding, ShortcutBinding(key: "t", modifiers: .command))
    XCTAssertEqual(Set(definitions.map(\.id)).count, definitions.count)
    let view = try XCTUnwrap(menu.items.first { $0.title == "View" }?.submenu)
    let item = try XCTUnwrap(view.items.first { $0.action == #selector(ShellWindowController.toggleSidebarVisibility(_:)) })
    item.title = "Show Sidebar"
    let renamed = ShortcutCatalog.definitions(from: menu)
    XCTAssertNotNil(renamed.first { $0.id == sidebar.id && $0.defaultBinding == sidebar.defaultBinding })
  }

  /// The manually bound menu keeps its selector and dispatches to an explicitly assigned window controller.
  /// App composition and responder-chain wiring are covered separately by ShortcutWiringTests.
  func testOverridesDriveRealMenuAndCommandAfterReload() throws {
    _ = NSApplication.shared
    let suite = "dev.arkt.tests.shortcutMenu.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { UserDefaults().removePersistentDomain(forName: suite) }
    let commands = AppCommands()
    let menu = MainMenu.make(commands: commands).menu
    let definitions = ShortcutCatalog.definitions(from: menu)
    let id = ShortcutActionID("toggleSidebarVisibility")
    let model = ShortcutEditorModel(catalog: definitions, defaults: defaults)
    let controller = ShellWindowController(engine: InMemoryEngine(), sidebar: StubSidebar.sample())
    defer { controller.close() }
    let view = try XCTUnwrap(menu.items.first { $0.title == "View" }?.submenu)
    let item = try XCTUnwrap(view.items.first { $0.action == #selector(ShellWindowController.toggleSidebarVisibility(_:)) })
    item.target = controller
    ShortcutCatalog.bind(model: model, to: menu)
    model.setBinding(ShortcutBinding(key: "k", modifiers: .command), for: id)
    XCTAssertEqual(item.keyEquivalent, "k")
    XCTAssertEqual(item.keyEquivalentModifierMask, [.command])
    XCTAssertEqual(item.action, #selector(ShellWindowController.toggleSidebarVisibility(_:)))

    let reloaded = ShortcutEditorModel(catalog: definitions, defaults: defaults)
    ShortcutCatalog.bind(model: reloaded, to: menu)
    func event(_ key: String) throws -> NSEvent {
      try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                     windowNumber: 0, context: nil, characters: key,
                                     charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0))
    }
    XCTAssertFalse(try view.performKeyEquivalent(with: event("s")))
    XCTAssertTrue(controller.isSidebarVisible)
    XCTAssertTrue(try view.performKeyEquivalent(with: event("k")))
    XCTAssertFalse(controller.isSidebarVisible)
    reloaded.setBinding(nil, for: id)
    XCTAssertEqual(item.keyEquivalent, "")
    XCTAssertFalse(try view.performKeyEquivalent(with: event("k")))
    let cleared = ShortcutEditorModel(catalog: definitions, defaults: defaults)
    ShortcutCatalog.bind(model: cleared, to: menu)
    XCTAssertEqual(item.keyEquivalent, "")
    XCTAssertFalse(try view.performKeyEquivalent(with: event("k")))
    cleared.reset(id)
    XCTAssertEqual(item.keyEquivalent, "s")
    XCTAssertTrue(try view.performKeyEquivalent(with: event("s")))
    XCTAssertTrue(controller.isSidebarVisible)
    let restored = ShortcutEditorModel(catalog: definitions, defaults: defaults)
    ShortcutCatalog.bind(model: restored, to: menu)
    XCTAssertEqual(item.keyEquivalent, "s")
    XCTAssertEqual(restored.binding(for: id), ShortcutBinding(key: "s", modifiers: .command))
  }

  func testNoMenuItemBindsCommandOrOptionReturn() {
    let items = allItems()
    XCTAssertTrue(items.contains { $0.keyEquivalent == "t" && $0.action == #selector(ShellWindowController.newTab(_:)) },
                  "the app's menu was built")
    let returnKeys: Set<String> = ["\r", "\n", "\u{3}"]                  // Return, newline, keypad Enter
    for item in items where returnKeys.contains(item.keyEquivalent) {
      XCTAssertTrue(item.keyEquivalentModifierMask.isDisjoint(with: [.command, .option]),
                    "\(item.title) binds Cmd- or Opt-Return, which the command bar takes first")
    }
  }

  /// KB-017, BH-001 (#102): View > Hide Sidebar on Cmd-S, first in the View menu; `validateMenuItem` flips the title.
  func testHideSidebarSitsFirstInTheViewMenuOnCommandS() throws {
    _ = NSApplication.shared
    let view = try XCTUnwrap(MainMenu.make(commands: AppCommands()).menu.items.first { $0.title == "View" }?.submenu)
    let item = try XCTUnwrap(view.items.first)
    XCTAssertEqual(item.title, "Hide Sidebar")
    XCTAssertEqual(item.action, #selector(ShellWindowController.toggleSidebarVisibility(_:)))
    XCTAssertEqual(item.keyEquivalent, "s")
    XCTAssertEqual(item.keyEquivalentModifierMask, [.command])
    XCTAssertNil(item.target, "reaches the main window's controller through the responder chain")
    let commandS = allItems().filter { $0.keyEquivalent == "s" && $0.keyEquivalentModifierMask == [.command] }
    XCTAssertEqual(commandS.count, 1, "no other item binds Cmd-S")
  }

  /// #1021: every command a text names is in the real menu under the id the text looks up.
  func testEveryCommandATextNamesHasItsDefaultKeyInTheMenu() {
    let menu = MainMenu.make(commands: AppCommands()).menu
    let expected: [(ShortcutActionID, String)] = [
      (ShortcutCommands.copyCurrentURL, "Shift-Command-C"), (ShortcutCommands.downloads, "Shift-Command-J"),
      (ShortcutCommands.toggleToolbar, "Shift-Command-D"), (ShortcutCommands.newTab, "Command-T"),
      (ShortcutCommands.openLocation, "Command-L"), (ShortcutCommands.closeTab, "Command-W"),
      (ShortcutCommands.quit, "Command-Q"),
    ]
    for (id, name) in expected {
      XCTAssertEqual(ShortcutCatalog.keyText(for: id, in: menu)?.hyphenated, name, id.rawValue)
    }
  }

  /// BH-196 (#404): the one-off tip names Copy URL's key as the menu binds it.
  func testTheCopyURLTipNamesTheMenusKey() throws {
    let item = try XCTUnwrap(allItems().first { $0.action == #selector(ShellWindowController.copyCurrentURL(_:)) })
    let flags = item.keyEquivalentModifierMask
    var keys = ""
    if flags.contains(.control) { keys += "\u{2303}" }
    if flags.contains(.option) { keys += "\u{2325}" }
    if flags.contains(.shift) { keys += "\u{21E7}" }
    if flags.contains(.command) { keys += "\u{2318}" }
    keys += item.keyEquivalent.uppercased()
    let menu = MainMenu.make(commands: AppCommands()).menu
    let key = try XCTUnwrap(ShortcutCatalog.keyText(for: ShortcutCommands.copyCurrentURL, in: menu))
    XCTAssertEqual(CopyLinkEducation.toast(for: key).text, "Copy links faster by pressing \(keys)")
  }

  /// #118 (KB-013 to KB-016): the copy-link items sit in the Edit menu with Arc's keys.
  func testCopyLinkItemsSitInTheEditMenuWithArcsKeys() throws {
    _ = NSApplication.shared
    let edit = try XCTUnwrap(MainMenu.make(commands: AppCommands()).menu.items.first { $0.title == "Edit" }?.submenu)
    let expected: [(String, Selector, String, NSEvent.ModifierFlags)] = [
      ("Copy URL", #selector(ShellWindowController.copyCurrentURL(_:)), "c", [.command, .shift]),
      ("Copy URL as Markdown", #selector(ShellWindowController.copyCurrentURLAsMarkdown(_:)), "c",
       [.command, .shift, .option]),
      ("Copy URL as Quote", #selector(ShellWindowController.copyCurrentURLAsQuote(_:)), "c",
       [.command, .shift, .control]),
      ("Paste URL as New Tab", #selector(ShellWindowController.pasteURLAsNewTab(_:)), "v", [.command, .option]),
    ]
    for (title, action, key, modifiers) in expected {
      let item = try XCTUnwrap(edit.items.first { $0.title == title }, title)
      XCTAssertEqual(item.action, action, title)
      XCTAssertEqual(item.keyEquivalent, key, title)
      XCTAssertEqual(item.keyEquivalentModifierMask, modifiers, title)
      XCTAssertNil(item.target, "reaches the main window's controller through the responder chain")
    }
  }

  // MARK: Split View (S5)

  /// RT-38 (passive read, #78): Arc's View menu holds these four directly, with these titles and keys.
  func testSplitViewItemsSitInTheViewMenuWithArcsKeys() throws {
    _ = NSApplication.shared
    let view = try XCTUnwrap(MainMenu.make(commands: AppCommands()).menu.items.first { $0.title == "View" }?.submenu)
    let expected: [(String, Selector, String)] = [
      ("Add Split View", #selector(ShellWindowController.addSplitPane(_:)), "="),                 // KB-070
      ("Close this Split Pane", #selector(ShellWindowController.closeSplitPane(_:)), "-"),        // KB-071
      ("Separate Page from Split View", #selector(ShellWindowController.separatePageFromSplit(_:)), ""),  // KB-075
      ("Expand Current Split", #selector(ShellWindowController.expandCurrentSplit(_:)), ""),      // KB-075
    ]
    for (title, action, key) in expected {
      let item = try XCTUnwrap(view.items.first { $0.title == title }, title)
      XCTAssertEqual(item.action, action, title)
      XCTAssertEqual(item.keyEquivalent, key, title)
      if !key.isEmpty { XCTAssertEqual(item.keyEquivalentModifierMask, [.control, .shift], title) }
    }
  }

  /// #206: the Spaces menu ends with Delete Space, without a key (PARITY(NEEDS-RUNTIME-CHECK): Arc's title and place).
  func testSpacesMenuEndsWithDeleteSpace() throws {
    _ = NSApplication.shared
    let spaces = try XCTUnwrap(MainMenu.make(commands: AppCommands()).menu.items.first { $0.title == "Spaces" }?.submenu)
    let item = try XCTUnwrap(spaces.items.last)
    XCTAssertEqual(item.title, "Delete Space...")
    XCTAssertEqual(item.action, #selector(ShellWindowController.deleteSpace(_:)))
    XCTAssertEqual(item.keyEquivalent, "")
    XCTAssertTrue(spaces.items.dropLast().last?.isSeparatorItem ?? false)
  }

  // MARK: Remaining defaults (#119, P10 gap review)

  /// The items a key press reaches, each probed alone.
  private func items(reachedBy event: NSEvent) -> [NSMenuItem] {
    allItems().filter { !$0.keyEquivalent.isEmpty && Self.matches($0, event) }
  }

  private func key(_ keyCode: Int, _ flags: CGEventFlags) throws -> NSEvent {
    let source = CGEventSource(stateID: .privateState)
    let event = try XCTUnwrap(CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(keyCode), keyDown: true))
    event.flags = flags
    return try XCTUnwrap(NSEvent(cgEvent: event))
  }

  /// KB-057: Cmd-= zooms in as well as Cmd-+ (Shift-Cmd-=), through a hidden alias of View > Zoom In.
  func testCommandEqualsIsAHiddenAliasOfZoomIn() throws {
    let equals = items(reachedBy: try key(kVK_ANSI_Equal, .maskCommand))
    XCTAssertEqual(equals.map(\.title), ["Zoom In"])
    let alias = try XCTUnwrap(equals.first)
    XCTAssertEqual(alias.tag, EngineCommand.zoomIn.rawValue)
    XCTAssertEqual(alias.action, #selector(ShellWindow.commandDispatch(_:)))
    XCTAssertTrue(alias.isHidden, "one Zoom In in the View menu")
    XCTAssertTrue(alias.allowsKeyEquivalentWhenHidden)
    let plus = items(reachedBy: try key(kVK_ANSI_Equal, [.maskCommand, .maskShift]))
    XCTAssertEqual(plus.map(\.title), ["Zoom In"])
    XCTAssertEqual(plus.first?.isHidden, false, "Cmd-+ is the visible item")
  }

  /// KB-049: F12 opens Developer Tools, a hidden alias of View > Developer > Developer Tools (Opt-Cmd-I). It has no
  /// Cmd, so it is reserved: a focused page would otherwise keep it.
  func testF12IsAHiddenAliasOfDeveloperToolsAndReserved() throws {
    let event = try key(kVK_F12, [])
    let hits = items(reachedBy: event)
    XCTAssertEqual(hits.map(\.title), ["Developer Tools"])
    let alias = try XCTUnwrap(hits.first)
    XCTAssertEqual(alias.tag, EngineCommand.devTools.rawValue)
    XCTAssertTrue(alias.isHidden)
    XCTAssertTrue(alias.allowsKeyEquivalentWhenHidden)
    XCTAssertTrue(ReservedKeys.arkt.matches(event))
    XCTAssertEqual(items(reachedBy: try key(kVK_ANSI_I, [.maskCommand, .maskAlternate])).first?.isHidden, false)
  }

  /// KB-031, KB-032 (#948): Cmd-Left and Cmd-Right go back and forward through hidden aliases of History > Back and
  /// Forward. They are not reserved, so a focused page keeps them first, and the History menu leaves them to editable
  /// text (`HistoryMenu`).
  func testCommandLeftAndRightAreHiddenAliasesOfBackAndForwardAndNotReserved() throws {
    let cases: [(Int, String, EngineCommand)] = [(kVK_LeftArrow, "Back", .back), (kVK_RightArrow, "Forward", .forward)]
    for (keyCode, title, command) in cases {
      let event = try key(keyCode, .maskCommand)
      let hits = items(reachedBy: event)
      XCTAssertEqual(hits.map(\.title), [title])
      let alias = try XCTUnwrap(hits.first)
      XCTAssertEqual(alias.tag, command.rawValue, title)
      XCTAssertEqual(alias.action, #selector(ShellWindow.commandDispatch(_:)), title)
      XCTAssertNil(alias.target, title)
      XCTAssertTrue(alias.isHidden, "one \(title) in the History menu")
      XCTAssertTrue(alias.allowsKeyEquivalentWhenHidden, title)
      XCTAssertTrue(alias.menu is HistoryMenu, title)
      XCTAssertFalse(ReservedKeys.arkt.matches(event), "\(title): a focused page keeps the key first")
      XCTAssertTrue(items(reachedBy: try key(keyCode, [.maskCommand, .maskShift])).isEmpty, "Shift-Cmd selects text")
    }
  }

  /// KB-069: Window > Minimize All on Opt-Cmd-M, the Option alternate of Minimize, sent to `NSApp` like the other
  /// app-level items.
  func testMinimizeAllIsTheOptionAlternateOfMinimize() throws {
    let window = try XCTUnwrap(MainMenu.make(commands: AppCommands()).windows)
    let index = window.indexOfItem(withTitle: "Minimize")
    XCTAssertGreaterThanOrEqual(index, 0)
    let all = try XCTUnwrap(window.item(at: index + 1))
    XCTAssertEqual(all.title, "Minimize All")
    XCTAssertEqual(all.action, #selector(NSApplication.miniaturizeAll(_:)))
    XCTAssertTrue(all.target === NSApp)
    XCTAssertTrue(all.isAlternate)
    XCTAssertEqual(all.keyEquivalent, "m")
    XCTAssertEqual(all.keyEquivalentModifierMask, [.command, .option])
    XCTAssertEqual(items(reachedBy: try key(kVK_ANSI_M, [.maskCommand, .maskAlternate])).map(\.title), ["Minimize All"])
    XCTAssertEqual(items(reachedBy: try key(kVK_ANSI_M, .maskCommand)).map(\.title), ["Minimize"])
  }

  /// KB-042 and KB-043: Tabs > Duplicate and Spaces > Collapse Pinned Section, both unbound, reach the main window's
  /// controller through the responder chain. `NSWindow` answers neither selector, so the window cannot take them.
  func testDuplicateAndCollapsePinnedSectionAreUnboundControllerItems() throws {
    let expected: [(String, String, Selector)] = [
      (TabsMenu.title, "Duplicate", #selector(ShellWindowController.duplicateSelectedTabs(_:))),
      (SpacesMenu.menuTitle, "Collapse Pinned Section", #selector(ShellWindowController.togglePinnedSection(_:))),
    ]
    let menu = MainMenu.make(commands: AppCommands()).menu
    for (menuTitle, title, action) in expected {
      let submenu = try XCTUnwrap(menu.items.first { $0.title == menuTitle }?.submenu, menuTitle)
      let item = try XCTUnwrap(submenu.items.first { $0.title == title }, title)
      XCTAssertEqual(item.action, action, title)
      XCTAssertEqual(item.keyEquivalent, "", "\(title) is unbound by default")
      XCTAssertNil(item.target, title)
      XCTAssertFalse(NSWindow.instancesRespond(to: action), title)
      XCTAssertTrue(ShellWindowController.instancesRespond(to: action), title)
    }
  }

  /// No two items share a key equivalent.
  func testKeyEquivalentsAreUnique() {
    var seen: [String: String] = [:]
    for item in allItems() where !item.keyEquivalent.isEmpty {
      let key = "\(item.keyEquivalent) \(item.keyEquivalentModifierMask.rawValue)"
      XCTAssertNil(seen[key], "\(item.title) and \(seen[key] ?? "") share a key equivalent")
      seen[key] = item.title
    }
  }

  /// Each split shortcut, as the US layout delivers it, matches exactly its own item and no other; plain Ctrl-1 ...
  /// Ctrl-4 still reach only the Space items (KB-035), not the pane items. Each item is probed alone, so an earlier
  /// item cannot hide a conflict.
  func testSplitShortcutsReachOnlyTheirOwnItem() throws {
    let items = allItems().filter { !$0.keyEquivalent.isEmpty }
    let cases: [(Int, NSEvent.ModifierFlags, String)] = [
      (kVK_ANSI_Equal, [.control, .shift], "Add Split View"),
      (kVK_ANSI_Minus, [.control, .shift], "Close this Split Pane"),
      (kVK_ANSI_RightBracket, [.control, .shift], "Next Split View Pane"),
      (kVK_ANSI_LeftBracket, [.control, .shift], "Previous Split View Pane"),
      (kVK_ANSI_1, [.control, .shift], "Switch to Split View 1"),
      (kVK_ANSI_2, [.control, .shift], "Switch to Split View 2"),
      (kVK_ANSI_3, [.control, .shift], "Switch to Split View 3"),
      (kVK_ANSI_4, [.control, .shift], "Switch to Split View 4"),
      (kVK_ANSI_1, [.control], "Space 1"),
      (kVK_ANSI_4, [.control], "Space 4"),
    ]
    for (keyCode, flags, title) in cases {
      let event = try SplitShortcutTests.key(keyCode, flags: flags)
      let matches = items.filter { Self.matches($0, event) }.map(\.title)
      XCTAssertEqual(matches, [title], "key \(keyCode) with \(flags.rawValue)")
    }
  }

  /// #497: whatever the active keyboard layout, a key press that a menu item without Cmd takes (Space 1 ... 9, the
  /// Split View items) is reserved. Every key code is tried with Ctrl and Ctrl-Shift, so the digit row and the
  /// punctuation keys are covered on the layout the test runs under (US, AZERTY, QWERTZ ...): ReservedKeys must be
  /// a superset of what the menu matches, or a focused page swallows the key.
  func testEveryMenuKeyWithoutCommandIsReservedOnTheActiveLayout() throws {
    // Ctrl-Space (Reveal Current Tab, KB-036) is not a Space or Split View item and is outside this check.
    let items = allItems().filter {
      !$0.keyEquivalent.isEmpty && $0.keyEquivalent != " " && !$0.keyEquivalentModifierMask.contains(.command)
    }
    XCTAssertGreaterThanOrEqual(items.count, 9 + 8, "the Space and Split View items carry keys")
    let source = CGEventSource(stateID: .privateState)
    var matched = 0
    for keyCode in 0..<128 {
      for flags in [CGEventFlags.maskControl, [.maskControl, .maskShift]] {
        guard let cg = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(keyCode), keyDown: true) else { continue }
        cg.flags = flags
        guard let event = NSEvent(cgEvent: cg) else { continue }
        for item in items where Self.matches(item, event) {
          matched += 1
          XCTAssertTrue(ReservedKeys.arkt.matches(event),
                        "\(item.title): key \(keyCode) types \(event.charactersIgnoringModifiers ?? "")")
        }
      }
    }
    XCTAssertGreaterThan(matched, 0, "some key on this layout reaches a Space or Split View item")
  }

  /// KB-047 (#599): Cmd-E cycles the pinned extensions. The item is hidden, because Settings, Shortcuts lists it in
  /// its own Pinned extensions row (#597), and it takes no key: the shell window hands Cmd-E to its controller only
  /// while an extension is pinned, and otherwise the page keeps it (a disabled item would still swallow it). The item
  /// names a selector `NSWindow` does not answer, and it makes Cmd-E Arkt's: both recorders name it as the owner.
  func testCommandECyclesPinnedExtensionsAndIsArkts() throws {
    let event = try key(kVK_ANSI_E, .maskCommand)
    let hits = items(reachedBy: event)
    XCTAssertEqual(hits.map(\.title), ["Cycle through pinned extensions"])
    let item = try XCTUnwrap(hits.first)
    XCTAssertEqual(item.action, #selector(ShellWindowController.cyclePinnedExtensions(_:)))
    XCTAssertNil(item.target)
    XCTAssertFalse(NSWindow.instancesRespond(to: #selector(ShellWindowController.cyclePinnedExtensions(_:))))
    XCTAssertTrue(item.isHidden)
    XCTAssertFalse(item.allowsKeyEquivalentWhenHidden, "the menu must not swallow Cmd-E with none pinned")
    XCTAssertFalse(ReservedKeys.arkt.matches(event), "reserved only while an extension is pinned")
    XCTAssertEqual(item.title, SettingsWindowController.cycleTitle, "the conflict notice names the Settings row")

    let menu = MainMenu.make(commands: AppCommands()).menu
    let cmdE = ShortcutBinding(key: "e", modifiers: .command)
    XCTAssertFalse(ShortcutCatalog.sections(from: menu).flatMap(\.entries).contains { $0.title == item.title },
                   "listed once in Settings, by the Pinned extensions row")
    XCTAssertEqual(ShortcutCatalog.keptOwnerIndex(in: menu, editable: [])[cmdE], [item.title])
    let editor = ShortcutEditorModel(catalog: ShortcutCatalog.definitions(from: menu),
                                     defaults: try XCTUnwrap(UserDefaults(suiteName: "dev.arkt.tests.cmdE.\(UUID())")))
    ShortcutCatalog.bind(model: editor, to: menu)
    defer { ShortcutCatalog.unbind(from: menu) }
    XCTAssertEqual(editor.protectedOwners?(cmdE).map(\.title), [item.title], "the app recorder reads it as taken")
  }

  /// Whether `item`'s key equivalent alone takes `event`: a one-item menu with the same key, aimed at a probe.
  static func matches(_ item: NSMenuItem, _ event: NSEvent) -> Bool {
    let probe = KeyProbe()
    let menu = NSMenu()
    let copy = NSMenuItem(title: item.title, action: #selector(KeyProbe.hit(_:)), keyEquivalent: item.keyEquivalent)
    copy.keyEquivalentModifierMask = item.keyEquivalentModifierMask
    copy.target = probe
    menu.addItem(copy)
    return menu.performKeyEquivalent(with: event) && probe.hits == 1
  }
}

@MainActor
private final class KeyProbe: NSObject {
  var hits = 0
  @objc func hit(_ sender: Any?) { hits += 1 }
}

/// W3-7 part D: the menu inventory and the conditions Chromium's menu code puts on it (week-3 results, W3-8). The same
/// menu is installed in both builds, so these checks cover the FakeEngine app and the Engine app alike.
@MainActor
final class MainMenuInventoryTests: XCTestCase {
  /// Chromium's menu tags (`chrome_command_ids.h`; week-3 results, W3-0 step 5 and W3-8).
  private enum IDC {
    static let exit = 34031
    static let fileMenu = 57326
    static let tabMenu = 57323
    static let historyMenu = 57324
    static let bookmarksMenu = 57333
  }

  private let commands = AppCommands()
  private var built: MainMenu.Built!

  override func setUp() async throws {
    _ = NSApplication.shared
    built = MainMenu.make(commands: commands)
  }

  private func allItems(_ menu: NSMenu? = nil) -> [NSMenuItem] {
    var items: [NSMenuItem] = []
    func collect(_ menu: NSMenu) {
      for item in menu.items {
        items.append(item)
        if let submenu = item.submenu { collect(submenu) }
      }
    }
    collect(menu ?? built.menu)
    return items
  }

  private func item(_ title: String) throws -> NSMenuItem {
    try XCTUnwrap(allItems().first { $0.title == title }, title)
  }

  // MARK: Tags (step 2)

  func testTheBookmarksPlaceholderIsHiddenAndEmptyAndNoChromiumMenuTagIsUsed() throws {
    let topLevel = built.menu.items
    let placeholder = try XCTUnwrap(topLevel.first { $0.tag == IDC.bookmarksMenu })
    XCTAssertTrue(placeholder.isHidden)
    XCTAssertEqual(placeholder.submenu?.items.count, 0)
    for tag in [IDC.fileMenu, IDC.tabMenu, IDC.historyMenu] {
      XCTAssertFalse(allItems().contains { $0.tag == tag }, "tag \(tag) must not be in Arkt's menu")
    }
  }

  // MARK: Targets (step 1)

  /// Through the commands, which ask before `terminate:` in the Engine build (#560); still tagged `IDC_EXIT`.
  func testQuitGoesToTheCommandsTaggedExitInTheFirstMenu() throws {
    let first = try XCTUnwrap(built.menu.items.first?.submenu)
    let quit = try XCTUnwrap(first.items.first { $0.tag == IDC.exit })
    XCTAssertEqual(quit.action, #selector(AppCommands.quit(_:)))
    XCTAssertTrue(quit.target is AppCommands)
    XCTAssertEqual(quit.keyEquivalent, "q")
    XCTAssertEqual(quit.keyEquivalentModifierMask, .command)
  }

  func testAppLevelItemsHaveExplicitTargets() throws {
    let toApp: [(String, Selector)] = [
      ("Hide Arkt", #selector(NSApplication.hide(_:))),
      ("Hide Others", #selector(NSApplication.hideOtherApplications(_:))),
      ("Show All", #selector(NSApplication.unhideAllApplications(_:))),
      ("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))),
    ]
    for (title, action) in toApp {
      let item = try item(title)
      XCTAssertEqual(item.action, action, title)
      XCTAssertTrue(item.target === NSApp, title)
    }
    let toCommands: [(String, Selector)] = [
      ("About Arkt", #selector(AppCommands.orderFrontStandardAboutPanel(_:))),
      ("New Window", #selector(AppCommands.newWindow(_:))),
      ("New Incognito Window", #selector(AppCommands.newIncognitoWindow(_:))),
      ("New Blank Window", #selector(AppCommands.newBlankWindow(_:))),
      ("Settings...", #selector(AppCommands.showSettings(_:))),
      ("Import Browser Data...", #selector(AppCommands.importFromArc(_:))),
      ("Show Archive", #selector(AppCommands.showArchive(_:))),
      ("Show Library", #selector(AppCommands.showLibrary(_:))),            // KB-065, #132
      ("Clear Archive...", #selector(AppCommands.clearArchive(_:))),   // KB-043, unbound
    ]
    for (title, action) in toCommands {
      let item = try item(title)
      XCTAssertEqual(item.action, action, title)
      XCTAssertTrue(item.target === commands, title)
    }
  }

  /// Search Menus... (#561) finds About Arkt, whichever window is under the bar (#71).
  func testSearchMenusOffersAboutArkt() {
    let found = MenuCommands.available(in: built.menu, from: nil).filter { $0.title == "About Arkt" }
    XCTAssertEqual(found.map(\.id.rawValue), ["orderFrontStandardAboutPanel"])
    XCTAssertEqual(found.map(\.menus), ["Arkt"])
  }

  /// Edit > Undo (Cmd-Z, KB-011) goes to the reopen router, which passes `undo:` on unless it reopens (#346).
  func testUndoTargetsTheReopenRouter() throws {
    let undo = try item("Undo")
    XCTAssertTrue(undo.target === commands.undoRouter)
    XCTAssertEqual(undo.action, #selector(ReopenUndoRouter.undo(_:)))
    XCTAssertEqual(undo.keyEquivalent, "z")
    XCTAssertEqual(undo.keyEquivalentModifierMask, .command)
  }

  /// File > Reopen Closed Tab goes to its router, so it works with no key window too (#355).
  func testReopenClosedTabTargetsItsRouter() throws {
    let reopen = try item("Reopen Closed Tab")
    XCTAssertTrue(reopen.target === commands.reopenRouter)
    XCTAssertEqual(reopen.action, #selector(ShellWindowController.reopenClosedTab(_:)))
  }

  /// AppController answers these at the end of the responder chain with Chromium's behaviour.
  func testNoNilTargetItemReachesChromiumsAppController() {
    let chromiumOnly: Set<String> = ["showPreferences:", "orderFrontStandardAboutPanel:", "toggleConfirmToQuit:",
                                     "terminate:"]
    for item in allItems() where item.target == nil {
      guard let action = item.action else { continue }
      XCTAssertFalse(chromiumOnly.contains(NSStringFromSelector(action)), "\(item.title) has a nil target")
    }
  }

  // MARK: Page commands (step 3)

  func testPageCommandsDispatchTheirEngineCommandWithANilTarget() throws {
    let expected: [(String, Int, String, NSEvent.ModifierFlags)] = [
      ("Reload This Page", 33002, "r", .command),
      ("Force Reload This Page", 33007, "r", [.command, .shift]),
      ("Stop", 33006, ".", .command),
      ("Back", 33000, "[", .command),
      ("Forward", 33001, "]", .command),
      ("Find...", 37000, "f", .command),
      ("Find Next", 37001, "g", .command),
      ("Find Previous", 37002, "g", [.command, .shift]),
      ("Actual Size", 38002, "0", .command),
      ("Zoom In", 38001, "+", .command),
      ("Zoom Out", 38003, "-", .command),
      ("Save Page As...", 35004, "s", [.command, .shift]),
      ("Print...", 35003, "p", .command),
      ("View Source", 35002, "u", [.command, .option]),
      ("Developer Tools", 40004, "i", [.command, .option]),
      ("Inspect Elements", 40023, "c", [.command, .option]),
      ("JavaScript Console", 40005, "j", [.command, .option]),
      ("Show All History", 40010, "y", .command),
      ("Downloads", 40012, "j", [.command, .shift]),
    ]
    // A user's own shortcut for a title (System Settings, Keyboard Shortcuts, App Shortcuts) replaces ours.
    let userKeys = UserDefaults.standard.dictionary(forKey: "NSUserKeyEquivalents") ?? [:]
    for (title, tag, key, modifiers) in expected {
      let item = try item(title)
      XCTAssertEqual(item.action, #selector(ShellWindow.commandDispatch(_:)), title)
      XCTAssertNil(item.target, title)
      XCTAssertEqual(item.tag, tag, title)
      guard userKeys[title] == nil else { continue }
      XCTAssertEqual(item.keyEquivalent, key, title)
      XCTAssertEqual(item.keyEquivalentModifierMask, modifiers, title)
    }
    let dispatching = allItems().filter { $0.action == #selector(ShellWindow.commandDispatch(_:)) }
    XCTAssertEqual(dispatching.filter { !$0.isHidden }.count, expected.count, "no other commandDispatch: item")
    // KB-057 and KB-049 (#119), KB-031 and KB-032 (#948): Cmd-=, F12, Cmd-Left and Cmd-Right, hidden second keys of
    // listed commands.
    XCTAssertEqual(dispatching.filter(\.isHidden).map(\.tag), [38001, 40004, 33000, 33001])
  }

  /// `IDC_NEW_WINDOW`, the one id the menu and host use that has no `EngineCommand` constant, matches
  /// `chrome_command_ids.h`.
  func testPendingCommandIdsMatchChromium() {
    XCTAssertEqual(PendingEngineCommands.all.map(\.rawValue), [34000])
  }

  // MARK: Shell items (step 4)

  func testShellItemsAndTheirKeys() throws {
    let expected: [(String, Selector, String, NSEvent.ModifierFlags)] = [
      ("New Tab", #selector(ShellWindowController.newTab(_:)), "t", .command),
      ("New Window", #selector(AppCommands.newWindow(_:)), "n", .command),
      ("New Incognito Window", #selector(AppCommands.newIncognitoWindow(_:)), "n", [.command, .shift]),
      ("New Blank Window", #selector(AppCommands.newBlankWindow(_:)), "n", [.command, .control]),
      ("Open Command Bar", #selector(ShellWindowController.openLocation(_:)), "l", .command),
      ("Search Menus...", #selector(ShellWindowController.searchMenus(_:)), "", []),                  // BH-114, #561
      ("Archive Tab", #selector(ShellWindowController.closeTab(_:)), "w", .command),
      ("Reopen Closed Tab", #selector(ShellWindowController.reopenClosedTab(_:)), "t", [.command, .shift]),   // KB-010
      ("Clear Today Tabs", #selector(ShellWindowController.clearTodayTabs(_:)), "k", [.command, .shift]),     // KB-019
      ("Close Window", #selector(NSWindow.performClose(_:)), "w", [.command, .shift]),
      ("Capture...", #selector(ShellWindowController.capturePage(_:)), "2", [.command, .shift]),              // KB-061
      ("Capture Full Page", #selector(ShellWindowController.captureFullPage(_:)), "", []),                    // KB-043
      ("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
      ("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m", .command),
      ("Zoom", #selector(NSWindow.performZoom(_:)), "", []),
      ("Jump to Selection", #selector(NSResponder.centerSelectionInVisibleArea(_:)), "j", .command),
      ("Settings...", #selector(AppCommands.showSettings(_:)), ",", .command),
      ("Show Archive", #selector(AppCommands.showArchive(_:)), "", []),
      ("Show Library", #selector(AppCommands.showLibrary(_:)), "l", [.command, .shift]),             // KB-065, #132
    ]
    for (title, action, key, modifiers) in expected {
      let item = try item(title)
      XCTAssertEqual(item.action, action, title)
      XCTAssertEqual(item.keyEquivalent, key, title)
      if !key.isEmpty { XCTAssertEqual(item.keyEquivalentModifierMask, modifiers, title) }
    }
  }

  /// Each reserved key, as the US layout delivers it, is the key of exactly the Arkt item it is reserved for.
  func testEveryReservedKeyBelongsToItsArktItem() throws {
    let items = allItems().filter { !$0.keyEquivalent.isEmpty }
    let cases: [(Int, CGEventFlags, String)] = [
      (kVK_ANSI_T, .maskCommand, "New Tab"),
      (kVK_ANSI_L, .maskCommand, "Open Command Bar"),
      (kVK_ANSI_W, .maskCommand, "Archive Tab"),
      (kVK_ANSI_W, [.maskCommand, .maskShift], "Close Window"),
      (kVK_ANSI_N, .maskCommand, "New Window"),
      (kVK_ANSI_N, [.maskCommand, .maskShift], "New Incognito Window"),
      (kVK_ANSI_N, [.maskCommand, .maskControl], "New Blank Window"),
      (kVK_ANSI_Q, .maskCommand, "Quit Arkt"),
      (kVK_RightArrow, [.maskCommand, .maskAlternate], "Next Space"),
      (kVK_LeftArrow, [.maskCommand, .maskAlternate], "Previous Space"),
      (kVK_ANSI_D, .maskCommand, "Pin Tab"),                                    // KB-012 (#108)
      (kVK_ANSI_T, [.maskCommand, .maskShift], "Reopen Closed Tab"),            // KB-010 (#346)
      (kVK_ANSI_K, [.maskCommand, .maskShift], "Clear Today Tabs"),             // KB-019 (#110)
      (kVK_ANSI_2, [.maskCommand, .maskShift], "Capture..."),                   // KB-061 (#646)
    ]
    let source = CGEventSource(stateID: .privateState)
    for (keyCode, flags, title) in cases {
      let cg = try XCTUnwrap(CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(keyCode), keyDown: true))
      cg.flags = flags
      let event = try XCTUnwrap(NSEvent(cgEvent: cg))
      XCTAssertTrue(ReservedKeys.arkt.matches(event), title)
      if keyCode != kVK_RightArrow, keyCode != kVK_LeftArrow {
        try XCTSkipUnless(event.characters(byApplyingModifiers: []) == event.charactersIgnoringModifiers?.lowercased(),
                          "keyboard layout is not US-compatible")
      }
      let matches = items.filter { MainMenuKeyEquivalentTests.matches($0, event) }.map(\.title)
      XCTAssertEqual(matches, [title], "key \(keyCode)")
    }
  }

  // MARK: Install (step 5)

  func testInstallPointsServicesWindowsAndHelpIntoTheMenu() throws {
    let saved = (NSApp.mainMenu, NSApp.servicesMenu, NSApp.windowsMenu, NSApp.helpMenu)
    defer {
      NSApp.mainMenu = saved.0
      NSApp.servicesMenu = saved.1
      NSApp.windowsMenu = saved.2
      NSApp.helpMenu = saved.3
    }
    // Chromium's menu, as `chrome::BuildMainMenu` leaves it: Services and Help point into it.
    let chromium = MainMenu.make(commands: AppCommands())
    NSApp.mainMenu = chromium.menu
    NSApp.servicesMenu = chromium.services
    NSApp.helpMenu = chromium.help

    MainMenu.install(commands: commands)

    let menu = try XCTUnwrap(NSApp.mainMenu)
    XCTAssertFalse(menu === chromium.menu)
    let submenus = allItems(menu).compactMap(\.submenu)
    for (name, target) in [("services", NSApp.servicesMenu), ("windows", NSApp.windowsMenu), ("help", NSApp.helpMenu)] {
      let target = try XCTUnwrap(target, name)
      XCTAssertTrue(submenus.contains { $0 === target }, "\(name) menu is inside Arkt's menu")
    }
  }

  func testReinstallBindsSharedEditorAndDisconnectsReplacedMenu() throws {
    let saved = (NSApp.mainMenu, NSApp.servicesMenu, NSApp.windowsMenu, NSApp.helpMenu)
    let suite = "dev.arkt.tests.menuInstall.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer {
      if let menu = NSApp.mainMenu { ShortcutCatalog.unbind(from: menu) }
      NSApp.mainMenu = saved.0
      NSApp.servicesMenu = saved.1
      NSApp.windowsMenu = saved.2
      NSApp.helpMenu = saved.3
      defaults.removePersistentDomain(forName: suite)
    }
    let definitions = ShortcutCatalog.definitions(from: MainMenu.make(commands: commands).menu)
    let id = ShortcutActionID("newTab")
    let editor = ShortcutEditorModel(catalog: definitions, defaults: defaults)
    let override = ShortcutBinding(key: "j", modifiers: .control)
    editor.setBinding(override, for: id)
    MainMenu.install(commands: commands, shortcutEditor: editor)
    let first = try XCTUnwrap(NSApp.mainMenu)
    let oldItem = try XCTUnwrap(allItems(first).first { $0.action == #selector(ShellWindowController.newTab(_:)) })
    XCTAssertEqual(oldItem.keyEquivalent, "j")
    XCTAssertEqual(oldItem.keyEquivalentModifierMask, .control)
    MainMenu.install(commands: commands, shortcutEditor: editor)
    let second = try XCTUnwrap(NSApp.mainMenu)
    let current = try XCTUnwrap(allItems(second).first { $0.action == #selector(ShellWindowController.newTab(_:)) })
    XCTAssertEqual(current.keyEquivalent, "j")
    XCTAssertEqual(current.keyEquivalentModifierMask, .control)
    editor.setBinding(nil, for: id)
    XCTAssertEqual(current.keyEquivalent, "")
    XCTAssertEqual(oldItem.keyEquivalent, "j")
    XCTAssertEqual(oldItem.keyEquivalentModifierMask, .control)
    XCTAssertEqual(ShortcutCatalog.definitions(from: second).first { $0.id == id }?.defaultBinding,
                   ShortcutBinding(key: "t", modifiers: .command))
    let reopened = ShortcutEditorModel(catalog: definitions, defaults: defaults)
    XCTAssertNil(reopened.binding(for: id))
    editor.reset(id)
    XCTAssertEqual(current.keyEquivalent, "t")
    XCTAssertNil(current.target)
  }

  /// Onboarding spec, section 12: "Welcome to Arkt" is the first Help item, with no shortcut and an explicit target.
  func testHelpMenuStartsWithWelcomeToArkt() throws {
    let commands = AppCommands()
    let built = MainMenu.make(commands: commands)
    let first = try XCTUnwrap(built.help.items.first)
    XCTAssertEqual(first.title, "Welcome to Arkt")
    XCTAssertEqual(first.action, #selector(AppCommands.showWelcome(_:)))
    XCTAssertTrue(first.target === commands)
    XCTAssertEqual(first.keyEquivalent, "")
  }

  /// KB-019 (#110): Clear Today Tabs sits in the File menu on Shift-Cmd-K, with the close actions.
  func testClearTodayTabsSitsInTheFileMenuOnShiftCommandK() throws {
    let file = try XCTUnwrap(built.menu.items.first { $0.title == "File" }?.submenu)
    let clear = try XCTUnwrap(file.items.first { $0.title == "Clear Today Tabs" })
    XCTAssertEqual(clear.action, #selector(ShellWindowController.clearTodayTabs(_:)))
    XCTAssertEqual(clear.keyEquivalent, "k")
    XCTAssertEqual(clear.keyEquivalentModifierMask, [.command, .shift])
    XCTAssertNil(clear.target, "reaches the main window's controller through the responder chain")
    let shiftCommandK = allItems().filter {
      $0.keyEquivalent == "k" && $0.keyEquivalentModifierMask == [.command, .shift]
    }
    XCTAssertEqual(shiftCommandK.count, 1, "no other item binds Shift-Cmd-K")
  }

  /// KB-043 (#1171): Share stands between Save Page As... and Print..., without a key.
  func testShareSitsInTheFileMenuWithoutAKey() throws {
    let file = try XCTUnwrap(built.menu.items.first { $0.title == "File" }?.submenu)
    let index = file.indexOfItem(withTitle: "Share")
    let share = try XCTUnwrap(file.item(at: index), "no Share")
    XCTAssertEqual(share.action, #selector(ShellWindowController.shareCurrentPage(_:)))
    XCTAssertNil(share.target, "reaches the main window's controller through the responder chain")
    XCTAssertEqual(share.keyEquivalent, "")
    XCTAssertEqual(file.item(at: index - 1)?.title, "Save Page As...")
    XCTAssertEqual(file.item(at: index + 1)?.title, "Print...")
  }

  /// KB-012 and KB-041 (#108): Pin Tab sits in the File menu on Cmd-D; Back to Pinned URL is unbound, as in Arc.
  /// Reset Pinned Tabs joins the Spaces menu's Space actions, without a key.
  func testPinnedTabItemsSitInTheFileAndSpacesMenus() throws {
    let menu = built.menu
    let file = try XCTUnwrap(menu.items.first { $0.title == "File" }?.submenu)
    let pin = try XCTUnwrap(file.items.first { $0.title == "Pin Tab" })
    XCTAssertEqual(pin.action, #selector(ShellWindowController.pinCurrentTab(_:)))
    XCTAssertEqual(pin.keyEquivalent, "d")
    XCTAssertEqual(pin.keyEquivalentModifierMask, [.command])
    XCTAssertNil(pin.target, "reaches the main window's controller through the responder chain")
    let reset = try XCTUnwrap(file.items.first { $0.title == "Back to Pinned URL" })
    XCTAssertEqual(reset.action, #selector(ShellWindowController.resetTab(_:)))
    XCTAssertEqual(reset.keyEquivalent, "")
    let spaces = try XCTUnwrap(menu.items.first { $0.title == "Spaces" }?.submenu)
    let resetSpace = try XCTUnwrap(spaces.items.first { $0.title == "Reset Pinned Tabs" })
    XCTAssertEqual(resetSpace.action, #selector(ShellWindowController.resetSpace(_:)))
    XCTAssertEqual(resetSpace.keyEquivalent, "")
    let commandD = allItems().filter { $0.keyEquivalent == "d" && $0.keyEquivalentModifierMask == [.command] }
    XCTAssertEqual(commandD.count, 1, "no other item binds Cmd-D")
  }

  /// #373: a nil-target action whose selector `NSWindow` implements is dead: the window comes before its controller in
  /// the responder chain, so the menu resolves the target to the window and the action goes nowhere. Found with
  /// Cmd-D: `NSWindow` has a private `pinTab:` (window tabbing), which swallowed File > Pin Tab while a text field
  /// held focus and (through the same chain) elsewhere. `toggleSidebarVisibility(_:)` exists for the same reason.
  func testNilTargetWindowItemsDoNotUseSelectorsTheWindowImplements() throws {
    let file = try XCTUnwrap(built.menu.items.first { $0.title == "File" }?.submenu)
    let pin = try XCTUnwrap(file.items.first { $0.title == "Pin Tab" })
    let pinAction = try XCTUnwrap(pin.action)
    XCTAssertFalse(NSWindow.instancesRespond(to: pinAction),
                   "NSWindow implements \(pinAction); Pin Tab would reach the window, not the controller")
    // Every nil-target item meant for the controller: none may be claimed by the window first.
    let controllerItems = allItems().filter {
      $0.target == nil && $0.action.map { ShellWindowController.instancesRespond(to: $0) } == true
    }
    XCTAssertFalse(controllerItems.isEmpty)
    for item in controllerItems {
      let action = try XCTUnwrap(item.action)
      XCTAssertFalse(NSWindow.instancesRespond(to: action),
                     "\(item.title): NSWindow implements \(action), so the controller never receives it")
    }
  }

  /// Decision 9: no menu item names Arc.
  func testNoMenuItemNamesArc() throws {
    let word = try Regex("\\bArc\\b")
    let built = MainMenu.make(commands: AppCommands())
    func walk(_ menu: NSMenu) -> [String] {
      menu.items.flatMap { [$0.title] + ($0.submenu.map(walk) ?? []) }
    }
    for title in walk(built.menu) { XCTAssertNil(title.firstMatch(of: word), title) }
  }

  /// The Dock menu without Little Arkt windows: New Window, then New Little Arkt Window with its key (#356).
  func testTheDockMenuEndsWithNewWindowAndNewLittleArktWindow() throws {
    _ = NSApplication.shared
    let commands = AppCommands()
    let menu = MainMenu.dockMenu(commands: commands, littleArkts: nil)
    XCTAssertEqual(menu.items.map(\.title), ["New Window", "New Little Arkt Window"])
    let little = try XCTUnwrap(menu.items.last)
    XCTAssertEqual(little.keyEquivalent, "n")
    XCTAssertEqual(little.keyEquivalentModifierMask, [.command, .option])
    XCTAssertTrue(menu.items.allSatisfy { $0.target === commands })
  }

  /// The Window menu's delegate rebuilds its Little Arkt section when it opens (#356).
  func testTheWindowMenuHasTheCommandsAsItsDelegate() {
    _ = NSApplication.shared
    let commands = AppCommands()
    let built = MainMenu.make(commands: commands)
    XCTAssertTrue(built.windows.delegate === commands)
  }
}
