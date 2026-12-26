import AppKit
import Testing
import EngineAPI
@testable import EngineAPITestSupport

/// Extension pin state, order, context menu, commands and install events (#591): the `EngineExtensions` defaults and
/// the InMemoryEngine behaviour the shell's extension surfaces build against (#595, #596, #597, #599).
@MainActor
struct InMemoryEngineExtensionTests {
  private func action(_ id: String, _ name: String, siteAccess: ExtensionSiteAccess = .noSiteAccess,
                      options: Bool = false) -> ExtensionAction {
    ExtensionAction(id: id, name: name, extensionID: id, hasOptionsPage: options, siteAccess: siteAccess)
  }

  private func engineWithActions(_ ids: [String] = ["a", "b", "c"]) -> (InMemoryEngine, EngineWindowID) {
    let engine = InMemoryEngine()
    let window = engine.createWindow(host: StubWindowHost())
    engine.setExtensionActions(ids.map { action($0, $0.uppercased()) }, in: window)
    return (engine, window)
  }

  private func listed(_ engine: InMemoryEngine, _ window: EngineWindowID) -> [String] {
    engine.extensionActions(in: window).map(\.id)
  }

  private func pinned(_ engine: InMemoryEngine, _ window: EngineWindowID) -> [String] {
    engine.extensionActions(in: window).filter(\.isPinned).map(\.id)
  }

  // MARK: - Values and defaults

  @Test func actionValuesAreAdditive() {
    let plain = ExtensionAction(id: "x", name: "X")
    #expect(plain.extensionID == "x")
    #expect(plain.isPinned == false)
    #expect(plain.hasOptionsPage == false)
    #expect(plain.siteAccess == .noSiteAccess)
    #expect(plain.canChangePin, "an engine that does not report it leaves every pin changeable (#917)")
    let full = ExtensionAction(id: "act", name: "N", extensionID: "ext", isPinned: true, hasOptionsPage: true,
                               siteAccess: .onAllSites)
    #expect(full.extensionID == "ext" && full.isPinned && full.hasOptionsPage && full.siteAccess == .onAllSites)
  }

  @Test func defaultsAreInertForAnEngineWithOnlyActions() {
    let engine = ActionsOnlyEngine()
    let window = EngineWindowID()
    var events: [EngineExtensionEvent] = []
    let token = engine.observeExtensions { events.append($0) }
    engine.setExtensionPinned("a", pinned: true)
    engine.movePinnedExtension("a", to: 0)
    engine.performExtensionContextCommand(ExtensionContextCommand.togglePin, forAction: "a", in: window)
    #expect(engine.pinnedExtensionIDs.isEmpty)
    #expect(engine.extensionContextMenu(forAction: "a", in: window).isEmpty)
    #expect(engine.extensionCommands.isEmpty)
    let id = ExtensionCommandID(extensionID: "a", name: "run")
    #expect(engine.setExtensionCommandShortcut(id, to: nil, scope: .inApp, replacingConflict: false) == .unknownCommand)
    #expect(events.isEmpty)
    token.cancel()
  }

  // MARK: - Pins the user cannot change (#917)

  /// A policy holds "b" in both windows: no pin, move or menu command changes it, and nothing is reported.
  @Test func aPolicyPinnedExtensionRefusesPinMoveAndItsMenu() throws {
    let engine = InMemoryEngine()
    let windows = [engine.createWindow(host: StubWindowHost()), engine.createWindow(host: StubWindowHost())]
    let list = ["a", "b", "c"].map { id in
      ExtensionAction(id: id, name: id.uppercased(), isPinned: true, canChangePin: id != "b")
    }
    for window in windows { engine.setExtensionActions(list, in: window) }
    var events: [EngineWindowEvent] = []
    let token = engine.observeWindows { events.append($0) }

    engine.setExtensionPinned("b", pinned: false)
    engine.movePinnedExtension("b", to: 0)
    for command in [ExtensionContextCommand.togglePin, ExtensionContextCommand.moveUp,
                    ExtensionContextCommand.moveDown] {
      engine.performExtensionContextCommand(command, forAction: "b", in: windows[0])
    }
    #expect(engine.pinnedExtensionIDs == ["a", "b", "c"])
    #expect(events.isEmpty && engine.performedExtensionContextCommands.isEmpty)
    #expect(engine.extensionActions(in: windows[0]).map(\.canChangePin) == [true, false, true])

    func enabled(_ id: String) -> [Bool] {
      let menu = engine.extensionContextMenu(forAction: id, in: windows[0])
      return ["Unpin", "Move Up", "Move Down"].map { title in menu.first { $0.title == title }?.isEnabled ?? false }
    }
    #expect(enabled("b") == [false, false, false])
    #expect(enabled("c") == [true, false, false])
    #expect(enabled("a") == [true, false, false])
    token.cancel()
  }

