import AppKit
@testable import CoreBridge
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// Spaces as a section of the Library window (#635).
@MainActor
final class SpacesInLibraryTests: XCTestCase {
  private var engine: InMemoryEngine!
  private var settings: AppSettings!
  private var source: StubSidebar!
  private var library: LibraryWindowController?
  private var tab = NodeID()

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    engine = InMemoryEngine()
    settings = .ephemeral()
    source = StubSidebar()
    tab = source.addTab(url: URL(string: "https://a.example")!, title: "A", in: .today(source.addSpace(title: "Work")))
    source.addSpace(title: "Empty")
  }

  override func tearDown() async throws {
    library?.window?.close()
    library = nil
    engine = nil
    source = nil
  }

  private func make(board: Bool = true) -> LibraryWindowController {
    let section = board ? SpacesSectionController(source: source, mover: SpacesMover(source: source) { [] }) : nil
    let library = LibraryWindowController(model: DownloadsModel(engine: engine, settings: settings), settings: settings,
                                          spaces: section)
    self.library = library
    return library
  }

  private func rail(_ library: LibraryWindowController) -> [LibraryRailItem] {
    library.window?.contentView?.subviews.compactMap { $0 as? LibraryRailItem } ?? []
  }

  func testSpacesComesLastInTheRail() {
    XCTAssertEqual(rail(make()).map(\.section), [.downloads, .history, .spaces])
  }

  func testALibraryWithoutABoardLeavesItOut() {
    settings.libraryLastSection = .spaces
    let library = make(board: false)
    XCTAssertEqual(library.section, .downloads)
    library.show(section: .spaces)
    XCTAssertEqual(library.section, .downloads)
    XCTAssertEqual(rail(library).map(\.section), [.downloads, .history])
  }

  func testTheBoardIsMadeWithTheLibraryAndOnlyOnce() throws {
    var made = 0
    let center = try XCTUnwrap(DownloadsCenter(engine: engine, settings: settings, spaces: { [source] in
      made += 1
      return SpacesSectionController(source: source!, mover: SpacesMover(source: source!) { [] })
    }))
    center.faviconChanged(Data(), of: tab)
    center.setFavicons([tab: Data()])
    XCTAssertEqual(made, 0)
    center.showLibrary(section: .spaces)
    center.showLibrary(section: .downloads)
    XCTAssertEqual(made, 1)
    library = center.library
  }

  func testItOpensWithTheFocusOnItsRows() throws {
    let library = make(), section = try XCTUnwrap(library.spaces)
    library.show(section: .spaces)
    XCTAssertEqual(settings.libraryLastSection, .spaces)
    XCTAssertEqual(section.columns.count, 2)
    XCTAssertTrue(library.window?.firstResponder === section.columns[0].table)
    XCTAssertTrue(library.searchField.isHidden)
    XCTAssertFalse(section.view.isHidden || section.searchField.isHidden)
    library.focusSearch()
    XCTAssertTrue((library.window?.firstResponder as? NSTextView)?.delegate === section.searchField)
  }

  /// From a section where nothing has the focus, the first time and later: the rows take it. A rail item keeps it.
  func testSpacesTakesTheFocusWhenNothingHasIt() throws {
    let library = make(), section = try XCTUnwrap(library.spaces), window = try XCTUnwrap(library.window)
    library.show(section: .history)
    for _ in 0..<2 {
      XCTAssertTrue(window.firstResponder === window)
      rail(library)[2].performClick(nil)
      XCTAssertTrue(window.firstResponder === section.columns[0].table)
      rail(library)[1].performClick(nil)
    }
    window.makeFirstResponder(rail(library)[2])
    rail(library)[2].performClick(nil)
    XCTAssertTrue(window.firstResponder === rail(library)[2])
  }

  /// Asked for again while it shows, the board keeps its search; from another section it starts without one.
  func testShowingItAgainKeepsTheSearch() throws {
    let library = make(), section = try XCTUnwrap(library.spaces)
    library.show(section: .spaces)
    section.setSearchText("zzz")
    library.show(section: .spaces)
    XCTAssertEqual(section.searchField.stringValue, "zzz")
    library.select(.downloads)
    XCTAssertTrue(section.view.isHidden && section.searchField.isHidden)
    XCTAssertFalse(library.searchField.isHidden)
    library.select(.spaces)
    XCTAssertEqual(section.searchField.stringValue, "")
    XCTAssertEqual(section.columns[0].column.nodes, [tab])
  }

  func testEscapeClearsTheSearchThenCloses() throws {
    let library = make(), section = try XCTUnwrap(library.spaces)
    library.show(section: .spaces)
    section.setSearchText("zzz")
    library.cancelOperation(nil)
    XCTAssertEqual(section.searchField.stringValue, "")
    XCTAssertEqual(library.window?.isVisible, true)
    library.cancelOperation(nil)
    XCTAssertEqual(library.window?.isVisible, false)
  }

  func testTabGoesFromTheSearchToTheRailAndTheRows() throws {
    let library = make(), section = try XCTUnwrap(library.spaces)
    library.show(section: .spaces)
    XCTAssertTrue(section.searchField.nextKeyView === rail(library)[0])
    XCTAssertTrue(rail(library)[2].nextKeyView === section.columns[0].table)
    XCTAssertTrue(section.columns[0].table.nextKeyView === section.searchField)
  }

  /// The section a window set makes: it moves in the set's windows and shows a tab in one of them.
  func testTheWindowSetsBoardShowsATab() throws {
    var world = try EngineWorld.make()
    let home = world.sidebar.addSpace(title: "Home")
    let set = ShellWindowSet(engine: engine, sidebar: ModelSidebarSource(sidebar: world.sidebar, now: { .now }),
                             hostLookup: { [engine] in engine!.host(of: $0) })
    defer { set.closeAllForTesting() }
    let window = set.openWindow(opensFirstTab: false)
    window.activate(node: world.today[0])
    let section = set.makeSpacesSection()
    section.announce = { _ in }
    section.open(startsOver: true)
    section.move([world.today[0]], toSpace: home)
    XCTAssertEqual(window.currentSpace, home)
    section.open(world.today[1])
    XCTAssertEqual(window.currentNode, world.today[1])
  }

  /// "Show Tab" for a tab a window shows already: that window comes forward and the page stays in it. Another tab goes
  /// to the window used last.
  func testATabOnScreenIsShownInItsWindow() throws {
    let world = try EngineWorld.make()
    let set = ShellWindowSet(engine: engine, sidebar: ModelSidebarSource(sidebar: world.sidebar, now: { .now }),
                             hostLookup: { [engine] in engine!.host(of: $0) })
    defer { set.closeAllForTesting() }
    let shows = set.openWindow(opensFirstTab: false), last = set.openWindow(opensFirstTab: false)
    shows.activate(node: world.panes[0])
    last.activate(node: world.today[0])
    NotificationCenter.default.post(name: NSWindow.didBecomeMainNotification, object: last.window)
    XCTAssertTrue(set.primaryRegular === last)
    let tabs = engine.tabIDs, section = set.makeSpacesSection()
    section.open(world.split)
    XCTAssertEqual(shows.visibleNodes, Set(world.panes))
    XCTAssertEqual(last.currentNode, world.today[0])
    XCTAssertEqual(engine.tabIDs, tabs, "no page opened or closed")
    NotificationCenter.default.post(name: NSWindow.didBecomeMainNotification, object: last.window)
    section.open(world.today[1])
    XCTAssertEqual(last.currentNode, world.today[1])
    XCTAssertEqual(shows.visibleNodes, Set(world.panes))
  }
}
