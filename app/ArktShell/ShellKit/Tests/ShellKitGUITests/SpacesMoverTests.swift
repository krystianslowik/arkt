import AppKit
@testable import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// Moving rows between Spaces from the Library (#635): the sidebar's rules for every open window, and undo.
@MainActor
final class SpacesMoverTests: XCTestCase {
  private var sets: [ShellWindowSet] = []

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  override func tearDown() async throws {
    for set in sets { set.closeAllForTesting() }
    sets = []
  }

  /// "Work" as `EngineWorld` makes it (one pinned tab, three in Today and a split) and "Home", which has two tabs.
  @MainActor
  private struct World {
    let set: ShellWindowSet
    let engine: InMemoryEngine
    let source: ModelSidebarSource
    let mover: SpacesMover
    let work: EngineWorld
    let home: SpaceID
    let homePinned: NodeID
    let homeToday: NodeID
    let restarted: Restarted

    func children(_ location: SidebarLocation) -> [NodeID] { source.children(of: location) }
    func url(_ node: NodeID) -> URL? {
      if case .tab(_, let url, _)? = source.node(node) { url } else { nil }
    }
  }
  private final class Restarted { var tabs: [NodeID] = [] }

  private func makeWorld() throws -> World {
    var work = try EngineWorld.make()
    let home = work.sidebar.addSpace(title: "Home")
    let pinned = try work.sidebar.addTab(url: EngineWorld.url("hp"), title: "HP", in: .pinned(home))
    let today = try work.sidebar.addTab(url: EngineWorld.url("ht"), title: "HT", in: .today(home))
    let engine = InMemoryEngine()
    let source = ModelSidebarSource(sidebar: work.sidebar, now: { EngineWorld.now })
    let set = ShellWindowSet(engine: engine, sidebar: source, hostLookup: { [engine] in engine.host(of: $0) })
    sets.append(set)
    let mover = SpacesMover(source: source) { [weak set] in set?.controllers ?? [] }
    let restarted = Restarted()
    mover.restartIdleClock = { restarted.tabs.append($0) }
    return World(set: set, engine: engine, source: source, mover: mover, work: work, home: home, homePinned: pinned,
                 homeToday: today, restarted: restarted)
  }

  // MARK: Places

  func testRowsKeepTheirSectionOnASpace() throws {
    let w = try makeWorld()
    let move = try XCTUnwrap(w.mover.move([w.work.today[1], w.work.pinned, w.work.today[0]], to: .space(w.home)))
    XCTAssertEqual(w.children(.pinned(w.home)), [w.homePinned, w.work.pinned])
    XCTAssertEqual(w.children(.today(w.home)), [w.work.today[1], w.work.today[0], w.homeToday])
    XCTAssertEqual(move.space, w.home)
    XCTAssertTrue(move.changedSpace)
  }

  func testRowsLandTogetherWhereTheyAreDropped() throws {
    let w = try makeWorld()
    try w.mover.move([w.work.pinned, w.work.today[2]], to: .at(.today(w.home), index: 1))
    XCTAssertEqual(w.children(.today(w.home)), [w.homeToday, w.work.pinned, w.work.today[2]])
    XCTAssertEqual(w.children(.pinned(w.work.space)), [])
  }

  func testAMoveThatChangesNothingIsNone() throws {
    let w = try makeWorld()
    XCTAssertNil(try w.mover.move([w.work.today[0]], to: .space(w.work.space)))
    XCTAssertNil(try w.mover.move([w.work.today[0]], to: .at(.today(w.work.space), index: 1)))
    XCTAssertNil(try w.mover.move([], to: .space(w.home)))
    XCTAssertFalse(try XCTUnwrap(w.mover.move([w.work.today[0]], to: .at(.today(w.work.space), index: 2))).changedSpace)
  }

  /// A pane never leaves its split on the board, and a tab in a moved folder goes with the folder.
  func testASplitAndAFolderMoveWhole() throws {
    let w = try makeWorld()
    try w.mover.move([w.work.panes[1]], to: .space(w.home))
    XCTAssertEqual(w.source.parent(of: w.work.split), .today(w.home))
    XCTAssertEqual(w.children(.split(w.work.split)), w.work.panes)

    let folder = try w.source.addFolder(title: "Trips", in: .pinned(w.work.space), at: nil)
    try w.source.moveNode(w.work.today[0], to: .folder(folder), at: 0)
    try w.mover.move([w.work.today[0], folder], to: .space(w.home))
    XCTAssertEqual(w.source.parent(of: folder), .pinned(w.home))
    XCTAssertEqual(w.children(.folder(folder)), [w.work.today[0]])
  }

