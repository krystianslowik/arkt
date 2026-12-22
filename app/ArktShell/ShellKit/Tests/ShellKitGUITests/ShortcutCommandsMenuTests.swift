import AppKit
import Carbon.HIToolbox
import EngineAPI
import XCTest
@testable import ShellUI

/// #946: every static command of the real `App/MainMenu.swift` is rebindable; the rest is read-only for a reason.
@MainActor
final class ShortcutCommandsMenuTests: XCTestCase {
  private var suite = ""
  private var defaults = UserDefaults.standard
  private var bound: [NSMenu] = []

  override func setUp() async throws {
    _ = NSApplication.shared
    NSMenuItem.usesUserKeyEquivalents = false       // the Mac's own App Shortcuts must not change the defaults
    suite = "dev.arkt.tests.shortcutCommands.\(UUID().uuidString)"
    defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
  }

  override func tearDown() async throws {
    bound.forEach { ShortcutCatalog.unbind(from: $0) }
    bound = []
    NSMenuItem.usesUserKeyEquivalents = true
    defaults.removePersistentDomain(forName: suite)
  }

  private func items(_ menu: NSMenu) -> [NSMenuItem] {
    menu.items.flatMap { [$0] + ($0.submenu.map(items) ?? []) }.filter { !$0.isSeparatorItem && $0.submenu == nil }
  }

  private func bind(commands: AppCommands = AppCommands()) -> (NSMenu, ShortcutEditorModel) {
    let menu = MainMenu.make(commands: commands).menu
    let model = ShortcutEditorModel(catalog: ShortcutCatalog.definitions(from: menu), defaults: defaults)
    ShortcutCatalog.bind(model: model, to: menu)
    bound.append(menu)
    return (menu, model)
  }

  private func item(_ id: String, in menu: NSMenu) throws -> NSMenuItem {
    try XCTUnwrap(items(menu).first { !$0.isHidden && ShortcutCommands.command(for: $0)?.id == ShortcutActionID(id) }, id)
  }

