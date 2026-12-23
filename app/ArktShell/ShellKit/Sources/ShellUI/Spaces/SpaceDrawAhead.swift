import AppKit
import Motion

/// What a page's drawing depends on. A title or favicon is not part of it: the page redraws only that row (#1027).
public struct SpacePageDrawState: Equatable {
  var size: NSSize
  var scale: CGFloat
  var flavor: ThemeFlavor
  var rowsGeneration: Int
  var scroll: NSPoint
}

/// Draws the Space pages next to the shown one before a swipe shows them (#1027). AppKit makes a view's images only
/// when its layer is committed visible inside the clip, so the first frame of a swipe drew the whole page, on a core
/// slowed down by the rest before it.
///
/// One page per block, nearest first, and only after a quiet moment: no input for `quiet` seconds and nothing moving on
/// the main thread. The block cannot be split (showing and hiding a page costs half of it), so anything that moves puts
/// it off.
///
/// Nothing runs while no neighbor is stale, nor while the window is covered or has a sheet, the sidebar is hidden, the
/// app is in the background, or in low power mode; the end of each of these asks again. While a page waits, every input
/// in the app moves one timer's date, so typing or scrolling wakes nothing extra.
@MainActor
final class SpaceDrawAhead {
  static let quiet: TimeInterval = 1
  /// Between two pages, so other work gets its turn.
  static let pause: TimeInterval = 0.1
  /// What counts as input. AppKit's own events (`.appKitDefined`, `.periodic` and the like) come at rest too.
  static let input: NSEvent.EventTypeMask = [
    .keyDown, .keyUp, .flagsChanged, .mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown,
    .rightMouseUp, .rightMouseDragged, .otherMouseDown, .otherMouseUp, .otherMouseDragged, .scrollWheel, .gesture,
    .beginGesture, .endGesture, .magnify, .smartMagnify, .rotate, .swipe, .pressure, .tabletPoint,
  ]
  /// Failed draws in a row after which it gives up until something changes.
  static let tries = 3
  /// The neighbors, and the page after each, which a settle's overshoot can show.
  static let reach = [1, -1, 2, -2]

  private unowned let pager: SpacePagerView
  private var drawn: [ObjectIdentifier: SpacePageDrawState] = [:]
  private weak var lastShown: NSView?
  private(set) var isWaiting = false
  private var failures = 0
  /// What the pages were like when it gave up. A failed draw can cause a layout, which asks again: without this it
  /// would go on for ever.
  private var gaveUpOn: Situation?
  private var timer: Timer?
  private var inputMonitor: Any?
  private var observers: [NSObjectProtocol] = []
  /// Tests: the pages drawn ahead so far, by index.
  private(set) var drawsForTesting: [Int] = []

  /// Tests: takes the timer's place; gets the delay, or nil when the wait ends. The test calls `fire()`.
  var timerForTesting: (@MainActor (TimeInterval?) -> Void)?
  /// Draws a page; false if it could not.
  var draw: @MainActor (Int) -> Bool
  var isLowPower: @MainActor () -> Bool = { ProcessInfo.processInfo.isLowPowerModeEnabled }
  var isInUse: @MainActor (NSWindow) -> Bool = {
    NSApp.isActive && $0.occlusionState.contains(.visible) && $0.attachedSheet == nil
  }
  var hasQueuedInput: @MainActor () -> Bool = {
    NSApp.nextEvent(matching: SpaceDrawAhead.input, until: .distantPast, inMode: .default, dequeue: false) != nil
  }
  var isMoving: @MainActor () -> Bool = { MainThreadMotion.isRunning }
  var mouseButtonsDown: @MainActor () -> Bool = { NSEvent.pressedMouseButtons != 0 }

  init(pager: SpacePagerView) {
    self.pager = pager
    draw = { [unowned pager] in pager.drawHiddenPage($0) }
  }

  isolated deinit {
    stopWaiting()
    observers.forEach(NotificationCenter.default.removeObserver)
  }

