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

  // MARK: The form the engine looks for (#1068)

  /// The engine's `MainMenuHasAccelerator`: the shifted character without Shift, or the plain one with it.
  private func engineFinds(_ plain: String, _ shifted: String, _ flags: NSEvent.ModifierFlags, in menu: NSMenu) -> Bool {
    func normalized(_ key: String, _ flags: NSEvent.ModifierFlags) -> ShortcutBinding {
      ShortcutBinding(key: key, modifiers: flags)     // an upper-case letter is Shift and the lower-case one
    }
    let held = Set(items(menu).filter { !$0.keyEquivalent.isEmpty }
      .map { normalized($0.keyEquivalent, $0.keyEquivalentModifierMask) })
    return held.contains(normalized(shifted, shifted == plain ? flags : flags.subtracting(.shift)))
      || held.contains(normalized(plain, flags))
  }

  private static let shiftedKeys: [(plain: String, shifted: String, code: Int)] = [
    ("1", "!", kVK_ANSI_1), ("8", "*", kVK_ANSI_8), ("=", "+", kVK_ANSI_Equal), (";", ":", kVK_ANSI_Semicolon),
    ("'", "\"", kVK_ANSI_Quote), ("`", "~", kVK_ANSI_Grave), (",", "<", kVK_ANSI_Comma), (".", ">", kVK_ANSI_Period), ("u", "U", kVK_ANSI_U),
  ]

  /// Recorded, found, run and reset with real key events.
  func testARecordedShiftedKeyIsFoundByTheEngineAndRunsTheCommand() throws {
    for (plain, shifted, code) in Self.shiftedKeys {
      try XCTSkipUnless(KeyboardLayout.character(UInt16(code), shift: true) == shifted
                          && KeyboardLayout.character(UInt16(code), shift: false) == plain, "needs a US-like layout")
    }
    for (plain, shifted, code) in Self.shiftedKeys {
      for flags in [[.command, .shift, .control], [.command, .shift]] as [NSEvent.ModifierFlags] {
        let (menu, model) = bind()
        let id = ShortcutCommands.closeTab
        let original = try XCTUnwrap(model.binding(for: id))
        let cgFlags = CGEventFlags(rawValue: UInt64(flags.rawValue))
        model.beginRecording(id)
        model.record(event: try press(code, cgFlags))
        let what = "\(shifted) \(flags.rawValue)"
        if shifted == "+", flags == [.command, .shift] {                 // tested below, with Zoom In moved
          XCTAssertEqual(model.conflictingActions, [ShortcutActionID("page.zoomIn")])
          model.keepExisting()
          continue
        }
        XCTAssertFalse(model.hasConflict, "\(what): \(model.conflictingActions) \(model.protectedConflicts)")
        XCTAssertTrue(engineFinds(plain, shifted, flags, in: menu), what)

        // Stored, shown and compared as before.
        XCTAssertEqual(model.binding(for: id), ShortcutBinding(key: shifted, modifiers: flags), what)
        XCTAssertEqual(ShortcutCatalog.keyText(for: id, in: menu)?.keys.contains("\u{21E7}"), true, what)
        XCTAssertEqual(ShortcutCatalog.definitions(from: menu).first { $0.id == id }?.defaultBinding, original, what)
        model.beginRecording(id)
        model.record(event: try press(code, cgFlags))
        XCTAssertFalse(model.hasConflict, "\(what): no conflict with itself")
        model.beginRecording(ShortcutCommands.newTab)
        model.record(event: try press(code, cgFlags))
        XCTAssertEqual(model.conflictingActions, [id], what)
        model.keepExisting()

        let target = MenuTarget()
        let item = try item(id.rawValue, in: menu)
        item.target = target
        item.action = #selector(MenuTarget.run(_:))
        XCTAssertFalse(menu.performKeyEquivalent(with: try press(code, cgFlags.subtracting(.maskShift)))
                         && target.runs > 0, "\(what): not without Shift")
        XCTAssertTrue(menu.performKeyEquivalent(with: try press(code, cgFlags)), what)
        XCTAssertEqual(target.runs, 1, what)
        item.action = #selector(ShellWindowController.closeTab(_:))

        model.reset(id)
        XCTAssertTrue(model.overrides.isEmpty, what)
        XCTAssertEqual(item.keyEquivalent, original.key, what)
        XCTAssertEqual(item.keyEquivalentModifierMask, original.modifiers, what)
      }
    }
  }

  /// Zoom In's hidden second key, Cmd-=, stays its own when another command takes Cmd-Shift-plus.
  func testCmdShiftPlusGoesToAnotherCommandOnceZoomInMoved() throws {
    let code = kVK_ANSI_Equal
    try XCTSkipUnless(KeyboardLayout.character(UInt16(code), shift: true) == "+", "needs a US-like layout")
    let (menu, model) = bind()
    model.setBinding(ShortcutBinding(key: "y", modifiers: [.command, .option, .control]), for: ShortcutActionID("page.zoomIn"))
    model.beginRecording(ShortcutCommands.closeTab)
    model.record(event: try press(code, [.maskCommand, .maskShift]))
    XCTAssertFalse(model.hasConflict)
    XCTAssertEqual(model.binding(for: ShortcutCommands.closeTab), ShortcutBinding(key: "+", modifiers: [.command, .shift]))
    XCTAssertTrue(engineFinds("=", "+", [.command, .shift], in: menu))
    let target = MenuTarget()
    let item = try item("closeTab", in: menu)
    item.target = target
    item.action = #selector(MenuTarget.run(_:))
    _ = menu.performKeyEquivalent(with: try press(code, .maskCommand))
    XCTAssertEqual(target.runs, 0, "Cmd-= is not Archive Tab's")
    XCTAssertTrue(menu.performKeyEquivalent(with: try press(code, [.maskCommand, .maskShift])))
    XCTAssertEqual(target.runs, 1)
  }

  @MainActor
  private final class MenuTarget: NSObject {
    private(set) var runs = 0
    @objc func run(_ sender: Any?) { runs += 1 }
  }

  /// A layout that types the key without Shift too, or does not say, leaves the item as it was; so does a default.
  func testOnlyAKeyThatNeedsShiftDropsIt() throws {
    let (menu, model) = bind()
    let defaults = items(menu).map { ShortcutBinding(key: $0.keyEquivalent, modifiers: $0.keyEquivalentModifierMask) }
    model.needsShift = { _ in true }
    model.setBinding(ShortcutBinding(key: "!", modifiers: [.command, .shift]), for: ShortcutCommands.closeTab)
    XCTAssertEqual(try item("closeTab", in: menu).keyEquivalentModifierMask, [.command])
    XCTAssertEqual(ShortcutCatalog.menuBinding(for: ShortcutCommands.closeTab, in: menu)?.modifiers, [.command])
    model.setBinding(ShortcutBinding(key: "1", modifiers: [.command, .shift]), for: ShortcutCommands.closeTab)
    XCTAssertEqual(try item("closeTab", in: menu).keyEquivalentModifierMask, [.command, .shift],
                   "\"1\" without Shift is another shortcut")
    model.needsShift = { _ in false }
    model.setBinding(ShortcutBinding(key: "!", modifiers: [.command, .shift]), for: ShortcutCommands.closeTab)
    XCTAssertEqual(try item("closeTab", in: menu).keyEquivalentModifierMask, [.command, .shift])
    model.needsShift = { _ in true }
    model.reset(ShortcutCommands.closeTab)
    XCTAssertEqual(items(menu).map { ShortcutBinding(key: $0.keyEquivalent, modifiers: $0.keyEquivalentModifierMask) },
                   defaults)
  }

  /// Minimize and Minimize All still pair on a shifted key.
  func testAlternatesPairOnAShiftedKey() throws {
    let (menu, model) = bind()
    model.needsShift = { _ in true }
    model.setBinding(ShortcutBinding(key: "!", modifiers: [.command, .shift]), for: ShortcutActionID("performMiniaturize"))
    XCTAssertFalse(try item("miniaturizeAll", in: menu).isAlternate)
    model.setBinding(ShortcutBinding(key: "!", modifiers: [.command, .option, .shift]), for: ShortcutActionID("miniaturizeAll"))
    XCTAssertTrue(try item("miniaturizeAll", in: menu).isAlternate)
  }

  /// The menu draws such a key without the Shift symbol, as it draws Zoom In: the row is narrower by one symbol.
  func testTheMenuDrawsAShiftedKeyWithoutTheShiftSymbol() {
    func width(_ key: String, _ flags: NSEvent.ModifierFlags) -> CGFloat {
      let menu = NSMenu()
      let item = NSMenuItem(title: "Archive Tab", action: nil, keyEquivalent: key)
      item.keyEquivalentModifierMask = flags
      menu.addItem(item)
      return menu.size.width
    }
    let symbol = width("a", [.command, .shift]) - width("a", .command)
    XCTAssertGreaterThan(symbol, 0)
    XCTAssertEqual(width("!", [.command, .shift]) - width("!", .command), symbol, accuracy: 1)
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
