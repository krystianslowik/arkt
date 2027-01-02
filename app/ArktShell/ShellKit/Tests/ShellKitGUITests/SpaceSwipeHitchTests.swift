import AppKit
import XCTest
import EngineAPITestSupport
@_spi(Smoke) @testable import ShellUI
@testable import Motion

/// Steps a scripted swipe once per display frame.
@MainActor
private final class SteppedSwipe: NSObject {
  private var link: CADisplayLink?
  private var remaining: Int
  private let step: @MainActor () -> Void
  private let done: @MainActor () -> Void

  init(view: NSView, frames: Int, step: @escaping @MainActor () -> Void, done: @escaping @MainActor () -> Void) {
    remaining = frames
    self.step = step
    self.done = done
    super.init()
    let link = view.displayLink(target: self, selector: #selector(tick(_:)))
    link.add(to: .main, forMode: .common)
    self.link = link
  }

  @objc private func tick(_ link: CADisplayLink) {
    guard remaining > 0 else { link.invalidate(); self.link = nil; done(); return }
    remaining -= 1
    step()
  }
}

/// #24: main-thread cost of each frame of a scripted Space swipe, per frame index and direction, measured with the
/// pacer's run loop probe (thread CPU time, so time the thread was preempted does not count).
@MainActor
final class SpaceSwipeHitchTests: XCTestCase {
  var controller: ShellWindowController!
  var sidebar: StubSidebar!
  /// Four gates here hold their limits with the main thread kept busy between the passes (`BusyMainThread`): the two
  /// Space switches, the first swipe into an imported Space and the first visit to an empty one. Without it they failed
  /// or passed by the core macOS chose, and a gate that fails by chance hides a real slowdown.
  ///
  /// People do get the slow cores, after a rest above all: a first visit to an empty Space takes about 27 ms there. So
  /// each of the four also measures without the pauses and prints it as `<name>.slowcore`, not asserted.
  private let busy = BusyMainThread()
  private var keepsBusy = false { didSet { if !keepsBusy { busy.stop() } } }

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    sidebar = StubSidebar.sample()
    controller = ShellWindowController(engine: InMemoryEngine(), sidebar: sidebar)
    controller.sidebarController.view.libraryButton = LibraryButton()     // as in the app: `DownloadsCenter` adds it
    controller.showWindow(nil)
    controller.window?.contentView?.layoutSubtreeIfNeeded()
  }

  // XCTest keeps each test case object until the run ends: release the windows too, not only hide them (#805).
  override func tearDown() async throws {
    keepsBusy = false
    controller.close()
    controller = nil
    sidebar = nil
  }

  /// One main run loop pass of an interaction.
  struct Pass {
    var cpu: Double
    var wall: Double
    /// The scripted step it ran, if any.
    var frame: Int?
    /// It is the last one, in which the strip comes to rest. Nothing moves in it or after it.
    var atRest: Bool
    /// Counted only while the thread is kept busy (`busy`); 0 otherwise and where the machine does not count them.
    var instructions: UInt64
  }

  /// Runs `start` (which begins an interaction that ends in a settle) and returns every main run loop pass up to and
  /// with the one that comes to rest, with the scripted step index for the passes that ran one.
  private func passes(_ start: (_ stepRan: @escaping @MainActor () -> Void) -> Void) async -> [Pass] {
    let probe = MainThreadBusyProbe(capacity: 4096)
    var stepTimes: [CFTimeInterval] = []
    probe.start()
    if keepsBusy { busy.keep() }
    let settled = expectation(description: "settled")
    var settledAt: CFTimeInterval = 0
    controller.pager.onSettleForTesting = { _ in
      settledAt = CACurrentMediaTime()
      settled.fulfill()
    }
    start { stepTimes.append(CACurrentMediaTime()) }
    await fulfillment(of: [settled], timeout: 5)
    controller.pager.onSettleForTesting = nil
    // The pass at rest goes on after that: what it does then belongs to the interaction too.
    func restWasSeen() -> Bool { (probe.spans.last?.end ?? 0) >= settledAt }
    for _ in 0..<10 where !restWasSeen() { await turnTheRunLoop() }
    XCTAssertTrue(restWasSeen(), "the probe saw the pass that comes to rest")
    probe.stop()
    let counts = keepsBusy ? busy.instructions : []
    if keepsBusy { XCTAssertEqual(counts.count, probe.spans.count, "every pass was counted") }
    return probe.spans.enumerated().map { index, span in
      Pass(cpu: span.cpu, wall: span.wall, frame: stepTimes.firstIndex { span.start <= $0 && $0 <= span.end },
           atRest: span.start <= settledAt && settledAt <= span.end,
           instructions: index < counts.count ? counts[index] : 0)
    }
  }

  /// The instructions of the passes of swipes or switches, limited where the machine counts them. They are the same on
  /// any core and under load, so this does not wait for a quiet run, and it notices what is far below a time limit:
  /// 40 million more in every frame of a switch still passed that one.
  ///
  /// `kinds` has the runs of each kind of switch. `moving` and `atRest` limit the longest pass while something moves
  /// and the one that comes to rest: of a kind, the median of its runs, because the first display of a new window can
  /// land in one of them. Both are half more than the most measured in Debug. `usual` limits the median pass, which a
  /// longest one hides, of the frames that follow the fingers and of all others: 0.5 to 0.7 million.
  ///
  /// The first round is limited by itself, at twice the most measured in Debug (23 and 28).
  ///
  /// In a batch only `usual` is asserted: work that earlier tests left behind lands in one pass or another.
  private func checkInstructions(_ name: String, _ kinds: [[[Pass]]], usual: Double = 2, moving: Double,
                                 atRest: Double) {
    func median(_ values: [Double]) -> Double { values.isEmpty ? 0 : values.sorted()[values.count / 2] }
    func million(_ passes: [Pass], _ kind: (Pass) -> Bool) -> [Double] {
      passes.filter(kind).map { Double($0.instructions) / 1e6 }
    }
    func longest(_ kind: (Pass) -> Bool) -> Double {
      kinds.map { runs in median(runs.map { million($0, kind).max() ?? 0 }) }.max() ?? 0
    }
    let all = kinds.flatMap { $0.flatMap { $0 } }
    let usualPass = max(median(million(all) { $0.frame != nil }),
                        median(million(all) { $0.frame == nil && !$0.atRest }))
    let longestMoving = longest { !$0.atRest }, longestAtRest = longest(\.atRest)
    // The medians do not show what only the first round does.
    func first(_ kind: (Pass) -> Bool) -> Double { kinds.compactMap { million($0.first ?? [], kind).max() }.max() ?? 0 }
    let firstMoving = first { !$0.atRest }, firstAtRest = first(\.atRest)
    print(String(format: "%@.instructions million usual=%.2f moving=%.1f atRest=%.1f firstMoving=%.1f firstAtRest=%.1f "
                   + "atRestMaxMs=%.2f asserted=%@",
                 name, usualPass, longestMoving, longestAtRest, firstMoving, firstAtRest,
                 (all.filter(\.atRest).map(\.cpu).max() ?? 0) * 1000, instructionsAsserted))
    guard countsInstructions else { return }
    XCTAssertGreaterThan(usualPass, 0, "\(name): the passes were counted")
    XCTAssertGreaterThan(longestAtRest, 0, "\(name): the passes at rest were counted")
    XCTAssertLessThan(usualPass, usual, "\(name): the usual frame runs more instructions (millions)")
    guard runsAlone else { return }
    XCTAssertLessThan(longestMoving, moving, "\(name): a pass while the Spaces move runs more instructions (millions)")
    XCTAssertLessThan(longestAtRest, atRest, "\(name): the pass that comes to rest runs more instructions (millions)")
    XCTAssertLessThan(firstMoving, 45, "\(name): a moving pass of the first round runs more instructions (millions)")
    XCTAssertLessThan(firstAtRest, 55, "\(name): the first pass at rest runs more instructions (millions)")
  }