  /// The pager moved to `window`: watches for the moments drawing becomes possible again.
  func windowChanged(_ window: NSWindow?) {
    observers.forEach(NotificationCenter.default.removeObserver)
    observers = []
    guard let window else { return stopWaiting() }
    for (name, object) in [(NSWindow.didChangeOcclusionStateNotification, window as AnyObject?),
                           (NSWindow.didEndSheetNotification, window),
                           (NSApplication.didBecomeActiveNotification, nil),
                           (.NSProcessInfoPowerStateDidChange, nil)] {
      observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) {
        [weak self] _ in MainActor.assumeIsolated { self?.request() }
      })
    }
  }

  /// The pager came to rest, or a page's look may have changed. Starts one wait if a neighbor is stale; a wait under
  /// way goes on as it is.
  func request() {
    guard !pager.isInteracting else { return }              // its rest asks again
    let canDraw = canDraw
    // A page is drawn as it was when it left the screen. Shown where nobody sees it, such as under a hidden sidebar or
    // before a launch restores the last Space, it was not drawn.
    if canDraw, let lastShown, let state = (lastShown as? SpacePagerPage)?.drawState {
      drawn[ObjectIdentifier(lastShown)] = state
    }
    // A page that changed and changed back lost its images on the way.
    for i in pager.pages.indices where drawn[ObjectIdentifier(pager.pages[i])] != state(i) {
      drawn[ObjectIdentifier(pager.pages[i])] = nil
    }
    lastShown = canDraw && pager.pages.indices.contains(pager.index) ? pager.pages[pager.index] : nil
    if !canDraw || gaveUpOn != situation { gaveUpOn = nil }
    guard !isWaiting, canDraw, gaveUpOn == nil, nextStale != nil else { return }
    isWaiting = true
    failures = 0
    // Seen only by this app's events, which is enough: input to another app makes this one inactive.
    inputMonitor = NSEvent.addLocalMonitorForEvents(matching: Self.input) { [weak self] event in
      self?.inputArrived()
      return event
    }
    setTimer(Self.quiet)
  }

  /// Input while a page waits: the quiet second starts over.
  func inputArrived() {
    if isWaiting { setTimer(Self.quiet) }
  }

  /// The wait is over: draws one page, or waits on if something moves.
  func fire() {
    guard isWaiting else { return }
    // Input that arrived but is not handled yet goes first.
    if hasQueuedInput() { return setTimer(Self.quiet) }
    // A layout or a swipe under way asks again at its end.
    guard isWaiting, canDraw, !pager.isInteracting, !pager.needsLayout, let next = nextStale
    else { return stopWaiting() }
    // A drag that pauses is still a drag.
    guard !mouseButtonsDown(), !isMoving() else { return setTimer(Self.quiet) }
    guard draw(next) else {
      failures += 1
      guard failures >= Self.tries else { return setTimer(Self.quiet) }
      gaveUpOn = situation
      return stopWaiting()
    }
    failures = 0
    drawsForTesting.append(next)
    drawn[ObjectIdentifier(pager.pages[next])] = state(next)
    if nextStale == nil { stopWaiting() } else { setTimer(Self.pause) }
  }

  private var canDraw: Bool {
    pager.window.map(isInUse) ?? false && !pager.isHiddenOrHasHiddenAncestor && !isLowPower()
  }

  private func state(_ i: Int) -> SpacePageDrawState? { (pager.pages[i] as? SpacePagerPage)?.drawState }

  private struct Situation: Equatable {
    var index: Int
    var pages: [ObjectIdentifier]
    var states: [SpacePageDrawState?]
  }

  private var situation: Situation {
    Situation(index: pager.index, pages: pager.pages.map(ObjectIdentifier.init), states: pager.pages.indices.map(state))
  }

  private var nextStale: Int? {
    Self.reach.map { pager.index + $0 }.first { i in
      guard pager.pages.indices.contains(i), pager.pages[i].isHidden, let now = state(i) else { return false }
      return drawn[ObjectIdentifier(pager.pages[i])] != now
    }
  }

  /// A page that left the pager: a new page may get its address.
  func pagesChanged() {
    let ids = Set(pager.pages.map(ObjectIdentifier.init))
    drawn = drawn.filter { ids.contains($0.key) }
    if let page = lastShown, !ids.contains(ObjectIdentifier(page)) { lastShown = nil }
  }

  private func setTimer(_ delay: TimeInterval) {
    if let timerForTesting { return timerForTesting(delay) }
    let date = Date(timeIntervalSinceNow: delay)
    if let timer { timer.fireDate = date; return }
    // Default mode only: it does not fire while a menu or another tracking loop runs, whose events no monitor sees.
    // Held back by one, or by a busy main thread, it fires late: then the moment is not known to be quiet.
    let timer = Timer(fire: date, interval: 0, repeats: false) { [weak self] timer in
      let late = Date.now.timeIntervalSince(timer.fireDate)
      MainActor.assumeIsolated {
        guard let self else { return }
        self.timer = nil
        if late > Self.pause { self.setTimer(Self.quiet) } else { self.fire() }
      }
    }
    RunLoop.main.add(timer, forMode: .default)
    self.timer = timer
  }

  private func stopWaiting() {
    isWaiting = false
    timer?.invalidate()
    timer = nil
    if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }
    inputMonitor = nil
    timerForTesting?(nil)
  }
}
