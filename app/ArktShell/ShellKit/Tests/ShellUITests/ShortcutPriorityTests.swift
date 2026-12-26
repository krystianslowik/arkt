import AppKit
import EngineAPI
import Testing
@testable import ShellUI

/// Who gets a shortcut first, the page or Arkt (#441, BH-200): what is saved, and where a key press goes.
@MainActor
struct ShortcutPriorityTests {
  private let newTab = ShortcutActionID("newTab"), quit = ShortcutCommands.quit
  private let save = ShortcutActionID("page.savePage"), split = ShortcutActionID("addSplitPane")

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
    _ = item("Add Split View", "addSplitPane:", "=", [.control, .shift])
    item("Save Page As", "commandDispatch:", "s", .command).tag = EngineCommand.savePage.rawValue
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
    let codes: [String: UInt16] = ["t": 17, "q": 12, "s": 1, "j": 38, "y": 16]
    try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: time,
                                  windowNumber: 0, context: nil, characters: key, charactersIgnoringModifiers: key,
                                  isARepeat: isRepeat, keyCode: try #require(codes[key])))
  }

  /// Wrapped: a mutating call cannot be a whole expectation.
  private func menuFirst(_ router: inout ShortcutRouter, _ event: NSEvent, _ rig: Rig) -> Bool {
    router.menuComesFirst(for: event, in: rig.menu, reserved: .arkt)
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

  @Test func quitAlwaysStaysArktFirst() throws {
    let rig = try makeRig(saved: ["quit": "website"])
    defer { rig.close() }
    #expect(rig.model.priority(for: quit) == .arkt, "also when saved by hand")
    rig.model.setPriority(.pressTwice, for: quit)
    #expect(rig.model.priority(for: quit) == .arkt)
    var router = ShortcutRouter()
    #expect(menuFirst(&router, try press("q"), rig))
  }

  // MARK: Saving

  @Test func aChoiceIsSavedAndTheKeyStays() throws {
    let rig = try makeRig()
    defer { rig.close() }
    var changes = 0
    _ = rig.model.observe { changes += 1 }
    rig.model.setPriority(.website, for: newTab)
    #expect(changes == 1)
    let reader = reload(rig)
    #expect(reader.priority(for: newTab) == .website)
    #expect(reader.overrides.isEmpty && rig.defaults.data(forKey: "shortcutOverrides") == nil)
    #expect(reader.binding(for: newTab) == ShortcutBinding(key: "t", modifiers: .command))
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

  /// A newer build's command or mode is ignored here and survives a save.
  @Test func unknownEntriesSurviveASave() throws {
    let rig = try makeRig(saved: ["future": "website", "newTab": "later", "page.savePage": "arkt"])
    defer { rig.close() }
    #expect(rig.model.priorities == [save: .arkt])
    rig.model.setPriority(.pressTwice, for: split)
    #expect(rig.defaults.dictionary(forKey: "shortcutPriorities") as? [String: String]
      == ["future": "website", "newTab": "later", "page.savePage": "arkt", "addSplitPane": "pressTwice"])
  }

  @Test func resetTakesTheChoiceBack() throws {
    let rig = try makeRig()
    defer { rig.close() }
    rig.model.setPriority(.website, for: newTab)
    rig.model.setPriority(.arkt, for: save)
    rig.model.reset(newTab)
    #expect(rig.model.priorities == [save: .arkt])
    rig.model.resetAll()
    #expect(reload(rig).priorities.isEmpty)
  }

  /// Reset with the default key in use elsewhere asks first: the choice goes with Use, and stays with Keep.
  @Test func resetThatAsksChangesTheChoiceOnlyWithUse() throws {
    let rig = try makeRig()
    defer { rig.close() }
    let command = ShortcutBinding(key: "t", modifiers: .command)
    rig.model.setBinding(ShortcutBinding(key: "j", modifiers: .command), for: newTab)
    rig.model.setBinding(command, for: save)
    rig.model.setPriority(.website, for: newTab)
    rig.model.reset(newTab)
    #expect(rig.model.hasConflict)
    rig.model.keepExisting()
    #expect(rig.model.priority(for: newTab) == .website)
    rig.model.reset(newTab)
    rig.model.useRecordedShortcut()
    #expect(rig.model.binding(for: newTab) == command)
    #expect(rig.model.priorities.isEmpty)
  }

  // MARK: Where a press goes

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
    rig.model.setPriority(.website, for: newTab)
    rig.model.setPriority(.arkt, for: save)
    var router = ShortcutRouter()
    #expect(!menuFirst(&router, try press("t", at: 1), rig))
    #expect(!menuFirst(&router, try press("t", at: 1.2), rig), "website first is no press twice")
    #expect(menuFirst(&router, try press("s"), rig))
  }

  /// The choice belongs to the command: it moves with a new key and leaves the old one.
  @Test func theChoiceFollowsTheKey() throws {
    let rig = try makeRig()
    defer { rig.close() }
    rig.model.setPriority(.website, for: newTab)
    rig.model.setBinding(ShortcutBinding(key: "j", modifiers: .command), for: newTab)
    var router = ShortcutRouter()
    #expect(!menuFirst(&router, try press("j"), rig))
    rig.model.setPriority(nil, for: newTab)
    #expect(menuFirst(&router, try press("j"), rig))
  }

  @Test func theSecondPressWithinASecondIsArkts() throws {
    let rig = try makeRig()
    defer { rig.close() }
    rig.model.setPriority(.pressTwice, for: newTab)
    rig.model.setPriority(.pressTwice, for: save)
    var router = ShortcutRouter()
    #expect(!menuFirst(&router, try press("t", at: 10), rig))
    #expect(menuFirst(&router, try press("t", at: 11), rig))
    #expect(!menuFirst(&router, try press("t", at: 11.1), rig), "a third press starts again")
    #expect(!menuFirst(&router, try press("t", at: 12.2), rig), "too late")
    #expect(!menuFirst(&router, try press("s", at: 12.3), rig), "another command")
    #expect(!menuFirst(&router, try press("t", at: 12.4), rig), "with a key between")
  }

  /// A held key repeats, and AppKit can offer one event twice: neither is a second press.
  @Test func aHeldKeyIsOnePress() throws {
    let rig = try makeRig()
    defer { rig.close() }
    rig.model.setPriority(.pressTwice, for: newTab)
    var router = ShortcutRouter()
    #expect(!menuFirst(&router, try press("t", at: 10), rig))
    #expect(!menuFirst(&router, try press("t", at: 10), rig))
    #expect(!menuFirst(&router, try press("t", at: 10.3, isRepeat: true), rig))
    #expect(menuFirst(&router, try press("t", at: 10.6), rig), "pressed again after the hold")
  }
}
