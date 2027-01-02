import AppKit
import Archive
@testable import CoreBridge
import EngineAPI
@testable import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// A page whose row is gone is gone for its window at once, also while its handlers still run. Each situation runs
/// with a plain page, which closes at once, and with one that only listens for its end: both must look the same.
@MainActor
final class FinishingPagesTests: XCTestCase {
  @MainActor private final class Fixture {
    let engine = InMemoryEngine()
    let source: ModelSidebarSource
    let set: ShellWindowSet
    let space: SpaceID
    let rows: [NodeID]
    let folder: NodeID, inFolder: NodeID, panes: [NodeID]
    let workSpaces: [SpaceID], workTab: NodeID
    /// The tab below the folder.
    let below: NodeID
    var archived: [UUID: ArchivedItem] = [:]

    init(workSpaces count: Int = 1, hasTabBelow: Bool = true) throws {
      _ = NSApplication.shared
      NSApp.setActivationPolicy(.accessory)
      var sidebar = SidebarModel.Sidebar()
      let space = sidebar.addSpace(title: "Work")
      self.space = space
      rows = try (0..<4).map {
        try sidebar.addTab(url: URL(string: "https://example.com/\($0)")!, title: "T\($0)", in: .today(space))
      }
      folder = try sidebar.addFolder(title: "F", in: .pinned(space))
      inFolder = try sidebar.addTab(url: URL(string: "https://example.com/f")!, title: "F0", in: .folder(folder))
      let split = try sidebar.addSplit(orientation: .horizontal, widthFactors: [0.5, 0.5], in: .folder(folder))
      panes = try ["l", "r"].map {
        try sidebar.addTab(url: URL(string: "https://example.com/\($0)")!, title: $0, in: .split(split))
      }
      let work = try sidebar.addProfile(name: "Work")
      workSpaces = (0..<count).map { sidebar.addSpace(title: "Office \($0)", profile: work) }
      below = try sidebar.addTab(url: URL(string: "https://example.com/below")!, title: "B",
                                 in: .pinned(hasTabBelow ? space : workSpaces[count - 1]))
      workTab = try sidebar.addTab(url: URL(string: "https://example.com/w")!, title: "W", in: .today(workSpaces[0]))
      engine.openProfiles.insert(EngineProfileID(work))
      engine.reportsLeaveSiteDialogs = true
      source = ModelSidebarSource(sidebar: sidebar)
      set = ShellWindowSet(engine: engine, sidebar: source, hostLookup: { [engine] in engine.host(of: $0) })
      set.configure = { [unowned self] window in
        window.onArchive = { [unowned self] in archive($0, reason: .manual) }
        window.onReopenArchived = { [unowned self] rows in
          source.restore(rows, from: archived, fallbackSpace: self.space).mapValues(\.nodeID)
        }
      }
    }

    func archive(_ ids: [NodeID], reason: ArchiveReason) {
      for item in source.archive(ids, reason: reason, at: .now) { archived[item.id] = item }
    }

    func window() -> ShellWindowController { set.openWindow(opensFirstTab: false) }

    /// `node`'s page in `window`, which only listens for its end when `listens`.
    func page(_ node: NodeID, in window: ShellWindowController, listens: Bool) throws -> TabID {
      window.activate(node: node)
      let page = try XCTUnwrap(window.engineTab(of: node))
      if listens { engine.listenForLeaving(page) }
      return page
    }

    /// Something gets typed between the answer and the close: the page asks after all.
    func asksAfterAll(_ page: TabID) {
      engine.listenForLeaving(page)
      engine.onClientCall = { [weak engine] in
        if $0 == .closeTab(page, .honourUnloadHandlers) { engine?.holdClose(page) }
      }
    }
  }

