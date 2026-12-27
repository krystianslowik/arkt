import AppKit
import Carbon.HIToolbox
import EngineAPI
import EngineAPITestSupport
import Foundation
import Testing
@testable import ShellUI

/// #946, over the real `App/MainMenu.swift`: every item is in a shortcut table, and no key has two active owners,
/// whatever is saved, recorded, used, cleared or reset.
@MainActor
struct ShortcutOwnershipTests {
  /// The menu, the editor bound to it and the extension commands, as the app connects them.
  @MainActor
  private final class Rig {
    let suite = "dev.arkt.tests.shortcutOwnership.\(UUID().uuidString)"
    let defaults: UserDefaults
    let engine = InMemoryEngine()
    let menu: NSMenu
    private(set) var editor: ShortcutEditorModel
    private(set) var extensions: ExtensionShortcutsModel
    /// #1033: as the session runs it, for every test here.
    private var check: ExtensionShortcutCheck?

    init(saved: String? = nil) throws {
      _ = NSApplication.shared
      defaults = try #require(UserDefaults(suiteName: suite))
      if let saved { defaults.set(Data(saved.utf8), forKey: "shortcutOverrides") }
      menu = MainMenu.make(commands: AppCommands()).menu
      (editor, extensions) = Self.connected(menu, defaults, engine)
      startCheck()
    }

    deinit { UserDefaults().removePersistentDomain(forName: suite) }

    /// A relaunch: the saved shortcuts are read again.
    func reload() {
      (editor, extensions) = Self.connected(menu, defaults, engine)
      hotKeyIsOn = false
      startCheck()
    }

    private func startCheck() {
      let editable = Set(editor.catalog.map(\.id))
      check = ExtensionShortcutCheck(engine: engine, editor: editor,
                                     shifted: ExtensionShortcutsModel.usShifted) { [weak menu] in
        ShortcutCatalog.keptOwnerIndex(in: menu, editable: editable)
      }
    }

    /// The system-wide Little Arkt shortcut, as Settings > General turns it on.
    var hotKeyIsOn = false { didSet { editor.setLittleArktHotKey(isOn: hotKeyIsOn) } }

    private static func connected(_ menu: NSMenu, _ defaults: UserDefaults, _ engine: InMemoryEngine)
      -> (ShortcutEditorModel, ExtensionShortcutsModel) {
      let editor = ShortcutEditorModel(catalog: ShortcutCatalog.definitions(from: menu), defaults: defaults)
      ShortcutCatalog.bind(model: editor, to: menu)
      let editable = Set(editor.catalog.map(\.id))
      let extensions = ExtensionShortcutsModel(engine: engine, editor: editor,
                                               shifted: ExtensionShortcutsModel.usShifted) { [weak menu] in
        ShortcutCatalog.keptOwnerIndex(in: menu, editable: editable)
      }
      extensions.connect(editor)
      return (editor, extensions)
    }

    func stopCheck() { check = nil }

    /// Tidy Clips as an installed extension with one command, so it can be turned off and on.
    func installClip(_ shortcut: ExtensionShortcut? = nil) {
      let id = ShortcutOwnershipTests.clip.extensionID
      engine.setInstalledExtensions([InstalledExtensionInfo(id: id, name: "Tidy Clips", version: "1.0")])
      engine.setExtensionCommands([ShortcutOwnershipTests.clipCommand(shortcut)])
    }

    func turnClip(on: Bool) {
      #expect(engine.setExtensionEnabled(ShortcutOwnershipTests.clip.extensionID, enabled: on) == .applied)
    }

    var saved: Data? { defaults.data(forKey: "shortcutOverrides") }

