import AppKit
import EngineAPI
import Testing
@testable import ShellUI

/// Who gets a shortcut first, the page or Arkt (#441, BH-200): what is saved, and where a key press goes.
@MainActor
struct ShortcutPriorityTests {
  private let newTab = ShortcutActionID("newTab"), quit = ShortcutCommands.quit
  private let save = ShortcutActionID("page.savePage"), find = ShortcutActionID("page.find")
  private let split = ShortcutActionID("addSplitPane"), location = ShortcutCommands.openLocation

  @MainActor private struct Rig {
    let menu: NSMenu
    let model: ShortcutEditorModel
    let defaults: UserDefaults
    let suite: String
    func close() {
      ShortcutCatalog.unbind(from: menu)
      defaults.removePersistentDomain(forName: suite)
    }
  }

  private func makeRig(saved: [String: String]? = nil) throws -> Rig {
    let menu = NSMenu()
    let item = { (title: String, action: String, key: String, flags: NSEvent.ModifierFlags) in
      let item = NSMenuItem(title: title, action: NSSelectorFromString(action), keyEquivalent: key)
      item.keyEquivalentModifierMask = flags
      menu.addItem(item)
      return item
    }
    _ = item("New Tab", "newTab:", "t", .command)
    _ = item("Quit", "quit:", "q", .command)
    _ = item("Open Location", "openLocation:", "l", .command)
    _ = item("Add Split View", "addSplitPane:", "=", [.control, .shift])
    item("Save Page As", "commandDispatch:", "s", .command).tag = EngineCommand.savePage.rawValue
    item("Find", "commandDispatch:", "f", .command).tag = EngineCommand.find.rawValue
    let suite = "dev.arkt.tests.priority.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    if let saved { defaults.set(saved, forKey: "shortcutPriorities") }
    let model = ShortcutEditorModel(catalog: ShortcutCatalog.definitions(from: menu), defaults: defaults)
    ShortcutCatalog.bind(model: model, to: menu)
    return Rig(menu: menu, model: model, defaults: defaults, suite: suite)
  }

  private func reload(_ rig: Rig) -> ShortcutEditorModel {
    ShortcutEditorModel(catalog: rig.model.catalog, defaults: rig.defaults)
  }

