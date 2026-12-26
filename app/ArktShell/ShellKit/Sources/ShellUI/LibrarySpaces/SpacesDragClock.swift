import AppKit
import Motion

/// Frames while a drag rests near an edge of the board. The scroll does not wait for the drag's own updates: they need
/// not come while the pointer stands still.
@MainActor
final class SpacesDragClock {
  /// One frame of `seconds`; false: nothing is left to scroll, and the clock stops.
  var onFrame: (@MainActor (_ seconds: Double) -> Bool)?
  /// Tests turn this off and step the scroll by hand.
  var drivesDisplayLink = true
  private var link: CADisplayLink?
  private var last: CFTimeInterval?

  var isRunning: Bool { link != nil }

  isolated deinit { link?.invalidate() }

  func start(in view: NSView) {
    guard drivesDisplayLink, link == nil, view.window != nil else { return }
    let target = SpacesDragClockTarget { [weak self] link in self?.tick(link) }
    let link = view.displayLink(target: target, selector: #selector(SpacesDragClockTarget.tick(_:)))
    link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
    link.add(to: .main, forMode: .common)
    MainThreadMotion.track(link)
    self.link = link
  }

  func stop() {
    link?.invalidate()
    link = nil
    last = nil
  }

  private func tick(_ link: CADisplayLink) {
    guard link === self.link else { return link.invalidate() }
    let now = link.targetTimestamp, seconds = now - (last ?? link.timestamp)
    last = now
    if onFrame?(seconds) != true { stop() }
  }
}

/// Display-link target that does not retain the clock.
@MainActor
private final class SpacesDragClockTarget: NSObject {
  let onTick: @MainActor (CADisplayLink) -> Void
  init(_ onTick: @escaping @MainActor (CADisplayLink) -> Void) { self.onTick = onTick }
  @objc func tick(_ link: CADisplayLink) { onTick(link) }
}
