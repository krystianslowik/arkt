import AppKit
import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// BH-049: only recently used Favorites stay loaded. Loading more than the limit unloads the least recently used
/// ones: the page closes (so its playback stops with it, BH-053) and the Favorite row stays, unloaded.
@MainActor
final class FavoritesUnloadTests: XCTestCase {
  private static let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

  /// One Space "Work" with one Today tab and `favorites` Favorites.
  private struct World {
    var sidebar = SidebarModel.Sidebar()
    var space: UUID
    var today: UUID
    var favorites: [UUID]
  }

  @MainActor
  private final class Harness {
    let source: ModelSidebarSource
    let engine = InMemoryEngine()
    let controller: ShellWindowController

    init(_ sidebar: SidebarModel.Sidebar) {
      let source = ModelSidebarSource(sidebar: sidebar, now: { FavoritesUnloadTests.now })
      self.source = source
      controller = ShellWindowController(engine: engine, sidebar: source)
      controller.window?.setFrame(NSRect(x: 0, y: 0, width: 1200, height: 800), display: false)
      controller.window?.contentView?.layoutSubtreeIfNeeded()
    }

    func activate(_ node: UUID) { controller.activate(node: node) }
    func tab(of node: UUID) -> TabID? { controller.engineTab(of: node) }
    func loadedIndexes(_ nodes: [UUID]) -> [Int] { nodes.indices.filter { tab(of: nodes[$0]) != nil } }
    func favoritesChildren() -> [UUID] { source.children(of: .favorites(profile: "default")) }
  }

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  private static func makeWorld(favorites count: Int) throws -> World {
    var sidebar = SidebarModel.Sidebar()
    let space = sidebar.addSpace(title: "Work")
    let today = try sidebar.addTab(url: URL(string: "https://example.com/t")!, title: "T", in: .today(space))
    let favorites = try (0..<count).map {
      try sidebar.addTab(url: URL(string: "https://example.com/f\($0)")!, title: "F\($0)",
                         in: .favorites(profile: "default"))
    }
    return World(sidebar: sidebar, space: space, today: today, favorites: favorites)
  }

  /// Loading more Favorites than the limit unloads the least recently used; the rows stay (the page goes, not the
  /// Favorite, so its playback stops with the page, BH-053).
  func testLoadingBeyondTheLimitUnloadsTheLeastRecentlyUsedFavorites() throws {
    let limit = FavoritesUnloadPolicy.maximumLoadedFavorites
    let world = try Self.makeWorld(favorites: limit + 2)
    let harness = Harness(world.sidebar)
    for favorite in world.favorites { harness.activate(favorite) }
    for favorite in world.favorites.prefix(world.favorites.count - limit) {
      XCTAssertNil(harness.tab(of: favorite), "the least recently used Favorite unloads")
    }
    for favorite in world.favorites.suffix(limit) {
      XCTAssertNotNil(harness.tab(of: favorite))
    }
    XCTAssertEqual(harness.favoritesChildren(), world.favorites)
    harness.controller.close()
  }

  /// A page that records or has its video in its own window is not closed unasked (#117), nor is one whose hidden
  /// Peek records: the next oldest goes.
  func testAFavoriteInUseStaysLoadedAndTheNextOneUnloads() throws {
    let limit = FavoritesUnloadPolicy.maximumLoadedFavorites
    let world = try Self.makeWorld(favorites: limit + 2)
    let harness = Harness(world.sidebar)
    harness.activate(world.favorites[0])
    harness.engine.setMediaUse(try XCTUnwrap(harness.tab(of: world.favorites[0])), .microphone)
    harness.activate(world.favorites[1])
    let source = try XCTUnwrap(harness.tab(of: world.favorites[1]))
    harness.controller.peek.open(URL(string: "https://example.com/peek")!, from: source)
    harness.engine.setMediaUse(try XCTUnwrap(harness.controller.peek.session).tab, .camera)
    harness.activate(world.favorites[2])
    harness.engine.setPlayback(try XCTUnwrap(harness.tab(of: world.favorites[2])),
                               TabPlayback(state: .paused, pictureInPicture: .active))
    for favorite in world.favorites.dropFirst(3) { harness.activate(favorite) }
    let loaded = world.favorites.filter { harness.tab(of: $0) != nil }
    XCTAssertEqual(loaded, world.favorites.prefix(3) + world.favorites.suffix(limit - 3))
    harness.controller.close()
  }

  /// A page with open Developer Tools stays loaded (#996), docked, in their own window or on a hidden Peek: they would
  /// close with their console. The next oldest goes; once the tools are closed, the page is the oldest again.
  func testAFavoriteWithOpenDeveloperToolsStaysLoaded() throws {
    let limit = FavoritesUnloadPolicy.maximumLoadedFavorites
    let world = try Self.makeWorld(favorites: limit + 3)
    let harness = Harness(world.sidebar)
    harness.activate(world.favorites[0])
    let docked = try XCTUnwrap(harness.tab(of: world.favorites[0]))
    harness.engine.dockTools(of: docked, .right)
    harness.activate(world.favorites[1])
    harness.engine.moveToolsToOwnWindow(of: try XCTUnwrap(harness.tab(of: world.favorites[1])))
    harness.activate(world.favorites[2])
    let source = try XCTUnwrap(harness.tab(of: world.favorites[2]))
    harness.controller.peek.open(URL(string: "https://example.com/peek")!, from: source)
    harness.engine.moveToolsToOwnWindow(of: try XCTUnwrap(harness.controller.peek.session).tab)
    for favorite in world.favorites[3..<(limit + 2)] { harness.activate(favorite) }
    XCTAssertEqual(harness.loadedIndexes(world.favorites), Array(0...2) + Array(5..<(limit + 2)))

    harness.engine.undockTools(of: docked)
    harness.activate(world.favorites[limit + 2])
    XCTAssertEqual(harness.loadedIndexes(world.favorites), Array(1...2) + Array(5..<(limit + 3)))
    harness.controller.close()
  }

