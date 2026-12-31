import AppKit
import EngineAPITestSupport

/// Keeps the main thread busy between its run loop passes, so a CPU gate measures its passes on a fast core.
///
/// A test's main thread sleeps most of the time, and macOS then runs its next pass on an efficiency core at a low
/// clock: the same instructions take three times as long or more. How often that happens is up to macOS, so a gate that
/// measures such passes fails and passes without a change in the code. The pauses are outside every measured pass: a
/// `MainThreadBusyProbe` started before `keep()` has ended its pass when the pause begins.
@MainActor
final class BusyMainThread {
  /// Most of a 120 Hz frame. With 4 ms the longest passes of a Space switch still ran on a slow core (6.0 to 7.8 ms),
  /// with 6 ms or more they did not (2.4 to 4.3 ms).
  private static let pause: CFTimeInterval = 0.006

  private var observer: CFRunLoopObserver?
  private var openedAt: UInt64?
  /// When the last pause began, and how many there were.
  private(set) var pausedAt: CFTimeInterval = 0
  private(set) var pauses = 0
  /// The instructions each pass took since the last `keep()`; zeros where the machine does not count them.
  private(set) var instructions: [UInt64] = []
  var mostInstructions: UInt64 { instructions.max() ?? 0 }

  /// Call it after each `start()` of a probe: of two observers with the same order, the one added last runs last.
  func keep() {
    stop()
    instructions = []
    openedAt = ThreadInstructions.now()                       // the pass this is called from, as the probe does
    let activities = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
    let observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, CFIndex.max) { [weak self] _, activity in
      MainActor.assumeIsolated { self?.observe(activity) }
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    self.observer = observer
  }

  func stop() {
    observer.map(CFRunLoopObserverInvalidate)
    observer = nil
  }

  isolated deinit { stop() }

  private func observe(_ activity: CFRunLoopActivity) {
    if activity.contains(.afterWaiting) {
      openedAt = ThreadInstructions.now()
      return
    }
    if let openedAt { instructions.append(ThreadInstructions.now() - openedAt) }
    openedAt = nil
    pauses += 1
    pausedAt = CACurrentMediaTime()
    while CACurrentMediaTime() < pausedAt + Self.pause {}
  }
}
