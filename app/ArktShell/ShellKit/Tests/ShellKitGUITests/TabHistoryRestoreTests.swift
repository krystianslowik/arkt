import AppKit
@testable import CoreBridge
import EngineAPI
import EngineAPITestSupport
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
      XCTAssertTrue(run.keeper.addresses.isEmpty)
    }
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