  private var countsInstructions: Bool { ThreadInstructions.now() > 0 }
  private var runsAlone: Bool { PacingEnvironment.gateAsserts(for: Self.self) }
  /// Whether the limits of the longest passes are asserted, for the log.
  private var instructionsAsserted: String {
    if !countsInstructions { return "no (this machine does not count them)" }
    return runsAlone ? "yes" : "no (run in a batch)"
  }

  /// What the same took without the pauses, for the log only: see `busy`.
  private func printSlowCore(_ name: String, _ label: String, seconds: Double) {
    print(String(format: "%@.slowcore label=%@ ms=%.3f asserted=no (the main thread rests between the passes)", name,
                 label, seconds * 1000))
  }

  /// A scripted swipe of 20 display frames of `delta` points each (the smoke's medium swipe), then release.
  private func swipe(delta: CGFloat) async -> [Pass] {
    let pager = controller.pager
    var script: SteppedSwipe?
    let result = await passes { stepRan in
      pager.gestureMayBegin()
      pager.beginTracking()
      script = SteppedSwipe(view: pager, frames: 20, step: {
        stepRan()
        pager.track(delta: delta, at: CACurrentMediaTime())
      }, done: { pager.endTracking() })
    }
    _ = script
    return result
  }

  private func keyboardSwitch(next: Bool) async -> [Pass] {
    await passes { _ in if next { controller.nextSpace(nil) } else { controller.previousSpace(nil) } }
  }

  /// The strip moves on its layer while the fingers track it: the view frame (and so AppKit's view geometry, layout
  /// and display under it) stays put, the layer translation follows the fingers without an implicit animation, and
  /// at rest the frame catches up and the translation is cleared.
  func testSwipeMovesTheStripLayerNotItsFrame() async throws {
    let pager = controller.pager
    let restFrame = pager.strip.frame
    pager.beginTracking()
    pager.track(delta: -0.3 * pager.bounds.width, at: 0.01)
    XCTAssertEqual(pager.strip.frame, restFrame, "no view frame change per frame")
    XCTAssertEqual(pager.stripLayerShiftForTesting, pager.offset - restFrame.minX, accuracy: 0.5)
    XCTAssertNil(pager.strip.layer?.animationKeys(), "the translation is not animated implicitly")
    let settled = expectation(description: "settled")
    pager.onSettleForTesting = { _ in settled.fulfill() }
    pager.endTracking()
    await fulfillment(of: [settled], timeout: 3)
    pager.onSettleForTesting = nil
    XCTAssertEqual(pager.index, 1)
    XCTAssertEqual(pager.stripLayerShiftForTesting, 0)
    XCTAssertEqual(pager.strip.frame.minX, -pager.bounds.width, accuracy: 0.01)
  }

  /// A swipe or a keyboard switch shows each page it passes at most once and hides it at most once at rest, however
  /// the settle swings around the destination: each show or hide updates every row's tracking areas, and those ask
  /// the window server where the pointer is (a blocking round trip on the main thread).
  func testAnInteractionShowsAndHidesEachPageOnce() async throws {
    try await checkShowsAndHidesEachPageOnce()
  }

  /// Reduce Motion: the settle presents its final value at once, before its completion runs.
  func testAnInteractionShowsAndHidesEachPageOnceWithReduceMotion() async throws {
    controller.pager.reduceMotionForTesting = true
    try await checkShowsAndHidesEachPageOnce()
  }

  private func checkShowsAndHidesEachPageOnce() async throws {
    let pager = controller.pager
    for (label, run) in [("swipe-next", { await self.swipe(delta: -9) }), ("swipe-back", { await self.swipe(delta: 9) }),
                         ("key-next", { await self.keyboardSwitch(next: true) }),
                         ("key-previous", { await self.keyboardSwitch(next: false) })] {
      let before = pager.pageVisibilityChangesForTesting
      _ = await run()
      for (page, count) in pager.pageVisibilityChangesForTesting {
        XCTAssertLessThanOrEqual(count - before[page, default: 0], 2, "\(label): page \(page) shown or hidden again")
      }
    }
  }

  /// Presents frames of the pager's running settle at chosen times, 1/120 s apart from `start`, until `reached`
  /// holds for the position or the spring stops. No display link and no waiting: the test runs on the main actor
  /// without suspending, so the real display link cannot present a frame in between.
  private func presentSettleFrames(_ pager: SpacePagerView, from start: CFTimeInterval,
                                   until reached: (CGFloat) -> Bool) -> CFTimeInterval {
    var time = start
    while pager.isSettling, !reached(pager.position), time < start + 2 {
      time += 1.0 / 120
      pager.driver.tick(at: time)
    }
    return time
  }

  /// Starts `go(to: 1)` from page 0 and stops it a third of the way (or more) there, with the strip shown on its
  /// layer translation. Returns the time of the last presented frame.
  private func midSettle(_ pager: SpacePagerView) throws -> CFTimeInterval {
    pager.reduceMotionForTesting = false
    XCTAssertEqual(pager.index, 0)
    let start = CACurrentMediaTime()
    pager.go(to: 1)
    let time = presentSettleFrames(pager, from: start) { $0 >= 0.3 }
    XCTAssertTrue(pager.isSettling, "mid-settle")
    XCTAssertGreaterThanOrEqual(pager.position, 0.3)
    XCTAssertLessThan(pager.position, 0.9)
    XCTAssertNotEqual(pager.stripLayerShiftForTesting, 0, "mid-settle the strip shows on its layer translation")
    return time
  }

  /// A click mid-settle lands on what is drawn under the pointer. In the pager's right part page 1 already shows
  /// there; the strip's view frame from before the settle puts page 0 there. The hit test brings the view geometry to
  /// the screen first, so the hit is on page 1 and page 1 converts the point with its on-screen frame (a table would
  /// pick the row under the pointer). The settle carries on to page 1 from there.
  func testAHitTestMidSettleFindsTheViewShownUnderThePoint() throws {
    let pager = controller.pager
    let window = try XCTUnwrap(pager.window)
    let width = pager.bounds.width
    let time = try midSettle(pager)
    let local = NSPoint(x: width * 0.85, y: pager.bounds.midY)
    let point = pager.convert(local, to: nil)
    let hit = try XCTUnwrap(window.contentView?.hitTest(point))
    XCTAssertTrue(hit === pager.pages[1] || hit.isDescendant(of: pager.pages[1]), "hit \(hit) is not on page 1")
    XCTAssertEqual(pager.stripLayerShiftForTesting, 0)
    XCTAssertEqual(pager.strip.frame.minX, pager.offset, accuracy: 0.5, "the synced frame is within a backing pixel")
    let framePixels = pager.strip.frame.minX * pager.shellBackingScale
    XCTAssertEqual(framePixels, framePixels.rounded(), accuracy: 0.000001)
    XCTAssertEqual(pager.pages[1].convert(point, from: nil).x, local.x - (pager.offset + width), accuracy: 0.5,
                   "page 1 converts the click with the frame it shows at")
    XCTAssertTrue(pager.isSettling, "the click does not stop the settle")
    _ = presentSettleFrames(pager, from: time) { _ in false }
    XCTAssertFalse(pager.isSettling)
    XCTAssertEqual(pager.index, 1)
    XCTAssertEqual(pager.stripLayerShiftForTesting, 0)
    XCTAssertEqual(pager.strip.frame.minX, -width, accuracy: 0.01)
  }