  /// A move never ends on the place of an extension a policy pins, as in Chromium: it stops before it, or goes past
  /// it to a place that is free. The capital letters are the policy's.
  @Test(arguments: [
    ("abP", "a", 2, "baP"), ("aP", "a", 1, "aP"), ("aPb", "a", 2, "Pba"), ("aPb", "a", 1, "aPb"),
    ("aPb", "b", 0, "baP"), ("Pab", "b", 0, "Pba"), ("aPQb", "b", 1, "aPQb"), ("abP", "a", 99, "baP"),
  ])
  func aMoveNeverTakesAPolicyPinnedPlace(order: String, moved: String, index: Int, result: String) {
    let engine = InMemoryEngine()
    let window = engine.createWindow(host: StubWindowHost())
    engine.setExtensionActions(order.map {
      ExtensionAction(id: String($0), name: String($0), isPinned: true, canChangePin: $0.isLowercase)
    }, in: window)
    var events = 0
    let token = engine.observeWindows { _ in events += 1 }
    engine.movePinnedExtension(moved, to: index)
    #expect(engine.pinnedExtensionIDs.joined() == result)
    #expect(events == (order == result ? 0 : 1))
    token.cancel()
  }

  /// Only the private window lists "a" as held: its menu is off there, and the profile's pin still changes.
  @Test func aPinHeldInOnePrivateWindowStillChangesFromAnother() {
    let engine = InMemoryEngine()
    let normal = engine.createWindow(host: StubWindowHost())
    let incognito = engine.createWindow(host: StubWindowHost())
    engine.setExtensionActions([ExtensionAction(id: "a", name: "A")], in: normal)
    engine.setExtensionActions([ExtensionAction(id: "a", name: "A", canChangePin: false)], in: incognito)

    engine.performExtensionContextCommand(ExtensionContextCommand.togglePin, forAction: "a", in: incognito)
    #expect(engine.pinnedExtensionIDs.isEmpty)
    engine.performExtensionContextCommand(ExtensionContextCommand.togglePin, forAction: "a", in: normal)
    #expect(engine.pinnedExtensionIDs == ["a"])
  }

  // MARK: - Pin and order

  @Test func pinAppendsToThePinnedOrderAndListsPinnedFirst() {
    let (engine, window) = engineWithActions()
    let recorder = EventRecorder(engine)
    engine.setExtensionPinned("c", pinned: true)
    engine.setExtensionPinned("a", pinned: true)
    #expect(engine.pinnedExtensionIDs == ["c", "a"])
    #expect(listed(engine, window) == ["c", "a", "b"])
    #expect(pinned(engine, window) == ["c", "a"])
    #expect(recorder.windowEvents == [.extensionActionsChanged(window), .extensionActionsChanged(window)])
  }

  @Test func pinningAPinnedExtensionReportsNothing() {
    let (engine, window) = engineWithActions()
    engine.setExtensionPinned("a", pinned: true)
    let recorder = EventRecorder(engine)
    engine.setExtensionPinned("a", pinned: true)
    engine.setExtensionPinned("b", pinned: false)
    #expect(recorder.windowEvents.isEmpty)
    #expect(pinned(engine, window) == ["a"])
  }

  @Test func unpinRemovesFromTheOrderAndKeepsTheRest() {
    let (engine, window) = engineWithActions()
    for id in ["a", "b", "c"] { engine.setExtensionPinned(id, pinned: true) }
    engine.setExtensionPinned("b", pinned: false)
    #expect(engine.pinnedExtensionIDs == ["a", "c"])
    #expect(listed(engine, window) == ["a", "c", "b"])
    #expect(engine.extensionActions(in: window).first { $0.id == "b" }?.isPinned == false)
  }

  @Test func moveAtBothEnds() {
    let (engine, window) = engineWithActions()
    for id in ["a", "b", "c"] { engine.setExtensionPinned(id, pinned: true) }
    let recorder = EventRecorder(engine)

    engine.movePinnedExtension("c", to: 0)
    #expect(engine.pinnedExtensionIDs == ["c", "a", "b"])
    engine.movePinnedExtension("c", to: 2)
    #expect(engine.pinnedExtensionIDs == ["a", "b", "c"])
    #expect(recorder.windowEvents.count == 2)

    // Past either end clamps; already there reports nothing.
    engine.movePinnedExtension("a", to: -5)
    engine.movePinnedExtension("c", to: 99)
    #expect(engine.pinnedExtensionIDs == ["a", "b", "c"])
    #expect(recorder.windowEvents.count == 2)

    engine.movePinnedExtension("a", to: 99)
    #expect(engine.pinnedExtensionIDs == ["b", "c", "a"])
    #expect(listed(engine, window) == ["b", "c", "a"])
  }

