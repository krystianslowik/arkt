import AppKit
@testable import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// A sheet that is up when another page comes to the front (#1046). A sheet keeps the user from the window, not the
/// engine: an extension can activate or open a tab, and a page can close itself or open another. The sheet then starts
/// below the rows of the pages that show now, without a resize. Every change here comes from the engine.
@MainActor
final class SheetPageChangeTests: XCTestCase {
  private var engine: InMemoryEngine!
  private var controller: ShellWindowController!
  private var window: NSWindow!
  /// Two Today tabs and a pinned one, a tab in a second Space, and the panes of two stacked splits, one of
  /// them pinned.
  private var first: NodeID!, second: NodeID!, pinned: NodeID!, elsewhere: NodeID!
  private var panes: [NodeID] = [], pinnedPanes: [NodeID] = []
  private var source: ModelSidebarSource!

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    var sidebar = SidebarModel.Sidebar()
    let work = sidebar.addSpace(title: "Work"), home = sidebar.addSpace(title: "Home")
    func add(_ name: String, in section: SidebarModel.Location) throws -> NodeID {
      try sidebar.addTab(url: XCTUnwrap(URL(string: "https://example.com/\(name)")), title: name, in: section)
    }
    first = try add("first", in: .today(work))
    second = try add("second", in: .today(work))
    pinned = try add("pinned", in: .pinned(work))
    elsewhere = try add("elsewhere", in: .today(home))
    let split = try sidebar.addSplit(orientation: .vertical, widthFactors: [0.5, 0.5], in: .today(work))
    panes = try ["top", "bottom"].map { try add($0, in: .split(split)) }
    let kept = try sidebar.addSplit(orientation: .vertical, widthFactors: [0.5, 0.5], in: .pinned(work))
    pinnedPanes = try ["kept-top", "kept-bottom"].map { try add($0, in: .split(kept)) }
    engine = InMemoryEngine()
    source = ModelSidebarSource(sidebar: sidebar, now: { .now })
    controller = ShellWindowController(engine: engine, sidebar: source)
    window = try XCTUnwrap(controller.window)
    window.setFrame(NSRect(x: 100, y: 100, width: 1200, height: 800), display: false)
    controller.showWindow(nil)
    controller.infobarStrips.reduceMotion = { true }
    controller.peek.reduceMotion = { true }
    controller.peek.animator.drivesDisplayLink = false
    controller.peek.scheduleClosedToast = { _, _ in }
  }

  // XCTest keeps each test case object until the run ends: release the windows too, not only hide them (#805).
  override func tearDown() async throws {
    controller.close()
    controller = nil
    source = nil
    window = nil
    engine = nil
  }

  // MARK: Another tab or Space

  func testASheetMovesBelowTheRowsOfTheTabTheEngineActivatesAndBack() throws {
    let back = try show(first), front = try show(second)
    raise(3, in: front)
    engine.engineActivate(back)
    let sheet = try beginTallSheet(over: back)
    defer { end(sheet) }
    let begun = sheet.frame

    engine.engineActivate(front)
    try assertBelowRows(of: front, sheet)
    XCTAssertEqual(sheet.frame.size, begun.size, "it moves, it does not resize")

    engine.engineActivate(back)
    XCTAssertEqual(sheet.frame, begun, "back where it began: that tab has no rows")
  }

  func testASheetFollowsTheTabTheEngineActivatesInAnotherSpace() throws {
    let front = try show(elsewhere)
    raise(3, in: front)
    let back = try show(first)
    let sheet = try beginTallSheet(over: back)
    defer { end(sheet) }

    engine.engineActivate(front)

    XCTAssertEqual(controller.currentTab, front, "fixture: the other Space's tab shows")
    try assertBelowRows(of: front, sheet)
  }

  /// A split whose top pane has the rows, brought up by the engine activating its lower pane.
  func testASheetFollowsASplitTheEngineBringsUp() throws {
    _ = try show(panes[1])
    let top = try tab(of: panes[0]), bottom = try tab(of: panes[1])
    raise(3, in: top)
    let back = try show(first)
    let sheet = try beginTallSheet(over: back)
    defer { end(sheet) }

    engine.engineActivate(bottom)

    XCTAssertEqual(controller.currentTab, bottom, "fixture: the split shows")
    try assertBelowRows(of: top, sheet)
  }

  /// The page with the rows closes itself: its rows go first (contract rule 21), so the sheet goes back up (#951).
  func testASheetGoesBackUpWhenThePageWithTheRowsClosesItself() throws {
    let tab = try show(first)
    raise(3, in: tab)
    let sheet = try beginTallSheet(over: tab)
    defer { end(sheet) }
    let below = sheet.frame

    engine.engineCloseTab(tab)

    XCTAssertNotEqual(controller.currentTab, tab, "fixture: gone")
    XCTAssertGreaterThan(sheet.frame.maxY, below.maxY + 0.5)
    assertSettled(sheet)
  }

  /// The top pane's page closes itself and its row is archived: the lower page takes the whole card, and the sheet goes
  /// below its rows, not by way of the lower pane.
  func testASheetFollowsTheLowerPaneWhenTheTopOneClosesItself() throws {
    controller.onArchive = { [unowned self] ids in _ = source.archive(ids, reason: .manual, at: .now) }
    _ = try show(panes[1])
    let top = try tab(of: panes[0]), bottom = try tab(of: panes[1])
    raise(3, in: bottom)
    let sheet = try beginTallSheet(over: top)
    defer { end(sheet) }

    let moves = try moves(of: sheet) {
      engine.engineCloseTab(top)
      waitUntil("the lower page is alone") { self.controller.splitState.split == nil }
    }

    XCTAssertEqual(controller.currentTab, bottom, "fixture")
    try assertBelowRows(of: bottom, sheet)
    XCTAssertEqual(moves, 1)
  }

  /// A Pinned split keeps an empty pane for the page that closed: the sheet stays at the top, over that pane.
  func testASheetStaysUpWhenTheTopPaneOfAPinnedSplitIsLeftEmpty() throws {
    _ = try show(pinnedPanes[1])
    let top = try tab(of: pinnedPanes[0])
    raise(3, in: try tab(of: pinnedPanes[1]))
    let sheet = try beginTallSheet(over: top)
    defer { end(sheet) }

    XCTAssertEqual(try moves(of: sheet) { engine.engineCloseTab(top) }, 0)

    XCTAssertTrue(controller.rootView.showsSplit, "fixture: the split stays, with an empty pane")
    assertSettled(sheet)
  }

  // MARK: A Peek

  /// A page opens a link in a new tab, which becomes a Peek of the pinned tab; then the Peek's page closes itself.
  func testASheetFollowsAPeekThatAPageOpensAndThatClosesItself() throws {
    let source = try show(pinned)
    // Its centered top is above the Peek's page, and it fits below that page's top.
    let sheet = beginSheet(height: try pageTop(of: source) - 60)
    defer { end(sheet) }
    let begun = sheet.frame

    let opened = try openFromPage(source)
    XCTAssertLessThan(try pageTop(of: opened), window.convertFromScreen(begun).maxY - 0.5, "fixture: it starts lower")
    try assertTop(sheet, at: try pageTop(of: opened), "at the top of the Peek's page")

    engine.engineCloseTab(opened)
    XCTAssertNil(controller.peek.session, "fixture: gone")
    XCTAssertEqual(sheet.frame, begun)
  }

  /// The page opens another link while its Peek is up: the new Peek takes its place, and the sheet, right for both,
  /// does not move up for the page behind in between.
  func testASheetStaysWhenOnePeekReplacesAnother() throws {
    let source = try show(pinned)
    let height = try pageTop(of: source) - 60
    let peek = try openPeek(over: source)
    let sheet = beginSheet(height: height)
    defer { end(sheet) }
    try assertTop(sheet, at: try pageTop(of: peek), "at the top of the Peek's page")

    let moves = try moves(of: sheet) {
      let next = try openFromPage(source)
      XCTAssertNotEqual(next, peek, "fixture")
    }

    XCTAssertEqual(moves, 0)
    assertSettled(sheet)
  }

  /// A Peek the shell opens itself, or brings back with Reopen.
  func testASheetFollowsAPeekTheShellOpens() throws {
    let source = try show(first)
    let sheet = beginSheet(height: try pageTop(of: source) - 60)
    defer { end(sheet) }

    let peek = try openPeek(over: source)

    try assertTop(sheet, at: try pageTop(of: peek), "at the top of the Peek's page")
  }

  /// A Peek hidden with its source comes back when the engine activates the source.
  func testASheetFollowsAPeekThatComesBackWithItsTab() throws {
    let source = try show(first)
    let peek = try openPeek(over: source)
    raise(3, in: peek)
    let back = try show(second)
    XCTAssertNil(controller.peek.session, "fixture: hidden")
    let sheet = try beginTallSheet(over: back)
    defer { end(sheet) }
    let begun = sheet.frame

    engine.engineActivate(source)
    XCTAssertEqual(controller.peek.session?.tab, peek, "fixture: back")
    try assertBelowRows(of: peek, sheet)

    engine.engineActivate(back)
    XCTAssertEqual(sheet.frame, begun, "hidden again")
  }

  /// The Peek is on its way to a tab when the sheet begins (an extension's dialog, the page's file chooser).
  func testASheetBegunWhileAPeekExpandsEndsBelowTheNewTabsRows() throws {
    let source = try show(first)
    let peek = try openPeek(over: source)
    raise(3, in: peek)
    controller.peek.openAsTab()
    XCTAssertEqual(controller.peek.session?.phase, .expanding, "fixture: on its way")
    let sheet = try beginTallSheet(over: source)
    defer { end(sheet) }

    controller.peek.animator.settleNow()

    XCTAssertEqual(controller.currentTab, peek, "fixture: a tab now")
    try assertBelowRows(of: peek, sheet)
  }

  /// A sheet that is up while the Peek becomes a tab, or a pane next to its source, goes from the Peek's rows to the
  /// new page's, not by way of the page behind.
  func testASheetMovesOnceWhenAPeekBecomesATabOrAPane() throws {
    let source = try show(first)
    for (name, commit) in [("a tab", { $0.openAsTab() }), ("a pane", { $0.addToSplitView() })]
      as [(String, (PeekController) -> Void)] {
      _ = try show(first)
      let peek = try openPeek(over: source)
      raise(3, in: peek)
      let sheet = try beginTallSheet(over: source)
      defer { end(sheet) }
      try assertBelowRows(of: peek, sheet)

      let moves = try moves(of: sheet) {
        commit(controller.peek)
        XCTAssertEqual(controller.peek.session?.phase, .expanding, "fixture: \(name), on its way")
        controller.peek.animator.settleNow()
      }

      XCTAssertEqual(controller.currentTab, peek, "fixture: \(name) now")
      XCTAssertEqual(moves, 1, name)
      try assertBelowRows(of: peek, sheet)
    }
    XCTAssertTrue(controller.rootView.showsSplit, "fixture: the second one is a pane")
  }

  /// The same for a Peek on its way out: the sheet begins without its rows and stays.
  func testASheetBegunWhileAPeekClosesStaysWhenItIsGone() throws {
    let source = try show(first)
    let peek = try openPeek(over: source)
    raise(3, in: peek)
    controller.peek.close(.keyboard)
    XCTAssertTrue(controller.peek.isClosing, "fixture: on its way out")
    let sheet = try beginTallSheet(over: source)
    defer { end(sheet) }
    let begun = sheet.frame

    controller.peek.animator.settleNow()

    XCTAssertNil(controller.peek.session, "fixture: gone")
    XCTAssertEqual(sheet.frame, begun)
  }

  // MARK: A sheet that already sits right

  func testAShortSheetDoesNotMoveWhenAnotherTabComesUp() throws {
    let back = try show(first), front = try show(second)
    raise(3, in: front)
    engine.engineActivate(back)
    let sheet = beginSheet(height: 100)
    defer { end(sheet) }

    XCTAssertEqual(try moves(of: sheet) { engine.engineActivate(front) }, 0, "it never left its place")

    XCTAssertEqual(controller.currentTab, front, "fixture")
  }

  func testATallSheetDoesNotMoveBetweenTabsWithTheSameRows() throws {
    let back = try show(first), front = try show(second)
    raise(3, in: front)
    raise(3, in: back)
    engine.engineActivate(back)
    let sheet = try beginTallSheet(over: back)
    defer { end(sheet) }
    try assertBelowRows(of: back, sheet)

    XCTAssertEqual(try moves(of: sheet) { engine.engineActivate(front) }, 0)

    try assertBelowRows(of: front, sheet)
  }

  /// A tab switch that brings back a Peek changes the pages twice, and the sheet moves once.
  func testASheetMovesOnceForATabThatBringsItsPeekBack() throws {
    let source = try show(first)
    raise(3, in: try openPeek(over: source))
    let back = try show(second)
    let sheet = try beginTallSheet(over: back)
    defer { end(sheet) }

    XCTAssertEqual(try moves(of: sheet) { engine.engineActivate(source) }, 1)
  }

  func testASheetTooTallForTheNewRowsStaysInsideTheWindow() throws {
    let back = try show(first), front = try show(second)
    raise(3, in: front)
    engine.engineActivate(back)
    let sheet = beginSheet(height: try pageTop(of: back) - 3 * InfobarMetrics.rowHeight + 60)
    defer { end(sheet) }

    engine.engineActivate(front)

    XCTAssertEqual(sheet.frame.minY, window.frame.minY, accuracy: 0.5, "as low as it can while it fits")
  }

  // MARK: Helpers

  /// Shows `node` and returns its tab, laid out.
  private func show(_ node: NodeID) throws -> TabID {
    controller.activate(node: node)
    window.contentView?.layoutSubtreeIfNeeded()
    let tab = try XCTUnwrap(controller.engineTab(of: node))
    XCTAssertEqual(controller.currentTab, tab, "fixture: the tab shows")
    return tab
  }

  private func tab(of node: NodeID) throws -> TabID { try XCTUnwrap(controller.engineTab(of: node)) }

  private func raise(_ rows: Int, in tab: TabID) {
    for index in 0..<rows { engine.raiseInfobar(in: tab, message: "Row \(index + 1)") }
  }

  /// The page of `source` opens a link in a new tab, and that tab becomes the Peek.
  private func openFromPage(_ source: TabID) throws -> TabID {
    let opened = engine.engineCreateTab(url: URL(string: "https://example.org/opened"),
                                        in: try XCTUnwrap(controller.engineWindow), opener: source)
    engine.engineActivate(opened)
    waitUntil("the Peek took the page") { self.controller.peek.session?.tab == opened }
    return opened
  }

  /// How often `sheet` changed its place during `change`.
  private func moves(of sheet: NSWindow, during change: () throws -> Void) rethrows -> Int {
    var places = [sheet.frame]
    let observation = sheet.observe(\.frame) { sheet, _ in
      MainActor.assumeIsolated { if places.last != sheet.frame { places.append(sheet.frame) } }
    }
    defer { observation.invalidate() }
    try change()
    if places.last != sheet.frame { places.append(sheet.frame) }
    return places.count - 1
  }

  private func openPeek(over source: TabID) throws -> TabID {
    controller.peek.open(try XCTUnwrap(URL(string: "https://example.org/peeked")), from: source)
    window.contentView?.layoutSubtreeIfNeeded()
    controller.peek.animator.settleNow()
    let session = try XCTUnwrap(controller.peek.session, "fixture: the Peek is open")
    XCTAssertEqual(session.phase, .open, "fixture")
    return session.tab
  }

  /// The top of `tab`'s page in the window's coordinates.
  private func pageTop(of tab: TabID) throws -> CGFloat {
    let page = try XCTUnwrap(engine.contentView(for: tab))
    XCTAssertTrue(page.window === window, "fixture: the page is on screen")
    return page.convert(page.bounds, to: nil).maxY
  }

  private func beginSheet(height: CGFloat) -> NSWindow {
    let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: height), styleMask: [.titled],
                         backing: .buffered, defer: true)
    sheet.isReleasedWhenClosed = false
    window.beginSheet(sheet)
    return sheet
  }

  /// Tall enough to reach 3 rows of a Peek when it is centered, and low enough to fit below them.
  private func beginTallSheet(over tab: TabID) throws -> NSWindow {
    beginSheet(height: try pageTop(of: tab) - 3 * InfobarMetrics.rowHeight - 60)
  }

  /// The sheet's top at the bottom of `tab`'s 3 rows, and where AppKit puts it when it is asked once more.
  private func assertBelowRows(of tab: TabID, _ sheet: NSWindow, file: StaticString = #filePath,
                               line: UInt = #line) throws {
    let strip = try XCTUnwrap(controller.infobarStrips.strip(for: tab), "fixture: the rows show", file: file, line: line)
    XCTAssertEqual(sheet.frame.maxY, strip.panel.frame.minY, accuracy: 0.5, "the sheet's top at the rows' bottom",
                   file: file, line: line)
    try assertTop(sheet, at: try pageTop(of: tab) - 3 * InfobarMetrics.rowHeight, "below the page's rows", file: file,
                  line: line)
  }

  private func assertTop(_ sheet: NSWindow, at top: CGFloat, _ message: String, file: StaticString = #filePath,
                         line: UInt = #line) throws {
    XCTAssertEqual(window.convertFromScreen(sheet.frame).maxY, top, accuracy: 0.5, message, file: file, line: line)
    assertSettled(sheet, file: file, line: line)
  }

  /// Once the content is laid out, asking AppKit again changes nothing.
  private func assertSettled(_ sheet: NSWindow, file: StaticString = #filePath, line: UInt = #line) {
    let placed = sheet.frame
    window.contentView?.layoutSubtreeIfNeeded()
    sheet.setFrame(sheet.frame, display: false)
    XCTAssertEqual(sheet.frame, placed, "a later question to AppKit moves it", file: file, line: line)
  }

  /// Ends the sheet and waits until the window has let it go, so no window outlives the class (#805).
  private func end(_ sheet: NSWindow) {
    window.endSheet(sheet)
    waitUntil("the sheet ended") { self.window.sheets.isEmpty }
    sheet.close()
  }
}
