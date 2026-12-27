import AppKit
@testable import CoreBridge
import EngineAPI
@testable import EngineAPITestSupport
import SidebarModel
import Synchronization
import XCTest
@_spi(Smoke) @testable import ShellUI

/// #612: a tab's back and forward list is saved while it is used and comes back after a restart. InMemoryEngine, one
/// engine per run of the app; no wall-clock waits.
@MainActor
final class TabHistoryRestoreTests: XCTestCase {
  private final class Store: TabHistorySaving {
    let lists = Mutex<[SidebarModel.NodeID: SavedTabHistory]>([:])
    func save(_ changes: [SidebarModel.NodeID: SavedTabHistory?]) async throws {
      lists.withLock { lists in for (node, list) in changes { lists[node] = list } }
    }
  }

  /// One run of the app over the stored sidebar and lists.
  private struct Run {
    let set: ShellWindowSet
    let source: ModelSidebarSource
    let engine: InMemoryEngine
    let keeper: TabHistoryKeeper
  }

  private var sets: [ShellWindowSet] = []
  private let store = Store()

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  override func tearDown() async throws {
    for set in sets { for controller in set.controllers { controller.close() } }
    for set in sets { set.closeAllForTesting() }
    sets = []
  }

  private func launch(_ sidebar: SidebarModel.Sidebar, engine: InMemoryEngine = InMemoryEngine()) -> Run {
    let source = ModelSidebarSource(sidebar: sidebar, now: { EngineWorld.now })
    let keeper = TabHistoryKeeper(lists: store.lists.withLock { $0 }, saving: store, sidebar: { source.sidebar })
    source.onDidChange = { _ in keeper.sidebarChanged() }
    let set = ShellWindowSet(engine: engine, sidebar: source, hostLookup: { [engine] in engine.host(of: $0) })
    engine.windowHostProvider = { [weak set] request in
      guard let set else { preconditionFailure("the set outlives the test") }
      return set.host(for: request)
    }
    set.configure = { $0.tabHistories = keeper }
    set.littleArktReduceMotion = { true }
    keeper.openPages = { [weak set] in set?.openPages(of: EngineProfileID($0)) ?? [] }
    if let history = engine.browsingHistory { keeper.follow(history) }
    sets.append(set)
    return Run(set: set, source: source, engine: engine, keeper: keeper)
  }

  private func page(_ name: String) -> URL { EngineWorld.url(name) }

  /// Opens `node`, then visits `pages` in its tab.
  private func visit(_ pages: [String], in node: ShellUI.NodeID, _ window: ShellWindowController,
                     _ engine: InMemoryEngine) throws -> TabID {
    window.activate(node: node)
    let tab = try XCTUnwrap(window.engineTab(of: node))
    for name in pages { engine.navigate(tab, to: page(name)) }
    return tab
  }

  private func sidebar(pinned: Bool = false) throws -> (SidebarModel.Sidebar, SidebarModel.NodeID) {
    var sidebar = SidebarModel.Sidebar()
    let work = sidebar.addSpace(title: "Work")
    let node = try sidebar.addTab(url: page("a"), title: "A", in: pinned ? .pinned(work) : .today(work))
    return (sidebar, node)
  }

  func testBackAndForwardComeBackAfterARestart() throws {
    let (stored, node) = try sidebar()
    let first = launch(stored)
    let window = first.set.openWindow(opensFirstTab: false)
    let tab = try visit(["b", "c", "d"], in: node, window, first.engine)
    first.engine.goBack(tab)
    XCTAssertTrue(first.keeper.flushBlocking(atMost: nil))

    let second = launch(first.source.sidebar)
    let reopened = second.set.openWindow(opensFirstTab: false)
    XCTAssertTrue(second.engine.tabIDs.isEmpty, "a row that is not shown opens no page")
    reopened.activate(node: node)
    let restored = try XCTUnwrap(reopened.engineTab(of: node))
    XCTAssertEqual(second.engine.snapshot(of: restored)?.url, page("c"))
    let history = try XCTUnwrap(reopened.rootView.card.toolbar.historyProvider?())
    XCTAssertEqual(history.back.map(\.url), [page("b"), page("a")])
    XCTAssertEqual(history.forward.map(\.url), [page("d")])
    second.engine.goBack(restored)
    XCTAssertEqual(second.engine.snapshot(of: restored)?.url, page("b"))
  }