  func testAFolderIsNotMovedIntoItself() throws {
    let w = try makeWorld()
    let outer = try w.source.addFolder(title: "Outer", in: .today(w.home), at: nil)
    let inner = try w.source.addFolder(title: "Inner", in: .folder(outer), at: nil)
    let before = w.source.sidebar
    XCTAssertThrowsError(try w.mover.move([outer], to: .at(.folder(inner), index: 0)))
    XCTAssertThrowsError(try w.mover.move([w.work.today[0]], to: .space(SpaceID())))
    XCTAssertThrowsError(try w.mover.move([w.work.today[0]], to: .at(.split(w.work.split), index: 0)))
    XCTAssertEqual(w.source.sidebar, before)
  }

  func testAnotherProfileIsRefused() throws {
    let source = StubSidebar()
    let here = source.addSpace(title: "Here", profile: "default", theme: ToastView.plainTheme(.light))
    let there = source.addSpace(title: "There", profile: "other", theme: ToastView.plainTheme(.light))
    let tab = source.addTab(url: EngineWorld.url("a"), title: "A", in: .today(here))
    let mover = SpacesMover(source: source) { [] }
    XCTAssertThrowsError(try mover.move([tab], to: .space(there))) {
      XCTAssertEqual($0 as? SpacesMoveError, .otherProfile)
    }
    XCTAssertEqual(source.parent(of: tab), .today(here))
  }

  /// Pinned rows went and the ones of Today are refused: then nothing has moved.
  func testARefusalInTheSecondSectionPutsTheFirstBack() throws {
    let source = StubSidebar()
    let old = source.addSpace(title: "Old"), new = source.addSpace(title: "New")
    let pinned = ["a", "b", "c"].map { source.addTab(url: EngineWorld.url($0), title: $0, in: .pinned(old)) }
    let today = source.addTab(url: EngineWorld.url("t"), title: "T", in: .today(old))
    let mover = SpacesMover(source: FailingSpaceSidebar(source, refuses: .today(new))) { [] }
    XCTAssertThrowsError(try mover.move([pinned[0], pinned[1], today], to: .space(new)))
    XCTAssertEqual(source.children(of: .pinned(old)), pinned)
    XCTAssertEqual(source.children(of: .today(old)), [today])
    XCTAssertEqual(source.children(of: .pinned(new)), [])
  }

  // MARK: Pages and windows

  /// The page is open in the window that was not used last: it stays the same page, and that window follows it.
  func testAShownTabKeepsItsPageAndItsWindowFollowsIt() throws {
    let w = try makeWorld()
    let shows = w.set.openWindow(opensFirstTab: false), other = w.set.openWindow(opensFirstTab: false)
    shows.activate(node: w.work.today[0])
    other.activate(node: w.work.today[1])
    let tab = try XCTUnwrap(shows.currentTab), otherTab = other.currentTab
    let tabs = w.engine.tabIDs

    try w.mover.move([w.work.today[0]], to: .space(w.home))

    XCTAssertEqual(w.engine.tabIDs, tabs, "no page closed or opened")
    XCTAssertEqual(shows.currentTab, tab)
    XCTAssertEqual(shows.currentSpace, w.home)
    XCTAssertEqual(other.currentTab, otherTab)
    XCTAssertEqual(other.currentSpace, w.work.space, "a window that shows another tab stays where it is")
  }

  /// A private window shows no rows of the sidebar: a move leaves it and its page alone.
  func testAPrivateWindowStaysAsItIs() throws {
    let w = try makeWorld()
    let regular = w.set.openWindow(opensFirstTab: false)
    regular.activate(node: w.work.today[0])
    let hidden = w.set.openWindow(opensFirstTab: false, kind: .incognito)
    hidden.openPrivately(EngineWorld.url("private"))
    let tab = try XCTUnwrap(hidden.currentTab), nodes = hidden.visibleNodes
    let move = try XCTUnwrap(w.mover.move([w.work.today[0], w.work.pinned], to: .at(.today(w.home), index: 0)))
    XCTAssertEqual(regular.currentSpace, w.home)
    XCTAssertEqual(hidden.currentTab, tab)
    XCTAssertEqual(hidden.visibleNodes, nodes)
    XCTAssertEqual(w.engine.snapshot(of: tab)?.url, EngineWorld.url("private"))
    w.mover.undo(move)
    XCTAssertEqual(hidden.currentTab, tab)
  }

