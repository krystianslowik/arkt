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
    ahead.mouseButtonsDown = { [unowned self] in mouseDown }
    controller.showWindow(nil)
    layout()
    pager.jump(to: 3)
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
}