  private func key(_ characters: String, _ flags: NSEvent.ModifierFlags, code: Int) throws -> NSEvent {
    try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                   windowNumber: 0, context: nil, characters: characters,
                                   charactersIgnoringModifiers: characters, isARepeat: false, keyCode: UInt16(code)))
  }

  /// As the window server sends it. A menu matches an event built with `NSEvent.keyEvent` loosely: Cmd-W reaches a
  /// Shift-Cmd-W item.
  private func press(_ code: Int, _ flags: CGEventFlags) throws -> NSEvent {
    let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: true))
    event.flags = flags
    return try XCTUnwrap(NSEvent(cgEvent: event))
  }

  /// A new menu item fails here until it is a command, a numbered family or a hidden second key.
  func testEveryMainMenuItemIsClassified() {
    let menu = MainMenu.make(commands: AppCommands()).menu
    var rebindable: [String] = [], readOnly: [String] = [], hidden: [String] = [], families: [ShortcutFamily: Int] = [:]
    for item in items(menu) {
      if item.isHidden {
        hidden.append(item.title)
      } else if let command = ShortcutCommands.command(for: item) {
        if command.readOnlyReason == nil { rebindable.append(command.id.rawValue) } else { readOnly.append(item.title) }
        if let title = command.title { XCTAssertEqual(title, item.title) }
      } else if let family = ShortcutCommands.family(for: item) {
        families[family, default: 0] += 1
      } else {
        XCTFail("\(item.title) is in no shortcut table (ShortcutCommands)")
      }
    }
    XCTAssertEqual(Set(rebindable).count, rebindable.count, "one id per command")
    XCTAssertEqual(rebindable.count, 84)
    XCTAssertEqual(readOnly, ["Undo", "Redo", "Cut", "Copy", "Paste", "Select All"])
    XCTAssertEqual(families, [.sidebarItem: 8, .lastSidebarItem: 1, .splitPane: 4])
    XCTAssertEqual(hidden.sorted(), ["Back", SettingsWindowController.cycleTitle, "Developer Tools", "Forward",
                                     "Next Tab", "Previous Tab", "Zoom In"].sorted())
    XCTAssertEqual(ShortcutCatalog.definitions(from: menu).map(\.id.rawValue), rebindable)
  }

  func testEveryCommandRecordsClearsResetsAndReloads() throws {
    let (menu, model) = bind()
    let probe = ShortcutBinding(key: "y", modifiers: [.command, .option, .control])
    for definition in model.catalog {
      let id = definition.id
      let item = try item(id.rawValue, in: menu)
      let original = (item.keyEquivalent, item.keyEquivalentModifierMask)
      model.beginRecording(id)
      model.record(event: try key("y", probe.modifiers, code: kVK_ANSI_Y))
      XCTAssertEqual(item.keyEquivalent, "y", id.rawValue)
      XCTAssertEqual(item.keyEquivalentModifierMask, probe.modifiers, id.rawValue)
      XCTAssertEqual(ShortcutEditorModel(catalog: model.catalog, defaults: defaults).binding(for: id), probe)
      model.beginRecording(id)
      model.record(event: try key("\u{7f}", [], code: kVK_Delete))
      XCTAssertEqual(item.keyEquivalent, "", id.rawValue)
      XCTAssertEqual(ShortcutEditorModel(catalog: model.catalog, defaults: defaults).overrides[id],
                     definition.defaultBinding == nil ? nil : .cleared, id.rawValue)
      model.reset(id)
      XCTAssertFalse(model.hasConflict, id.rawValue)
      XCTAssertEqual(item.keyEquivalent, original.0, id.rawValue)
      if !original.0.isEmpty { XCTAssertEqual(item.keyEquivalentModifierMask, original.1, id.rawValue) }
    }
    XCTAssertTrue(model.overrides.isEmpty)
  }

  /// The bytes the six-command editor (#828) wrote.
  func testStoredBindingsOfTheFirstSixCommandsKeepWorking() throws {
    let option = NSEvent.ModifierFlags.option.rawValue, control = NSEvent.ModifierFlags.control.rawValue
    let json = """
      {"newTab":{"key":"k","modifiers":\(control | option)},"toggleSidebarVisibility":{},
       "copyCurrentURL":{"key":"e","modifiers":\(control | option)},
       "copyCurrentURLAsMarkdown":{"key":"m","modifiers":\(control | option)},
       "copyCurrentURLAsQuote":{},"pasteURLAsNewTab":{"key":"v","modifiers":\(control | option)}}
      """
    defaults.set(Data(json.utf8), forKey: "shortcutOverrides")
    let (menu, model) = bind()
    let expected = ["newTab": "k", "toggleSidebarVisibility": "", "copyCurrentURL": "e",
                    "copyCurrentURLAsMarkdown": "m", "copyCurrentURLAsQuote": "", "pasteURLAsNewTab": "v"]
    for (id, letter) in expected {
      let item = try item(id, in: menu)
      XCTAssertEqual(item.keyEquivalent, letter, id)
      if !letter.isEmpty { XCTAssertEqual(item.keyEquivalentModifierMask, [.control, .option], id) }
    }
    XCTAssertTrue(model.blockedOverrides.isEmpty)
    XCTAssertEqual(model.overrides.count, 6)
  }

  /// A saved key that was Unavailable because a then read-only command held it stays so; both must not get it.
  func testASavedKeyOnAnotherCommandsDefaultStaysUnavailable() throws {
    let command = NSEvent.ModifierFlags.command.rawValue
    defaults.set(Data(#"{"newTab":{"key":"n","modifiers":\#(command)}}"#.utf8), forKey: "shortcutOverrides")
    let (menu, model) = bind()
    let newTab = ShortcutActionID("newTab")
    XCTAssertEqual(model.blockedOverrides[newTab]?.map(\.title), ["New Window"])
    XCTAssertEqual(try item("newTab", in: menu).keyEquivalent, "")
    XCTAssertEqual(try item("newWindow", in: menu).keyEquivalent, "n")
    model.setBinding(nil, for: ShortcutActionID("newWindow"))
    XCTAssertEqual(try item("newTab", in: menu).keyEquivalent, "n", "free once New Window gives it up")
  }

  func testHiddenSecondKeysStayWhenTheirCommandIsReboundOrCleared() throws {
    let (menu, model) = bind()
    let aliases = items(menu).filter(\.isHidden)
    let keys = aliases.map { ShortcutBinding(key: $0.keyEquivalent, modifiers: $0.keyEquivalentModifierMask) }
    for (index, id) in ["page.back", "page.forward", "page.zoomIn", "page.devTools", "nextSidebarTab",
                        "previousSidebarTab"].enumerated() {
      model.setBinding(ShortcutBinding(key: "\(index)", modifiers: [.command, .option, .control]),
                       for: ShortcutActionID(id))
      XCTAssertEqual(try item(id, in: menu).keyEquivalent, "\(index)")
      model.setBinding(nil, for: ShortcutActionID(id))
      XCTAssertEqual(try item(id, in: menu).keyEquivalent, "")
    }
    XCTAssertEqual(aliases.map { ShortcutBinding(key: $0.keyEquivalent, modifiers: $0.keyEquivalentModifierMask) }, keys)
    model.beginRecording(ShortcutActionID("newTab"))
    model.record(event: try key("}", [.command, .shift], code: kVK_ANSI_RightBracket))
    XCTAssertEqual(model.protectedConflicts.map(\.title), ["Next Tab"], "a second key cannot be taken")
  }

  /// The recorder gets "+" for Shift-=, while Add Split View holds "=" with Shift.
  func testShiftedPunctuationFindsItsOwner() throws {
    let (menu, model) = bind()
    let cases: [(String, NSEvent.ModifierFlags, Int, String)] = [
      ("+", [.control, .shift], kVK_ANSI_Equal, "addSplitPane"), ("_", [.control, .shift], kVK_ANSI_Minus, "closeSplitPane"),
      ("+", [.command, .shift], kVK_ANSI_Equal, "page.zoomIn"),
    ]
    for (characters, flags, code, owner) in cases {
      model.beginRecording(ShortcutActionID("newTab"))
      model.record(event: try key(characters, flags, code: code))
      XCTAssertEqual(model.conflictingActions, [ShortcutActionID(owner)], owner)
      model.keepExisting()
      // The command's own default, recorded again, is the default and not a customization.
      model.beginRecording(ShortcutActionID(owner))
      model.record(event: try key(characters, flags, code: code))
      XCTAssertNil(model.overrides[ShortcutActionID(owner)], owner)
    }
    model.beginRecording(ShortcutActionID("newTab"))
    model.record(event: try key("!", [.control, .shift], code: kVK_ANSI_1))
    XCTAssertEqual(model.protectedConflicts.map(\.title), ["Switch to Split View 1"])
    model.keepExisting()
    XCTAssertEqual(try item("page.zoomIn", in: menu).keyEquivalent, "+")
  }

  /// Minimize All replaces Minimize while Option is held only as long as both use the same letter.
  func testMinimizeAllIsAnAlternateOnlyWhileItSharesTheLetter() throws {
    let (menu, model) = bind()
    let all = try item("miniaturizeAll", in: menu)
    let minimize = ShortcutActionID("performMiniaturize")
    XCTAssertTrue(all.isAlternate)
    model.setBinding(ShortcutBinding(key: "y", modifiers: [.command, .control]), for: minimize)
    XCTAssertFalse(all.isAlternate)
    model.setBinding(nil, for: minimize)
    XCTAssertFalse(all.isAlternate)
    model.reset(minimize)
    XCTAssertTrue(all.isAlternate)
    let window = try XCTUnwrap(ShortcutCatalog.sections(from: menu).first { $0.title == "Window" })
    XCTAssertTrue(window.entries.contains { $0.title == "Minimize All" })
  }

  /// A key Arkt reserves goes to the menu first; with no owner the menu passes it on, so the page gets it.
  func testAClearedReservedKeyIsNoLongerTakenByTheMenu() throws {
    let (menu, model) = bind()
    let press = try press(kVK_ANSI_W, .maskCommand)
    XCTAssertTrue(ReservedKeys.arkt.matches(press))
    model.setBinding(nil, for: ShortcutActionID("closeTab"))
    XCTAssertFalse(menu.performKeyEquivalent(with: press))
    XCTAssertFalse(ShortcutCatalog.reserves(press, in: menu))
    model.setBinding(ShortcutBinding(key: "y", modifiers: [.command, .control]), for: ShortcutActionID("closeTab"))
    XCTAssertTrue(ShortcutCatalog.reserves(try key("y", [.command, .control], code: kVK_ANSI_Y), in: menu))
  }

  /// The quit warning hangs on the action, so any key reaches it and the old one does not.
  func testAReboundQuitReachesTheQuitAction() throws {
    let commands = AppCommands()
    let (menu, model) = bind(commands: commands)
    model.setBinding(ShortcutBinding(key: "y", modifiers: [.command, .control]), for: ShortcutActionID("quit"))
    XCTAssertFalse(menu.performKeyEquivalent(with: try press(kVK_ANSI_Q, .maskCommand)))
    XCTAssertEqual(commands.quits, 0)
    XCTAssertTrue(menu.performKeyEquivalent(with: try press(kVK_ANSI_Y, [.maskCommand, .maskControl])))
    XCTAssertEqual(commands.quits, 1)
    XCTAssertEqual(try item("quit", in: menu).tag, EngineCommand.exit.rawValue)
  }
}