  func testAShownSplitKeepsItsPagesToo() throws {
    let w = try makeWorld()
    let window = w.set.openWindow(opensFirstTab: false)
    window.activate(node: w.work.panes[1])
    let shown = window.visibleNodes, tabs = w.engine.tabIDs
    XCTAssertEqual(shown, Set(w.work.panes))
    try w.mover.move([w.work.split], to: .space(w.home))
    XCTAssertEqual(window.visibleNodes, shown)
    XCTAssertEqual(w.engine.tabIDs, tabs)
    XCTAssertEqual(window.currentNode, w.work.panes[1])
    XCTAssertEqual(window.currentSpace, w.home)
  }

  func testWithoutAWindowTheMoveIsMade() throws {
    let w = try makeWorld()
    XCTAssertTrue(w.set.controllers.isEmpty)
    XCTAssertNotNil(try w.mover.move([w.work.pinned], to: .at(.today(w.home), index: 0)))
    XCTAssertEqual(w.children(.today(w.home)), [w.work.pinned, w.homeToday])
    XCTAssertEqual(w.restarted.tabs, [w.work.pinned])
  }

  /// A pinned tab keeps its address while its page is elsewhere. In Today it takes the page's, whichever window has it,
  /// and an undo gives it the pinned one again.
  func testAPinnedTabTakesItsPagesAddressInTodayAndUndoGivesItBack() throws {
    let w = try makeWorld()
    let has = w.set.openWindow(opensFirstTab: false), last = w.set.openWindow(opensFirstTab: false)
    has.activate(node: w.work.pinned)
    last.activate(node: w.work.today[1])
    let pinned = try XCTUnwrap(w.url(w.work.pinned)), page = EngineWorld.url("elsewhere")
    w.engine.navigate(try XCTUnwrap(has.currentTab), to: page)
    XCTAssertEqual(w.url(w.work.pinned), pinned)

    let move = try XCTUnwrap(w.mover.move([w.work.pinned], to: .at(.today(w.home), index: 0)))
    XCTAssertEqual(w.url(w.work.pinned), page)
    XCTAssertEqual(w.restarted.tabs, [w.work.pinned])

    let undone = try XCTUnwrap(w.mover.undo(move).again)
    XCTAssertEqual(w.source.parent(of: w.work.pinned), .pinned(w.work.space))
    XCTAssertEqual(w.url(w.work.pinned), pinned)
    XCTAssertEqual(has.currentSpace, w.work.space, "the window follows it back")
    XCTAssertEqual(w.engine.snapshot(of: try XCTUnwrap(has.currentTab))?.url, page, "its page stays")

    w.mover.undo(undone)
    XCTAssertEqual(w.url(w.work.pinned), page)
    XCTAssertEqual(w.source.parent(of: w.work.pinned), .today(w.home))
  }

  func testRowsMovedWithinTodayKeepTheirIdleClock() throws {
    let w = try makeWorld()
    try w.mover.move([w.work.today[0]], to: .space(w.home))
    XCTAssertEqual(w.restarted.tabs, [])
  }

  // MARK: Undo

  func testUndoPutsEveryRowBackWhereItWas() throws {
    let w = try makeWorld()
    let before = w.source.sidebar
    var writes = 0
    let observation = w.source.observe { if case .structure(.today(w.work.space)) = $0 { writes += 1 } }
    defer { observation.cancel() }
    let ids = [w.work.today[0], w.work.today[1], w.work.pinned, w.work.split]
    let move = try XCTUnwrap(w.mover.move(ids, to: .space(w.home)))
    writes = 0
    let undone = try XCTUnwrap(w.mover.undo(move).again)
    XCTAssertEqual(w.source.sidebar, before)
    XCTAssertEqual(writes, 2, "neighbors go back in one write")
    w.mover.undo(undone)
    XCTAssertEqual(w.children(.today(w.home)), [w.work.today[0], w.work.today[1], w.work.split, w.homeToday])
    XCTAssertEqual(w.children(.pinned(w.home)), [w.homePinned, w.work.pinned])
  }

  /// Rows that did not stand together go back one by one; done again they are in the order of the first time.
  func testAMoveOfRowsApartIsDoneAgainInTheSameOrder() throws {
    let source = StubSidebar()
    let work = source.addSpace(title: "Work"), home = source.addSpace(title: "Home")
    let p = ["p0", "p1", "p2"].map { source.addTab(url: EngineWorld.url($0), title: $0, in: .pinned(work)) }
    let hp = source.addTab(url: EngineWorld.url("hp"), title: "HP", in: .pinned(home))
    let mover = SpacesMover(source: source) { [] }
    var move = try XCTUnwrap(mover.move([p[0], p[2]], to: .space(home)))
    for _ in 0..<3 {
      XCTAssertEqual(source.children(of: .pinned(home)), [hp, p[0], p[2]])
      move = try XCTUnwrap(mover.undo(move).again)
      XCTAssertEqual(source.children(of: .pinned(work)), p)
      XCTAssertEqual(source.children(of: .pinned(home)), [hp])
      move = try XCTUnwrap(mover.undo(move).again)
    }
  }