  /// "Home" uses Default, "Office" the profile Work (#101).
  private func twoProfiles() throws -> (SidebarModel.Sidebar, home: UUID, office: UUID, EngineProfileID) {
    var sidebar = SidebarModel.Sidebar()
    let work = try sidebar.addProfile(name: "Work")
    let home = sidebar.addSpace(title: "Home"), office = sidebar.addSpace(title: "Office", profile: work)
    return (sidebar, home, office, EngineProfileID(work))
  }

  /// The list opens in the engine window of the row's profile, with that one's sign-ins, not in Default's (#101).
  func testASavedListOpensInTheProfileOfItsRow() throws {
    let (spaces, home, office, work) = try twoProfiles()
    var stored = spaces
    let front = try stored.addTab(url: page("home"), title: "Home", in: .today(home))
    let node = try stored.addTab(url: page("a"), title: "A", in: .today(office))
    let first = launch(stored)
    first.engine.openProfiles.insert(work)
    _ = try visit(["b"], in: node, first.set.openWindow(opensFirstTab: false), first.engine)
    XCTAssertTrue(first.keeper.flushBlocking(atMost: nil))

    let second = launch(first.source.sidebar)
    second.engine.openProfiles.insert(work)
    let window = second.set.openWindow(opensFirstTab: false)
    window.activate(node: front)
    window.activate(node: node)
    let tab = try XCTUnwrap(window.engineTab(of: node))
    XCTAssertEqual(second.engine.history(of: tab)?.back.map(\.url), [page("a")])
    XCTAssertEqual(second.engine.profile(of: try XCTUnwrap(second.engine.snapshot(of: tab)?.window)), work)
  }

  /// A row that goes to another profile takes its address along, not its list (#101).
  func testARowThatChangesItsProfileOpensWithoutItsList() throws {
    let (spaces, home, office, work) = try twoProfiles()
    var stored = spaces
    let node = try stored.addTab(url: page("a"), title: "A", in: .today(home))
    let run = launch(stored)
    run.engine.openProfiles.insert(work)
    let window = run.set.openWindow(opensFirstTab: false)
    _ = try visit(["b"], in: node, window, run.engine)
    XCTAssertTrue(run.set.profileMover.exchange([node]) {
      (try? run.source.moveNode(node, to: .today(office), at: 0)) != nil
    })
    let tab = try XCTUnwrap(window.engineTab(of: node))
    XCTAssertEqual(run.engine.snapshot(of: tab)?.url, page("b"))
    XCTAssertEqual(run.engine.history(of: tab)?.back.map(\.url), [])
    XCTAssertEqual(run.engine.profile(of: try XCTUnwrap(run.engine.snapshot(of: tab)?.window)), work)
    XCTAssertTrue(run.keeper.flushBlocking(atMost: nil))
    XCTAssertEqual(store.lists.withLock { $0[node]?.entries.map(\.url) } ?? [page("b")], [page("b")])
  }

  /// The row is in Work already and its old page still in Default: that page's list is not saved for Work.
  func testThePageARowLeftBehindSavesNoList() throws {
    let (spaces, home, office, work) = try twoProfiles()
    var stored = spaces
    let node = try stored.addTab(url: page("a"), title: "A", in: .today(home))
    let run = launch(stored)
    run.engine.openProfiles.insert(work)
    let window = run.set.openWindow(opensFirstTab: false)
    _ = try visit(["b"], in: node, window, run.engine)
    let old = try XCTUnwrap(window.engineTab(of: node))
    try run.source.moveNode(node, to: .today(office), at: 0)
    run.engine.navigate(old, to: page("c"))
    XCTAssertTrue(run.keeper.flushBlocking(atMost: nil))
    XCTAssertNil(store.lists.withLock { $0[node] })
  }