  @Test func movingAnUnpinnedOrUnknownExtensionDoesNothing() {
    let (engine, _) = engineWithActions()
    engine.setExtensionPinned("a", pinned: true)
    let recorder = EventRecorder(engine)
    engine.movePinnedExtension("b", to: 0)
    engine.movePinnedExtension("missing", to: 0)
    #expect(engine.pinnedExtensionIDs == ["a"])
    #expect(recorder.windowEvents.isEmpty)
  }

  @Test func pinsAreProfileWideAndOutliveWindows() {
    let (engine, first) = engineWithActions()
    engine.setExtensionPinned("b", pinned: true)
    engine.setExtensionPinned("a", pinned: true)
    let second = engine.createWindow(host: StubWindowHost())
    let recorder = EventRecorder(engine)
    engine.setExtensionActions(["a", "b", "c"].map { action($0, $0) }, in: second)
    #expect(listed(engine, second) == ["b", "a", "c"])

    engine.setExtensionPinned("c", pinned: true)
    #expect(recorder.windowEvents.filter { $0 != .extensionActionsChanged(second) }
            == [.extensionActionsChanged(first)])

    engine.closeWindow(first)
    let third = engine.createWindow(host: StubWindowHost())
    engine.setExtensionActions(["c", "b", "a"].map { action($0, $0) }, in: third)
    #expect(pinned(engine, third) == ["b", "a", "c"])
  }

  @Test func driverActionsMarkedPinnedSeedTheOrderOnce() {
    let engine = InMemoryEngine()
    let window = engine.createWindow(host: StubWindowHost())
    let list = [ExtensionAction(id: "a", name: "A"), ExtensionAction(id: "b", name: "B", isPinned: true)]
    engine.setExtensionActions(list, in: window)
    #expect(engine.pinnedExtensionIDs == ["b"])
    engine.setExtensionPinned("b", pinned: false)
    engine.setExtensionActions(list, in: window)
    #expect(engine.pinnedExtensionIDs.isEmpty)
  }

  // MARK: - Context menu

  @Test func contextMenuOfAnUnpinnedActionWithSiteAccess() throws {
    let engine = InMemoryEngine()
    let window = engine.createWindow(host: StubWindowHost())
    engine.createTab(url: URL(string: "https://news.example.com/a"), in: window)
    engine.setExtensionActions([action("a", "Alpha", siteAccess: .onClick, options: true)], in: window)

    let menu = engine.extensionContextMenu(forAction: "a", in: window)
    #expect(menu.map(\.title) == ["Alpha", "Options...", "Pin", "This Can Read and Change Site Data", "",
                                  "Manage Extension...", "Remove from Arkt..."])
    #expect(menu[0].isEnabled == false && menu[0].command == ExtensionContextCommand.header)
    #expect(menu[1].isEnabled && menu[1].command == ExtensionContextCommand.options)
    #expect(menu[2].command == ExtensionContextCommand.togglePin)
    #expect(menu[4].isSeparator)
    let access = menu[3].submenu ?? []
    #expect(access.map(\.title) == ["When You Click the Extension", "On news.example.com", "On All Sites"])
    #expect(access.map(\.isChecked) == [true, false, false])
    #expect(access.map(\.command) == [ExtensionContextCommand.siteAccessOnClick,
                                      ExtensionContextCommand.siteAccessOnThisSite,
                                      ExtensionContextCommand.siteAccessOnAllSites])
  }

  @Test func contextMenuOfPinnedActionsDisablesMovesAtTheEnds() {
    let (engine, window) = engineWithActions()
    for id in ["a", "b", "c"] { engine.setExtensionPinned(id, pinned: true) }
    func moves(_ id: String) -> [Bool] {
      engine.extensionContextMenu(forAction: id, in: window)
        .filter { $0.title == "Move Up" || $0.title == "Move Down" }.map(\.isEnabled)
    }
    #expect(moves("a") == [false, true])
    #expect(moves("b") == [true, true])
    #expect(moves("c") == [true, false])
    let menu = engine.extensionContextMenu(forAction: "a", in: window)
    #expect(menu.contains { $0.title == "Unpin" })
    #expect(menu.first { $0.title == "Options..." }?.isEnabled == false)
    #expect(!menu.contains { $0.title == "This Can Read and Change Site Data" })
    #expect(engine.extensionContextMenu(forAction: "missing", in: window).isEmpty)
  }

  @Test func contextCommandsPinMoveAndSetSiteAccess() {
    let engine = InMemoryEngine()
    let window = engine.createWindow(host: StubWindowHost())
    engine.setExtensionActions([action("a", "A", siteAccess: .onClick, options: true), action("b", "B")], in: window)
    let run = { (command: EngineMenuCommand, id: String) in
      engine.performExtensionContextCommand(command, forAction: id, in: window)
    }
    typealias C = ExtensionContextCommand
    run(C.togglePin, "a")
    run(C.togglePin, "b")
    #expect(engine.pinnedExtensionIDs == ["a", "b"])
    run(C.moveUp, "b")
    #expect(engine.pinnedExtensionIDs == ["b", "a"])
    run(C.moveDown, "b")
    #expect(engine.pinnedExtensionIDs == ["a", "b"])
    run(C.togglePin, "a")
    #expect(engine.pinnedExtensionIDs == ["b"])

    let recorder = EventRecorder(engine)
    run(C.siteAccessOnAllSites, "a")
    #expect(engine.extensionActions(in: window).first { $0.id == "a" }?.siteAccess == .onAllSites)
    #expect(recorder.windowEvents == [.extensionActionsChanged(window)])

    run(C.options, "a")
    run(C.manage, "a")
    run(C.remove, "a")
    run(C.options, "missing")
    #expect(engine.performedExtensionContextCommands.map(\.command).suffix(3) == [C.options, C.manage, C.remove])
    #expect(engine.performedExtensionContextCommands.allSatisfy { $0.actionID != "missing" })
  }

  // MARK: - The extension's own items (#915)

  @Test func customCommandsAreTheRangeAboveTheFixedTen() {
    typealias C = ExtensionContextCommand
    #expect(C.customRange == 1000...2000)
    #expect(C.custom(0) == EngineMenuCommand(rawValue: 1000))
    #expect(C.custom(7) == EngineMenuCommand(rawValue: 1007))
    #expect(C.isCustom(C.custom(0)) && C.isCustom(EngineMenuCommand(rawValue: 2000)))
    #expect(!C.isCustom(C.remove) && !C.isCustom(EngineMenuCommand(rawValue: 2001)))
    #expect(!C.isCustom(EngineMenuCommand(rawValue: -1)))
  }

  @Test func extensionsOwnItemsFollowTheHeaderBetweenSeparators() {
    let (engine, window) = engineWithActions(["a"])
    typealias C = ExtensionContextCommand
    let own: [EngineMenuItem] = [
      EngineMenuItem(title: "Run Probe", command: C.custom(0)),
      EngineMenuItem(title: "Follow This Site", command: C.custom(1), isChecked: true),
      .submenu("More", [EngineMenuItem(title: "Child One", command: C.custom(3))]),
    ]
    engine.setExtensionContextItems(own, forExtension: "a")
    let menu = engine.extensionContextMenu(forAction: "a", in: window)
    #expect(Array(menu.prefix(6)) == [
      EngineMenuItem(title: "A", command: C.header, isEnabled: false), .separator,
    ] + own + [.separator])
    #expect(menu[6] == EngineMenuItem(title: "Options...", command: C.options, isEnabled: false))

    engine.setExtensionContextItems([], forExtension: "a")
    #expect(engine.extensionContextMenu(forAction: "a", in: window)[1].title == "Options...")
  }

  @Test func onlyOfferedEnabledCustomItemsRun() {
    let (engine, window) = engineWithActions(["a"])
    typealias C = ExtensionContextCommand
    engine.setExtensionContextItems([
      EngineMenuItem(title: "Run Probe", command: C.custom(0)),
      .submenu("More", [EngineMenuItem(title: "Child One", command: C.custom(2)),
                        EngineMenuItem(title: "Child Off", command: C.custom(3), isEnabled: false)]),
    ], forExtension: "a")
    for command in [C.custom(0), C.custom(2), C.custom(3), C.custom(9)] {
      engine.performExtensionContextCommand(command, forAction: "a", in: window)
    }
    #expect(engine.performedExtensionContextCommands.map(\.command) == [C.custom(0), C.custom(2)])
  }

  // MARK: - Commands

  private func commandsEngine() -> InMemoryEngine {
    let engine = InMemoryEngine()
    engine.setExtensionCommands([
      ExtensionCommand(id: ExtensionCommandID(extensionID: "a", name: "open"), extensionName: "A",
                       description: "Open A",
                       shortcut: ExtensionShortcut(key: .letter(.e), modifiers: [.command, .shift])),
      ExtensionCommand(id: ExtensionCommandID(extensionID: "b", name: "save"), extensionName: "B",
                       description: "Save page"),
    ])
    return engine
  }

  /// The recorder suspends extension shortcuts while it listens (#597; engine side #954). The default is a no-op, so an
  /// engine without the call keeps working; InMemoryEngine records the flag for the shell's tests.
  @Test func shortcutHandlingSuspensionIsRecordedAndDefaultsToANoOp() {
    let plain = ActionsOnlyEngine()
    plain.setExtensionShortcutHandlingSuspended(true)
    let engine = InMemoryEngine()
    #expect(engine.isExtensionShortcutHandlingSuspended == false)
    engine.setExtensionShortcutHandlingSuspended(true)
    #expect(engine.isExtensionShortcutHandlingSuspended)
    let reached: any EngineExtensions = engine
    reached.setExtensionShortcutHandlingSuspended(false)
    #expect(engine.isExtensionShortcutHandlingSuspended == false, "the call reaches the engine through the protocol")
  }

  @Test func commandsDefaultToTheAppScope() {
    let engine = commandsEngine()
    #expect(engine.extensionCommands.map(\.scope) == [.inApp, .inApp])
    #expect(engine.extensionCommands.map(\.id.name) == ["open", "save"])
  }

  @Test func settingAShortcutAndScopeReportsCommandsChanged() {
    let engine = commandsEngine()
    var events: [EngineExtensionEvent] = []
    let token = engine.observeExtensions { events.append($0) }
    let save = ExtensionCommandID(extensionID: "b", name: "save")
    let shortcut = ExtensionShortcut(key: .letter(.s), modifiers: [.option, .shift])
    #expect(engine.setExtensionCommandShortcut(save, to: shortcut, scope: .global, replacingConflict: false)
            == .applied)
    let command = engine.extensionCommands.first { $0.id == save }
    #expect(command?.shortcut == shortcut && command?.scope == .global)
    #expect(events == [.commandsChanged])

    // The same values again: applied, nothing reported. Clearing keeps the scope.
    #expect(engine.setExtensionCommandShortcut(save, to: shortcut, scope: .global, replacingConflict: false)
            == .applied)
    #expect(events == [.commandsChanged])
    #expect(engine.setExtensionCommandShortcut(save, to: nil, scope: .global, replacingConflict: false) == .applied)
    #expect(engine.extensionCommands.first { $0.id == save }?.shortcut == nil)
    #expect(events == [.commandsChanged, .commandsChanged])
    token.cancel()
  }

  @Test func conflictIsReportedWithoutAChange() {
    let engine = commandsEngine()
    var events: [EngineExtensionEvent] = []
    let token = engine.observeExtensions { events.append($0) }
    let open = ExtensionCommandID(extensionID: "a", name: "open")
    let save = ExtensionCommandID(extensionID: "b", name: "save")
    let taken = ExtensionShortcut(key: .letter(.e), modifiers: [.shift, .command])
    #expect(engine.setExtensionCommandShortcut(save, to: taken, scope: .inApp, replacingConflict: false)
            == .conflict(with: open))
    #expect(engine.extensionCommands.first { $0.id == save }?.shortcut == nil)
    #expect(engine.extensionCommands.first { $0.id == open }?.shortcut == taken)
    #expect(events.isEmpty)

    // A different scope still conflicts: one key, one command.
    #expect(engine.setExtensionCommandShortcut(save, to: taken, scope: .global, replacingConflict: false)
            == .conflict(with: open))
    // Setting a command's own shortcut is not a conflict.
    #expect(engine.setExtensionCommandShortcut(open, to: taken, scope: .inApp, replacingConflict: false) == .applied)
    token.cancel()
  }

  @Test func replacingAConflictMovesTheShortcut() {
    let engine = commandsEngine()
    var events: [EngineExtensionEvent] = []
    let token = engine.observeExtensions { events.append($0) }
    let open = ExtensionCommandID(extensionID: "a", name: "open")
    let save = ExtensionCommandID(extensionID: "b", name: "save")
    let taken = ExtensionShortcut(key: .letter(.e), modifiers: [.command, .shift])
    #expect(engine.setExtensionCommandShortcut(save, to: taken, scope: .inApp, replacingConflict: true) == .applied)
    #expect(engine.extensionCommands.first { $0.id == save }?.shortcut == taken)
    #expect(engine.extensionCommands.first { $0.id == open }?.shortcut == nil)
    #expect(events == [.commandsChanged])
    token.cancel()
  }

  @Test func unknownCommandIsReported() {
    let engine = commandsEngine()
    let missing = ExtensionCommandID(extensionID: "z", name: "nope")
    #expect(engine.setExtensionCommandShortcut(missing, to: nil, scope: .inApp, replacingConflict: false)
            == .unknownCommand)
  }

  @Test func shortcutKeysAreTheUnshiftedBaseKey() throws {
    // Cmd-Shift-2: key code kVK_ANSI_2 (0x13) types "@" on a US layout; the shortcut is still 2 with Shift.
    let fromKeyCode = ExtensionShortcut(key: try #require(.init(keyCode: 0x13)), modifiers: [.command, .shift])
    let fromCharacter = ExtensionShortcut(key: try #require(.init(character: "2")), modifiers: [.command, .shift])
    #expect(fromKeyCode == fromCharacter)
    #expect(fromKeyCode.key == .digit(.two))
    #expect(ExtensionShortcut.Key(character: "@") == nil)
    #expect(ExtensionShortcut.Key(character: "E") == .letter(.e))
    #expect(ExtensionShortcut.Key(keyCode: 0x0E) == .letter(.e))
    #expect(ExtensionShortcut.Key(keyCode: 0x7E) == .up)
    #expect(ExtensionShortcut.Key(keyCode: 0x30) == .tab)
    #expect(ExtensionShortcut.Key(keyCode: 0x7A) == nil)  // F1: not a command key
    #expect(ExtensionShortcut.Key(keyCode: 0x35) == nil)  // Escape
    #expect(ExtensionShortcut(key: .letter(.e), modifiers: .command)
            != ExtensionShortcut(key: .letter(.e), modifiers: .control))
  }

  @Test func forbiddenShortcutsAreRejectedWithoutAChange() {
    let engine = commandsEngine()
    var events: [EngineExtensionEvent] = []
    let token = engine.observeExtensions { events.append($0) }
    let save = ExtensionCommandID(extensionID: "b", name: "save")
    func set(_ key: ExtensionShortcut.Key, _ modifiers: ExtensionShortcut.Modifiers,
             _ scope: ExtensionCommandScope = .inApp) -> ExtensionShortcutResult {
      engine.setExtensionCommandShortcut(save, to: ExtensionShortcut(key: key, modifiers: modifiers), scope: scope,
                                         replacingConflict: false)
    }
    #expect(set(.letter(.k), []) == .rejected(.notAllowed))
    #expect(set(.letter(.k), .shift) == .rejected(.notAllowed))
    #expect(set(.letter(.k), [.control, .option]) == .rejected(.notAllowed))
    #expect(set(.letter(.k), [.command, .option]) == .rejected(.notAllowed))
    #expect(set(.mediaPlayPause, .command) == .rejected(.notAllowed))
    engine.heldGlobalShortcuts = [ExtensionShortcut(key: .letter(.k), modifiers: [.command, .shift])]
    #expect(set(.letter(.k), [.command, .shift], .global) == .rejected(.globalShortcutTaken))
    #expect(engine.extensionCommands.first { $0.id == save }?.shortcut == nil)
    #expect(events.isEmpty)

    #expect(set(.mediaPlayPause, []) == .applied)
    #expect(set(.letter(.k), [.command, .shift]) == .applied)
    #expect(set(.letter(.k), [.option]) == .applied)
    #expect(set(.tab, [.option, .shift]) == .applied)
    token.cancel()
  }

  @Test func mediaKeysAreRejectedOnActionCommands() {
    let engine = InMemoryEngine()
    let names = ["_execute_action", "_execute_browser_action", "_execute_page_action"]
    engine.setExtensionCommands(names.map {
      ExtensionCommand(id: ExtensionCommandID(extensionID: "a", name: $0), extensionName: "A", description: $0)
    })
    for name in names {
      let id = ExtensionCommandID(extensionID: "a", name: name)
      #expect(engine.setExtensionCommandShortcut(id, to: ExtensionShortcut(key: .mediaStop, modifiers: []),
                                                 scope: .inApp, replacingConflict: false) == .rejected(.notAllowed))
    }
    let action = ExtensionCommandID(extensionID: "a", name: "_execute_action")
    #expect(engine.setExtensionCommandShortcut(action, to: ExtensionShortcut(key: .letter(.y), modifiers: .command),
                                               scope: .inApp, replacingConflict: false) == .applied)
  }

  @Test func scopeAloneChangesWithNoShortcut() {
    let engine = commandsEngine()
    var events: [EngineExtensionEvent] = []
    let token = engine.observeExtensions { events.append($0) }
    let save = ExtensionCommandID(extensionID: "b", name: "save")
    #expect(engine.setExtensionCommandShortcut(save, to: nil, scope: .global, replacingConflict: false) == .applied)
    let command = engine.extensionCommands.first { $0.id == save }
    #expect(command?.shortcut == nil && command?.scope == .global)
    #expect(events == [.commandsChanged])
    token.cancel()
  }

  @Test func replacingWithTheCommandsOwnShortcutChangesNothing() {
    let engine = commandsEngine()
    let before = engine.extensionCommands
    var events: [EngineExtensionEvent] = []
    let token = engine.observeExtensions { events.append($0) }
    let open = ExtensionCommandID(extensionID: "a", name: "open")
    let own = ExtensionShortcut(key: .letter(.e), modifiers: [.command, .shift])
    #expect(engine.setExtensionCommandShortcut(open, to: own, scope: .inApp, replacingConflict: true) == .applied)
    #expect(engine.extensionCommands == before)
    #expect(events.isEmpty)
    token.cancel()
  }

  // MARK: - Install events

  @Test func installReportsTheExtensionAndPinsWhenAsked() {
    let (engine, window) = engineWithActions(["a", "b"])
    var events: [EngineExtensionEvent] = []
    let token = engine.observeExtensions { events.append($0) }
    let recorder = EventRecorder(engine)
    let info = InstalledExtension(id: "b", name: "Beta", iconPNG: Data([7]))
    engine.installExtension(info, pinned: true)
    #expect(events == [.installedExtensionsChanged, .installed(info)], "listed first (#600)")
    #expect(engine.pinnedExtensionIDs == ["b"])
    #expect(recorder.windowEvents == [.extensionActionsChanged(window)])

    let other = InstalledExtension(id: "c", name: "Gamma")
    engine.installExtension(other)
    #expect(events == [.installedExtensionsChanged, .installed(info), .installedExtensionsChanged, .installed(other)])
    #expect(engine.pinnedExtensionIDs == ["b"])
    token.cancel()
  }

  @Test func installAddsTheActionBeforeReportingInstalled() {
    let engine = InMemoryEngine()
    let first = engine.createWindow(host: StubWindowHost())
    let second = engine.createWindow(host: StubWindowHost())
    var log: [String] = []
    let windows = engine.observeWindows {
      if case .extensionActionsChanged(let window) = $0 { log.append(window == first ? "first" : "second") }
    }
    let extensions = engine.observeExtensions { if case .installed = $0 { log.append("installed") } }
    let info = InstalledExtension(id: "n", name: "New")
    engine.installExtension(info, action: action("n", "New"), pinned: true)
    #expect(log == ["first", "second", "installed"])
    #expect(pinned(engine, first) == ["n"] && pinned(engine, second) == ["n"])
    windows.cancel(); extensions.cancel()
  }

  @Test func pinningAnExtensionTheEngineNeverSawDoesNothing() {
    let (engine, _) = engineWithActions()
    let recorder = EventRecorder(engine)
    engine.setExtensionPinned("never-seen", pinned: true)
    #expect(engine.pinnedExtensionIDs.isEmpty)
    #expect(recorder.windowEvents.isEmpty)
  }

  @Test func extensionEventsShareTheEngineQueue() {
    let (engine, window) = engineWithActions(["a"])
    var log: [String] = []
    let windows = engine.observeWindows { if case .extensionActionsChanged = $0 { log.append("actions") } }
    let extensions = engine.observeExtensions { event in
      guard case .installed(let info) = event else { return }     // the list change before it is not the subject
      log.append("installed")
      engine.setExtensionPinned(info.id, pinned: true)
      log.append("handler done")
    }
    engine.installExtension(InstalledExtension(id: "a", name: "A"))
    #expect(log == ["installed", "handler done", "actions"])
    #expect(pinned(engine, window) == ["a"])
    windows.cancel(); extensions.cancel()
  }

  // MARK: - Uninstall (#720)

  @Test func uninstallIsANoOpByDefault() {
    let engine = ActionsOnlyEngine()
    var events: [EngineExtensionEvent] = []
    let token = engine.observeExtensions { events.append($0) }
    engine.uninstallExtension("a", reportAbuse: true)
    #expect(events.isEmpty)
    token.cancel()
  }

  @Test func uninstallRemovesTheActionPinAndCommandsFromEveryWindow() {
    let engine = commandsEngine()
    let first = engine.createWindow(host: StubWindowHost())
    let second = engine.createWindow(host: StubWindowHost())
    for window in [first, second] { engine.setExtensionActions([action("a", "A"), action("b", "B")], in: window) }
    engine.setExtensionPinned("a", pinned: true)
    engine.setExtensionPinned("b", pinned: true)
    var events: [EngineExtensionEvent] = []
    let token = engine.observeExtensions { events.append($0) }
    let recorder = EventRecorder(engine)

    engine.uninstallExtension("a", reportAbuse: false)

    #expect(listed(engine, first) == ["b"] && listed(engine, second) == ["b"])
    #expect(engine.pinnedExtensionIDs == ["b"])
    #expect(engine.extensionCommands.map(\.id.extensionID) == ["b"])
    #expect(recorder.windowEvents == [.extensionActionsChanged(first), .extensionActionsChanged(second)])
    #expect(events == [.commandsChanged])
    #expect(engine.uninstalledExtensions == [.init(extensionID: "a", reportAbuse: false)])
    token.cancel()
  }

  @Test func uninstallWithoutCommandsReportsNoCommandsChangeAndRecordsReportAbuse() {
    let (engine, window) = engineWithActions(["a", "c"])
    var events: [EngineExtensionEvent] = []
    let token = engine.observeExtensions { events.append($0) }
    let recorder = EventRecorder(engine)
    engine.uninstallExtension("c", reportAbuse: true)
    #expect(listed(engine, window) == ["a"])
    #expect(recorder.windowEvents == [.extensionActionsChanged(window)])
    #expect(events.isEmpty)
    #expect(engine.uninstalledExtensions == [.init(extensionID: "c", reportAbuse: true)])

    // Seen again later (a reinstall), it starts unpinned like any new extension.
    engine.setExtensionActions([action("a", "A"), action("c", "C")], in: window)
    #expect(pinned(engine, window).isEmpty)
    engine.setExtensionPinned("c", pinned: true)
    #expect(pinned(engine, window) == ["c"])
    token.cancel()
  }

  @Test func uninstallingAnUnknownExtensionChangesNothing() {
    let (engine, window) = engineWithActions(["a"])
    var events: [EngineExtensionEvent] = []
    let token = engine.observeExtensions { events.append($0) }
    let recorder = EventRecorder(engine)
    engine.uninstallExtension("zz", reportAbuse: false)
    #expect(listed(engine, window) == ["a"])
    #expect(recorder.windowEvents.isEmpty)
    #expect(events.isEmpty)
    #expect(engine.uninstalledExtensions == [.init(extensionID: "zz", reportAbuse: false)], "the call is recorded")
    token.cancel()
  }

  // MARK: - Uninstall from a window, and what the user may do (#721)

  @Test func actionsDefaultToRemovableWithAReportPage() {
    let plain = ExtensionAction(id: "a", name: "A")
    #expect(plain.canUninstall && plain.canReportAbuse)
  }

  @Test func uninstallRecordsTheWindowItCameFrom() {
    let (engine, window) = engineWithActions(["a", "b"])
    engine.uninstallExtension("a", reportAbuse: true, in: window)
    #expect(listed(engine, window) == ["b"])
    #expect(engine.uninstalledExtensions == [.init(extensionID: "a", reportAbuse: true, window: window)])
  }

  @Test func theCallWithoutAWindowRecordsNone() {
    let (engine, window) = engineWithActions(["a"])
    let extensions: any EngineExtensions = engine
    extensions.uninstallExtension("a", reportAbuse: false)
    #expect(listed(engine, window).isEmpty)
    #expect(engine.uninstalledExtensions == [.init(extensionID: "a", reportAbuse: false, window: nil)])
  }

  @Test func anExtensionTheUserMayNotRemoveStays() {
    let engine = InMemoryEngine()
    let window = engine.createWindow(host: StubWindowHost())
    engine.setExtensionActions([ExtensionAction(id: "kept", name: "Kept", canUninstall: false),
                                ExtensionAction(id: "b", name: "B")], in: window)
    let recorder = EventRecorder(engine)
    engine.uninstallExtension("kept", reportAbuse: true, in: window)
    #expect(listed(engine, window) == ["kept", "b"])
    #expect(recorder.windowEvents.isEmpty)
    #expect(engine.uninstalledExtensions == [.init(extensionID: "kept", reportAbuse: true, window: window)],
            "the call is recorded")
  }

  /// An engine that implements only the call without a window still hears the remove sheet's call.
  @Test func theWindowVariantDefaultsToTheCallWithoutAWindow() {
    let engine = WindowlessUninstallEngine()
    let extensions: any EngineExtensions = engine
    extensions.uninstallExtension("a", reportAbuse: true, in: EngineWindowID())
    #expect(engine.calls.map(\.0) == ["a"] && engine.calls.map(\.1) == [true])
  }
}

/// An engine that implements uninstall without the window variant (an engine written before #721).
@MainActor
private final class WindowlessUninstallEngine: EngineExtensions {
  private(set) var calls: [(String, Bool)] = []
  func extensionActions(in window: EngineWindowID) -> [ExtensionAction] { [] }
  func runExtensionAction(_ id: String, in window: EngineWindowID, anchor: NSView) {}
  func uninstallExtension(_ extensionID: String, reportAbuse: Bool) { calls.append((extensionID, reportAbuse)) }
}

/// An engine that implements only the two required `EngineExtensions` members.
@MainActor
private final class ActionsOnlyEngine: EngineExtensions {
  func extensionActions(in window: EngineWindowID) -> [ExtensionAction] { [] }
  func runExtensionAction(_ id: String, in window: EngineWindowID, anchor: NSView) {}
}
