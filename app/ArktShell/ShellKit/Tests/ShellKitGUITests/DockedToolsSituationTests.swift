import AppKit
import Carbon.HIToolbox
@testable import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// Docked Developer Tools (#996) while other things happen: tabs are archived, pages crash or load, tabs change places,
/// the window changes its size, and the tools stand in their own window.
@MainActor
final class DockedToolsSituationTests: DockedToolsTestCase {
  // MARK: Archiving

  /// A set whose windows archive like the app, into the model.
  private func makeArchivingSet() -> ShellWindowSet {
    let set = makeSet()
    set.configure = { [source] controller in
      controller.onArchive = { ids in source?.archive(ids, reason: .manual, at: EngineWorld.now) }
    }
    return set
  }

  /// Clear Today and auto-archive leave a tab with open tools alone, docked or in their own window: its console would
  /// be gone without a word. Once they are closed the tab is like any other.
  func testATabWithOpenToolsIsNotArchivedByItself() throws {
    let set = makeArchivingSet()
    let controller = makeWindow(in: set)
    let docked = try shown(controller, world.today[1])
    engine.dockTools(of: docked, .right)
    let undocked = try shown(controller, world.today[2])
    engine.moveToolsToOwnWindow(of: undocked)
    _ = try shown(controller, world.panes[0])
    let pane = try XCTUnwrap(controller.engineTab(of: world.panes[1]))
    engine.dockTools(of: pane, .bottom)
    _ = try shown(controller, world.today[0])

    let exempt = set.autoArchiveExempt
    XCTAssertTrue(exempt.isSuperset(of: [world.today[1], world.today[2], world.panes[1], world.split]))
    XCTAssertFalse(exempt.contains(world.panes[0]), "the other pane has no tools")
    controller.clearTodayTabs(nil)
    controller.settlePendingClear()
    XCTAssertEqual(Set(source.children(of: .today(world.space))), Set(world.today + [world.split]))
    XCTAssertNotNil(engine.inMemoryTools(of: docked))

    for tab in [docked, undocked, pane] { engine.undockTools(of: tab) }
    XCTAssertTrue(set.autoArchiveExempt.isDisjoint(with: [world.today[1], world.today[2], world.split]))
    controller.clearTodayTabs(nil)
    controller.settlePendingClear()
    XCTAssertEqual(source.children(of: .today(world.space)), [world.today[0]])
  }

  /// A Peek that waits hidden with its page closes with that page, and its tools with it: such a page stays too.
  func testATabWhoseHiddenPeekHasToolsIsNotArchivedByItself() throws {
    let set = makeArchivingSet()
    let controller = makeWindow(in: set)
    controller.peek.animator.drivesDisplayLink = false
    let source = try shown(controller, world.today[1])
    controller.peek.open(EngineWorld.url("peeked"), from: source)
    controller.peek.animator.settleNow()
    let peek = try XCTUnwrap(controller.peek.session).tab
    engine.dockTools(of: peek, .right)
    _ = try shown(controller, world.today[0])
    XCTAssertEqual(controller.peek.hiddenPeeks[source]?.tab, peek)

    XCTAssertTrue(set.autoArchiveExempt.contains(world.today[1]))
    controller.clearTodayTabs(nil)
    controller.settlePendingClear()
    XCTAssertTrue(self.source.children(of: .today(world.space)).contains(world.today[1]))
    XCTAssertTrue(engine.hasOpenTools(peek))

    engine.undockTools(of: peek)
    XCTAssertFalse(set.autoArchiveExempt.contains(world.today[1]))
  }

  // MARK: The page