  private func turns() { for _ in 0..<20 { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) } }

  private func run(_ body: (Fixture, Bool) throws -> Void) throws {
    for listens in [false, true] {
      let f = try Fixture()
      try body(f, listens)
      turns()
      for window in f.set.controllers { XCTAssertTrue(window.finishingPages.isEmpty) }
      f.set.closeAllForTesting()
    }
  }

  // MARK: The row goes

  func testDeletingTheFolderOfTheShownTabShowsTheNextOne() throws {
    try run { f, listens in
      let window = f.window()
      let page = try f.page(f.inFolder, in: window, listens: listens)
      window.deleteFolder(f.folder)
      XCTAssertNotEqual(window.currentTab, page, "listens \(listens)")
      XCTAssertNil(window.engineTab(of: f.inFolder))
      XCTAssertEqual(f.engine.snapshot(of: page) != nil, listens, "its handlers run")
      XCTAssertEqual(window.currentNode, f.below)
      turns()
      XCTAssertEqual(window.currentNode, f.below, "its end changes nothing any more")
      XCTAssertEqual(window.visibleNodes, [f.below])
      XCTAssertNil(f.engine.snapshot(of: page))
    }
  }

  func testDeletingTheFolderOfAShownSplitShowsTheNextOne() throws {
    try run { f, listens in
      let window = f.window()
      window.activate(node: f.panes[0])
      let pages = try f.panes.map { try XCTUnwrap(window.engineTab(of: $0)) }
      if listens { pages.forEach(f.engine.listenForLeaving) }
      window.deleteFolder(f.folder)
      XCTAssertTrue(window.visibleNodes.isDisjoint(with: f.panes))
      XCTAssertEqual(window.currentNode, f.below, "listens \(listens)")
      turns()
      XCTAssertEqual(window.visibleNodes, [f.below])
      for page in pages { XCTAssertNil(f.engine.snapshot(of: page)) }
      XCTAssertFalse(window.isClosed)
    }
  }

  /// What the page asked while it was shown goes with it.
  func testNothingOfAnAlertIsLeft() throws {
    try run { f, listens in
      let window = f.window()
      let page = try f.page(f.inFolder, in: window, listens: listens)
      f.engine.raiseDialog(in: page, kind: .alert, message: "Hello")
      XCTAssertNotNil(window.javaScriptDialogs.pending[page])
      window.deleteFolder(f.folder)
      turns()
      XCTAssertNil(window.javaScriptDialogs.pending[page], "listens \(listens)")
      XCTAssertEqual(window.currentNode, f.below)
    }
  }

  // MARK: The row returns at once

  func testARowThatReturnsAtOnceOpensAPageOfItsOwn() throws {
    try run { f, listens in
      let window = f.window()
      let page = try f.page(f.rows[3], in: window, listens: listens)
      window.activate(node: f.rows[0])
      f.archive([f.rows[3]], reason: .auto)
      window.rememberAutoArchived([f.rows[3]], toast: nil)
      window.reopenClosedTab(nil)
      window.activate(node: f.rows[3])
      let fresh = try XCTUnwrap(window.engineTab(of: f.rows[3]))
      XCTAssertNotEqual(fresh, page)
      turns()
      XCTAssertEqual(window.currentTab, fresh, "listens \(listens)")
      XCTAssertNotNil(f.engine.snapshot(of: fresh))
      XCTAssertNil(f.engine.snapshot(of: page))
    }
  }

  func testARowThatReturnsAtOnceOpensWhenItsPageWasInAnotherWindow() throws {
    try run { f, listens in
      let (here, other) = (f.window(), f.window())
      let page = try f.page(f.rows[3], in: other, listens: listens)
      other.activate(node: f.rows[1])
      here.activate(node: f.rows[0])
      var modes: [CloseMode] = []
      f.engine.onClientCall = { if case .closeTab(page, let mode) = $0 { modes.append(mode) } }
      here.close(node: f.rows[3])
      XCTAssertEqual(modes, [listens ? .honourUnloadHandlers : .skipUnloadHandlers])
      XCTAssertNil(f.source.node(f.rows[3]))
      here.reopenClosedTab(nil)
      turns()
      XCTAssertEqual(here.currentNode, f.rows[3], "listens \(listens)")
      XCTAssertNotNil(here.engineTab(of: f.rows[3]))
      XCTAssertNil(f.engine.snapshot(of: page))
    }
  }

  // MARK: While it finishes

  func testAPageItOpensGetsNoRow() throws {
    let f = try Fixture()
    let window = f.window()
    let page = try f.page(f.rows[3], in: window, listens: true)
    window.activate(node: f.rows[0])
    f.archive([f.rows[3]], reason: .auto)
    let rows = f.source.children(of: .today(f.space))
    let opened = f.engine.engineCreateTab(url: URL(string: "https://example.com/opened")!,
                                          in: try XCTUnwrap(window.engineWindow), opener: page)
    turns()
    XCTAssertNil(f.engine.snapshot(of: opened))
    XCTAssertEqual(f.source.children(of: .today(f.space)), rows)
    XCTAssertEqual(window.currentNode, f.rows[0])
    f.set.closeAllForTesting()
  }

  func testTheWindowAndTheAppCloseWhileItFinishes() throws {
    for quits in [false, true] {
      let f = try Fixture()
      let window = f.window()
      _ = try f.page(f.rows[3], in: window, listens: true)
      window.activate(node: f.rows[0])
      f.archive([f.rows[3]], reason: .auto)
      if quits { f.engine.engineQuit() } else { window.window?.performClose(nil) }
      turns()
      XCTAssertTrue(window.isClosed, "quits \(quits)")
      XCTAssertEqual(f.engine.tabIDs, [])
      f.set.closeAllForTesting()
    }
  }

  // MARK: It asks after all

  /// The row was archived by a pass whose Undo belongs to another window: it comes back with its page, and only once.
  func testAPageThatAsksAfterAllStaysWithItsRow() throws {
    let f = try Fixture()
    let (first, window) = (f.window(), f.window())
    let page = try f.page(f.rows[3], in: window, listens: true)
    window.activate(node: f.rows[0])
    f.asksAfterAll(page)
    f.archive([f.rows[3], f.rows[2]], reason: .auto)
    first.rememberAutoArchived([f.rows[3], f.rows[2]], toast: nil)
    turns()
    XCTAssertEqual(f.engine.dialogAnswers.map(\.accepted), [false])
    XCTAssertNil(window.javaScriptDialogs.pending[page], "no question")
    XCTAssertNotNil(f.source.node(f.rows[3]))
    XCTAssertEqual(window.engineTab(of: f.rows[3]), page)
    XCTAssertEqual(f.engine.snapshot(of: page)?.isMuted, false)
    XCTAssertEqual(f.engine.snapshot(of: page)?.isClosing, false)
    XCTAssertEqual(window.currentNode, f.rows[0], "nothing comes forward")
    XCTAssertTrue(window.finishingPages.isEmpty)
    XCTAssertNil(first.reopenStack.closedNode(f.rows[3]), "nothing of it to undo")
    XCTAssertNotNil(first.reopenStack.closedNode(f.rows[2]))

    first.reopenClosedTab(nil)
    turns()
    XCTAssertEqual(Set(f.source.children(of: .today(f.space))), Set(f.rows), "each row once")
    XCTAssertEqual(window.engineTab(of: f.rows[3]), page)
    f.set.closeAllForTesting()
  }

  func testClearKeepsARowWhosePageAsksAfterAll() throws {
    let f = try Fixture()
    let window = f.window()
    let page = try f.page(f.rows[2], in: window, listens: true)
    f.engine.setMuted(page, muted: true)
    window.activate(node: f.rows[0])
    f.asksAfterAll(page)
    window.clearTodayTabs(nil)
    window.settlePendingClear()
    turns()
    XCTAssertEqual(f.source.children(of: .today(f.space)), [f.rows[0], f.rows[2]])
    XCTAssertEqual(window.engineTab(of: f.rows[2]), page)
    XCTAssertEqual(f.engine.snapshot(of: page)?.isMuted, true, "the user muted it")
    f.set.closeAllForTesting()
  }

  /// No Archive entry, or an Undo was quicker: the page still has its text, so it gets a row of its own.
  func testAPageWhoseRowCannotReturnGetsOne() throws {
    for undoes in [false, true] {
      let f = try Fixture()
      let window = f.window()
      let page = try f.page(f.rows[3], in: window, listens: true)
      window.activate(node: f.rows[0])
      f.asksAfterAll(page)
      if undoes {
        f.archive([f.rows[3]], reason: .auto)
        window.rememberAutoArchived([f.rows[3]], toast: nil)
        window.reopenClosedTab(nil)
        window.activate(node: f.rows[3])
        XCTAssertNotNil(window.engineTab(of: f.rows[3]))
      } else {
        _ = f.source.archive([f.rows[3]], reason: .auto, at: .now)
      }
      turns()
      let row = try XCTUnwrap(window.nodeByTab[page], "undoes \(undoes)")
      XCTAssertNotEqual(row, f.rows[3])
      XCTAssertEqual(f.source.section(containing: row), .today(f.space))
      f.set.closeAllForTesting()
    }
  }

  /// Its question comes while the window closes or the app quits: it leaves, and neither waits nor opens again.
  func testAPageThatAsksDuringTheEndHoldsNothingUp() throws {
    for quits in [false, true] {
      let f = try Fixture()
      f.engine.leavingHandlersHang = true
      let window = f.window()
      let page = try f.page(f.rows[3], in: window, listens: true)
      window.activate(node: f.rows[0])
      f.archive([f.rows[3]], reason: .auto)
      f.engine.holdClose(page)
      if quits {
        f.set.appQuits(true)
        f.engine.engineQuit()
      } else {
        window.window?.performClose(nil)
      }
      turns()
      XCTAssertEqual(f.engine.dialogAnswers.map(\.accepted), [true], "quits \(quits)")
      XCTAssertTrue(window.isClosed)
      XCTAssertEqual(f.set.controllers.count, 0, "no window opens")
      XCTAssertEqual(f.engine.tabIDs, [])
      XCTAssertNil(f.source.node(f.rows[3]), "it stays in the Archive")
      f.set.closeAllForTesting()
    }
  }

  /// The window goes between the page's answer and its return.
  func testAPageDoesNotReturnToAClosedWindow() throws {
    let f = try Fixture()
    let window = f.window()
    let page = try f.page(f.rows[3], in: window, listens: true)
    window.activate(node: f.rows[0])
    f.asksAfterAll(page)
    f.archive([f.rows[3]], reason: .auto)
    XCTAssertEqual(window.finishingPages[page]?.stays, true)
    f.engine.engineEndWindow(try XCTUnwrap(window.engineWindow), reason: .userClose)
    turns()
    XCTAssertTrue(window.isClosed)
    XCTAssertEqual(f.set.controllers.count, 0)
    XCTAssertNil(f.source.node(f.rows[3]))
    f.set.closeAllForTesting()
  }

  /// Its Space was deleted: Today of a Space with the same profile takes it. With the profile gone too it leaves.
  func testAPageWhoseSpaceIsGoneStaysInItsProfile() throws {
    for hasAnotherSpace in [true, false] {
      let f = try Fixture(workSpaces: hasAnotherSpace ? 2 : 1)
      let window = f.window()
      let page = try f.page(f.workTab, in: window, listens: true)
      window.activate(node: f.rows[0])
      f.asksAfterAll(page)
      let today = f.source.children(of: .today(f.space))
      for item in f.source.removeSpace(f.workSpaces[0], at: .now) { f.archived[item.id] = item }
      f.archived = [:]                                          // the app restores nothing into another profile
      turns()
      XCTAssertEqual(f.source.children(of: .today(f.space)), today, "never in another profile")
      if hasAnotherSpace {
        let row = try XCTUnwrap(window.nodeByTab[page])
        XCTAssertEqual(f.source.children(of: .today(f.workSpaces[1])), [row])
      } else {
        XCTAssertNil(f.engine.snapshot(of: page))
        XCTAssertNil(window.nodeByTab[page])
      }
      XCTAssertEqual(window.currentNode, f.rows[0])
      f.set.closeAllForTesting()
    }
  }

  // MARK: It may ask, and that was known

  /// Delete Folder takes the page off the screen and never its text. A page that may ask and does not just closes.
  func testDeletingAFolderKeepsAPageWithText() throws {
    for hasText in [true, false] {
      let f = try Fixture()
      let window = f.window()
      let page = try f.page(f.inFolder, in: window, listens: false)
      f.engine.holdClose(page)
      if !hasText {                       // as with an engine that cannot tell the two apart
        f.engine.onClientCall = { [weak engine = f.engine] in
          if $0 == .closeTab(page, .honourUnloadHandlers) { engine?.stopAsking(page) }
        }
      }
      let today = f.source.children(of: .today(f.space))
      window.deleteFolder(f.folder)
      XCTAssertEqual(window.currentNode, f.below)
      turns()
      XCTAssertNil(f.source.node(f.folder))
      XCTAssertEqual(window.currentNode, f.below, "it does not come forward")
      XCTAssertNil(window.javaScriptDialogs.pending[page], "no question")
      if hasText {
        let row = try XCTUnwrap(window.nodeByTab[page])
        XCTAssertEqual(f.source.children(of: .today(f.space)).filter { !today.contains($0) }, [row])
        XCTAssertEqual(f.engine.snapshot(of: page)?.isMuted, false)
        window.reopenClosedTab(nil)
        XCTAssertEqual(window.nodeByTab[page], row)
        XCTAssertTrue(row == f.inFolder || f.source.node(f.inFolder) == nil, "an Undo brings no second row")
      } else {
        XCTAssertNil(f.engine.snapshot(of: page))
        XCTAssertEqual(f.source.children(of: .today(f.space)), today)
      }
      XCTAssertTrue(window.finishingPages.isEmpty)
      f.set.closeAllForTesting()
    }
  }

  func testDeletingASpaceKeepsAPageWithText() throws {
    let f = try Fixture(workSpaces: 2)
    let window = f.window()
    let page = try f.page(f.workTab, in: window, listens: false)
    f.engine.holdClose(page)
    for item in f.source.removeSpace(f.workSpaces[0], at: .now) { f.archived[item.id] = item }
    f.archived = [:]
    turns()
    let row = try XCTUnwrap(window.nodeByTab[page])
    XCTAssertEqual(f.source.children(of: .today(f.workSpaces[1])), [row])
    XCTAssertNil(window.javaScriptDialogs.pending[page])
    f.set.closeAllForTesting()
  }

  /// The user closed the tab, its question is up, and then its folder goes: the question goes, the page stays.
  func testAQuestionThatIsUpGoesWithTheRow() throws {
    let f = try Fixture()
    let window = f.window()
    let page = try f.page(f.inFolder, in: window, listens: false)
    f.engine.holdClose(page)
    window.closeTab(nil)
    XCTAssertNotNil(window.javaScriptDialogs.pending[page])
    window.deleteFolder(f.folder)
    turns()
    XCTAssertNil(window.javaScriptDialogs.pending[page])
    XCTAssertEqual(f.engine.snapshot(of: page)?.isClosing, false)
    XCTAssertNotNil(window.nodeByTab[page])
    XCTAssertEqual(window.currentNode, f.below)
    f.set.closeAllForTesting()
  }

  /// The engine brings such a page forward to ask: the window and the engine stay with the page on screen.
  func testAPageTheEngineBringsForwardIsNotFollowed() throws {
    let f = try Fixture()
    f.engine.leavingHandlersHang = true
    let window = f.window()
    let page = try f.page(f.rows[3], in: window, listens: true)
    window.activate(node: f.rows[0])
    f.archive([f.rows[3]], reason: .auto)
    f.engine.engineActivate(page)
    turns()
    XCTAssertEqual(window.currentNode, f.rows[0])
    XCTAssertEqual(f.engine.activeTab(in: try XCTUnwrap(window.engineWindow)), window.currentTab)
    f.engine.giveUpOnHandlers(of: page)
    turns()
    XCTAssertEqual(window.currentNode, f.rows[0])
    f.set.closeAllForTesting()
  }

  /// The same in a profile at the back, where the window shows nothing of it: it stays in its Space, also when the page
  /// has closed and the engine takes the next one there.
  func testAPageBroughtForwardInAProfileAtTheBackIsNotFollowed() throws {
    let f = try Fixture(workSpaces: 2, hasTabBelow: false)
    f.engine.leavingHandlersHang = true
    let window = f.window()
    let page = try f.page(f.workTab, in: window, listens: true)
    let next = try f.page(f.below, in: window, listens: false)
    let slot = window.slot(ofTab: page)
    window.activate(node: f.rows[0])
    XCTAssertFalse(slot === window.frontSlot)
    _ = f.source.removeSpace(f.workSpaces[0], at: .now)
    f.engine.engineActivate(page)
    XCTAssertEqual(slot.activeTab, page, "the engine's page there is known")
    f.engine.giveUpOnHandlers(of: page)
    turns()
    XCTAssertEqual(slot.activeTab, next)
    XCTAssertEqual(window.currentNode, f.rows[0])
    f.set.closeAllForTesting()
  }

  // MARK: A handler that hangs

  /// Nothing waits for it. With no tab to show next the window stays empty, also when the engine gives up on the page
  /// and picks a tab of its own.
  func testAHandlerThatHangsHoldsNothingUp() throws {
    let f = try Fixture(hasTabBelow: false)
    f.engine.leavingHandlersHang = true
    let window = f.window()
    _ = try f.page(f.rows[1], in: window, listens: false)
    let page = try f.page(f.inFolder, in: window, listens: true)
    window.deleteFolder(f.folder)
    XCTAssertNil(window.currentNode)
    turns()
    XCTAssertNotNil(f.engine.snapshot(of: page))
    XCTAssertNil(window.currentNode)
    window.lifecycle.send(.reactivationEnded(generation: nil))    // its time is over before the engine's
    f.engine.giveUpOnHandlers(of: page)
    turns()
    XCTAssertNil(window.currentNode)
    XCTAssertTrue(window.finishingPages.isEmpty)
    window.activate(node: f.rows[2])
    XCTAssertEqual(window.currentNode, f.rows[2])
    f.set.closeAllForTesting()
  }

  // MARK: A Peek

  func testAPeekThePersonClosesFinishesAndLeavesAlsoIfItAsks() throws {
    for asks in [false, true] {
      let f = try Fixture()
      let window = f.window()
      let source = try f.page(f.rows[0], in: window, listens: false)
      window.peek.open(URL(string: "https://example.com/peek")!, from: source)
      let peek = try XCTUnwrap(window.peek.session).tab
      f.engine.listenForLeaving(peek)
      if asks { f.asksAfterAll(peek) }
      window.peek.teardown(closingTab: true, remember: true)
      XCTAssertNil(window.peek.session)
      XCTAssertEqual(f.engine.snapshot(of: peek) != nil, !asks, "its handlers run")
      turns()
      XCTAssertNil(f.engine.snapshot(of: peek))
      XCTAssertNil(window.javaScriptDialogs.pending[peek])
      XCTAssertEqual(window.currentTab, source)
      f.set.closeAllForTesting()
    }
  }
}
