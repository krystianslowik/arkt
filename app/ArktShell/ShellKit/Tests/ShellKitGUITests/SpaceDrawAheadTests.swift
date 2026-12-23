import AppKit
import EngineAPITestSupport
@testable import Motion
import XCTest
@_spi(Smoke) @testable import ShellUI

/// #1027: the pages next to the shown one are drawn ahead at a quiet moment. No clock: the timer is stepped by hand.
@MainActor
final class SpaceDrawAheadTests: XCTestCase {
  private var controller: ShellWindowController!
  private var sidebar: StubSidebar!
  /// The timer: the delay it was last set to, nil when it does not run.
  private var delay: TimeInterval?
  private var timesSet = 0
  private var inUse = true
  private var lowPower = false
  private var mouseDown = false
  private var queuedInput = false
  private var pager: SpacePagerView { controller.pager }
  private var ahead: SpaceDrawAhead { pager.drawAhead }

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    sidebar = StubSidebar.sample()
    while sidebar.spaceOrder.count < 6 { _ = sidebar.addSpace(title: "Space \(sidebar.spaceOrder.count)") }
    controller = ShellWindowController(engine: InMemoryEngine(), sidebar: sidebar)
    ahead.timerForTesting = { [unowned self] in delay = $0; timesSet += 1 }
    ahead.isInUse = { [unowned self] _ in inUse }
    ahead.isLowPower = { [unowned self] in lowPower }
    ahead.isMoving = { false }                             // the process is shared with other tests' motion
    ahead.hasQueuedInput = { [unowned self] in queuedInput }
    ahead.mouseButtonsDown = { [unowned self] in mouseDown }
    controller.showWindow(nil)
    layout()
    controller.sidebarController.showSpace(sidebar.spaceOrder[3])
    pager.stopInteraction()
    layout()
  }

  override func tearDown() async throws {
    controller.close()
    controller = nil
    sidebar = nil
  }

  private func layout() { controller.window?.contentView?.layoutSubtreeIfNeeded() }

  /// Lets the timer fire until the wait ends; returns the pages drawn, in order.
  @discardableResult
  private func runAll(limit: Int = 20) -> [Int] {
    let before = ahead.drawsForTesting.count
    for _ in 0..<limit where delay != nil { ahead.fire() }
    return Array(ahead.drawsForTesting.dropFirst(before))
  }

  private func makePageTwoStale() throws {
    let page = try XCTUnwrap(pager.pages[2] as? SpacePageView)
    page.setFlavor(page.flavor == .dark ? .light : .dark)
  }

  func testTheNeighborsAreDrawnNearestFirstAndNothingIsLeftRunning() {
    XCTAssertEqual(delay, SpaceDrawAhead.quiet)
    ahead.fire()
    XCTAssertEqual(ahead.drawsForTesting, [4], "one page per block")
    XCTAssertEqual(delay, SpaceDrawAhead.pause)
    XCTAssertEqual(runAll(), [2, 5, 1], "never page 0, three away")
    XCTAssertNil(delay)
    ahead.request()
    XCTAssertNil(delay, "nothing is stale: no timer")
    XCTAssertEqual(pager.pages.map(\.isHidden), [true, true, true, false, true, true])
    for (i, page) in pager.pages.enumerated() {
      XCTAssertEqual(page.layer?.opacity, 1)
      XCTAssertEqual(page.frame.minX, CGFloat(i) * pager.bounds.width)
    }
  }

  func testAPageIsDrawnAgainOnlyWhenItsDrawingIsStale() throws {
    runAll()
    try makePageTwoStale()
    XCTAssertEqual(runAll(), [2], "a new flavor")
    let url = try XCTUnwrap(URL(string: "https://a.example/"))
    let tab = sidebar.addTab(url: url, title: "A", in: .today(sidebar.spaceOrder[4]))
    layout()
    XCTAssertEqual(runAll(), [4], "a new row")
    for i in 0..<50 { sidebar.updateTab(tab, url: nil, title: "Loading \(i)"); layout() }
    XCTAssertNil(delay, "a title changes only its row")

    pager.jump(to: 2)
    XCTAssertEqual(runAll(), [], "0 and 3 were shown, 1 and 4 are drawn")
    var frame = try XCTUnwrap(controller.window).frame
    frame.size.height -= 100
    controller.window?.setFrame(frame, display: true)
    layout()
    XCTAssertEqual(runAll(), [3, 1, 4, 0], "a new height")
  }

  /// A page scrolled while it is shown leaves the screen drawn as it is.
  func testAPageThatWasShownIsNotDrawnAgain() throws {
    runAll()
    let url = try XCTUnwrap(URL(string: "https://a.example/"))
    for i in 0..<100 { _ = sidebar.addTab(url: url, title: "Tab \(i)", in: .today(sidebar.spaceOrder[3])) }
    layout()
    let page = try XCTUnwrap(pager.pages[3] as? SpacePageView)
    page.outlineView.scrollRowToVisible(80)
    XCTAssertGreaterThan(page.scrollView.contentView.bounds.minY, 0)
    pager.jump(to: 4)
    XCTAssertEqual(runAll(), [])
  }

  func testAPageShownInAWindowNobodySeesDoesNotCountAsDrawn() {
    runAll()
    inUse = false
    pager.jump(to: 0)
    inUse = true
    pager.jump(to: 1)
    XCTAssertEqual(runAll(), [], "0 was drawn when the window opened")
    let page = pager.pages[0] as? SpacePageView
    inUse = false
    pager.jump(to: 0)
    page?.setFlavor(page?.flavor == .dark ? .light : .dark)
    inUse = true
    pager.jump(to: 1)
    XCTAssertEqual(runAll(), [0])
  }

  func testAChangingTitleDoesNotStartTheWaitAgain() throws {
    let url = try XCTUnwrap(URL(string: "https://a.example/"))
    let tab = sidebar.addTab(url: url, title: "A", in: .today(sidebar.spaceOrder[4]))
    layout()
    let before = timesSet
    for i in 0..<50 { sidebar.updateTab(tab, url: nil, title: "Loading \(i)"); layout() }
    XCTAssertEqual(timesSet, before)
    XCTAssertEqual(runAll(), [4, 2, 5, 1])
  }

  /// Input moves the timer's date, and only while a page waits.
  func testInputPutsItOffWithoutWakingAnything() throws {
    let event = try XCTUnwrap(NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: [],
                                              timestamp: 0, windowNumber: 0, context: nil, characters: "",
                                              charactersIgnoringModifiers: "", isARepeat: false, keyCode: 56))
    func deliver() {
      NSApp.postEvent(event, atStart: true)
      if let next = NSApp.nextEvent(matching: .flagsChanged, until: nil, inMode: .default, dequeue: true) {
        NSApp.sendEvent(next)
      }
    }
    ahead.fire()
    XCTAssertEqual(delay, SpaceDrawAhead.pause)
    deliver()
    XCTAssertEqual(delay, SpaceDrawAhead.quiet, "the quiet second starts over")
    runAll()
    NSApp.postEvent(event, atStart: true)
    XCTAssertTrue(SpaceDrawAhead(pager: pager).hasQueuedInput())
    XCTAssertNotNil(NSApp.nextEvent(matching: .flagsChanged, until: nil, inMode: .default, dequeue: true),
                    "looking for queued input leaves it in the queue")
    try makePageTwoStale()
    queuedInput = true
    ahead.fire()
    XCTAssertEqual(delay, SpaceDrawAhead.quiet, "queued input goes first")
    queuedInput = false
    XCTAssertEqual(runAll(), [2])
    let before = timesSet
    deliver()
    XCTAssertEqual(timesSet, before, "no page waits: input is not watched")
  }

  func testMotionAndAHeldButtonPutItOff() throws {
    runAll()
    try makePageTwoStale()
    mouseDown = true
    ahead.fire()
    XCTAssertEqual(delay, SpaceDrawAhead.quiet)
    mouseDown = false
    ahead.isMoving = { MainThreadMotion.isRunning }
    let spring = SpringDriver(reduceMotion: { false })
    let view = try XCTUnwrap(controller.window?.contentView)
    // The pool lets go of the stopped link, as the end of a run loop pass does in the app.
    autoreleasepool {
      spring.animate(in: view, from: 0, to: 1, initialVelocity: 0, parameters: SpacePagerView.settlePreset.parameters,
                     onUpdate: { _ in })
      XCTAssertTrue(MainThreadMotion.isRunning)
      XCTAssertFalse(MainThreadMotion.isRunning(at: CACurrentMediaTime() + MainThreadMotion.silence),
                     "a link that shows no frames stops counting")
      ahead.fire()
      XCTAssertEqual(delay, SpaceDrawAhead.quiet)
      spring.stop()
    }
    ahead.isMoving = { false }
    XCTAssertEqual(runAll(), [2], "and not before")
  }

  func testASwipeEndsTheWaitAndItsRestAsksAgain() throws {
    runAll()
    try makePageTwoStale()
    pager.beginTracking()
    ahead.fire()
    XCTAssertNil(delay)
    pager.stopInteraction()
    XCTAssertEqual(runAll(), [2])
  }

  /// Covered, in the background, with a sheet up or in low power mode: no timer, and one that waited draws nothing.
  func testNothingRunsWhileTheWindowIsNotInUseOrPowerIsLow() {
    inUse = false
    XCTAssertEqual(runAll(), [])
    ahead.request()
    XCTAssertNil(delay)
    let window = controller.window
    for (name, object) in [(NSWindow.didChangeOcclusionStateNotification, window),
                           (NSWindow.didEndSheetNotification, window),
                           (NSApplication.didBecomeActiveNotification, nil)] {
      inUse = true
      NotificationCenter.default.post(name: name, object: object)
      XCTAssertEqual(delay, SpaceDrawAhead.quiet, "\(name.rawValue) asks again")
      inUse = false
      ahead.fire()
      XCTAssertNil(delay)
    }
    inUse = true
    lowPower = true
    ahead.request()
    XCTAssertNil(delay)
    lowPower = false
    NotificationCenter.default.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
    XCTAssertEqual(runAll(), [4, 2, 5, 1])
  }

  /// The next page's slot lies over the web page, so a pointer there can be at one of its rows. A draw shows the page
  /// for a moment, which asks for a hover read; by the time that runs, the page is hidden again.
  func testADrawLightsNoRowUnderAPointerOverTheWebPage() throws {
    let url = try XCTUnwrap(URL(string: "https://a.example/"))
    _ = sidebar.addTab(url: url, title: "A", in: .today(sidebar.spaceOrder[4]))
    layout()
    let outline = try XCTUnwrap(pager.pages[4] as? SpacePageView).outlineView
    let pointer = HoverPointerStub(window: try XCTUnwrap(controller.window))
    outline.hoverPointerLookup = pointer.lookup
    outline.hoverResyncEnqueue = pointer.enqueue
    outline.hoverResyncEnqueueWhenStill = pointer.enqueueWhenStill
    let row = try XCTUnwrap(outline.rowView(atRow: outline.numberOfRows - 1, makeIfNecessary: true) as? SidebarRowView)
    pointer.move(toCenterOf: row)
    XCTAssertFalse(pager.bounds.contains(pager.convert(pointer.pointInWindow, from: nil)), "over the web page")

    ahead.fire()
    XCTAssertEqual(ahead.drawsForTesting, [4])
    pointer.becomeStill()
    pointer.runNextTurn()
    XCTAssertFalse(row.isHovered)
    XCTAssertEqual(pointer.windowServerQueries, 0, "a hidden page does not look for the pointer")

    pager.reduceMotionForTesting = false
    pager.driver.drivesDisplayLink = false
    controller.nextSpace(nil)
    pager.driver.tick(at: CACurrentMediaTime() + 0.05)
    XCTAssertTrue(pager.isSettling)
    XCTAssertFalse(pager.pages[4].isHidden)
    XCTAssertFalse(row.isHovered, "the page slides in without a lit row")
  }

  func testADrawKeepsFocusAndScrollPosition() throws {
    let url = try XCTUnwrap(URL(string: "https://a.example/"))
    for space in [3, 4] {
      for i in 0..<100 { _ = sidebar.addTab(url: url, title: "Tab \(i)", in: .today(sidebar.spaceOrder[space])) }
    }
    layout()
    let pages = try [3, 4].map { try XCTUnwrap(pager.pages[$0] as? SpacePageView) }
    for page in pages { page.outlineView.scrollRowToVisible(80) }
    let scrolled = pages.map { $0.scrollView.contentView.bounds.origin }
    XCTAssertTrue(scrolled.allSatisfy { $0.y > 0 })
    let window = try XCTUnwrap(controller.window)
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 80, height: 20))
    window.contentView?.addSubview(field)
    XCTAssertTrue(window.makeFirstResponder(field))
    let focus = window.firstResponder
    XCTAssertEqual(runAll(), [4, 2, 5, 1])
    XCTAssertTrue(window.firstResponder === focus)
    XCTAssertEqual(pages.map { $0.scrollView.contentView.bounds.origin }, scrolled)
  }

  func testASpaceAddedOrDeletedDuringAWaitIsHandled() {
    XCTAssertEqual(pager.index, 3)
    ahead.fire()
    XCTAssertEqual(ahead.drawsForTesting, [4])
    _ = sidebar.addSpace(title: "New", after: sidebar.spaceOrder[3])
    layout()
    XCTAssertEqual(pager.index, 3)
    XCTAssertEqual(runAll(), [4, 2, 1], "the new Space, not the one drawn before, which is 5 now")
    _ = sidebar.addSpace(title: "Newer", after: sidebar.spaceOrder[3])
    layout()
    XCTAssertNotNil(delay)
    sidebar.removeSpace(sidebar.spaceOrder[4])
    layout()
    XCTAssertEqual(runAll(), [], "the page that waited is gone")
    XCTAssertNil(delay)
  }

  /// Hiding the sidebar changes its height, so every neighbor is stale, but nothing can be drawn under it.
  func testNothingIsDrawnWhileTheSidebarIsHidden() {
    ahead.fire()
    XCTAssertEqual(ahead.drawsForTesting, [4])
    controller.rootView.sidebarVisible = false
    layout()
    XCTAssertTrue(pager.isHiddenOrHasHiddenAncestor)
    ahead.fire()
    XCTAssertNil(delay, "the wait ends at once")
    XCTAssertEqual(ahead.drawsForTesting, [4])
    ahead.request()
    XCTAssertNil(delay)
    controller.rootView.sidebarOverlay.isHidden = false
    XCTAssertEqual(delay, SpaceDrawAhead.quiet, "shown again, before any layout: it asks")
    controller.rootView.sidebarOverlay.isHidden = true
    ahead.fire()
    XCTAssertNil(delay)
    pager.jump(to: 2)
    controller.rootView.sidebarVisible = true
    layout()
    XCTAssertEqual(runAll().sorted(), [0, 1, 3, 4], "each changed its size, and 3 left the screen while hidden")
  }

  func testAPageThatStillNeedsLayoutIsNotDrawn() {
    pager.needsLayout = true
    ahead.fire()
    XCTAssertEqual(ahead.drawsForTesting, [])
    XCTAssertNil(delay, "the layout asks again at its end")
    layout()
    XCTAssertEqual(runAll(), [4, 2, 5, 1])
  }

  /// A page that cannot be drawn does not wake the app every second.
  func testItGivesUpAfterThreeFailuresUntilSomethingChanges() throws {
    let draw = ahead.draw
    var tries = 0
    ahead.draw = { _ in tries += 1; return false }
    func expectGivesUp(_ why: String) {
      tries = 0
      XCTAssertEqual(delay, SpaceDrawAhead.quiet, why)
      XCTAssertEqual(runAll(), [])
      XCTAssertEqual(tries, SpaceDrawAhead.tries, why)
      XCTAssertNil(delay, why)
      pager.needsLayout = true
      layout()
      ahead.request()
      XCTAssertNil(delay, "\(why): asking again changes nothing")
    }
    expectGivesUp("the first wait")
    try makePageTwoStale()
    expectGivesUp("a new flavor")
    controller.rootView.sidebarVisible = false
    layout()
    controller.rootView.sidebarVisible = true
    layout()
    expectGivesUp("the sidebar came back")
    pager.jump(to: 2)
    layout()
    expectGivesUp("another Space is shown")
    _ = sidebar.addSpace(title: "New", after: sidebar.spaceOrder[5])
    layout()
    expectGivesUp("a new page")

    try makePageTwoStale()
    var failed = false
    ahead.draw = { page in
      failed.toggle()
      return !failed && draw(page)
    }
    XCTAssertFalse(runAll(limit: 40).isEmpty)
    XCTAssertNil(delay, "single failures do not add up: every page is drawn")
  }
}