  /// A row that is not opened in the next run keeps its list for the one after.
  func testARowThatWasNotOpenedKeepsItsList() throws {
    let (stored, node) = try sidebar()
    let first = launch(stored)
    _ = try visit(["b"], in: node, first.set.openWindow(opensFirstTab: false), first.engine)
    XCTAssertTrue(first.keeper.flushBlocking(atMost: nil))
    let second = launch(first.source.sidebar)
    _ = second.set.openWindow(opensFirstTab: false)
    XCTAssertTrue(second.keeper.flushBlocking(atMost: nil))
    XCTAssertEqual(store.lists.withLock { $0[node]?.entries.map(\.url) }, [page("a"), page("b")])
  }

  /// A pinned tab opens at its pinned page, as before #612; where it was left is one Forward away.
  func testAPinnedTabOpensAtItsPinnedPage() throws {
    let (stored, node) = try sidebar(pinned: true)
    let first = launch(stored)
    _ = try visit(["b"], in: node, first.set.openWindow(opensFirstTab: false), first.engine)
    XCTAssertTrue(first.keeper.flushBlocking(atMost: nil))
    let second = launch(first.source.sidebar)
    let window = second.set.openWindow(opensFirstTab: false)
    window.activate(node: node)
    let tab = try XCTUnwrap(window.engineTab(of: node))
    XCTAssertEqual(second.engine.snapshot(of: tab)?.url, page("a"))
    XCTAssertEqual(second.engine.history(of: tab)?.forward.map(\.url), [page("b")])
  }

  /// The pages close with their window, and their rows open with their lists in the next one.
  func testClosingTheWindowKeepsTheLists() throws {
    let (stored, node) = try sidebar()
    let run = launch(stored)
    let window = run.set.openWindow(opensFirstTab: false)
    _ = try visit(["b"], in: node, window, run.engine)
    run.engine.closeWindow(try XCTUnwrap(window.engineWindow))
    XCTAssertNil(window.engineTab(of: node))
    let next = run.set.openWindow(opensFirstTab: false)
    next.activate(node: node)
    let tab = try XCTUnwrap(next.engineTab(of: node))
    XCTAssertEqual(run.engine.history(of: tab)?.back.map(\.url), [page("a")])
  }

  /// Cmd-W on a pinned tab keeps the row; it opens anew, without a list. Reopen Closed Tab brings page and list back.
  func testClosingAPinnedTabDeletesItsListAndReopeningBringsItBack() throws {
    let (stored, node) = try sidebar(pinned: true)
    let run = launch(stored)
    let window = run.set.openWindow(opensFirstTab: false)
    let tab = try visit(["b"], in: node, window, run.engine)
    XCTAssertTrue(run.keeper.flushBlocking(atMost: nil))
    window.rememberClose(of: node, pages: [node], archived: false)
    run.engine.closeTab(tab, mode: .skipUnloadHandlers)
    XCTAssertTrue(run.keeper.flushBlocking(atMost: nil))
    XCTAssertNil(store.lists.withLock { $0[node] })
    XCTAssertTrue(window.reopenClosed())
    XCTAssertTrue(run.keeper.flushBlocking(atMost: nil))
    XCTAssertEqual(store.lists.withLock { $0[node]?.entries.map(\.url) }, [page("a"), page("b")])
  }

  func testPrivateWindowsSaveNothing() throws {
    for incognito in [true, false] {
      let run = launch(try sidebar().0)
      let window = run.set.openWindow(opensFirstTab: false)
      if incognito { window.makeIncognito() } else { window.makeBlank() }
      window.openPrivately(page("secret"), inNewPage: true)
      let tab = try XCTUnwrap(window.currentTab)
      run.engine.navigate(tab, to: page("secret-2"))
      XCTAssertEqual(run.engine.history(of: tab)?.back.map(\.url), [page("secret")])
      XCTAssertFalse(run.keeper.needsFlush)
      XCTAssertTrue(run.keeper.addresses().isEmpty)
    }
  }

  private func delete(_ name: String, _ run: Run) async throws {
    let history = ListForgettingHistory(run.engine.pageHistory, keeper: run.keeper)
    let visits = try await history.visits(matching: BrowsingHistoryQuery(text: name), after: nil, limit: 10).visits
    XCTAssertFalse(visits.isEmpty, "\(name) was visited")
    try await history.delete(visits, source: .all)
  }

  private func historyEngine() -> InMemoryEngine {
    let engine = InMemoryEngine()
    engine.offersBrowsingHistory = true
    return engine
  }