  private func press(_ key: String, _ flags: NSEvent.ModifierFlags = .command, at time: TimeInterval = 0,
                     isRepeat: Bool = false) throws -> NSEvent {
    // The layout types the character from the key code.
    let codes: [String: UInt16] = ["t": 17, "q": 12, "l": 37, "s": 1, "j": 38, "y": 16, "f": 3]
    let code = try #require(codes[key])               // not inside the next one: Swift 6.3 rejects a nested macro
    return try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: time,
                                         windowNumber: 0, context: nil, characters: key,
                                         charactersIgnoringModifiers: key, isARepeat: isRepeat, keyCode: code))
  }

  /// Wrapped: a mutating call cannot be a whole expectation.
  private func menuFirst(_ router: inout ShortcutRouter, _ event: NSEvent, _ rig: Rig) -> Bool {
    router.turn(for: event, in: rig.menu, reserved: .arkt) == .menu
  }

  // MARK: What a command has

  /// An untouched command says what happens today: the reserved keys are Arkt's, the others the page's first.
  @Test func anUntouchedCommandShowsTodaysRouting() throws {
    let rig = try makeRig()
    defer { rig.close() }
    #expect(rig.model.priority(for: newTab) == .arkt)
    #expect(rig.model.priority(for: split) == .arkt, "Control-Shift-= is reserved")
    #expect(rig.model.priority(for: save) == .website)
    #expect(rig.model.priorities.isEmpty)
  }

  /// A key the user recorded goes to Arkt first, as before.
  @Test func aRecordedKeyIsArktFirst() throws {
    let rig = try makeRig()
    defer { rig.close() }
    rig.model.setBinding(ShortcutBinding(key: "j", modifiers: [.command, .option]), for: save)
    #expect(rig.model.priority(for: save) == .arkt)
  }

  /// Every key in the real table is told from its binding alone, arrows, Tab and F12 included.
  @Test func reservedKeysAreFoundByTheirBinding() {
    let arrow = String(UnicodeScalar(UInt32(NSRightArrowFunctionKey))!)
    let f12 = String(UnicodeScalar(UInt32(NSF12FunctionKey))!)
    #expect(ReservedKeys.arkt.contains(ShortcutBinding(key: arrow, modifiers: [.command, .option])))
    #expect(ReservedKeys.arkt.contains(ShortcutBinding(key: f12, modifiers: [])))
    #expect(ReservedKeys.arkt.contains(ShortcutBinding(key: "+", modifiers: [.control, .shift])))
    #expect(ReservedKeys.arkt.contains(ShortcutBinding(key: "T", modifiers: .command)), "Shift-Command-T")
    #expect(!ReservedKeys.arkt.contains(ShortcutBinding(key: arrow, modifiers: .command)))
    #expect(!ReservedKeys.arkt.contains(ShortcutBinding(key: "s", modifiers: .command)))
  }

  /// Quit and its like are Arkt's for good, with any key and also when another choice was saved by hand.
  @Test func quittingClosingAndOpeningStayArktFirst() throws {
    let rig = try makeRig(saved: ["quit": "website", "newTab": "pressTwice"])
    defer { rig.close() }
    rig.model.setBinding(ShortcutBinding(key: "j", modifiers: .command), for: newTab)
    for id in [quit, newTab] {
      #expect(!rig.model.canChangePriority(of: id))
      rig.model.setPriority(.website, for: id)
      #expect(rig.model.priority(for: id) == .arkt)
    }
    var router = ShortcutRouter()
    #expect(menuFirst(&router, try press("q"), rig))
    #expect(menuFirst(&router, try press("j"), rig))
    #expect(ShortcutCommands.alwaysArktFirst.map(\.rawValue).sorted()
      == ["closeTab", "newIncognitoWindow", "newTab", "newWindow", "performClose", "quit"])
  }

  /// The other reserved keys only start at Arkt first (Open Location, Add Split View).
  @Test func anotherReservedKeyCanGoToThePage() throws {
    let rig = try makeRig()
    defer { rig.close() }
    var router = ShortcutRouter()
    #expect(rig.model.priority(for: location) == .arkt)
    #expect(menuFirst(&router, try press("l"), rig))
    rig.model.setPriority(.website, for: location)
    #expect(rig.model.priority(for: location) == .website)
    #expect(!menuFirst(&router, try press("l"), rig))
    rig.model.setPriority(.arkt, for: location)
    #expect(rig.model.priorities.isEmpty, "what it has anyway")

    rig.model.setPriority(.website, for: split)
    #expect(rig.model.priority(for: split) == .arkt, "no Command in Control-Shift-=")
    rig.model.setPriority(.pressTwice, for: split)
    #expect(rig.model.priority(for: split) == .pressTwice)
  }

  /// The rule is the command's: a key it gave up can be given to the page by the next one.
  @Test func aKeyOnceNewTabsIsNotFixedForAnotherCommand() throws {
    let rig = try makeRig()
    defer { rig.close() }
    rig.model.setBinding(ShortcutBinding(key: "j", modifiers: .command), for: newTab)
    rig.model.setBinding(ShortcutBinding(key: "t", modifiers: .command), for: save)
    var router = ShortcutRouter()
    #expect(menuFirst(&router, try press("t"), rig), "recorded")
    rig.model.setPriority(.website, for: save)
    #expect(!menuFirst(&router, try press("t"), rig))
    #expect(menuFirst(&router, try press("j"), rig))
  }

  /// Without Command only an engine that tells every unused key can give the page the first turn.
  @Test func websiteFirstNeedsCommandUntilTheEngineReportsAllKeys() throws {
    let rig = try makeRig()
    defer { rig.close() }
    rig.model.setPriority(.website, for: find)
    rig.model.setBinding(ShortcutBinding(key: "j", modifiers: [.command, .option]), for: find)
    rig.model.setPriority(.website, for: find)
    rig.model.setBinding(ShortcutBinding(key: "j", modifiers: .control), for: find)
    #expect(rig.model.priority(for: find) == .arkt, "chosen for a key with Command")
    var router = ShortcutRouter()
    #expect(menuFirst(&router, try press("j", .control), rig))
    rig.model.pagesReturnAllKeys = true
    #expect(rig.model.priority(for: find) == .website)
    #expect(!menuFirst(&router, try press("j", .control), rig))
  }

  // MARK: Saving

  @Test func aChoiceIsSavedAndTheKeyStays() throws {
    let rig = try makeRig()
    defer { rig.close() }
    var changes = 0
    _ = rig.model.observe { changes += 1 }
    rig.model.setPriority(.arkt, for: save)
    #expect(changes == 1)
    let reader = reload(rig)
    #expect(reader.priority(for: save) == .arkt)
    #expect(reader.overrides.isEmpty && rig.defaults.data(forKey: "shortcutOverrides") == nil)
    #expect(reader.binding(for: save) == ShortcutBinding(key: "s", modifiers: .command))
  }

  /// Choosing what the command has anyway saves nothing and drops an earlier choice.
  @Test func theOwnPriorityIsNotSaved() throws {
    let rig = try makeRig()
    defer { rig.close() }
    rig.model.setPriority(.website, for: save)
    #expect(rig.model.priorities.isEmpty)
    rig.model.setPriority(.arkt, for: save)
    #expect(rig.model.priorities == [save: .arkt])
    rig.model.setPriority(.website, for: save)
    #expect(rig.model.priorities.isEmpty && rig.defaults.object(forKey: "shortcutPriorities") == nil)
  }

  /// A choice made for a recorded key says nothing new once the default key is back.
  @Test func aChoiceThatIsTheDefaultIsDroppedWithTheRecordedKey() throws {
    let rig = try makeRig()
    defer { rig.close() }
    rig.model.setBinding(ShortcutBinding(key: "j", modifiers: .command), for: save)
    rig.model.setPriority(.website, for: save)
    #expect(rig.model.priorities == [save: .website])
    rig.model.setBinding(ShortcutBinding(key: "s", modifiers: .command), for: save)
    #expect(rig.model.priorities.isEmpty && rig.defaults.object(forKey: "shortcutPriorities") == nil)
  }

  /// A newer build's command or mode is ignored here and survives a save.
  @Test func unknownEntriesSurviveASave() throws {
    let rig = try makeRig(saved: ["future": "website", "hide": "later", "page.savePage": "arkt"])
    defer { rig.close() }
    #expect(rig.model.priorities == [save: .arkt])
    rig.model.setPriority(.pressTwice, for: find)
    #expect(rig.defaults.dictionary(forKey: "shortcutPriorities") as? [String: String]
      == ["future": "website", "hide": "later", "page.savePage": "arkt", "page.find": "pressTwice"])
  }

  @Test func resetTakesTheChoiceBack() throws {
    let rig = try makeRig()
    defer { rig.close() }
    rig.model.setPriority(.pressTwice, for: find)
    rig.model.setPriority(.arkt, for: save)
    #expect(rig.model.isChanged(find) && rig.model.hasChanges)
    rig.model.reset(find)
    #expect(rig.model.priorities == [save: .arkt])
    rig.model.resetAll()
    #expect(reload(rig).priorities.isEmpty)
  }

  /// Reset with the default key in use elsewhere asks first: the choice goes with Use, and stays with Keep.
  @Test func resetThatAsksChangesTheChoiceOnlyWithUse() throws {
    let rig = try makeRig()
    defer { rig.close() }
    let command = ShortcutBinding(key: "f", modifiers: .command)
    rig.model.setBinding(ShortcutBinding(key: "j", modifiers: .command), for: find)
    rig.model.setBinding(command, for: save)
    rig.model.setPriority(.website, for: find)
    rig.model.reset(find)
    #expect(rig.model.hasConflict)
    rig.model.keepExisting()
    #expect(rig.model.priority(for: find) == .website)
    rig.model.reset(find)
    rig.model.useRecordedShortcut()
    #expect(rig.model.binding(for: find) == command)
    #expect(rig.model.priorities.isEmpty)
  }

  // MARK: Where a press goes

  @Test func pressTwiceIsOnePressWhenNoPageHasTheKeyboard() throws {
    let rig = try makeRig()
    defer { rig.close() }
    rig.model.setPriority(.pressTwice, for: find)
    var router = ShortcutRouter()
    for isRepeat in [false, true] {
      let turn = router.turn(for: try press("f", isRepeat: isRepeat), in: rig.menu, reserved: .arkt,
                             pageHasKeyboard: { false })
      #expect(turn == .menu, "repeat \(isRepeat)")
    }
  }

  @Test func withoutAChoiceNothingChanges() throws {
    let rig = try makeRig()
    defer { rig.close() }
    var router = ShortcutRouter()
    #expect(menuFirst(&router, try press("t"), rig))
    #expect(!menuFirst(&router, try press("s"), rig))
    #expect(!menuFirst(&router, try press("y"), rig))
  }

  @Test func aChoiceDecides() throws {
    let rig = try makeRig()
    defer { rig.close() }
    rig.model.setBinding(ShortcutBinding(key: "j", modifiers: .command), for: find)
    rig.model.setPriority(.website, for: find)
    rig.model.setPriority(.arkt, for: save)
    var router = ShortcutRouter()
    #expect(!menuFirst(&router, try press("j", at: 1), rig))
    #expect(!menuFirst(&router, try press("j", at: 1.2), rig), "website first is no press twice")
    #expect(menuFirst(&router, try press("s"), rig))
  }

  /// The choice belongs to the command: it moves with a new key and leaves the old one.
  @Test func theChoiceFollowsTheKey() throws {
    let rig = try makeRig()
    defer { rig.close() }
    rig.model.setPriority(.pressTwice, for: find)
    rig.model.setBinding(ShortcutBinding(key: "j", modifiers: .command), for: find)
    var router = ShortcutRouter()
    #expect(!menuFirst(&router, try press("j"), rig))
    rig.model.setPriority(nil, for: find)
    #expect(menuFirst(&router, try press("j"), rig))
  }

  @Test func theSecondPressWithinASecondIsArkts() throws {
    let rig = try makeRig()
    defer { rig.close() }
    rig.model.setPriority(.pressTwice, for: find)
    rig.model.setPriority(.pressTwice, for: save)
    var router = ShortcutRouter()
    #expect(!menuFirst(&router, try press("f", at: 10), rig))
    #expect(menuFirst(&router, try press("f", at: 11), rig))
    #expect(!menuFirst(&router, try press("f", at: 11.1), rig), "a third press starts again")
    #expect(!menuFirst(&router, try press("f", at: 12.2), rig), "too late")
    #expect(!menuFirst(&router, try press("s", at: 12.3), rig), "another command")
    #expect(!menuFirst(&router, try press("f", at: 12.4), rig), "with a key between")
  }

  /// A held key repeats, and AppKit can offer one event twice: neither is a second press.
  @Test func aHeldKeyIsOnePress() throws {
    let rig = try makeRig()
    defer { rig.close() }
    rig.model.setPriority(.pressTwice, for: find)
    var router = ShortcutRouter()
    #expect(!menuFirst(&router, try press("f", at: 10), rig))
    #expect(!menuFirst(&router, try press("f", at: 10), rig))
    #expect(!menuFirst(&router, try press("f", at: 10.3, isRepeat: true), rig))
    #expect(menuFirst(&router, try press("f", at: 10.6), rig), "pressed again after the hold")
  }

  /// The repeats of the second press must not reach the page, nor run the command again.
  @Test func theSecondPressHeldStaysAwayFromThePage() throws {
    let rig = try makeRig()
    defer { rig.close() }
    rig.model.setPriority(.pressTwice, for: find)
    var router = ShortcutRouter(), turns: [ShortcutRouter.Turn] = []
    let presses = [(10, false), (10.3, true), (10.6, false), (10.9, true), (11, true), (12, false), (12.3, true)]
    for (time, isRepeat) in presses {
      let event = try press("f", at: time, isRepeat: isRepeat)
      turns.append(router.turn(for: event, in: rig.menu, reserved: .arkt))
    }
    #expect(turns == [.page, .page, .menu, .nobody, .nobody, .page, .page])
  }

  /// The page left the first press and the command ran: the second one is swallowed, a third starts again.
  @Test func aSecondPressAfterTheCommandRanIsNobodys() throws {
    let rig = try makeRig()
    defer { rig.close() }
    rig.model.setPriority(.pressTwice, for: find)
    var router = ShortcutRouter(), turns: [ShortcutRouter.Turn] = []
    for (time, isLeft) in [(10, true), (10.4, false), (10.8, false), (11.2, false)] {
      turns.append(router.turn(for: try press("f", at: time), in: rig.menu, reserved: .arkt))
      if isLeft { rig.model.presses.noteRun(of: find, at: time) }
    }
    #expect(turns == [.page, .nobody, .page, .menu])
    #expect(rig.model.presses.isLate(find, at: 10.8) && !rig.model.presses.isLate(find, at: 11.2))
  }

  /// With the system-wide shortcut on, macOS takes Option-Command-N before any window (#354).
  @Test func theSystemWideShortcutHasNoChoice() throws {
    let little = ShortcutCommands.newLittleArktWindow, suite = "dev.arkt.tests.priority.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let key = ShortcutBinding(key: "n", modifiers: [.command, .option])
    let model = ShortcutEditorModel(
      catalog: [ShortcutDefinition(id: little, title: "New Little Arkt Window", defaultBinding: key)],
      defaults: defaults)
    model.setPriority(.pressTwice, for: little)
    model.setLittleArktHotKey(isOn: true)
    #expect(!model.canChangePriority(of: little) && model.priority(for: little) == .arkt)
    #expect(model.fixedReason(for: little) == "Works in every app, so no page gets it.")
    model.setBinding(ShortcutBinding(key: "j", modifiers: .command), for: little)
    #expect(model.priority(for: little) == .pressTwice, "another key is the window's again")
    model.setBinding(key, for: little)
    model.setLittleArktHotKey(isOn: false)
    #expect(model.priority(for: little) == .pressTwice, "the choice was kept")
  }

  /// Control-Space has no Command, so a page that left it would lose Reveal Current Tab.
  @Test func revealCurrentTabIsArktFirst() {
    #expect(ReservedKeys.arkt.contains(ShortcutBinding(key: " ", modifiers: .control)))
    #expect(!ReservedKeys.arkt.contains(ShortcutBinding(key: " ", modifiers: [])))
  }

  // MARK: A page used the key (BH-195)

  @Test func theToastNamesTheKeyOncePerCommand() throws {
    let rig = try makeRig()
    defer { rig.close() }
    let first = try #require(ShortcutCatalog.pageUsedToast(for: try press("s"), in: rig.menu))
    #expect(first.toast.text == "This page used Command-S" && first.toast.actionTitle == "Edit the shortcut")
    #expect(first.command == save)
    #expect(ShortcutCatalog.pageUsedToast(for: try press("s"), in: rig.menu) == nil)
    #expect(ShortcutCatalog.pageUsedToast(for: try press("y"), in: rig.menu) == nil, "no command")
  }

  /// Someone who made a choice knows where to change it.
  @Test func noToastAfterAChoice() throws {
    let rig = try makeRig()
    defer { rig.close() }
    rig.model.setPriority(.pressTwice, for: save)
    #expect(ShortcutCatalog.pageUsedToast(for: try press("s"), in: rig.menu) == nil)
  }
}
