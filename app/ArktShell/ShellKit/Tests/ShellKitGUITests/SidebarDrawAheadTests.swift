import AppKit
import CoreTestSupport
import EngineAPITestSupport
import XCTest
@_spi(Smoke) @testable import ShellUI

/// #780: a sidebar hidden before the window first showed it is drawn once during the wait at the edge, so the first
/// reveal draws nothing. No clock: the waits are stepped by hand, and drawing is counted, not timed.
@MainActor
final class SidebarDrawAheadTests: XCTestCase {
  private static let half = SidebarOverlayView.defaultRevealDelay / 2
  private static let full = SidebarOverlayView.defaultRevealDelay

  private var controllers: [ShellWindowController] = []
  private var sleeper: ManualSleeper!
  private var queuedInput = false
  private var busy = false
  private var mouseDown = false
  /// `updateLayer` calls of sidebar rows and tab cells.
  private var draws = 0
  private var onDraw: (() -> Void)?
  private var originals: [(cls: AnyClass, updateLayer: IMP, types: UnsafePointer<CChar>?)] = []

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    sleeper = ManualSleeper()
    let selector = #selector(NSView.updateLayer)
    for cls in [SidebarRowView.self, SidebarTabCellView.self] as [AnyClass] {
      let method = try XCTUnwrap(class_getInstanceMethod(cls, selector))
      let original = method_getImplementation(method)
      typealias UpdateLayer = @convention(c) (AnyObject, Selector) -> Void
      let call = unsafeBitCast(original, to: UpdateLayer.self)
      let counting: @convention(block) (AnyObject) -> Void = { [weak self] view in
        MainActor.assumeIsolated {
          self?.draws += 1
          self?.onDraw?()
        }
        call(view, selector)
      }
      // Per class: a class without its own `updateLayer` would otherwise change every view's.
      let types = method_getTypeEncoding(method)
      class_replaceMethod(cls, selector, imp_implementationWithBlock(counting), types)
      originals.append((cls, original, types))
    }
  }

  override func tearDown() async throws {
    for (cls, original, types) in originals {
      class_replaceMethod(cls, #selector(NSView.updateLayer), original, types)
    }
    originals = []
    onDraw = nil
    controllers.forEach { $0.close() }
    controllers = []
    sleeper = nil
  }

  /// A window whose sidebar is hidden before it shows, as a launch restores it, or after it was drawn.
  private func makeWindow(hiddenFromTheStart: Bool = true) async -> ShellWindowController {
    let controller = ShellWindowController(engine: InMemoryEngine(), sidebar: StubSidebar.sample())
    controllers.append(controller)
    let overlay = controller.rootView.sidebarOverlay
    overlay.sleep = sleeper.sleep
    overlay.pointerIsInside = { true }
    overlay.mouseButtonsDown = { [unowned self] in mouseDown }
    overlay.hasQueuedInput = { [unowned self] in queuedInput }
    overlay.isBusy = { [unowned self] in busy }              // the process is shared with other tests' motion
    overlay.reduceMotionForTesting = false
    if hiddenFromTheStart { controller.rootView.sidebarVisible = false }
    controller.showWindow(nil)
    await finishPendingPasses()
    if !hiddenFromTheStart {
      await waitUntilTrue("the sidebar was drawn") { draws > 0 }
      controller.rootView.sidebarVisible = false
      await finishPendingPasses()
    }
    return controller
  }

  /// Lets the run loop lay the window out and draw it as it does in the app.
  private func finishPendingPasses() async {
    for _ in 0..<3 {
      let turned = expectation(description: "a main run loop turn")
      RunLoop.main.perform { turned.fulfill() }
      await fulfillment(of: [turned], timeout: 5)
    }
  }

  /// Lets started tasks reach their wait, which they do off the main actor.
  private func waitForParked(_ count: Int, file: StaticString = #filePath, line: UInt = #line) async {
    await waitUntilTrue("\(count) waits", file: file, line: line) { sleeper.parkedCount == count }
  }

  /// The 5 s are a ceiling for a failure.
  private func waitUntilTrue(_ what: String, file: StaticString = #filePath, line: UInt = #line,
                             _ condition: () -> Bool) async {
    let deadline = ContinuousClock.now + .seconds(5)
    while !condition(), ContinuousClock.now < deadline { await Task.yield() }
    XCTAssertTrue(condition(), what, file: file, line: line)
  }

  /// The pointer reaches the edge and half the wait passes.
  private func reachEdgeAndPassHalf(_ controller: ShellWindowController) async throws {
    controller.rootView.pointerReachedRevealEdge()
    await waitForParked(2)
    XCTAssertEqual(sleeper.parkedDurations.sorted(), [Self.half, Self.full])
    let draw = try XCTUnwrap(controller.rootView.sidebarOverlay.pendingDrawForTesting)
    sleeper.resume(Self.half)
    await draw.value
  }

  /// The rest of the wait passes; returns what the whole reveal drew.
  private func finishReveal(_ controller: ShellWindowController) async -> Int {
    let overlay = controller.rootView.sidebarOverlay
    let before = draws
    let settled = expectation(description: "revealed")
    overlay.onSettleForTesting = { _ in settled.fulfill() }
    sleeper.resume(Self.full)
    await fulfillment(of: [settled], timeout: 5)
    overlay.onSettleForTesting = nil
    XCTAssertTrue(overlay.isRevealed)
    XCTAssertFalse(overlay.isHidden)
    XCTAssertEqual(overlay.alphaValue, 1)
    return draws - before
  }

  private func assertConcealed(_ controller: ShellWindowController,
                               file: StaticString = #filePath, line: UInt = #line) {
    let overlay = controller.rootView.sidebarOverlay
    XCTAssertTrue(overlay.isHidden, file: file, line: line)
    XCTAssertFalse(overlay.isRevealed, file: file, line: line)
    XCTAssertFalse(overlay.isDrawingAhead, file: file, line: line)
    XCTAssertEqual(controller.window?.standardWindowButton(.closeButton)?.isHidden, true, file: file, line: line)
  }

  func testTheFirstRevealDrawsNothingAfterDrawingAhead() async throws {
    for reduceMotion in [false, true] {
      let controller = await makeWindow()
      controller.rootView.sidebarOverlay.reduceMotionForTesting = reduceMotion
      XCTAssertEqual(draws, 0, "never drawn")
      try await reachEdgeAndPassHalf(controller)
      XCTAssertGreaterThan(draws, 0, "drawn during the wait")
      assertConcealed(controller)
      let drawn = await finishReveal(controller)
      XCTAssertEqual(drawn, 0, "Reduce Motion \(reduceMotion): the reveal draws no row")
      controller.close()                                     // the count is for every open window
      draws = 0
    }
  }

  /// While it draws, the overlay is transparent and the window buttons stay hidden; afterwards all is as before.
  func testDrawingAheadShowsNothingAndLeavesEverythingAsItWas() async throws {
    let controller = await makeWindow()
    let root = controller.rootView, overlay = root.sidebarOverlay
    let window = try XCTUnwrap(controller.window as? ShellWindow)
    let close = try XCTUnwrap(window.standardWindowButton(.closeButton))
    let alpha = overlay.alphaValue, buttonFrame = close.frame
    let focus = window.firstResponder
    var presented = 0
    let present = overlay.onPresent
    overlay.onPresent = { presented += 1; present?($0, $1) }
    var opacities: Set<Float> = [], buttonsHidden: Set<Bool> = []
    onDraw = {
      root.reapplyTrafficLights()                            // as a layout of the window during the drawing would
      opacities.insert(overlay.layer?.opacity ?? -1)
      buttonsHidden.insert(close.isHidden)
    }
    try await reachEdgeAndPassHalf(controller)
    onDraw = nil
    XCTAssertGreaterThan(draws, 0)
    XCTAssertEqual(opacities, [0])
    XCTAssertEqual(buttonsHidden, [true])
    XCTAssertEqual(presented, 0, "the window buttons hear nothing of it")

    root.pointerLeftRevealEdge()
    await waitForParked(0)
    assertConcealed(controller)
    XCTAssertLessThan(try XCTUnwrap(overlay.layer).affineTransform().tx, -overlay.frame.maxX, "off the window")
    XCTAssertEqual(overlay.alphaValue, alpha)
    XCTAssertEqual(close.frame, buttonFrame)
    XCTAssertTrue(window.firstResponder === focus)
    let hit = try XCTUnwrap(root.hitTest(NSPoint(x: overlay.frame.midX, y: overlay.frame.midY)))
    XCTAssertFalse(hit.isDescendant(of: overlay), "a click there reaches the page")
    let offered = (root.accessibilityChildren() ?? []).compactMap { $0 as? NSView }
    XCTAssertFalse(offered.contains { $0.isDescendant(of: overlay) }, "VoiceOver does not find it")

    root.pointerReachedRevealEdge()
    XCTAssertNil(overlay.pendingDrawForTesting, "once per window")
    await waitForParked(1)
    let drawn = await finishReveal(controller)
    XCTAssertEqual(drawn, 0)
  }

  func testAPointerPassingByDrawsNothing() async throws {
    let controller = await makeWindow()
    let overlay = controller.rootView.sidebarOverlay
    controller.rootView.pointerReachedRevealEdge()
    await waitForParked(2)
    let draw = try XCTUnwrap(overlay.pendingDrawForTesting)
    controller.rootView.pointerLeftRevealEdge()
    XCTAssertTrue(draw.isCancelled)
    await waitForParked(0)
    XCTAssertEqual(draws, 0)
    XCTAssertFalse(overlay.wasDrawn)
    assertConcealed(controller)
  }

  func testEachWindowIsDrawnOnItsOwn() async throws {
    let first = await makeWindow(), second = await makeWindow()
    try await reachEdgeAndPassHalf(first)
    XCTAssertTrue(first.rootView.sidebarOverlay.wasDrawn)
    XCTAssertFalse(second.rootView.sidebarOverlay.wasDrawn)
    first.rootView.pointerLeftRevealEdge()
    await waitForParked(0)
    draws = 0
    try await reachEdgeAndPassHalf(second)
    XCTAssertGreaterThan(draws, 0)
  }

  func testASidebarThatWasShownIsNotDrawnAhead() async throws {
    let controller = await makeWindow(hiddenFromTheStart: false)
    XCTAssertGreaterThan(draws, 0, "drawn while it was docked")
    controller.rootView.pointerReachedRevealEdge()
    XCTAssertNil(controller.rootView.sidebarOverlay.pendingDrawForTesting)
  }

  func testQueuedInputGoesFirst() async throws {
    let controller = await makeWindow()
    let overlay = controller.rootView.sidebarOverlay
    queuedInput = true
    controller.rootView.pointerReachedRevealEdge()
    await waitForParked(2)
    let draw = try XCTUnwrap(overlay.pendingDrawForTesting)
    sleeper.resume(Self.half)
    await waitForParked(2)
    XCTAssertEqual(sleeper.parkedDurations.sorted(), [SidebarOverlayView.drawAheadPause, Self.full])
    XCTAssertEqual(draws, 0)
    queuedInput = false
    sleeper.resume(SidebarOverlayView.drawAheadPause)
    await draw.value
    XCTAssertGreaterThan(draws, 0)
  }

  /// Typing, motion or a held button: not drawn ahead, and the reveal comes as it always did.
  func testNothingIsDrawnAheadWhileTheUserIsBusy() async throws {
    for held in [false, true] {
      let controller = await makeWindow()
      controller.rootView.pointerReachedRevealEdge()
      await waitForParked(2)
      let draw = try XCTUnwrap(controller.rootView.sidebarOverlay.pendingDrawForTesting)
      (busy, mouseDown) = (!held, held)
      sleeper.resume(Self.half)
      await waitForParked(2)
      XCTAssertEqual(sleeper.parkedDurations.sorted(), [SidebarOverlayView.drawAheadPause, Self.full], "it looks again")
      XCTAssertEqual(draws, 0)
      (busy, mouseDown) = (false, false)
      let drawn = await finishReveal(controller)
      XCTAssertTrue(draw.isCancelled, "the reveal ends the wait")
      await waitForParked(0)
      XCTAssertGreaterThan(drawn, 0, "the reveal draws the rows itself")
      XCTAssertEqual(draws, drawn, "and nothing else does")
      controller.close()                                     // the count is for every open window
      draws = 0
    }
  }

  func testARevealDoesNotWaitForADrawingThatDidNotStart() async throws {
    let controller = await makeWindow()
    let overlay = controller.rootView.sidebarOverlay
    controller.rootView.pointerReachedRevealEdge()
    await waitForParked(2)
    let draw = try XCTUnwrap(overlay.pendingDrawForTesting)
    let drawn = await finishReveal(controller)
    XCTAssertGreaterThan(drawn, 0)
    XCTAssertTrue(draw.isCancelled, "the reveal ends the wait")
    await waitForParked(0)
    XCTAssertEqual(draws, drawn, "nothing is drawn a second time")
  }
}