  /// A page deleted from History while it is on screen: closing and reopening its tab is no visit to it.
  func testReopeningATabDoesNotSaveADeletedPageAgain() async throws {
    let (stored, node) = try sidebar(pinned: true)
    let run = launch(stored, engine: historyEngine())
    let window = run.set.openWindow(opensFirstTab: false)
    let tab = try visit(["b", "gone"], in: node, window, run.engine)
    try await delete("gone", run)
    window.rememberClose(of: node, pages: [node], archived: false)
    run.engine.closeTab(tab, mode: .skipUnloadHandlers)
    XCTAssertTrue(window.reopenClosed())
    XCTAssertTrue(run.keeper.flushBlocking(atMost: nil))
    XCTAssertEqual(store.lists.withLock { $0[node]?.entries.map(\.url) }, [page("a"), page("b")])
  }

  /// A Little Arkt page has no row and no list. Moved to the sidebar, its earlier pages come along, not a deleted one.
  func testALittleArktPageSavesItsListOnceItHasARow() async throws {
    let run = launch(try sidebar().0, engine: historyEngine())
    let window = run.set.openWindow(opensFirstTab: false)
    let little = run.set.openLittleArkt(url: page("first"))
    let tab = try XCTUnwrap(little.engineWindow.flatMap { run.engine.activeTab(in: $0) })
    for name in ["gone", "last"] { run.engine.navigate(tab, to: page(name)) }
    XCTAssertFalse(run.keeper.needsFlush, "nothing is saved for it")
    try await delete("gone", run)

    let space = try XCTUnwrap(window.currentSpace)
    let node = try run.source.addTab(url: page("last"), title: "Last", in: .today(space), at: 0)
    _ = window.adoptHandedOffTab(tab, for: node)
    XCTAssertTrue(run.keeper.flushBlocking(atMost: nil))
    XCTAssertEqual(store.lists.withLock { $0[node]?.entries.map(\.url) }, [page("first"), page("last")])
  }

  /// The same for a Peek, which is a tab of the window without a row.
  func testAPeekSavesNothingWhileItHasNoRow() throws {
    let (stored, node) = try sidebar()
    let run = launch(stored)
    let window = run.set.openWindow(opensFirstTab: false)
    window.peek.reduceMotion = { true }
    let source = try visit([], in: node, window, run.engine)
    window.peek.open(page("peeked"), from: source)
    let peek = try XCTUnwrap(window.peek.session?.tab)
    run.engine.navigate(peek, to: page("peeked-2"))
    XCTAssertFalse(run.keeper.needsFlush)
    XCTAssertTrue(run.keeper.addresses().isSuperset(of: [page("peeked"), page("peeked-2")]), "a deletion reaches them")
  }

  func testATabKeepsItsListInAnotherWindow() throws {
    let (stored, node) = try sidebar()
    let run = launch(stored)
    let first = run.set.openWindow(opensFirstTab: false)
    let tab = try visit(["b"], in: node, first, run.engine)
    let second = run.set.openWindow(opensFirstTab: false)
    second.activate(node: node)
    XCTAssertEqual(second.engineTab(of: node), tab, "the page moved")
    run.engine.navigate(tab, to: page("c"))
    XCTAssertTrue(run.keeper.flushBlocking(atMost: nil))
    XCTAssertEqual(store.lists.withLock { $0[node]?.entries.map(\.url) }, [page("a"), page("b"), page("c")])
  }

  /// An engine that refuses the list opens the page as before.
  func testARefusedListOpensThePage() throws {
    let (stored, node) = try sidebar()
    store.lists.withLock {
      $0[node] = SavedTabHistory(entries: [.init(url: page("a")), .init(url: page("b"))], current: 0, changed: .now)
    }
    let engine = InMemoryEngine()
    engine.restoresTabHistory = false
    let run = launch(stored, engine: engine)
    let window = run.set.openWindow(opensFirstTab: false)
    window.activate(node: node)
    let tab = try XCTUnwrap(window.engineTab(of: node))
    XCTAssertEqual(engine.snapshot(of: tab)?.url, page("a"))
    XCTAssertEqual(engine.tabIDs, [tab])
  }
}
