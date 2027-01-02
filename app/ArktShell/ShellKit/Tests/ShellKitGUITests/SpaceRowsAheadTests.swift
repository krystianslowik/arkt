import AppKit
import EngineAPITestSupport
@testable import Motion
import SidebarModel
import XCTest
@_spi(Smoke) @testable import ShellUI

/// The rows of hidden Spaces are built after a new window's first frame. No clock: the timer is stepped by hand, except
/// in the first test, which turns the run loop.
@MainActor
final class SpaceRowsAheadTests: XCTestCase {
  private var controller: ShellWindowController!
  private var sidebar: StubSidebar!
  /// The timer: the delay it was last set to, nil when it does not run.
  private var delay: TimeInterval?
  private var moving = false
  private var queuedInput = false
  private var pager: SpacePagerView { controller.pager }
  private var ahead: SpaceRowsAhead { pager.rowsAhead }

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    sidebar = StubSidebar.sample()
    while sidebar.spaceOrder.count < 9 { _ = sidebar.addSpace(title: "Space \(sidebar.spaceOrder.count)") }
    let url = try XCTUnwrap(URL(string: "https://a.example/"))
    for space in sidebar.spaceOrder {
      for i in 0..<40 { _ = sidebar.addTab(url: url, title: "Tab \(i)", in: .today(space)) }
    }
  }

  /// The window, not shown yet. Made in the test and not in `setUp`: the run loop turns between the two.
  private func makeWindow() {
    controller = ShellWindowController(engine: InMemoryEngine(), sidebar: sidebar)
    pager.drawAhead.timerForTesting = { _ in }             // it builds rows too, after a second
    pager.reduceMotionForTesting = false                   // whatever this Mac is set to
    ahead.isMoving = { [unowned self] in moving }
    ahead.hasQueuedInput = { [unowned self] in queuedInput }
  }

  override func tearDown() async throws {
    controller?.close()
    controller = nil
    sidebar = nil
  }

  private func layout() { controller.window?.contentView?.layoutSubtreeIfNeeded() }

  /// Shows the window at Space 4, with a timer stepped by hand. Every other page waits, but page 0 has rows
  /// already: it was the shown one when the window was made.
  private func open(sidebarVisible: Bool = true) {
    makeWindow()
    controller.rootView.sidebarVisible = sidebarVisible
    ahead.stop()
    ahead.timerForTesting = { [unowned self] in delay = $0 }
    controller.sidebarController.showSpace(sidebar.spaceOrder[4])
    pager.jump(to: 4)
    controller.showWindow(nil)
    layout()
  }

  private func rows(_ page: NSView) -> Int {
    var count = 0
    (page as? SpacePageView)?.outlineView.enumerateAvailableRowViews { _, _ in count += 1 }
    return count
  }

  /// The hidden pages with rows, without page 0 (see `open()`).
  private var built: [Int] {
    pager.pages.indices.filter { $0 > 0 && pager.pages[$0].isHidden && rows(pager.pages[$0]) > 0 }
  }

  /// Turns the run loop and runs `body` where it would wait: Core Animation has committed by then. The loop itself ends
  /// a little later and can fire a timer on the way.
  private func turnUntilItWaits(_ body: @escaping () -> Void) {
    var isOver = false
    let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, false,
                                                      CFIndex.max) { _, _ in
      body()
      isOver = true
      CFRunLoopStop(CFRunLoopGetMain())
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .defaultMode)
    // More than once: a stop that an earlier test left behind ends the first one at its start.
    for _ in 0..<10 where !isOver { CFRunLoopRunInMode(.defaultMode, 10, false) }
    CFRunLoopObserverInvalidate(observer)
  }

  private static var busySource: CFRunLoopSource?
  private static var busyPasses = 0

  /// A source that has work in each of the next passes, as at a launch: the run loop then skips its wait, and with it
  /// the commit, so a timer could come before the frame.
  private static func keepRunLoopBusy(passes: Int) {
    var context = CFRunLoopSourceContext()
    context.perform = { _ in
      MainActor.assumeIsolated {
        guard let source = SpaceRowsAheadTests.busySource else { return }
        SpaceRowsAheadTests.busyPasses -= 1
        if SpaceRowsAheadTests.busyPasses > 0 { return CFRunLoopSourceSignal(source) }
        CFRunLoopSourceInvalidate(source)
        SpaceRowsAheadTests.busySource = nil
      }
    }
    busyPasses = passes
    busySource = CFRunLoopSourceCreate(nil, 0, &context)
    CFRunLoopAddSource(CFRunLoopGetMain(), busySource, .defaultMode)
    CFRunLoopSourceSignal(busySource)
  }

  func testTheFirstFrameDoesNotWaitForHiddenSpacesAndTheyFollowByThemselves() {
    makeWindow()
    controller.showWindow(nil)
    layout()
    CFRunLoopStop(CFRunLoopGetMain())                      // as an earlier test can leave it
    Self.keepRunLoopBusy(passes: 20)
    var atTheFrame: (shown: Int, built: [Int])?
    turnUntilItWaits { [unowned self] in atTheFrame = (rows(pager.pages[pager.index]), built) }
    XCTAssertGreaterThan(atTheFrame?.shown ?? 0, 0, "the shown Space has its rows")
    XCTAssertEqual(atTheFrame?.built, [], "no hidden Space was built before the frame was committed")
    for _ in 0..<2000 where !ahead.isEmpty { CFRunLoopRunInMode(.defaultMode, 0.01, false) }
    XCTAssertEqual(built, Array(1...8))
  }

  func testOneSpaceIsBuiltPerPassNearestFirst() {
    open()
    XCTAssertEqual(delay, 0)
    XCTAssertEqual(built, [])
    for expected in [[3], [3, 5], [2, 3, 5], [2, 3, 5, 6]] {
      ahead.fire()
      XCTAssertEqual(built, expected)
      XCTAssertEqual(delay, 0)
    }
    for _ in 0..<4 { ahead.fire() }
    XCTAssertEqual(built, [1, 2, 3, 5, 6, 7, 8])
    XCTAssertNil(delay, "nothing is left running")
    ahead.request()
    XCTAssertNil(delay)
  }

  func testQueuedInputGoesFirst() {
    open()
    queuedInput = true
    ahead.fire()
    XCTAssertEqual(built, [])
    XCTAssertEqual(delay, SpaceRowsAhead.retry)
    queuedInput = false
    ahead.fire()
    XCTAssertEqual(built, [3])
  }

  func testOnlyTheSpacesASwipeCanReachAreBuiltWhileSomethingMoves() {
    open()
    moving = true
    for _ in 0..<8 { ahead.fire() }
    XCTAssertEqual(built, [2, 3, 5, 6])
    XCTAssertEqual(delay, SpaceRowsAhead.retry)
    moving = false
    ahead.fire()
    XCTAssertEqual(built, [1, 2, 3, 5, 6])
  }

  func testASwipeHasItsRowsBeforeItMovesAndTheRestFollowWhenItRests() {
    open()
    pager.beginTracking()
    XCTAssertEqual(built, [2, 3, 5, 6])
    ahead.fire()
    XCTAssertEqual(built, [2, 3, 5, 6], "nothing is built while the strip moves")
    XCTAssertNil(delay)
    pager.jump(to: 4)
    XCTAssertEqual(delay, 0, "the rest asks again")
    for _ in 0..<4 { ahead.fire() }
    XCTAssertEqual(built, [1, 2, 3, 5, 6, 7, 8])
  }

  func testASwitchHasTheRowsOfItsWholeWayBeforeItMoves() {
    open()
    pager.driver.drivesDisplayLink = false
    controller.sidebarController.goToSpace(at: 0)
    XCTAssertEqual(built, [1, 2, 3, 5])
    pager.stopInteraction()
  }

  /// Rows that change before they are built are built as they are then.
  func testATabAddedToASpaceThatWaitsIsInItsRows() throws {
    open()
    let url = try XCTUnwrap(URL(string: "https://b.example/"))
    let pinned = sidebar.addTab(url: url, title: "New", in: .pinned(sidebar.spaceOrder[3]))
    layout()
    XCTAssertEqual(built, [], "a change builds nothing by itself")
    ahead.fire()
    XCTAssertTrue(try hasCell(pinned, onPage: 3))
  }

  private func hasCell(_ tab: NodeID, onPage index: Int) throws -> Bool {
    let page = try XCTUnwrap(pager.pages[index] as? SpacePageView)
    let row = page.outlineController.row(for: tab)
    return page.outlineView.view(atColumn: 0, row: row, makeIfNecessary: false) is SidebarTabCellView
  }

  func testSpacesAddedAndDeletedWhileOthersWait() {
    open()
    sidebar.removeSpace(sidebar.spaceOrder[3])
    layout()
    _ = sidebar.addSpace(title: "New", after: sidebar.spaceOrder[7])
    layout()
    XCTAssertEqual(pager.pages.count, 9)
    XCTAssertEqual(built, [8], "a new Space has its rows at once")
    for _ in 0..<20 where delay != nil { ahead.fire() }
    XCTAssertNil(delay)
    XCTAssertTrue(ahead.isEmpty)
    XCTAssertEqual(built, (1...8).filter { $0 != pager.index })
  }

  func testPagesLaidOutBeforeTheirWindowAreBuiltOnceTheyAreInIt() {
    let pages = SidebarController(source: sidebar).view.pager
    pages.removeFromSuperview()
    pages.rowsAhead.timerForTesting = { [unowned self] in delay = $0 }
    pages.frame = NSRect(x: 0, y: 0, width: 190, height: 600)
    pages.layoutSubtreeIfNeeded()
    XCTAssertFalse(pages.rowsAhead.isEmpty)
    XCTAssertNil(delay, "nobody can see them yet")
    let window = NSWindow(contentRect: pages.frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView?.addSubview(pages)
    XCTAssertEqual(delay, 0)
    pages.removeFromSuperview()
    window.close()
  }

  /// AppKit makes no rows under a hidden sidebar: a page built there would be empty and count as done.
  func testASidebarHiddenRightAfterTheStartBuildsItsSpacesWhenItShows() {
    open()
    controller.toggleSidebarVisibility(nil)
    layout()
    ahead.fire()
    XCTAssertNil(delay, "nothing runs while it is hidden")
    XCTAssertFalse(ahead.isEmpty)
    controller.toggleSidebarVisibility(nil)
    XCTAssertEqual(delay, 0)
    for _ in 0..<8 { ahead.fire() }
    XCTAssertEqual(built, [1, 2, 3, 5, 6, 7, 8])
  }

  func testASidebarHiddenSinceTheLastTimeBuildsItsSpacesWhenItShows() {
    open(sidebarVisible: false)
    XCTAssertTrue(pager.isHiddenOrHasHiddenAncestor, "fixture")
    XCTAssertNil(delay)
    controller.sidebarController.goToSpace(at: 0)          // a switch prepares pages too
    pager.jump(to: 4)
    controller.toggleSidebarVisibility(nil)
    layout()
    for _ in 0..<9 { ahead.fire() }
    XCTAssertEqual(built, [1, 2, 3, 5, 6, 7, 8])
    XCTAssertTrue(ahead.isEmpty)
  }

  func testRowsChangedUnderAHiddenSidebarAreBuiltWhenItShows() throws {
    open()
    for _ in 0..<8 { ahead.fire() }
    controller.toggleSidebarVisibility(nil)
    layout()
    let url = try XCTUnwrap(URL(string: "https://b.example/"))
    let pinned = sidebar.addTab(url: url, title: "New", in: .pinned(sidebar.spaceOrder[3]))
    layout()
    controller.toggleSidebarVisibility(nil)
    layout()
    for _ in 0..<8 where delay != nil { ahead.fire() }
    XCTAssertTrue(try hasCell(pinned, onPage: 3))
  }

  func testNothingIsBuiltWhileTheSidebarComesOut() {
    open()
    controller.toggleSidebarVisibility(nil)
    moving = true
    controller.toggleSidebarVisibility(nil)
    ahead.fire()
    XCTAssertEqual(built, [])
    XCTAssertEqual(delay, SpaceRowsAhead.retry)
    moving = false
    ahead.fire()
    XCTAssertEqual(built, [3])
  }

  /// A width of zero starts the first layout over.
  func testARowChangedAfterAWidthOfZeroIsBuilt() throws {
    open()
    for _ in 0..<8 { ahead.fire() }
    let frame = pager.frame
    pager.frame.size.width = 0
    pager.layoutSubtreeIfNeeded()
    pager.frame = frame
    pager.layoutSubtreeIfNeeded()
    XCTAssertTrue(ahead.isEmpty, "the pages have their rows")
    let url = try XCTUnwrap(URL(string: "https://b.example/"))
    let pinned = sidebar.addTab(url: url, title: "New", in: .pinned(sidebar.spaceOrder[3]))
    layout()
    XCTAssertTrue(try hasCell(pinned, onPage: 3))
  }

  func testAClosedWindowBuildsNothingMore() {
    open()
    XCTAssertEqual(delay, 0)
    controller.close()
    XCTAssertNil(delay)
    XCTAssertEqual(built, [])
  }
}