    func item(_ id: ShortcutActionID) throws -> NSMenuItem {
      try #require(ShortcutOwnershipTests.items(menu).first {
        !$0.isHidden && ShortcutCommands.command(for: $0)?.id == id
      })
    }

    func record(_ key: Key, for id: ShortcutActionID, use: Bool) throws {
      editor.beginRecording(id)
      editor.record(event: try key.event())
      if editor.hasConflict, use { editor.useRecordedShortcut() }
      if editor.hasConflict { return editor.keepExisting() }
      // Menu order alone would also leave one owner, but the wrong one.
      #expect(editor.binding(for: id)?.canonical == key.binding.canonical, "\(id.rawValue) has the key just recorded")
    }

    /// The keys with more than one owner among the menu items, Arkt's keys outside the menu, the extension commands and,
    /// while it is on, the system-wide Little Arkt shortcut.
    func sharedKeys() -> [String] {
      var owners: [ShortcutBinding: [String]] = [:]
      for item in ShortcutOwnershipTests.items(menu) where !["", "\0"].contains(item.keyEquivalent) {
        let binding = ShortcutBinding(key: item.keyEquivalent, modifiers: item.keyEquivalentModifierMask)
        owners[binding.canonical, default: []].append(item.title)
      }
      for owner in ShortcutCatalog.ownersOutsideTheMenu {
        owners[owner.binding.canonical, default: []].append(owner.title)
      }
      if hotKeyIsOn {
        // New Little Arkt Window opens the same window, so it may share the key.
        let key = ShortcutBinding(key: "n", modifiers: [.command, .option])
        let little = editor.binding(for: ShortcutCommands.newLittleArktWindow) == key
        if !little { owners[key, default: []].append("the system-wide Little Arkt shortcut") }
      }
      for command in engine.extensionCommands {
        guard let shortcut = command.shortcut else { continue }
        for form in Set(extensions.bindings(for: shortcut).map(\.canonical)) {
          owners[form, default: []].append(command.description)
        }
      }
      return owners.values.filter { $0.count > 1 }.map { $0.sorted().joined(separator: " + ") }.sorted()
    }
  }

  /// A key press as the recorder gets it on a US layout.
  private struct Key {
    let characters: String
    let flags: NSEvent.ModifierFlags
    let code: Int

    @MainActor func event() throws -> NSEvent {
      try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                    windowNumber: 0, context: nil, characters: characters,
                                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: UInt16(code)))
    }

    var stored: String { #"{"key":"\#(characters.lowercased())","modifiers":\#(flags.rawValue)}"# }
    var binding: ShortcutBinding { ShortcutBinding(key: characters, modifiers: flags) }
  }

  private static func items(_ menu: NSMenu) -> [NSMenuItem] {
    menu.items.flatMap { [$0] + ($0.submenu.map(items) ?? []) }.filter { !$0.isSeparatorItem && $0.submenu == nil }
  }

  private let newTab = ShortcutActionID("newTab")
  private let newWindow = ShortcutActionID("newWindow")
  private let copyURL = ShortcutActionID("copyCurrentURL")
  private let addSplit = ShortcutActionID("addSplitPane")
  private let settings = ShortcutActionID("showSettings")
  private static let clip = ExtensionCommandID(extensionID: "clips", name: "clip-page")
  private var clip: ExtensionCommandID { Self.clip }
  private let controlPlus = Key(characters: "+", flags: [.control, .shift], code: kVK_ANSI_Equal)
  private let commandN = Key(characters: "n", flags: .command, code: kVK_ANSI_N)
  private let free = Key(characters: "k", flags: [.control, .option], code: kVK_ANSI_K)

  private func clipCommand(_ shortcut: ExtensionShortcut? = nil) -> ExtensionCommand { Self.clipCommand(shortcut) }

  private static func clipCommand(_ shortcut: ExtensionShortcut?) -> ExtensionCommand {
    ExtensionCommand(id: clip, extensionName: "Tidy Clips", description: "Clip this page", shortcut: shortcut)
  }

  // MARK: - The tables

  /// A new menu item fails here until it is a command, a numbered family or a hidden second key.
  @Test func everyMainMenuItemIsClassified() {
    _ = NSApplication.shared
    let menu = MainMenu.make(commands: AppCommands()).menu
    var rebindable: [String] = [], readOnly: [String] = [], hidden: [String] = [], families: [ShortcutFamily: Int] = [:]
    for item in Self.items(menu) {
      if item.isHidden {
        hidden.append(item.title)
      } else if let command = ShortcutCommands.command(for: item) {
        if command.readOnlyReason == nil { rebindable.append(command.id.rawValue) } else { readOnly.append(item.title) }
        if let title = command.title { #expect(title == item.title) }
      } else if let family = ShortcutCommands.family(for: item) {
        families[family, default: 0] += 1
      } else {
        Issue.record("\(item.title) is in no shortcut table (ShortcutCommands)")
      }
    }
    #expect(Set(rebindable).count == rebindable.count, "one id per command")
    #expect(rebindable.count == 88)
    #expect(readOnly == ["Undo", "Redo", "Cut", "Copy", "Paste", "Select All"])
    #expect(families == [.sidebarItem: 8, .lastSidebarItem: 1, .splitPane: 4])
    #expect(hidden.sorted() == ["Back", SettingsWindowController.cycleTitle, "Developer Tools", "Forward",
                                "Next Tab", "Previous Tab", "Zoom In",
                                "Enter Picture in Picture"].sorted())     // until the engine can (#117)
    #expect(ShortcutCatalog.definitions(from: menu).map(\.id.rawValue) == rebindable)
  }

  // MARK: - Saved keys

  /// The six-command editor compared keys exactly, so it accepted Ctrl-Shift-= ("+") for New Tab while Add Split View
  /// held "=" with Shift. Using that key for Copy URL must take it from both.
  @Test func useTakesTheKeyFromAnUnavailableCommandToo() throws {
    let rig = try Rig(saved: #"{"newTab":\#(controlPlus.stored)}"#)
    #expect(rig.editor.blockedOverrides[newTab]?.map(\.title) == ["Add Split View"])

    try rig.record(controlPlus, for: copyURL, use: true)
    for _ in 0..<2 {
      #expect(rig.editor.binding(for: copyURL) == controlPlus.binding)
      #expect(rig.editor.binding(for: newTab) == nil)
      #expect(rig.editor.binding(for: addSplit) == nil)
      #expect(rig.editor.blockedOverrides.isEmpty)
      #expect(rig.sharedKeys() == [])
      rig.reload()
    }
  }

  /// Two commands saved on one key: the first in the menu has it, the other is Unavailable, and nothing is deleted.
  @Test func ofTwoCommandsSavedOnOneKeyTheFirstInTheMenuHasIt() throws {
    let rig = try Rig(saved: #"{"copyCurrentURL":\#(free.stored),"newTab":\#(free.stored)}"#)
    let bytes = rig.saved
    for _ in 0..<5 {
      #expect(rig.editor.binding(for: newTab) == free.binding)
      #expect(rig.editor.binding(for: copyURL) == nil)
      #expect(rig.editor.blockedOverrides[copyURL]?.map(\.title) == ["New Tab"])
      #expect(rig.editor.overrides[copyURL] == .binding(free.binding))
      #expect(rig.sharedKeys() == [])
      rig.reload()
    }
    #expect(rig.saved == bytes)
    rig.editor.reset(newTab)
    #expect(rig.editor.binding(for: copyURL) == free.binding, "free once New Tab gives it up")
  }

  /// Accepted (#946): a saved key that is a built-in one in its other form was active before and is Unavailable now.
  @Test func aSavedShiftedKeyThatIsABuiltInOneIsUnavailableAndKept() throws {
    let key = Key(characters: "}", flags: [.command, .shift], code: kVK_ANSI_RightBracket)
    let rig = try Rig(saved: #"{"newTab":\#(key.stored)}"#)
    let bytes = rig.saved
    #expect(rig.editor.blockedOverrides[newTab]?.map(\.title) == ["Next Tab"])
    #expect(try rig.item(newTab).keyEquivalent == "")
    #expect(rig.editor.overrides[newTab] == .binding(key.binding))
    #expect(rig.saved == bytes)
    #expect(rig.sharedKeys() == [])
    rig.editor.reset(newTab)
    #expect(try rig.item(newTab).keyEquivalent == "t")
  }

  // MARK: - Extensions

  /// An extension that takes Cmd-N from New Window must not hand it to New Tab, which was saved on it.
  @Test func anExtensionTakesTheKeyFromAnUnavailableCommandToo() throws {
    let rig = try Rig(saved: #"{"newTab":\#(commandN.stored)}"#)
    rig.engine.setExtensionCommands([clipCommand()])
    #expect(rig.editor.blockedOverrides[newTab]?.map(\.title) == ["New Window"])
    rig.extensions.begin(clip)
    rig.extensions.record(event: try commandN.event())
    rig.extensions.useRecorded()
    #expect(rig.extensions.command(clip)?.shortcut == ExtensionShortcut(key: .letter(.n), modifiers: .command))
    #expect(rig.editor.binding(for: newWindow) == nil)
    #expect(rig.editor.binding(for: newTab) == nil)
    #expect(rig.sharedKeys() == [])
  }

  @Test func aRefusedExtensionPutsEveryCommandBack() throws {
    let rig = try Rig(saved: #"{"newTab":\#(commandN.stored)}"#)
    let overrides = rig.editor.overrides
    rig.engine.setExtensionCommands([clipCommand()])
    rig.engine.heldGlobalShortcuts = [ExtensionShortcut(key: .letter(.n), modifiers: .command)]
    rig.extensions.setScope(.global, for: clip)
    rig.extensions.begin(clip)
    rig.extensions.record(event: try commandN.event())
    rig.extensions.useRecorded()
    #expect(rig.extensions.command(clip)?.shortcut == nil)
    #expect(rig.editor.overrides == overrides)
    #expect(rig.editor.blockedOverrides[newTab]?.map(\.title) == ["New Window"])
    #expect(rig.editor.binding(for: newWindow) == commandN.binding)
    rig.reload()
    #expect(rig.editor.overrides == overrides, "saved too")
  }

  /// #1033: the extension takes Cmd-N with Use, is turned off, New Window is reset, and the extension comes back.
  @Test func anExtensionTurnedOnAgainLeavesArktItsKey() throws {
    let rig = try Rig()
    rig.installClip()
    rig.extensions.begin(clip)
    rig.extensions.record(event: try commandN.event())
    rig.extensions.useRecorded()
    #expect(rig.extensions.command(clip)?.shortcut != nil, "the check leaves Use alone")
    #expect(rig.editor.binding(for: newWindow) == nil)

    rig.turnClip(on: false)
    #expect(rig.extensions.command(clip) == nil)
    rig.editor.reset(newWindow)
    #expect(!rig.editor.hasConflict, "nothing lists the extension's key")
    rig.turnClip(on: true)

    #expect(rig.editor.binding(for: newWindow) == commandN.binding)
    #expect(try rig.item(newWindow).keyEquivalent == "n")
    #expect(rig.extensions.command(clip) != nil && rig.extensions.command(clip)?.shortcut == nil,
            "its row offers Set Shortcut")
    #expect(rig.sharedKeys() == [])
    rig.turnClip(on: false)
    rig.turnClip(on: true)
    #expect(rig.extensions.command(clip)?.shortcut == nil, "cleared in the engine, not only here")
  }

  @Test func anExtensionTurnedOnAgainKeepsAKeyThatIsStillItsOwn() throws {
    let rig = try Rig()
    let key = ExtensionShortcut(key: .digit(.seven), modifiers: [.command, .shift])
    rig.installClip(key)
    rig.turnClip(on: false)
    rig.turnClip(on: true)
    #expect(rig.extensions.command(clip)?.shortcut == key)
  }

  /// Arkt's command recorded while the extension was off, on the layout's own character for the key.
  @Test func aShiftedKeyArktTookMeanwhileStaysArkts() throws {
    let rig = try Rig()
    rig.installClip(ExtensionShortcut(key: .digit(.seven), modifiers: [.command, .shift]))
    rig.turnClip(on: false)
    let at = Key(characters: "&", flags: [.command, .shift], code: kVK_ANSI_7)
    try rig.record(at, for: copyURL, use: true)
    rig.turnClip(on: true)
    #expect(rig.editor.binding(for: copyURL) == at.binding)
    #expect(rig.extensions.command(clip)?.shortcut == nil)
    #expect(rig.sharedKeys() == [])
  }

  /// A profile that already has two owners is put right when the session starts.
  @Test func aKeyWithTwoOwnersAtLaunchIsArkts() throws {
    let rig = try Rig()
    rig.stopCheck()
    rig.engine.setExtensionCommands([clipCommand(ExtensionShortcut(key: .letter(.n), modifiers: .command))])
    #expect(rig.sharedKeys().count == 1)
    rig.reload()
    #expect(rig.sharedKeys() == [])
    #expect(rig.editor.binding(for: newWindow) == commandN.binding)
  }

  // MARK: - The system-wide Little Arkt shortcut

  /// While it is on, only New Little Arkt Window, which opens the same window, may also have Option-Command-N.
  @Test func theSystemWideLittleArktShortcutHasItsKeyAlone() throws {
    let key = Key(characters: "n", flags: [.command, .option], code: kVK_ANSI_N)
    let little = ShortcutCommands.newLittleArktWindow
    let rig = try Rig(saved: #"{"newTab":\#(key.stored),"\#(little.rawValue)":{}}"#)
    #expect(rig.editor.binding(for: newTab) == key.binding, "free while the setting is off")
    rig.hotKeyIsOn = true
    #expect(rig.editor.binding(for: newTab) == nil)
    #expect(rig.editor.overrides[newTab] == .binding(key.binding), "kept")
    #expect(rig.sharedKeys() == [])
    try rig.record(key, for: copyURL, use: true)
    #expect(rig.editor.binding(for: copyURL) != key.binding, "Use cannot take it")
    try rig.record(key, for: little, use: true)
    #expect(rig.editor.binding(for: little) == key.binding)
    #expect(rig.sharedKeys() == [])
    rig.hotKeyIsOn = false
    #expect(rig.editor.binding(for: newTab) == nil, "New Little Arkt Window has its default again")
    #expect(rig.sharedKeys() == [])
  }

  // MARK: - Reset All

  private func holding(_ key: ExtensionShortcut.Key) -> ExtensionCommand {
    clipCommand(ExtensionShortcut(key: key, modifiers: .command))
  }

  /// The extension keeps Cmd-comma, Settings keeps the user's key, and everything else resets.
  @Test func resetAllLeavesAnExtensionsKeyAlone() throws {
    let rig = try Rig(saved: #"{"showSettings":\#(free.stored),"newTab":{},"laterCommand":{}}"#)
    rig.engine.setExtensionCommands([holding(.comma)])
    let kept = rig.editor.resetAll()
    #expect(kept.map(\.definition.id) == [settings])
    #expect(SettingsWindowController.notResetText(kept, limit: 3)
      == "Settings was not reset, because Clip this page (Tidy Clips) uses Command Comma.")
    for _ in 0..<2 {
      #expect(rig.editor.overrides == [settings: .binding(free.binding)])
      #expect(rig.editor.binding(for: settings) == free.binding)
      #expect(try rig.item(newTab).keyEquivalent == "t")
      #expect(rig.extensions.command(clip)?.shortcut != nil)
      #expect(rig.sharedKeys() == [])
      rig.reload()
    }
    rig.engine.setExtensionCommands([clipCommand()])
    #expect(rig.editor.resetAll().isEmpty, "the extension gave the key up")
    #expect(rig.editor.overrides.isEmpty)
    #expect(rig.saved == nil)
  }

  /// Settings is on New Window's default: New Window gets it back, and Settings is Unavailable with its key saved.
  @Test func resetAllGivesADefaultBackBeforeAKeptCommand() throws {
    let rig = try Rig(saved: #"{"showSettings":\#(commandN.stored),"newWindow":\#(free.stored)}"#)
    rig.engine.setExtensionCommands([holding(.comma)])
    #expect(rig.editor.binding(for: settings) == commandN.binding)
    let kept = rig.editor.resetAll()
    #expect(SettingsWindowController.notResetText(kept, unavailable: Set(rig.editor.blockedOverrides.keys), limit: 3)
      == "Settings was not reset, because Clip this page (Tidy Clips) uses Command Comma. "
      + "Its current shortcut is unavailable.")
    #expect(rig.editor.binding(for: newWindow) == commandN.binding)
    #expect(rig.editor.blockedOverrides[settings]?.map(\.title) == ["New Window"])
    #expect(rig.editor.overrides == [settings: .binding(commandN.binding)])
    #expect(rig.sharedKeys() == [])
  }

  @Test func theNoticeNamesTheCommandsNotReset() {
    func kept(_ titles: [String]) -> [(definition: ShortcutDefinition, owners: [ShortcutEditorModel.ProtectedConflict])] {
      titles.map { (ShortcutDefinition(id: ShortcutActionID($0), title: $0, defaultBinding: commandN.binding),
                    [.init(title: "Clip", binding: commandN.binding)]) }
    }
    #expect(SettingsWindowController.unavailableNote([]) == "")
    #expect(SettingsWindowController.unavailableNote(["A...", "B"])
      == " Using it here also removes the unavailable shortcut saved for A and B.")
    let reason = "were not reset, because extensions use their default shortcuts."
    #expect(SettingsWindowController.notResetText(kept(["A...", "B"]), limit: 3) == "A and B \(reason)")
    #expect(SettingsWindowController.notResetText(kept(["A", "B", "C"]), limit: 3) == "A, B and C \(reason)")
    #expect(SettingsWindowController.notResetText(kept(["A", "B"]), unavailable: [ShortcutActionID("B")], limit: 3)
      == "A and B \(reason) The current shortcut of B is unavailable.")
    #expect(SettingsWindowController.notResetText(kept(["A", "B"]), unavailable: Set(["A", "B"].map(ShortcutActionID.init)),
                                                  limit: 3)
      == "A and B \(reason) The current shortcuts of A and B are unavailable.")
    let five = kept(["A", "B", "C", "D", "E"])
    #expect(SettingsWindowController.notResetText(five, limit: 3) == "A, B, C and 2 more \(reason)")
    #expect(SettingsWindowController.notResetText(five, limit: 5) == "A, B, C, D and E \(reason)")
  }

  /// Every punctuation key has a name in a sentence; the row and the search keep the character.
  @Test func sentencesNamePunctuationKeys() {
    let ascii = (0x21...0x7E).map { String(UnicodeScalar(UInt8($0))) }.filter { !$0.first!.isLetter && !$0.first!.isNumber }
    #expect(ascii.count == 32)
    let words = ascii.map { ShortcutCatalog.words(for: ShortcutBinding(key: $0, modifiers: .command)) }
    #expect(words.allSatisfy { $0.hasPrefix("Command ") && $0.allSatisfy { $0.isLetter || $0 == " " } }, "\(words)")
    #expect(Set(words).count == 32)
    #expect(ShortcutCatalog.words(for: controlPlus.binding) == "Control Shift Plus")
    #expect(ShortcutCatalog.words(for: commandN.binding) == "Command N")
    // Keys the table has no name for.
    let others: [(String, String)] = [
      ("\u{E9}", "Command \u{C9}"), ("\u{444}", "Command \u{424}"), ("\u{A7}", "Command \u{A7}"), ("5", "Command 5"),
      (String(UnicodeScalar(NSF5FunctionKey)!), "Command F5"), (String(UnicodeScalar(NSF20FunctionKey)!), "Command F20"),
      (String(UnicodeScalar(NSHelpFunctionKey)!), "Command Unnamed Key"),
    ]
    for (key, words) in others {
      #expect(ShortcutCatalog.words(for: ShortcutBinding(key: key, modifiers: .command)) == words)
    }
    #expect(ShortcutCatalog.entry(for: ShortcutBinding(key: ",", modifiers: .command))?.spoken == "Command ,")
  }

  // MARK: - Any series

  /// Fixed seeds, so a failure repeats.
  private struct Dice: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
      state &+= 0x9E37_79B9_7F4A_7C15
      var z = state
      z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
      z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
      return z ^ (z >> 31)
    }
  }

  @Test(arguments: 0..<20) func noSeriesOfChangesLeavesAKeyWithTwoOwners(seed: Int) throws {
    var dice = Dice(state: UInt64(seed))
    let keys = [
      controlPlus, commandN, free,
      Key(characters: "t", flags: .command, code: kVK_ANSI_T),
      Key(characters: ",", flags: .command, code: kVK_ANSI_Comma),
      Key(characters: "}", flags: [.command, .shift], code: kVK_ANSI_RightBracket),
      Key(characters: "@", flags: [.command, .shift], code: kVK_ANSI_2),
      Key(characters: "n", flags: [.command, .option], code: kVK_ANSI_N),
    ]
    let ids = [newTab, newWindow, copyURL, addSplit, settings, ShortcutCommands.newLittleArktWindow]
    // Keys an older build could have saved: any, on any command.
    let saved = try ids.map { id in
      let key = try #require(keys.randomElement(using: &dice))
      return #""\#(id.rawValue)":\#(key.stored)"#
    }
    let rig = try Rig(saved: "{\(saved.joined(separator: ","))}")
    rig.installClip()
    #expect(rig.sharedKeys() == [], "as loaded")
    var log: [String] = []
    for _ in 0..<60 {
      let id = try #require(ids.randomElement(using: &dice)), key = try #require(keys.randomElement(using: &dice))
      let step = Int.random(in: 0..<10, using: &dice)
      switch step {
      case 0, 1: try rig.record(key, for: id, use: true)
      case 2: try rig.record(key, for: id, use: false)
      case 3: rig.editor.setBinding(nil, for: id)
      case 4:
        rig.editor.reset(id)
        if rig.editor.hasConflict { rig.editor.useRecordedShortcut() }
        if rig.editor.hasConflict { rig.editor.keepExisting() }
      case 5: rig.reload()
      case 6: rig.hotKeyIsOn = Bool.random(using: &dice)
      case 7:
        let before = rig.extensions.command(clip)
        rig.editor.resetAll()
        #expect(rig.extensions.command(clip) == before, "extensions keep their keys")
      case 8: rig.turnClip(on: rig.extensions.command(clip) == nil)
      default:
        rig.extensions.begin(clip)
        rig.extensions.record(event: try key.event())
        rig.extensions.useRecorded()
        rig.extensions.cancel()
      }
      log.append("\(step) \(id.rawValue) \(key.characters)")
      let shared = rig.sharedKeys()
      #expect(shared == [], "after \(log.suffix(5).joined(separator: ", "))")
      if !shared.isEmpty { return }
    }
  }
}
