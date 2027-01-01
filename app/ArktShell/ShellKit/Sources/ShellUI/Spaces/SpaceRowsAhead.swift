import AppKit
import Motion

/// Builds the rows of the hidden Spaces after a new window's first frame. Built before it, as they were (#297), they
/// made the frame wait for Spaces nobody sees yet.
///
/// One page at a time, the nearest first, each in a run loop pass of its own, so input and frames get their turn
/// between two. The pages a swipe can show (`SpacePagerView.beginTracking`) are built right after the first frame.
/// Those further away also wait while something moves. A swipe or a switch builds the pages it needs by itself, at
/// once, and this goes on when the strip rests again.
@MainActor
final class SpaceRowsAhead {
  /// Between two pages: a frame at 120 Hz.
  static let pause: TimeInterval = 1.0 / 120
  /// After input that is not handled yet, or while something moves.
  static let retry: TimeInterval = 0.05
  /// How far a swipe can reach.
  static let reach = 2

  /// Weak: looking for queued input runs the run loop, and a window that just closed can be freed in it.
  private weak var pager: SpacePagerView?
  private var waiting: Set<ObjectIdentifier> = []
  private var timer: Timer?
  /// `fire()` is under way: a timer or a layout inside its look for input starts nothing.
  private var isFiring = false

  /// Tests: takes the timer's place; gets the delay, or nil when nothing waits. The test calls `fire()`.
  var timerForTesting: (@MainActor (TimeInterval?) -> Void)?
  var isMoving: @MainActor () -> Bool = { MainThreadMotion.isRunning }
  var hasQueuedInput: @MainActor () -> Bool = {
    NSApp.nextEvent(matching: SpaceDrawAhead.input, until: .distantPast, inMode: .default, dequeue: false) != nil
  }

  init(pager: SpacePagerView) { self.pager = pager }

  isolated deinit { timer?.invalidate() }

  var isEmpty: Bool { waiting.isEmpty }

  func contains(_ page: NSView) -> Bool { waiting.contains(ObjectIdentifier(page)) }

  /// Takes these pages; `request()` starts with them.
  func add(_ pages: [NSView]) { waiting.formUnion(pages.map(ObjectIdentifier.init)) }

  /// `page` has its rows now, or needs none.
  func remove(_ page: NSView) { waiting.remove(ObjectIdentifier(page)) }

  /// Pages that left the pager: a new page may get the address of one.
  func pagesChanged() { waiting.formIntersection((pager?.pages ?? []).map(ObjectIdentifier.init)) }

  /// The strip rests, or pages were added.
  func request() {
    guard timer == nil, !isFiring, !waiting.isEmpty, canBuild else { return }
    setTimer(0)
  }

  /// Builds the nearest page that waits, or puts it off.
  func fire() {
    guard !isFiring else { return }
    isFiring = true
    defer { isFiring = false }
    let hasInput = hasQueuedInput()
    guard canBuild, let (page, distance) = nearest else { return stop() }        // the strip's rest asks again
    if hasInput || (distance > Self.reach && isMoving()) { return setTimer(Self.retry) }
    build(page)
    if waiting.isEmpty { stop() } else { setTimer(Self.pause) }
  }

  /// Tests: builds every page that waits, now.
  func finishForTesting() {
    while let (page, _) = nearest { build(page) }
    stop()
  }

  private var canBuild: Bool { pager.map { $0.window != nil && !$0.isInteracting } ?? false }

  private func build(_ page: Int) {
    guard let pager else { return }
    pager.preparePageForDisplay(page)
    remove(pager.pages[page])                              // also when it could not be built, or this never ends
  }

  private var nearest: (page: Int, distance: Int)? {
    guard let pager else { return nil }
    // A page that was shown since has built its rows itself.
    for page in pager.pages where !page.isHidden { remove(page) }
    return pager.pages.indices.filter { contains(pager.pages[$0]) }.map { ($0, abs($0 - pager.index)) }
      .min { $0.1 < $1.1 }
  }

  private func setTimer(_ delay: TimeInterval) {
    if let timerForTesting { return timerForTesting(delay) }
    timer?.invalidate()
    // Default mode only: nothing is built while a menu or another tracking loop runs.
    let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.timer = nil
        self?.fire()
      }
    }
    RunLoop.main.add(timer, forMode: .default)
    self.timer = timer
  }

  private func stop() {
    timer?.invalidate()
    timer = nil
    timerForTesting?(nil)
  }
}