  /// Hit tests for the changed-phase and momentum events of a scroll gesture leave the geometry alone (they stream at
  /// display rate); the first event of a gesture, a wheel click and every other event bring it to the screen.
  func testOnlyGestureStartsAndNonScrollEventsSyncTheGeometryOnAHitTest() throws {
    func scroll(phase: Int64, momentum: Int64 = 0, continuous: Bool = true) throws -> NSEvent {
      let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                     wheel1: 0, wheel2: -4, wheel3: 0))
      cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: continuous ? 1 : 0)
      cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
      cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
      return try XCTUnwrap(NSEvent(cgEvent: cg))
    }
    XCTAssertTrue(SpacePagerView.hitTestNeedsCurrentGeometry(for: nil))
    XCTAssertTrue(SpacePagerView.hitTestNeedsCurrentGeometry(for: try scroll(phase: 128)), "may begin")
    XCTAssertTrue(SpacePagerView.hitTestNeedsCurrentGeometry(for: try scroll(phase: 1)), "began")
    XCTAssertFalse(SpacePagerView.hitTestNeedsCurrentGeometry(for: try scroll(phase: 2)), "changed")
    XCTAssertFalse(SpacePagerView.hitTestNeedsCurrentGeometry(for: try scroll(phase: 0, momentum: 2)), "momentum")
    XCTAssertTrue(SpacePagerView.hitTestNeedsCurrentGeometry(for: try scroll(phase: 0, continuous: false)), "wheel")
    let click = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [],
                                                 timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
                                                 clickCount: 1, pressure: 1))
    XCTAssertTrue(SpacePagerView.hitTestNeedsCurrentGeometry(for: click))
  }

  /// A pointer moving over the strip mid-settle syncs the geometry, so rows enter and leave by where they show.
  func testAPointerMoveMidSettleSyncsTheStripFrame() throws {
    let pager = controller.pager
    let window = try XCTUnwrap(pager.window)
    _ = try midSettle(pager)
    let move = try XCTUnwrap(NSEvent.mouseEvent(with: .mouseMoved,
                                                location: pager.convert(NSPoint(x: 10, y: 10), to: nil),
                                                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
    pager.mouseMoved(with: move)
    XCTAssertEqual(pager.stripLayerShiftForTesting, 0)
    XCTAssertEqual(pager.strip.frame.minX, pager.offset, accuracy: 0.5)
    XCTAssertTrue(pager.isSettling)
    pager.stopInteraction()
  }

  /// A pointer moving on every frame of a settle must not put the per-frame geometry sync back (#295): at most one
  /// sync per `pointerSyncFrameInterval` presented frames, while the first move still syncs and hover stays right at
  /// rest.
  func testAPointerMovingEveryFrameMidSettleSyncsAtMostOncePerFewFrames() throws {
    let pager = controller.pager
    let window = try XCTUnwrap(pager.window)
    var time = try midSettle(pager)
    let move = try XCTUnwrap(NSEvent.mouseEvent(with: .mouseMoved,
                                                location: pager.convert(NSPoint(x: 10, y: 10), to: nil),
                                                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
    // The first move of the settle syncs: the frame catches up to the screen and hover is right from there.
    pager.mouseMoved(with: move)
    let synced = pager.stripFrameSyncsForTesting
    XCTAssertGreaterThanOrEqual(synced, 1)
    XCTAssertEqual(pager.stripLayerShiftForTesting, 0)
    // Each following frame moves the strip again. A pointer move on each of them, inside the interval, must leave
    // the geometry alone; it is the per-frame path #24 removed.
    for _ in 1..<SpacePagerView.pointerSyncFrameInterval {
      time += 1.0 / 120
      pager.driver.tick(at: time)
      pager.mouseMoved(with: move)
      XCTAssertEqual(pager.stripFrameSyncsForTesting, synced, "a pointer move synced again inside the rate limit")
      XCTAssertNotEqual(pager.stripLayerShiftForTesting, 0, "the strip still translates on its layer")
    }
    // The next presented frame is past the interval: a move syncs again.
    time += 1.0 / 120
    pager.driver.tick(at: time)
    pager.mouseMoved(with: move)
    XCTAssertEqual(pager.stripFrameSyncsForTesting, synced + 1)
    XCTAssertEqual(pager.stripLayerShiftForTesting, 0)
    // At rest, hover does not need another sync: the settle leaves the frame on the page boundary.
    pager.stopInteraction()
    let atRest = pager.stripFrameSyncsForTesting
    pager.mouseMoved(with: move)
    XCTAssertEqual(pager.stripFrameSyncsForTesting, atRest)
    XCTAssertEqual(pager.strip.frame.minX, pager.offset, accuracy: 0.001)
  }

  /// A sync mid-motion rounds the strip frame to whole backing pixels, so the layer translations that follow start
  /// from a pixel-aligned origin instead of keeping the fractional offset of the frame that happened to be current.
  func testASyncMidMotionRoundsTheStripFrameToBackingPixels() throws {
    let pager = controller.pager
    let window = try XCTUnwrap(pager.window)
    let scale = pager.shellBackingScale
    XCTAssertGreaterThan(scale, 0)
    pager.beginTracking()
    pager.track(delta: -100.3, at: 0.01)
    let fractionalPixels = pager.offset * scale
    XCTAssertNotEqual(fractionalPixels.rounded(), fractionalPixels, accuracy: 0.0001,
                      "the tracked offset is between backing pixels")
    let move = try XCTUnwrap(NSEvent.mouseEvent(with: .mouseMoved,
                                                location: pager.convert(NSPoint(x: 10, y: 10), to: nil),
                                                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
    pager.mouseMoved(with: move)
    XCTAssertTrue(pager.isTracking)
    let framePixels = pager.strip.frame.minX * scale
    XCTAssertEqual(framePixels, framePixels.rounded(), accuracy: 0.000001,
                   "the synced frame origin is a whole number of backing pixels")
    XCTAssertEqual(pager.stripLayerShiftForTesting, 0)
    // The next translation is measured from the aligned frame, so the strip stays on whole pixels mid-motion.
    pager.track(delta: -1.3, at: 0.02)
    let shownPixels = (pager.strip.frame.minX + pager.stripLayerShiftForTesting) * scale
    XCTAssertEqual(shownPixels, shownPixels.rounded(), accuracy: 0.000001)
    pager.stopInteraction()
  }

  /// A backing change mid-settle (the window dragged to a display with another scale) moves the strip's geometry to
  /// where it shows and clears the translation, so AppKit resetting the backing layer's transform loses nothing; the
  /// next frame translates from there.
  func testABackingChangeMidSettleKeepsTheStripWhereItShows() throws {
    let pager = controller.pager
    let time = try midSettle(pager)
    let shown = pager.strip.frame.minX + pager.stripLayerShiftForTesting
    pager.viewDidChangeBackingProperties()
    XCTAssertEqual(pager.stripLayerShiftForTesting, 0)
    XCTAssertEqual(pager.strip.frame.minX, shown, accuracy: 0.5, "the strip stays where it showed")
    XCTAssertTrue(pager.isSettling)
    pager.driver.tick(at: time + 1.0 / 120)
    XCTAssertEqual(pager.strip.frame.minX + pager.stripLayerShiftForTesting, pager.offset, accuracy: 0.5)
    pager.stopInteraction()
  }

  /// Touching down freezes the settle with the view frame where the strip shows, so rows under the fingers hit-test.
  func testFrozenSettleSyncsTheStripFrame() throws {
    let pager = controller.pager
    _ = try midSettle(pager)
    pager.gestureMayBegin()
    XCTAssertFalse(pager.isSettling)
    XCTAssertEqual(pager.frozenTarget, 1)
    XCTAssertEqual(pager.stripLayerShiftForTesting, 0)
    XCTAssertEqual(pager.strip.frame.minX, pager.offset, accuracy: 0.5 / pager.shellBackingScale + 0.01)
    pager.stopInteraction()
  }

  /// Stopping mid-settle leaves the pager at rest on its last settled page: the moving range is dropped, so a later
  /// at-rest update cannot show the abandoned target.
  func testStopInteractionMidSettleRestsOnTheSettledPage() throws {
    let pager = controller.pager
    _ = try midSettle(pager)
    XCTAssertFalse(pager.pages[1].isHidden, "page 1 shows while the strip moves")
    pager.stopInteraction()
    XCTAssertFalse(pager.isSettling)
    XCTAssertEqual(pager.targetIndex, pager.index)
    XCTAssertEqual(pager.pages.indices.filter { !pager.pages[$0].isHidden }, [pager.index])
    XCTAssertEqual(pager.stripLayerShiftForTesting, 0)
  }

  /// Personal -> Work -> Dev (dark) -> Work -> Personal, by swipe and by keyboard. The two `flavor` legs cross the
  /// halfway point where the sidebar chrome flips between light and dark; that pass is reported but not gated here
  /// (#275: the appearance flip costs 4 ms in an optimized build and up to 16 ms in Debug).
  private static let labels = ["swipe-next", "key-flavor-next", "swipe-flavor-back", "swipe-back", "key-next",
                               "key-previous"]

  /// The screen-only pacing gate looks at the display, not at load: a test that measures thread CPU time still
  /// prints its numbers on a loaded machine, unlike the wall-clock pacing tests.
  func testScreenOnlyPacingGateIgnoresLoad() throws {
    XCTAssertNil(PacingEnvironment.screenNotMeasurableReason(fps: 120))
    XCTAssertEqual(PacingEnvironment.screenNotMeasurableReason(fps: 60), "screen 60 Hz")
    XCTAssertThrowsError(try PacingEnvironment.skipIfScreenBelow120Hz(fps: 60)) { error in
      XCTAssertTrue(error is XCTSkip)
    }
    XCTAssertNoThrow(try PacingEnvironment.skipIfScreenBelow120Hz(fps: 120))
  }

  /// #24: main-thread CPU of every run loop pass during scripted swipes and keyboard switches both ways stays under
  /// one 120 Hz refresh. Asserted when this class runs alone on a quiet machine, printed otherwise
  /// (`PacingEnvironment.checkCPUGate`, #842). Before the fix (strip moved with `setFrameOrigin`) single passes
  /// took 10-15 ms of CPU and about 1 in 20 passes of a swipe-back went over 8.3 ms; after it the maximum was
  /// under 5 ms. The legs that flip the chrome between light and dark count too (#275).
  func testSpaceSwitchPassesStayUnderOneFrameOfMainThreadCPU() async throws {
    // A virtualized runner below 120 Hz (CI) is not the machine this budget is for, and its display link ticks too
    // rarely to drive the scripted frames.
    try PacingEnvironment.skipIfScreenBelow120Hz(fps: controller.window?.screen?.maximumFramesPerSecond ?? 0)
    await finishPendingPasses()                              // the new window's first display is not a switch's (#838)
    await checkSpaceSwitchPasses()
  }

  /// #648: the same switches with the sidebar banner shown and Personal's rows running under its fade, so the row
  /// list is masked while Personal is in view and not on the pages whose rows end above it. Opt-in: it runs only with
  /// `ARKT_PACING_GATE=1` (the frame-timing lane), never in the required lane, since its swipes wait on the display.
  func testSpaceSwitchPassesWithTheBannerStayUnderOneFrameOfMainThreadCPU() async throws {
    guard ProcessInfo.processInfo.environment["ARKT_PACING_GATE"] == "1" else {
      throw XCTSkip("set ARKT_PACING_GATE=1 to run the banner's Space switch pacing")
    }
    try PacingEnvironment.skipIfScreenBelow120Hz(fps: controller.window?.screen?.maximumFramesPerSecond ?? 0)
    controller.close()
    sidebar = StubSidebar.sample()
    let personal = sidebar.spaceOrder[0]
    for index in 0..<40 {
      _ = sidebar.addTab(url: URL(string: "https://example.com/banner/\(index)")!, title: "Long list tab \(index)",
                         in: .today(personal))
    }
    controller = ShellWindowController(engine: InMemoryEngine(), sidebar: sidebar)
    let model = SidebarBannerModel(source: ManualSidebarNoticeSource(notices: [.update(version: "1.4.2")]),
                                   dismissals: .ephemeral()) { _, _ in }
    model.reduceMotion = { true }
    let center = SidebarBannerCenter(model: model)
    center.attach(to: controller)
    controller.showWindow(nil)
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    await finishPendingPasses()                              // the new window's first display is not a switch's (#838)
    let container = controller.sidebarController.view
    XCTAssertFalse(container.banner.isHidden)
    XCTAssertTrue(container.pager.layer?.mask === container.bannerSlot.fade, "Personal's rows reach the fade")
    await checkSpaceSwitchPasses(prefix: "banner.")
    withExtendedLifetime(center) {}
  }

  private func checkSpaceSwitchPasses(prefix: String = "") async {
    let rounds = Int(ProcessInfo.processInfo.environment["ARKT_SWIPE_ROUNDS"] ?? "") ?? 6
    keepsBusy = true
    let kinds = await spaceSwitchPasses(rounds: rounds, prefix: prefix)
    keepsBusy = false
    // After the gate, so the gate has the first switch of the process.
    printSlowCore(prefix + "spaceswipe", "worst-pass",
                  seconds: longestMoving(await spaceSwitchPasses(rounds: min(rounds, 2), prefix: prefix + "slowcore.")))
    checkInstructions(prefix + "spaceswipe", kinds, moving: 18, atRest: 32)
    PacingEnvironment.checkCPUGate(prefix + "spaceswipe", [
      .init(label: "worst-pass", seconds: longestMoving(kinds), budget: FrameStats().designBudget,
            failure: "a Space switch pass took a whole 120 Hz frame of main-thread CPU"),
    ], gate: Self.self, in: self)
  }

  /// Switches both ways, `rounds` times each, prints each kind's passes and returns them by kind and round.
  private func spaceSwitchPasses(rounds: Int, prefix: String) async -> [[[Pass]]] {
    var hitches: [HitchDetail] = []
    var all: [String: [[Pass]]] = [:]
    for _ in 0..<rounds {
      for label in Self.labels {
        switch label {
        case "swipe-next": all[label, default: []].append(await swipe(delta: -9))
        case "swipe-back", "swipe-flavor-back": all[label, default: []].append(await swipe(delta: 9))
        case "key-next", "key-flavor-next": all[label, default: []].append(await keyboardSwitch(next: true))
        default: all[label, default: []].append(await keyboardSwitch(next: false))
        }
        hitches += controller.pager.pacer.hitchDetails
      }
    }
    for label in Self.labels {
      let passes = (all[label] ?? []).flatMap { $0 }.filter { !$0.atRest }
      let cpu = passes.map(\.cpu).sorted()
      let frame0 = passes.filter { $0.frame == 0 }.map(\.cpu).sorted()
      func ms(_ v: [Double], _ q: Double) -> Double { v.isEmpty ? 0 : v[min(v.count - 1, Int(Double(v.count) * q))] * 1000 }
      print(prefix + String(format: "spaceswipe.cost label=%@ passes=%d cpuMedianMs=%.2f cpuP95Ms=%.2f cpuMaxMs=%.2f "
                   + "over8.3=%d over4=%d frame0MedianMs=%.2f frame0MaxMs=%.2f", label, cpu.count, ms(cpu, 0.5),
                   ms(cpu, 0.95), (cpu.last ?? 0) * 1000, cpu.filter { $0 > 0.0083 }.count,
                   cpu.filter { $0 > 0.004 }.count, ms(frame0, 0.5), (frame0.last ?? 0) * 1000))
      XCTAssertGreaterThan(cpu.count, rounds * 10, "\(label): the probe saw the interaction's passes")
    }
    for h in hitches {
      print(prefix + String(format: "spaceswipe.hitch label=%@ frame=%d ms=%.2f prevLateMs=%.2f busyMs=%.2f cpuMs=%.2f "
                   + "offCpuMs=%.2f passes=%d", h.label, h.frame, h.interval * 1000, h.previousLate * 1000,
                   (h.longest?.wall ?? 0) * 1000, (h.longest?.cpu ?? 0) * 1000, (h.longest?.offCPU ?? 0) * 1000,
                   h.passes))
    }
    var load = [0.0]
    _ = getloadavg(&load, 1)
    print(prefix + String(format: "spaceswipe.summary rounds=%d hitches=%d load1=%.2f", rounds, hitches.count, load[0]))
    return Array(all.values)
  }

  /// The longest pass while the Spaces move. The pass that comes to rest is not in it: it took 3 to 6 ms and once 10,
  /// so a limit of one frame on it fails by chance. `checkInstructions` limits it.
  private func longestMoving(_ kinds: [[[Pass]]]) -> Double {
    kinds.flatMap { $0.flatMap { $0 } }.filter { !$0.atRest }.map(\.cpu).max() ?? 0
  }

  /// #1198: the first visit to an empty Space makes its page, with the large symbol's drawing off the main thread.
  /// The page is made in the pass in which the swipe comes to rest, so nothing moves then. In Debug that pass takes
  /// 7 to 9 ms, 4 to 5 of them without the page: about one 120 Hz frame, so the limit is two. The symbol drawn on the
  /// main thread takes 39.
  ///
  /// Instructions are counted too, and those assertions do not wait for a quiet run: they are the same on any core and
  /// under load. No pass of the visit runs as many as drawing the symbol once, 460 to 470 million, so none of them drew
  /// it. When the class runs alone, the limits are smaller parts of that:
  /// - A quarter for each pass. The longest one, 72 to 73, shows the picture when it is drawn.
  /// - An eighth for the pass at rest, which takes 38. Making the page and laying it out are about 7 of those, so it
  ///   fails when they take three to four times as many.
  func testTheFirstVisitToAnEmptySpaceStaysUnderTwoFramesOfMainThreadCPU() async throws {
    try PacingEnvironment.skipIfScreenBelow120Hz(fps: controller.window?.screen?.maximumFramesPerSecond ?? 0)
    keepsBusy = true
    let visit = try await firstVisitToAnEmptySpace()
    keepsBusy = false
    controller.close()
    sidebar = StubSidebar.sample()
    controller = ShellWindowController(engine: InMemoryEngine(), sidebar: sidebar)
    controller.showWindow(nil)
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    printSlowCore("emptyspace", "first-visit", seconds: try await firstVisitToAnEmptySpace().seconds)

    let start = ThreadInstructions.now()
    XCTAssertNotNil(PageSymbolView.image(visit.drawing.symbol, color: PageSymbolView.onLight,
                                         pixels: 1080))   // as on a 2x screen, whatever this one is
    let symbol = ThreadInstructions.now() - start
    print(String(format: "emptyspace.instructions million visit=%.1f atRest=%.1f symbol=%.1f asserted=%@",
                 Double(visit.instructions) / 1e6, Double(visit.atRest) / 1e6, Double(symbol) / 1e6,
                 instructionsAsserted))
    if symbol > 0 {
      XCTAssertGreaterThan(visit.atRest, 0, "the visit was counted")
      XCTAssertLessThan(visit.instructions, symbol, "a pass of the first visit ran as many as drawing the symbol")
    }
    if symbol > 0, runsAlone {
      XCTAssertLessThan(visit.instructions, symbol / 4, "a pass of the first visit ran a quarter of drawing the symbol")
      XCTAssertLessThan(visit.atRest, symbol / 8, "the pass that makes the page ran an eighth of drawing the symbol")
    }
    PacingEnvironment.checkCPUGate("emptyspace", [
      .init(label: "first-visit", seconds: visit.seconds, budget: 2 * FrameStats().designBudget,
            failure: "the first visit to an empty Space took two whole 120 Hz frames of main-thread CPU"),
    ], gate: Self.self, in: self)
  }

  /// The longest pass of the first visit to an empty Space, the most instructions of a pass and those of the pass at
  /// rest, which makes the page (counted while the thread is kept busy), and what the page draws.
  private func firstVisitToAnEmptySpace() async throws
    -> (seconds: Double, instructions: UInt64, atRest: UInt64, drawing: PageSymbolView.Drawing) {
    _ = sidebar.addSpace(title: "Empty", after: sidebar.spaceOrder[0])
    await finishPendingPasses()
    XCTAssertEqual(controller.emptyPagesMade, 0, "fixture: the window shows a tab")
    var worst: [Double] = [], instructions: [UInt64] = [], atRest: [UInt64] = []
    var drawing: PageSymbolView.Drawing?
    for _ in 0..<2 {
      // One probe over the whole visit: the page's picture arrives in a pass after the last one of `swipe(delta:)`.
      let probe = MainThreadBusyProbe(capacity: 4096)
      probe.start()
      let made = controller.emptyPagesMade
      let passes = await swipe(delta: -9)
      XCTAssertEqual(controller.emptyPagesMade, made + 1, "the swipe's last pass made the page")
      atRest.append(passes.last { $0.atRest }?.instructions ?? 0)
      await finishPendingPasses()
      let notice = try XCTUnwrap(controller.rootView.card.pageOverlayView as? PageNoticeView, "the empty Space's page")
      drawing = try XCTUnwrap(notice.symbolView.drawing, "the window laid the page out by itself")
      await notice.symbolView.pendingDrawing?.value
      XCTAssertTrue(notice.symbolView.hasPicture)
      await finishPendingPasses()
      probe.stop()
      worst.append(probe.spans.map(\.cpu).max() ?? 0)
      instructions.append(busy.mostInstructions)
      _ = await swipe(delta: 9)
    }
    print(String(format: "emptyspace.cost firstVisitMaxMs=%.2f secondVisitMaxMs=%.2f",
                 worst[0] * 1000, worst[1] * 1000))
    return (worst[0], instructions[0], atRest[0], try XCTUnwrap(drawing))
  }

  // MARK: Imported profile (#605)

  /// A distinct favicon per index (as after an import: every site its own icon), `pixels` square, with enough detail
  /// that its PNG does not shrink to a few bytes.
  static func importedFaviconPNG(_ index: Int, pixels: Int) -> Data {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let hue = CGFloat(index % 97) / 97
    context.setFillColor(NSColor(hue: hue, saturation: 0.7, brightness: 0.9, alpha: 1).cgColor)
    context.fill(CGRect(x: 0, y: 0, width: pixels, height: pixels))
    var seed = UInt64(index) &* 6_364_136_223_846_793_005 &+ 1
    for _ in 0..<(pixels / 2) {
      seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      let x = CGFloat(seed >> 40 & 0xFF) / 255 * CGFloat(pixels)
      let y = CGFloat(seed >> 24 & 0xFF) / 255 * CGFloat(pixels)
      let r = CGFloat(seed >> 16 & 0x0F) / 15 * CGFloat(pixels) / 4 + 1
      let dot = NSColor(hue: CGFloat(seed & 0xFF) / 255, saturation: 0.8, brightness: 0.6, alpha: 0.8)
      context.setFillColor(dot.cgColor)
      context.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
    }
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    CGImageDestinationFinalize(destination)
    return data as Data
  }

  /// The sample sidebar with an imported Space of `tabs` Today tabs (each with its own favicon unless `pixels` is 0)
  /// right after Personal, with every favicon handed to the sidebar the way the app does after an import. By default
  /// the Space is there when a fresh window opens (a relaunch after the import); `intoOpenWindow` imports it into a
  /// window already on screen instead, so its page is created mid-session.
  private func showImportedProfile(tabs: Int, pixels: Int, intoOpenWindow: Bool = false) async {
    controller.close()
    sidebar = StubSidebar.sample()
    func makeWindow() async {
      controller = ShellWindowController(engine: InMemoryEngine(), sidebar: sidebar)
      controller.showWindow(nil)
      controller.window?.contentView?.layoutSubtreeIfNeeded()
      await finishPendingPasses()
    }
    if intoOpenWindow { await makeWindow() }
    let imported = sidebar.addSpace(title: "Imported", after: sidebar.spaceOrder[0])
    var favicons: [NodeID: Data] = [:]
    for index in 0..<tabs {
      let node = sidebar.addTab(url: URL(string: "https://site\(index).example/page")!,
                                title: "Imported tab \(index) with a fairly long page title", in: .today(imported))
      if pixels > 0 { favicons[node] = Self.importedFaviconPNG(index, pixels: pixels) }
    }
    if !intoOpenWindow { await makeWindow() }
    controller.sidebarController.setFavicons(favicons)
    await controller.sidebarController.settleFaviconDecodes()
    await finishPendingPasses()
  }

  private func turnTheRunLoop() async {
    let turned = expectation(description: "a main run loop turn")
    RunLoop.main.perform { turned.fulfill() }
    await fulfillment(of: [turned], timeout: 5)
  }

  /// Turns the main run loop until two passes have finished, so the work the fixture queued (a window it just showed,
  /// a Space it just imported) is done before a measured interaction starts. The first pass after a window is shown
  /// draws and commits the whole window for the first time: about 70 ms of main-thread CPU in Debug, the same with an
  /// empty Space as with 300 tabs (#676). In the app that pass is over long before a swipe can start; a swipe begun
  /// inside it would be charged for it. Bounded by turns, not by time.
  ///
  /// The rows of hidden Spaces are part of it: a new window builds them after its first frame. A switch before that
  /// builds them itself; `StartSpeedTests` measures that one.
  private func finishPendingPasses(maxTurns: Int = 200) async {
    let probe = MainThreadBusyProbe(capacity: 8)
    probe.start()
    for _ in 0..<maxTurns where probe.spans.count < 2 || !controller.pager.rowsAhead.isEmpty {
      await turnTheRunLoop()
    }
    probe.stop()
    XCTAssertGreaterThanOrEqual(probe.spans.count, 2, "the fixture's pending passes finished")
    XCTAssertTrue(controller.pager.rowsAhead.isEmpty, "every hidden Space has its rows")
  }

  /// #605: the first swipe into a Space of 300 imported tabs draws every visible favicon for the first time inside
  /// the swipe's frames. Main-thread CPU of each pass from the first frame on stays under one 120 Hz frame, and so
  /// does the pass that begins the gesture (before any frame; #676). Before the fix the favicons were
  /// `NSImage(data:)`, decoded lazily on the main thread at first draw.
  func testFirstSwipeIntoAnImportedSpaceStaysUnderOneFrameOfMainThreadCPU() async throws {
    try PacingEnvironment.skipIfScreenBelow120Hz(fps: controller.window?.screen?.maximumFramesPerSecond ?? 0)
    let pixels = Int(ProcessInfo.processInfo.environment["ARKT_IMPORTED_FAVICON_PIXELS"] ?? "") ?? 256
    await checkFirstSwipeIntoImportedSpace(tabs: 300, pixels: pixels, keptBusy: true)
  }

  /// #676: the same first swipe with no favicons at all (an import whose icons have not loaded): nothing in the
  /// fixture waits on a decode, so the swipe starts right after the window opened. The pass that begins the gesture
  /// and every frame after it stay under one 120 Hz frame of main-thread CPU.
  func testFirstSwipeIntoAnImportedSpaceWithoutFaviconsStaysUnderOneFrameOfMainThreadCPU() async throws {
    try PacingEnvironment.skipIfScreenBelow120Hz(fps: controller.window?.screen?.maximumFramesPerSecond ?? 0)
    await checkFirstSwipeIntoImportedSpace(tabs: 300, pixels: 0)
  }

  /// #676: the same Space imported into a window already on screen: its page is created and its visible rows built
  /// when the import lands (#297), so the first swipe into it does not show and lay it out for the first time.
  func testFirstSwipeIntoASpaceImportedIntoAnOpenWindowStaysUnderOneFrameOfMainThreadCPU() async throws {
    try PacingEnvironment.skipIfScreenBelow120Hz(fps: controller.window?.screen?.maximumFramesPerSecond ?? 0)
    await checkFirstSwipeIntoImportedSpace(tabs: 300, pixels: 0, intoOpenWindow: true)
  }

  /// Row views the page has built (realized), visible or not.
  private func realizedRows(_ page: NSView) throws -> Int {
    let outline = try XCTUnwrap(page as? SpacePageView, "a Space page").outlineView
    var count = 0
    outline.enumerateAvailableRowViews { _, _ in count += 1 }
    return count
  }

  /// #676: tabs imported into a Space whose page is hidden get their row views when the import lands, in that pass's
  /// layout, not on the first frame that shows the page. One build however many tabs arrive in the pass. Runs on any
  /// screen (no frame timing).
  func testRowsImportedIntoAHiddenPageAreBuiltBeforeItIsShown() throws {
    let pager = controller.pager
    let imported = sidebar.addSpace(title: "Imported", after: sidebar.spaceOrder[0])
    let page = pager.pages[1]
    XCTAssertTrue(page.isHidden)
    let empty = try realizedRows(page)
    for index in 0..<300 {
      _ = sidebar.addTab(url: URL(string: "https://site\(index).example/page")!, title: "Imported tab \(index)",
                         in: .today(imported))
    }
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    XCTAssertTrue(page.isHidden, "the page stays hidden")
    let visibleRows = Int(pager.bounds.height / SidebarMetrics.rowPitch)
    XCTAssertGreaterThan(try realizedRows(page), empty + visibleRows / 2, "the hidden page built its visible rows")
    XCTAssertLessThan(try realizedRows(page), 150, "only the rows around the scrolled position, not all 300")
  }

  /// The row views a page has built, and its cells by row.
  private func builtRows(_ page: NSView) throws -> (rows: Set<ObjectIdentifier>, outline: SidebarOutlineView) {
    let outline = try XCTUnwrap(page as? SpacePageView, "a Space page").outlineView
    var rows: Set<ObjectIdentifier> = []
    outline.enumerateAvailableRowViews { view, _ in rows.insert(ObjectIdentifier(view)) }
    return (rows, outline)
  }

  private func cell(of node: NodeID, in outline: SidebarOutlineView) -> SidebarTabCellView? {
    let row = (0..<outline.numberOfRows).first { (outline.item(atRow: $0) as? OutlineItem)?.nodeID == node }
    return row.flatMap { outline.view(atColumn: 0, row: $0, makeIfNecessary: false) as? SidebarTabCellView }
  }

  /// No page is drawn ahead (#1063) from here on, nor by a wait that has begun. Drawing ahead shows a hidden page for a
  /// moment, and a page shown between a row reload and AppKit's clean-up keeps the rows it was about to lose. It
  /// runs only while the app is active, so whether it did here depended on the tests before.
  private func holdDrawAhead() {
    controller.pager.rowsAhead.finishForTesting()          // the hidden pages a new window leaves for after its frame
    controller.pager.drawAhead.isInUse = { _ in false }
  }

  /// A hidden Space of 300 tabs with its rows built; `inView` has a cell, `outOfView` has none.
  private func hiddenSpaceWithTabs() throws -> (page: NSView, inView: NodeID, outOfView: NodeID) {
    holdDrawAhead()
    let space = sidebar.addSpace(title: "Imported", after: sidebar.spaceOrder[0])
    let nodes = (0..<300).map {
      sidebar.addTab(url: URL(string: "https://site\($0).example/page")!, title: "Imported tab \($0)", in: .today(space))
    }
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    let page = controller.pager.pages[1]
    XCTAssertTrue(page.isHidden)
    let outline = try builtRows(page).outline
    return (page, try XCTUnwrap(nodes.first { cell(of: $0, in: outline) != nil }, "a tab with a built row"),
            try XCTUnwrap(nodes.last { cell(of: $0, in: outline) == nil }, "a tab without a row"))
  }

  /// Whether AppKit drops a hidden page's rows after a row reload: macOS 27 does, macOS 26 in CI did not. Found out
  /// once, by the first test that needs it, so the others do not wait for nothing.
  private static var dropsReloadedRows: Bool?

  /// AppKit drops the rows of a hidden page only some time after a row reload. This reloads a row of another hidden
  /// page and returns once that page has lost its rows: a drop that an earlier change queued has run by then too.
  /// Returns at once where AppKit drops none; the rows are then compared all the same.
  private func letAppKitDropReloadedRows() throws {
    guard Self.dropsReloadedRows != false else { return }
    let page = controller.pager.pages[2]
    XCTAssertTrue(page.isHidden)
    controller.pager.pageRowsChanged(page)                  // built again, if an earlier call emptied it
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    let (rows, outline) = try builtRows(page)
    XCTAssertFalse(rows.isEmpty)
    outline.reloadItem(outline.item(atRow: 0), reloadChildren: false)
    // AppKit drops them from a timer a quarter of a second after the reload (`_removeRowsBeingAnimatedOff`), which does
    // not end a run loop turn: `waitUntil` would sit out its deadline.
    let deadline = Date().addingTimeInterval(10)
    while try !builtRows(page).rows.isEmpty, Date() < deadline {
      RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }
    let dropped = try builtRows(page).rows.isEmpty
    if Self.dropsReloadedRows == true { XCTAssertTrue(dropped, "AppKit dropped the rows before, but not now") }
    if Self.dropsReloadedRows == nil {
      print("spaceswipe.rowdrop appkit-drops-reloaded-rows=\(dropped)")
      Self.dropsReloadedRows = dropped
    }
  }

  /// #1027: a new title or favicon of a tab on a hidden page, in view or not, keeps every row the page has built, so
  /// the next swipe does not build them inside its first frame.
  func testATitleOrFaviconChangeKeepsAHiddenPagesRows() async throws {
    let (page, inView, outOfView) = try hiddenSpaceWithTabs()
    let (rows, outline) = try builtRows(page)
    XCTAssertGreaterThan(rows.count, 5)
    let favicon = Self.importedFaviconPNG(1, pixels: 32)
    for node in [inView, outOfView] {
      sidebar.updateTab(node, url: nil, title: "New title")
      try letAppKitDropReloadedRows()
      XCTAssertEqual(try builtRows(page).rows, rows, "a title change keeps the rows")
      let image = cell(of: node, in: outline)?.faviconView.image
      controller.sidebarController.setFavicons([node: favicon])
      await controller.sidebarController.settleFaviconDecodes()
      try letAppKitDropReloadedRows()
      XCTAssertEqual(try builtRows(page).rows, rows, "a favicon change keeps the rows")
      if node == inView {
        XCTAssertEqual(cell(of: node, in: outline)?.titleField.stringValue, "New title")
        XCTAssertFalse(cell(of: node, in: outline)?.faviconView.image === image, "the built cell has the new favicon")
      }
    }
    // The row that was out of view reads the new title when it is made.
    controller.pager.jump(to: 1)
    outline.scrollRowToVisible(try XCTUnwrap((0..<outline.numberOfRows).first {
      (outline.item(atRow: $0) as? OutlineItem)?.nodeID == outOfView
    }))
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    XCTAssertEqual(cell(of: outOfView, in: outline)?.titleField.stringValue, "New title")
  }

  /// #1027: a hidden page whose tab changes its title over and over, at rest and while the strip moves, keeps its
  /// rows and asks the pager for no layout, so no change costs a rebuild and nothing is left to run afterwards.
  func testRepeatedTitleChangesOnAHiddenPageBuildNothing() throws {
    let (page, inView, _) = try hiddenSpaceWithTabs()
    let pager = controller.pager
    let (rows, outline) = try builtRows(page)
    XCTAssertFalse(pager.needsLayout)
    for count in 0..<20 { sidebar.updateTab(inView, url: nil, title: "(\(count)) Inbox") }
    XCTAssertFalse(pager.needsLayout, "a title change at rest asks for no rebuild")
    try letAppKitDropReloadedRows()
    XCTAssertEqual(try builtRows(page).rows, rows)

    pager.beginTracking()
    XCTAssertTrue(page.isHidden, "no frame has shown it yet")
    sidebar.updateTab(inView, url: nil, title: "During the swipe")
    XCTAssertEqual(try builtRows(page).rows, rows)
    pager.track(delta: -20, at: 0.01)
    XCTAssertFalse(page.isHidden, "the swipe shows it")
    XCTAssertEqual(try builtRows(page).rows, rows, "the frame that shows it builds no row")
    XCTAssertEqual(cell(of: inView, in: outline)?.titleField.stringValue, "During the swipe")
    pager.jump(to: 0)
    try letAppKitDropReloadedRows()
    XCTAssertEqual(try builtRows(page).rows, rows, "the change during the swipe kept the rows")
  }

  /// #1027: a title or favicon change on the shown page, or on a page half in view in a swipe, reloads the row; leaving
  /// the page before AppKit has tidied up after that reload keeps the page's rows too.
  func testAPageLeftRightAfterAChangeKeepsItsRows() async throws {
    let (page, inView, _) = try hiddenSpaceWithTabs()
    let pager = controller.pager
    let favicon = Self.importedFaviconPNG(1, pixels: 32)
    for change in ["title", "favicon"] {
      for midSwipe in [false, true] {
        pager.jump(to: midSwipe ? 0 : 1)
        await finishPendingPasses()
        let rows = try builtRows(page).rows
        XCTAssertGreaterThan(rows.count, 5)
        if midSwipe {
          pager.beginTracking()
          pager.track(delta: -pager.bounds.width / 2, at: 0.01)
        }
        XCTAssertFalse(page.isHidden)
        if change == "title" {
          sidebar.updateTab(inView, url: nil, title: "Loaded, mid-swipe \(midSwipe)")
        } else {
          controller.sidebarController.setFavicons([inView: midSwipe ? favicon : Self.importedFaviconPNG(2, pixels: 32)])
          await controller.sidebarController.settleFaviconDecodes()
        }
        pager.jump(to: 0)
        XCTAssertTrue(page.isHidden)
        try letAppKitDropReloadedRows()
        XCTAssertEqual(try builtRows(page).rows, rows, "\(change), mid-swipe: \(midSwipe)")
      }
    }
  }

  /// #1027: on a hidden page a split's row follows its panes' titles and a folder's row its name, in the built cells,
  /// and the page keeps its rows. A tab that gets an X while the pointer rests on its row shows it.
  func testSplitFolderAndCloseButtonFollowAChangeOnAHiddenPage() throws {
    holdDrawAhead()
    let space = sidebar.addSpace(title: "Mixed", after: sidebar.spaceOrder[0])
    let url = try XCTUnwrap(URL(string: "https://site.example/"))
    let pinned = sidebar.addTab(url: url, title: "Pinned", in: .pinned(space))
    let folder = sidebar.addFolder(title: "Folder", in: .pinned(space))
    let split = sidebar.addSplit(in: .today(space))
    let pane = sidebar.addTab(url: url, title: "Left", in: .split(split))
    _ = sidebar.addTab(url: url, title: "Right", in: .split(split))
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    let page = controller.pager.pages[1]
    XCTAssertTrue(page.isHidden)
    let (rows, outline) = try builtRows(page)

    sidebar.updateTab(pane, url: nil, title: "New left")
    XCTAssertEqual(cell(of: split, in: outline)?.titleField.stringValue, "New left | Right")
    sidebar.renameNode(folder, to: "New folder")
    XCTAssertEqual(cell(of: folder, in: outline)?.titleField.stringValue, "New folder")

    let pinnedCell = try XCTUnwrap(cell(of: pinned, in: outline))
    try XCTUnwrap(pinnedCell.superview as? SidebarRowView).isHovered = true
    XCTAssertFalse(pinnedCell.isCloseButtonShown, "a pinned tab without a page has no X")
    controller.sidebarController.markLoaded(node: pinned)
    XCTAssertTrue(pinnedCell.isCloseButtonShown, "its page opened under the pointer")

    try letAppKitDropReloadedRows()
    XCTAssertEqual(try builtRows(page).rows, rows)
  }

  /// A hidden page whose rows change while the strip moves is not built mid-motion (that would sync the strip
  /// geometry inside a frame); it is built when the settle comes to rest.
  func testRowsChangedInAHiddenPageWhileTheStripMovesAreBuiltAtRest() async throws {
    let pager = controller.pager
    let dev = sidebar.spaceOrder[2]
    let page = pager.pages[2]
    pager.rowsAhead.finishForTesting()
    let before = try realizedRows(page)
    let restFrame = pager.strip.frame
    pager.reduceMotionForTesting = true
    pager.beginTracking()
    pager.track(delta: 20, at: 0.01)
    XCTAssertTrue(page.isHidden, "the strip rubber-bands before page 0; page 2 stays hidden")
    let syncs = pager.stripFrameSyncsForTesting
    for index in 0..<40 {
      _ = sidebar.addTab(url: URL(string: "https://dev\(index).example/")!, title: "Dev tab \(index)", in: .today(dev),
                         at: 0)
    }
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    XCTAssertEqual(pager.stripFrameSyncsForTesting, syncs, "no strip sync inside the motion")
    XCTAssertEqual(pager.strip.frame, restFrame, "no strip frame move inside the motion")
    XCTAssertNotEqual(pager.stripLayerShiftForTesting, 0, "the strip still moves on its layer translation")
    XCTAssertEqual(try realizedRows(page), before, "not built while the strip moves")
    let settled = expectation(description: "settled")
    pager.onSettleForTesting = { _ in settled.fulfill() }
    pager.endTracking()
    await fulfillment(of: [settled], timeout: 5)
    pager.onSettleForTesting = nil
    XCTAssertEqual(pager.index, 0)
    XCTAssertTrue(page.isHidden)
    XCTAssertGreaterThan(try realizedRows(page), before, "built at rest, before a switch shows it")
  }

  /// #1027: the same first swipe after a second of rest, when the main thread starts on a slow core, which is what
  /// this one is about: it is not kept busy (`busy`). The pages were
  /// drawn ahead before it, as in the app: here the draw-ahead's timer is stepped by hand and the window counts as in
  /// use, because a test process is never the active app.
  func testRestedFirstSwipeIntoAnImportedSpaceStaysUnderOneFrameOfMainThreadCPU() async throws {
    try PacingEnvironment.skipIfScreenBelow120Hz(fps: controller.window?.screen?.maximumFramesPerSecond ?? 0)
    await checkFirstSwipeIntoImportedSpace(tabs: 300, pixels: 256, rested: true)
  }

  /// #1027, without a clock or a rest: the first frame of a swipe into a page drawn ahead costs what it costs into a
  /// page that was just on screen, so nothing of it is drawn then. AppKit asks for no more `draw` or `updateLayer`
  /// calls for a page never drawn (its images are made at the commit), so the main thread's instructions are counted: unlike
  /// time, they do not depend on the core, its speed or other processes.
  func testTheFirstFrameIntoAPageDrawnAheadDrawsNothingOfIt() async throws {
    try XCTSkipIf(ThreadInstructions.now() == 0, "this machine does not count instructions")
    var cost: [String: Double] = [:]
    for page in ["warm-up", "never drawn", "drawn ahead", "just shown"] {
      await showImportedProfile(tabs: 300, pixels: 64)
      let pager = controller.pager
      if page == "drawn ahead" {
        drawAhead()
      } else if page == "just shown" {
        pager.jump(to: 1)
        await finishPendingPasses()
        pager.jump(to: 0)
      }
      await finishPendingPasses()
      XCTAssertTrue(pager.pages[1].isHidden)
      let before = try builtRows(pager.pages[1]).rows
      let start = ThreadInstructions.now()
      pager.beginTracking()
      pager.track(delta: -9, at: 0.01)
      controller.window?.contentView?.layoutSubtreeIfNeeded()
      controller.window?.displayIfNeeded()
      CATransaction.flush()
      cost[page] = Double(ThreadInstructions.now() - start) / 1e6
      XCTAssertFalse(pager.pages[1].isHidden)
      XCTAssertTrue(try before.isSubset(of: builtRows(pager.pages[1]).rows), "\(page): the rows were built before")
      pager.stopInteraction()
    }
    let never = try XCTUnwrap(cost["never drawn"]), ahead = try XCTUnwrap(cost["drawn ahead"])
    let shown = try XCTUnwrap(cost["just shown"])
    print(String(format: "spaceswipe.firstframe million-instructions never=%.1f ahead=%.1f shown=%.1f", never, ahead,
                 shown))
    XCTAssertGreaterThan(never, shown * 1.5, "drawing a page shows in the count, or this test guards nothing")
    XCTAssertLessThan(ahead, (never + shown) / 2, "the first frame drew the page")
  }

  /// Draws the neighbors ahead, the timer stepped by hand.
  private func drawAhead() {
    let ahead = controller.pager.drawAhead
    ahead.timerForTesting = { _ in }
    ahead.isInUse = { _ in true }
    ahead.isLowPower = { false }
    ahead.isMoving = { false }
    ahead.hasQueuedInput = { false }
    ahead.mouseButtonsDown = { false }
    ahead.request()
    for _ in 0..<10 where ahead.isWaiting { ahead.fire() }
    XCTAssertEqual(ahead.drawsForTesting, [1, 2], "the imported page and the one after it are drawn")
  }

  /// Draws the neighbors ahead, then leaves the window alone for one real second. No other test waits like this: here
  /// the rest is what is measured, because it is what slows the core down. It is not a wait for something, and nothing
  /// depends on it being exact. `testTheFirstFrameIntoAPageDrawnAheadDrawsNothingOfIt` guards the same without a clock.
  private func drawAheadAndRest() async {
    drawAhead()
    let rested = expectation(description: "a second of rest")
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { rested.fulfill() }
    await fulfillment(of: [rested], timeout: 10)
  }

  private func checkFirstSwipeIntoImportedSpace(tabs: Int, pixels: Int, intoOpenWindow: Bool = false,
                                                rested: Bool = false, keptBusy: Bool = false) async {
    func coldSwipe() async -> [Pass] {
      await showImportedProfile(tabs: tabs, pixels: pixels, intoOpenWindow: intoOpenWindow)
      if rested { await drawAheadAndRest() }
      return await swipe(delta: -9)
    }
    keepsBusy = keptBusy
    let cold = await coldSwipe()
    XCTAssertEqual(controller.pager.index, 1, "the swipe landed on the imported Space")
    _ = await swipe(delta: 9)
    let warm = await swipe(delta: -9)
    keepsBusy = false
    if keptBusy {
      checkInstructions("importedswipe", [[cold]], moving: 36, atRest: 47)
      // After the gate: the first of these swipes fills caches of the whole process, which is part of its cost.
      printSlowCore("importedswipe", "first-swipe", seconds: longestMoving([[await coldSwipe()]]))
    }
    /// Passes from the swipe's first frame on, and the ones before it, without the one that comes to rest.
    func split(_ all: [Pass]) -> (begin: [Pass], frames: [Pass]) {
      let passes = all.filter { !$0.atRest }
      let first = passes.firstIndex { $0.frame == 0 } ?? passes.count
      return (Array(passes[..<first]), Array(passes[first...]))
    }
    func worst(_ passes: [Pass]) -> Double { (passes.map(\.cpu).max() ?? 0) * 1000 }
    func frame0(_ passes: [Pass]) -> Double { (passes.filter { $0.frame == 0 }.map(\.cpu).max() ?? 0) * 1000 }
    print((rested ? "rested." : "") + String(format: "importedswipe.cost tabs=%d pixels=%d live=%d coldBeginMs=%.2f "
                 + "coldFramesMaxMs=%.2f "
                 + "coldFrame0Ms=%.2f warmBeginMs=%.2f warmFramesMaxMs=%.2f warmFrame0Ms=%.2f", tabs, pixels, intoOpenWindow ? 1 : 0,
                 worst(split(cold).begin), worst(split(cold).frames), frame0(cold), worst(split(warm).begin),
                 worst(split(warm).frames), frame0(warm)))
    XCTAssertFalse(split(cold).begin.isEmpty, "the probe saw the pass that begins the first swipe")
    PacingEnvironment.checkCPUGate(rested ? "rested.importedswipe" : "importedswipe", [
      .init(label: "first-swipe-begin", seconds: worst(split(cold).begin) / 1000, budget: FrameStats().designBudget,
            failure: "the pass that begins the first swipe into the imported Space took a whole 120 Hz frame of "
              + "main-thread CPU"),
      .init(label: "first-swipe-frame", seconds: worst(split(cold).frames) / 1000, budget: FrameStats().designBudget,
            failure: "a frame of the first swipe into the imported Space took a whole 120 Hz frame of main-thread CPU"),
    ], gate: Self.self, in: self)
  }
}