  /// The notice of a crashed page stands in the page's part, goes out of sight with it, and leaves after the reload.
  /// The tools stay where they are.
  func testACrashedPageKeepsItsToolsAndSaysSoInItsPart() throws {
    let controller = makeWindow()
    controller.crashedTabs.announce = { _, _ in }
    let tab = try shown(controller, world.today[0])
    let card = controller.rootView.card
    engine.dockTools(of: tab, .right)
    let view = try XCTUnwrap(engine.inMemoryTools(of: tab)).view
    engine.crash(tab, status: .crashed)
    layout(controller)
    let notice = try XCTUnwrap(controller.crashedTabs.view(on: card))
    XCTAssertEqual(notice.frame, try page(tab).frame)
    try assertFits(card, tab, "crashed")

    engine.dockTools(of: tab, .bottom, length: 220)
    XCTAssertEqual(notice.frame, try page(tab).frame, "it follows the divider")
    engine.setToolsHidePage(true, in: tab)
    XCTAssertTrue(notice.isHidden)
    engine.setToolsHidePage(false, in: tab)
    XCTAssertFalse(notice.isHidden)

    engine.reload(tab)
    layout(controller)
    XCTAssertNil(controller.crashedTabs.view(on: card))
    XCTAssertTrue(card.dockedTools?.toolsView === view, "the same tools")
    try assertFits(card, tab, "reloaded")
  }

  /// A reload and another site change nothing about the tools, their place or their keyboard.
  func testLoadingAnotherPageLeavesTheToolsAlone() throws {
    let controller = makeWindow()
    let tab = try shown(controller, world.today[0])
    engine.dockTools(of: tab, .right)
    let tools = try XCTUnwrap(engine.inMemoryTools(of: tab))
    let frame = try page(tab).frame
    engine.reload(tab)
    engine.finishLoad(tab, title: "Again")
    engine.navigate(tab, to: try XCTUnwrap(URL(string: "https://example.org/other")))
    engine.finishLoad(tab, title: "Other")
    layout(controller)
    XCTAssertTrue(controller.rootView.card.dockedTools?.toolsView === tools.view)
    XCTAssertEqual(try page(tab).frame, frame)
    XCTAssertTrue(controller.window?.firstResponder === tools.view)
    XCTAssertEqual(tools.focusCount, 1)
  }

  // MARK: Places

  /// The tools stay with their tab in another Space, and are not shown there meanwhile.
  func testASpaceSwitchHidesTheToolsAndBringsThemBack() throws {
    var sidebar = world.sidebar
    let other = sidebar.addSpace(title: "Other")
    let node = try sidebar.addTab(url: EngineWorld.url("o"), title: "O", in: .today(other))
    source = ModelSidebarSource(sidebar: sidebar, now: { EngineWorld.now })
    let controller = makeWindow()
    let tab = try shown(controller, world.today[0])
    engine.dockTools(of: tab, .left)
    _ = try shown(controller, node)
    XCTAssertEqual(controller.currentSpace, other)
    XCTAssertNil(controller.rootView.card.dockedTools)
    XCTAssertEqual(try shown(controller, world.today[0]), tab)
    try assertFits(controller.rootView.card, tab, "back in the first Space")
  }

  /// Two single tabs become a split: the inspected one takes its tools into its pane.
  func testATabThatBecomesAPaneTakesItsToolsAlong() throws {
    let controller = makeWindow(width: 1700)
    let tab = try shown(controller, world.today[0])
    engine.dockTools(of: tab, .bottom)
    let view = try XCTUnwrap(engine.inMemoryTools(of: tab)).view
    controller.openInSplitView([world.today[0], world.today[1]])
    layout(controller)
    XCTAssertNil(controller.rootView.card.dockedTools)
    let card = try XCTUnwrap(controller.card(showing: tab))
    XCTAssertTrue(controller.rootView.split.paneCards.contains(card))
    XCTAssertTrue(card.dockedTools?.toolsView === view)
    try assertFits(card, tab, "in the pane")
  }

  /// A Peek that becomes a tab may dock its tools from then on.
  func testAPeekThatBecomesATabMayDock() throws {
    let controller = makeWindow()
    controller.peek.animator.drivesDisplayLink = false
    let source = try shown(controller, world.today[0])
    controller.peek.open(EngineWorld.url("peeked"), from: source)
    controller.peek.animator.settleNow()
    let tab = try XCTUnwrap(controller.peek.session).tab
    engine.dockTools(of: tab, .right)
    XCTAssertTrue(engine.hasOpenTools(tab), "in a window of their own")
    controller.peek.openAsTab()
    controller.peek.animator.settleNow()
    layout(controller)
    XCTAssertEqual(controller.currentTab, tab)
    XCTAssertFalse(engine.dockingRefused.contains(tab))
    XCTAssertNil(controller.rootView.card.dockedTools, "nothing docks by itself")
    engine.dockTools(of: tab, .right)
    try assertFits(controller.rootView.card, tab, "a tab of its own")
  }