  /// A page that would ask before it closes (unsaved text), or whose hidden Peek would, is not asked: the question
  /// would come from a page the user does not see. The next oldest goes.
  func testAFavoriteThatWouldAskBeforeClosingIsNotAsked() throws {
    let limit = FavoritesUnloadPolicy.maximumLoadedFavorites
    let world = try Self.makeWorld(favorites: limit + 2)
    let harness = Harness(world.sidebar)
    harness.activate(world.favorites[0])
    let unsaved = try XCTUnwrap(harness.tab(of: world.favorites[0]))
    harness.engine.holdClose(unsaved)
    harness.activate(world.favorites[1])
    let source = try XCTUnwrap(harness.tab(of: world.favorites[1]))
    harness.controller.peek.open(URL(string: "https://example.com/peek")!, from: source)
    let peek = try XCTUnwrap(harness.controller.peek.session).tab
    harness.engine.holdClose(peek)
    for favorite in world.favorites.dropFirst(2) { harness.activate(favorite) }
    XCTAssertEqual(harness.loadedIndexes(world.favorites), Array(0...1) + Array(4..<(limit + 2)))
    for page in [unsaved, source, peek] {
      XCTAssertEqual(harness.engine.snapshot(of: page)?.isClosing, false, "the page is not asked")
    }
    harness.controller.close()
  }

  /// A page that only listens for its end is unloaded like any other.
  func testAFavoriteThatOnlyListensForItsEndIsUnloaded() throws {
    let limit = FavoritesUnloadPolicy.maximumLoadedFavorites
    let world = try Self.makeWorld(favorites: limit + 1)
    let harness = Harness(world.sidebar)
    harness.activate(world.favorites[0])
    let page = try XCTUnwrap(harness.tab(of: world.favorites[0]))
    harness.engine.listenForLeaving(page)
    for favorite in world.favorites.dropFirst() { harness.activate(favorite) }
    let end = Date(timeIntervalSinceNow: 5)
    while harness.engine.snapshot(of: page) != nil, Date() < end { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
    XCTAssertEqual(harness.loadedIndexes(world.favorites), Array(1...limit))
    harness.controller.close()
  }

  /// One that asks after all stays loaded, without a question.
  func testAFavoriteThatAsksAfterAllStays() throws {
    let limit = FavoritesUnloadPolicy.maximumLoadedFavorites
    let world = try Self.makeWorld(favorites: limit + 1)
    let harness = Harness(world.sidebar)
    harness.engine.reportsLeaveSiteDialogs = true
    harness.activate(world.favorites[0])
    let page = try XCTUnwrap(harness.tab(of: world.favorites[0]))
    harness.engine.listenForLeaving(page)
    harness.engine.onClientCall = { [weak engine = harness.engine] in
      if $0 == .closeTab(page, .honourUnloadHandlers) { engine?.holdClose(page) }
    }
    for favorite in world.favorites.dropFirst() { harness.activate(favorite) }
    XCTAssertEqual(harness.tab(of: world.favorites[0]), page)
    XCTAssertEqual(harness.engine.snapshot(of: page)?.isClosing, false)
    XCTAssertEqual(harness.engine.dialogAnswers.map(\.accepted), [false])
    XCTAssertNil(harness.controller.javaScriptDialogs.pending[page])
    XCTAssertTrue(harness.controller.quietCloses.isEmpty)
    harness.controller.close()
  }

  /// Re-activating a Favorite makes it the most recently used: the next eviction skips it.
  func testReactivatingRefreshesRecency() throws {
    let limit = FavoritesUnloadPolicy.maximumLoadedFavorites
    let world = try Self.makeWorld(favorites: limit + 1)
    let harness = Harness(world.sidebar)
    for favorite in world.favorites.prefix(limit) { harness.activate(favorite) }
    harness.activate(world.favorites[0])      // f0 is now the most recently used
    harness.activate(world.favorites[limit])  // the ninth load: one eviction past the limit
    XCTAssertNotNil(harness.tab(of: world.favorites[0]))
    XCTAssertNil(harness.tab(of: world.favorites[1]))
    harness.controller.close()
  }

  /// A loaded Favorite that moved to Pinned leaves the recency order: later evictions never close it.
  func testAFavoriteMovedToPinnedIsNeverUnloaded() throws {
    let limit = FavoritesUnloadPolicy.maximumLoadedFavorites
    let world = try Self.makeWorld(favorites: limit + 2)
    let harness = Harness(world.sidebar)
    harness.activate(world.favorites[0])
    try harness.source.moveNode(world.favorites[0], to: .pinned(world.space), at: 0)
    for favorite in world.favorites.dropFirst() { harness.activate(favorite) }
    XCTAssertNotNil(harness.tab(of: world.favorites[0]), "a Pinned tab is not a Favorite to unload")
    XCTAssertNil(harness.tab(of: world.favorites[1]), "the least recently used Favorite still unloads")
    harness.controller.close()
  }

  /// Pinned and Today tabs are never unloaded by the Favorites limit.
  func testTodayTabsStayLoaded() throws {
    let world = try Self.makeWorld(favorites: FavoritesUnloadPolicy.maximumLoadedFavorites + 1)
    let harness = Harness(world.sidebar)
    harness.activate(world.today)
    for favorite in world.favorites { harness.activate(favorite) }
    XCTAssertNotNil(harness.tab(of: world.today))
    harness.controller.close()
  }
}