  /// The folder went to a Space with another profile: the row returns to the section it was in instead.
  func testUndoNeverTakesARowToAnotherProfile() throws {
    let source = StubSidebar()
    let old = source.addSpace(title: "Old"), new = source.addSpace(title: "New")
    let other = source.addSpace(title: "Other", profile: "other", theme: ToastView.plainTheme(.light))
    let folder = source.addFolder(title: "Trips", in: .today(old))
    let tab = source.addTab(url: EngineWorld.url("a"), title: "A", in: .folder(folder))
    let mover = SpacesMover(source: source) { [] }
    let move = try XCTUnwrap(mover.move([tab], to: .space(new)))
    source.moveNode(folder, to: .today(other), at: 0)
    XCTAssertNotNil(mover.undo(move).again)
    XCTAssertEqual(source.parent(of: tab), .today(old))

    let again = try XCTUnwrap(mover.move([tab], to: .space(new)))
    source.removeSpace(old)
    let undone = mover.undo(again)
    XCTAssertNil(undone.again)
    XCTAssertFalse(undone.wasRefused, "no place to go to is no refusal")
    XCTAssertEqual(source.parent(of: tab), .today(new))
  }

  func testUndoSaysWhenTheSidebarRefuses() throws {
    let source = StubSidebar()
    let old = source.addSpace(title: "Old"), new = source.addSpace(title: "New")
    let tab = source.addTab(url: EngineWorld.url("a"), title: "A", in: .today(old))
    let mover = SpacesMover(source: FailingSpaceSidebar(source, refuses: .today(old))) { [] }
    let undone = mover.undo(try XCTUnwrap(mover.move([tab], to: .space(new))))
    XCTAssertNil(undone.again)
    XCTAssertTrue(undone.wasRefused)
  }

  func testUndoOfAReorderInOneSpace() throws {
    let w = try makeWorld()
    let before = w.children(.today(w.work.space))
    for (from, to) in [(0, 4), (2, 0), (3, 1), (0, 2)] {
      let move = try XCTUnwrap(w.mover.move([before[from]], to: .at(.today(w.work.space), index: to)))
      XCTAssertNotEqual(w.children(.today(w.work.space)), before)
      w.mover.undo(move)
      XCTAssertEqual(w.children(.today(w.work.space)), before, "from \(from) to \(to)")
    }
  }

  /// Between the move and its undo one row was closed, one was moved on, and one got a new neighbor.
  func testUndoLeavesRowsAloneThatMovedOn() throws {
    let w = try makeWorld()
    let (a, b, c) = (w.work.today[0], w.work.today[1], w.work.today[2])
    let move = try XCTUnwrap(w.mover.move([a, b, c], to: .space(w.home)))
    w.source.removeNode(a)
    try w.source.moveNode(b, to: .pinned(w.home), at: 0)
    let new = try w.source.addTab(url: EngineWorld.url("n"), title: "New", in: .today(w.work.space), at: 0)
    w.mover.undo(move)
    XCTAssertEqual(w.source.parent(of: b), .pinned(w.home))
    XCTAssertEqual(w.children(.today(w.work.space)), [new, c, w.work.split])
  }

  func testUndoAfterTheFolderIsGoneUsesItsSection() throws {
    let w = try makeWorld()
    let folder = try w.source.addFolder(title: "Trips", in: .pinned(w.work.space), at: nil)
    try w.source.moveNode(w.work.today[0], to: .folder(folder), at: 0)
    let move = try XCTUnwrap(w.mover.move([w.work.today[0]], to: .space(w.home)))
    w.source.removeNode(folder)
    w.mover.undo(move)
    XCTAssertEqual(w.children(.pinned(w.work.space)), [w.work.pinned, w.work.today[0]])
  }

  func testUndoAfterTheSpaceIsGoneDoesNothing() throws {
    let source = StubSidebar()
    let old = source.addSpace(title: "Old"), new = source.addSpace(title: "New")
    let tab = source.addTab(url: EngineWorld.url("a"), title: "A", in: .today(old))
    let mover = SpacesMover(source: source) { [] }
    let move = try XCTUnwrap(mover.move([tab], to: .space(new)))
    source.removeSpace(old)
    XCTAssertNil(mover.undo(move).again)
    XCTAssertEqual(source.parent(of: tab), .today(new))
  }
}