  /// A tab that comes back from Little Arkt may dock its tools again. They are never closed on the way.
  func testATabBackFromLittleArktMayDockAgain() throws {
    let set = makeSet()
    set.littleArktReduceMotion = { true }
    let controller = makeWindow(in: set)
    let tab = try shown(controller, world.today[0])
    engine.dockTools(of: tab, .right)
    XCTAssertTrue(controller.moveToLittleArkt(world.today[0]))
    let little = try XCTUnwrap(set.littleArkts.first)
    XCTAssertNil(engine.inMemoryTools(of: tab))
    XCTAssertTrue(engine.hasOpenTools(tab), "they went to a window of their own")
    little.openIn()
    little.flight?.runToEnd()
    waitUntil("the page is back in the main window") { controller.currentTab == tab }
    layout(controller)
    XCTAssertFalse(engine.dockingRefused.contains(tab))
    XCTAssertTrue(engine.hasOpenTools(tab))
    engine.dockTools(of: tab, .right)
    try assertFits(controller.rootView.card, tab, "back in the window")
  }

  /// The window's smallest size, and the sidebar hidden, shown and resized: the tools keep their width while there is
  /// room, and the page keeps the rest.
  func testTheWindowAndTheSidebarResizeAroundTheTools() throws {
    let controller = makeWindow()
    let root = controller.rootView
    let tab = try shown(controller, world.today[0])
    for side in [DockedToolsSide.right, .left, .bottom] {
      engine.dockTools(of: tab, side, length: 300)
      let shown = try page(tab).frame.width
      root.sidebarVisible = false
      layout(controller)
      try assertFits(root.card, tab, "\(side), no sidebar")
      XCTAssertGreaterThan(try page(tab).frame.width, shown)
      root.sidebarVisible = true
      root.sidebarWidth = 340
      layout(controller)
      try assertFits(root.card, tab, "\(side), a wide sidebar")
      XCTAssertEqual(try page(tab).frame.width, root.card.clipView.bounds.width - (side == .bottom ? 0 : 300))
      root.sidebarWidth = 240
      controller.window?.setContentSize(NSSize(width: 640, height: 420))
      layout(controller)
      try assertFits(root.card, tab, "\(side), the smallest window")
      XCTAssertFalse(try page(tab).isHidden, "\(side): the page is still there")
      controller.window?.setContentSize(NSSize(width: 1200, height: 800))
      layout(controller)
    }
  }

  func testTheFindBarStaysOnThePagesPart() throws {
    let controller = makeWindow()
    let tab = try shown(controller, world.today[0])
    let card = controller.rootView.card
    engine.dockTools(of: tab, .right, length: 400)
    controller.findBar.open()
    layout(controller)
    let bar = try XCTUnwrap(card.findBarView)
    XCTAssertFalse(bar.isHidden)
    let part = card.convert(try page(tab).bounds, from: try page(tab))
    XCTAssertTrue(part.contains(bar.frame), "\(bar.frame) in \(part)")
    let left = bar.frame.minX
    engine.dockTools(of: tab, .right, length: 300)
    XCTAssertEqual(bar.frame.minX, left + 100, "it follows the divider")
  }

  // MARK: The keyboard

  /// With the keyboard in the tools, Tab and Esc are theirs, and so is every page command they use.
  func testTypingAndPageCommandsReachTheTools() throws {
    let controller = makeWindow()
    let tab = try shown(controller, world.today[0])
    let window = try XCTUnwrap(controller.window as? ShellWindow)
    engine.dockTools(of: tab, .right)
    let tools = try XCTUnwrap(engine.inMemoryTools(of: tab))
    XCTAssertTrue(window.firstResponder === tools.view)
    window.sendEvent(try key(kVK_Tab, "\t", in: window))
    window.sendEvent(try key(kVK_Escape, "\u{1B}", in: window))
    XCTAssertEqual(tools.placeholder.typedKeyCodes, [UInt16(kVK_Tab), UInt16(kVK_Escape)])
    XCTAssertTrue(window.firstResponder === tools.view)

    let option: NSEvent.ModifierFlags = [.command, .option]
    let keys: [(Int, String, NSEvent.ModifierFlags)] = [
      (kVK_ANSI_F, "f", .command), (kVK_ANSI_R, "r", .command), (kVK_ANSI_L, "l", .command),
      (kVK_ANSI_I, "i", option), (kVK_ANSI_J, "j", option), (kVK_ANSI_C, "c", option),
    ]
    for (code, letter, flags) in keys {
      let target = MenuTarget()
      try withMainMenu([item(#selector(MenuTarget.chosen(_:)), letter, flags, target: target)]) {
        let press = try key(code, letter, flags, in: window)
        tools.placeholder.usedKeys = [letter]
        XCTAssertTrue(window.performKeyEquivalent(with: press), letter)
        XCTAssertEqual(target.count, 0, letter)
        tools.placeholder.usedKeys = []
        XCTAssertFalse(window.performKeyEquivalent(with: press), "\(letter) is left for the menu")
      }
    }
  }

  /// A choice of who is first (#441) is about pages: docked tools still get a command on "Arkt first" before it, and
  /// Command-W never reaches them.
  func testAChosenPriorityDoesNotPutACommandAheadOfTheTools() throws {
    final class Commands: NSObject {
      var chosen: [String] = []
      @objc func showSettings(_ sender: Any?) { chosen.append("j") }
      @objc func closeTab(_ sender: Any?) { chosen.append("w") }
    }
    let controller = makeWindow()
    let tab = try shown(controller, world.today[0])
    let window = try XCTUnwrap(controller.window as? ShellWindow)
    engine.dockTools(of: tab, .right)
    let tools = try XCTUnwrap(engine.inMemoryTools(of: tab))
    XCTAssertTrue(window.firstResponder === tools.view)
    let commands = Commands(), suite = "dev.arkt.tests.toolsPriority.\(UUID().uuidString)"
    defer { UserDefaults().removePersistentDomain(forName: suite) }
    let items = [item(#selector(Commands.showSettings(_:)), "j", .command, target: commands),
                 item(#selector(Commands.closeTab(_:)), "w", .command, target: commands)]
    try withMainMenu(items) {
      let menu = try XCTUnwrap(NSApp.mainMenu)
      let model = ShortcutEditorModel(catalog: ShortcutCatalog.definitions(from: menu),
                                      defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
      ShortcutCatalog.bind(model: model, to: menu)
      defer { ShortcutCatalog.unbind(from: menu) }
      model.setPriority(.website, for: ShortcutActionID("showSettings"))
      model.setPriority(.arkt, for: ShortcutActionID("showSettings"))
      XCTAssertEqual(model.priority(for: ShortcutActionID("showSettings")), .arkt)
      tools.placeholder.usedKeys = ["j", "w"]
      XCTAssertTrue(window.performKeyEquivalent(with: try key(kVK_ANSI_J, "j", .command, in: window)))
      XCTAssertEqual(commands.chosen, [], "the tools had it")
      XCTAssertTrue(window.performKeyEquivalent(with: try key(kVK_ANSI_W, "w", .command, in: window)))
      XCTAssertEqual(commands.chosen, ["w"])
    }
  }

  /// Control-Tab opens the tab switcher also from the tools.
  func testControlTabInTheToolsSwitchesTabs() throws {
    let controller = makeWindow()
    _ = try shown(controller, world.today[1])
    let tab = try shown(controller, world.today[0])
    let window = try XCTUnwrap(controller.window as? ShellWindow)
    engine.dockTools(of: tab, .right)
    let tools = try XCTUnwrap(engine.inMemoryTools(of: tab))
    XCTAssertTrue(window.eventInterceptor?(try key(kVK_Tab, "\t", .control, in: window)) == true)
    XCTAssertEqual(tools.placeholder.typedKeyCodes, [])
  }

  // MARK: Tools in their own window

  /// Undocked tools leave a view behind the page, for the bar of device mode. While that is off nothing of it shows:
  /// it never gets the keyboard, not by itself and not by F6, and VoiceOver does not read it.
  func testAnUnseenDeviceBarNeverGetsTheKeyboard() throws {
    let controller = makeWindow()
    let tab = try shown(controller, world.today[0])
    let window = try XCTUnwrap(controller.window)
    engine.focusPage(of: tab)
    engine.moveToolsToOwnWindow(of: tab)
    let bar = try XCTUnwrap(engine.inMemoryTools(of: tab))
    let holder = try XCTUnwrap(controller.rootView.card.dockedTools)
    XCTAssertTrue(window.firstResponder === (try page(tab)), "opening tools in their own window")
    let f6 = try key(kVK_F6, "\u{F709}", in: window)
    XCTAssertFalse(controller.engineHost.handleUnhandledKeyDown(f6, in: tab))
    XCTAssertTrue(window.firstResponder === (try page(tab)))
    XCTAssertTrue(holder.isAccessibilityHidden())

    engine.dockTools(of: tab, .deviceBarOnly, length: 26)
    XCTAssertTrue(window.firstResponder === (try page(tab)), "device mode does not take it either")
    XCTAssertFalse(holder.isAccessibilityHidden())
    XCTAssertFalse(controller.engineHost.handleUnhandledKeyDown(f6, in: tab), "F6 does not stop at it")
    engine.setToolsHidePage(true, in: tab)
    engine.focusPage(of: tab)
    XCTAssertFalse(window.firstResponder === bar.view, "nor does it get the keyboard of a hidden page")
  }

  /// An unseen bar that gets the keyboard all the same changes nothing about which pane is the current one. One that
  /// shows was clicked: Cmd-W then means its tab.
  func testAnUnseenDeviceBarDoesNotChangeThePane() throws {
    let controller = makeWindow(width: 1700)
    _ = try shown(controller, world.panes[0])
    let left = try XCTUnwrap(controller.engineTab(of: world.panes[0]))
    let right = try XCTUnwrap(controller.engineTab(of: world.panes[1]))
    engine.focusPage(of: left)
    engine.moveToolsToOwnWindow(of: right)
    try XCTUnwrap(engine.inMemoryTools(of: right)).focus()
    XCTAssertEqual(controller.currentTab, left)
    engine.focusPage(of: left)
    engine.dockTools(of: right, .deviceBarOnly, length: 26)
    XCTAssertEqual(controller.currentTab, left)
    try XCTUnwrap(engine.inMemoryTools(of: right)).focus()
    XCTAssertEqual(controller.currentTab, right)
  }

  /// A click gave the bar of device mode the keyboard. The page gets it back when the page covers the bar, when the
  /// bar goes, also when something else makes the shell look first, and in full screen.
  func testADeviceBarThatGoesGivesThePageTheKeyboard() throws {
    let controller = makeWindow()
    let tab = try shown(controller, world.today[0])
    let window = try XCTUnwrap(controller.window)
    let ways: [(String, () -> Void)] = [
      ("covered", { self.engine.dockTools(of: tab, .deviceBarOnly, length: 0) }),
      ("closed", { self.engine.undockTools(of: tab) }),
      ("closed, looked at before the event", {
        self.engine.undockTools(of: tab) { self.engine.raiseInfobar(in: tab, message: "Hello") }
      }),
      ("full screen", { self.engine.setTabFullscreen(tab, true) })
    ]
    for (name, goes) in ways {
      engine.dockTools(of: tab, .deviceBarOnly, length: 26)
      let bar = try XCTUnwrap(engine.inMemoryTools(of: tab))
      bar.focus()
      engine.dockTools(of: tab, .deviceBarOnly, length: 30)
      XCTAssertTrue(window.firstResponder === bar.view, "\(name): a bar that stays keeps it")
      goes()
      XCTAssertTrue(window.firstResponder === (try page(tab)), name)
    }
  }

  /// A page that goes into full screen gets the keyboard of its tools, which are not there meanwhile.
  func testFullScreenGivesThePageTheKeyboardOfItsTools() throws {
    let controller = makeWindow()
    let tab = try shown(controller, world.today[0])
    let window = try XCTUnwrap(controller.window)
    engine.dockTools(of: tab, .right)
    XCTAssertTrue(window.firstResponder === engine.inMemoryTools(of: tab)?.view)
    engine.setTabFullscreen(tab, true)
    XCTAssertTrue(window.firstResponder === (try page(tab)))
    engine.setTabFullscreen(tab, false)
    XCTAssertTrue(window.firstResponder === (try page(tab)), "and keeps it")
  }

  /// The engine takes the view of closed tools out first and says so later. Something else may make the shell look in
  /// between: the page still gets the keyboard.
  func testToolsThatCloseGiveTheirKeyboardBackWhateverComesFirst() throws {
    let controller = makeWindow()
    let tab = try shown(controller, world.today[0])
    let window = try XCTUnwrap(controller.window)
    engine.dockTools(of: tab, .right)
    XCTAssertTrue(window.firstResponder === engine.inMemoryTools(of: tab)?.view)
    engine.undockTools(of: tab) { engine.raiseInfobar(in: tab, message: "Hello") }
    XCTAssertTrue(window.firstResponder === (try page(tab)))
  }

  /// A page that crashes leaves the keyboard in its tools, and Return there is not Reload.
  func testACrashedPageLeavesTheToolsTheKeyboard() throws {
    let controller = makeWindow()
    controller.crashedTabs.announce = { _, _ in }
    let tab = try shown(controller, world.today[0])
    let window = try XCTUnwrap(controller.window)
    engine.dockTools(of: tab, .right)
    let tools = try XCTUnwrap(engine.inMemoryTools(of: tab))
    engine.crash(tab, status: .crashed)
    layout(controller)
    XCTAssertTrue(window.firstResponder === tools.view)
    let notice = try XCTUnwrap(controller.crashedTabs.view(on: controller.rootView.card))
    XCTAssertFalse(notice.performKeyEquivalent(with: try key(kVK_Return, "\r", in: window)))
    XCTAssertNotNil(engine.snapshot(of: tab)?.crash)
    engine.focusPage(of: tab)
    XCTAssertTrue(notice.performKeyEquivalent(with: try key(kVK_Return, "\r", in: window)))
    XCTAssertNil(engine.snapshot(of: tab)?.crash)
  }

  /// Docked tools that move to their own window give the page the keyboard back in this one, and get it when they dock
  /// again.
  func testUndockingGivesThePageTheKeyboardBack() throws {
    let controller = makeWindow()
    let tab = try shown(controller, world.today[0])
    let window = try XCTUnwrap(controller.window)
    engine.dockTools(of: tab, .right)
    XCTAssertTrue(window.firstResponder === engine.inMemoryTools(of: tab)?.view)
    engine.moveToolsToOwnWindow(of: tab)
    XCTAssertTrue(window.firstResponder === (try page(tab)))
    engine.dockTools(of: tab, .bottom)
    XCTAssertTrue(window.firstResponder === engine.inMemoryTools(of: tab)?.view)
  }

  // MARK: Cost

  /// Each step of a dragged divider is an event. What the shell does for it does not grow with the open tabs,
  /// nor with the messages that wait in them.
  func testADraggedDividerCostsTheSameWithManyTabs() throws {
    var sidebar = world.sidebar
    let more = try (0..<60).map {
      try sidebar.addTab(url: EngineWorld.url("m\($0)"), title: "M\($0)", in: .today(world.space))
    }
    source = ModelSidebarSource(sidebar: sidebar, now: { EngineWorld.now })
    let controller = makeWindow()
    let tab = try shown(controller, world.today[0])
    engine.dockTools(of: tab, .right)
    func cost() -> Int {
      let before = engine.contentViewCount
      for step in 0..<10 { engine.dockTools(of: tab, .right, length: 300 + CGFloat(step)) }
      return engine.contentViewCount - before
    }
    let few = cost()
    for node in more { XCTAssertNotNil(controller.openEngineTab(for: node)) }
    XCTAssertEqual(controller.currentTab, tab)
    XCTAssertEqual(cost(), few)
    for node in more {
      XCTAssertNotNil(engine.raiseInfobar(in: try XCTUnwrap(controller.engineTab(of: node)), message: "Hello"))
    }
    XCTAssertEqual(cost(), few, "with messages in other tabs")
  }
}
