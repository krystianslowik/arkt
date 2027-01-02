import AppKit

/// The page loading line on a card's top edge (#649, #1173, design/page-loading/README.md, direction A): a 2 pt ink
/// line, 34 % of the card wide, that sweeps from left to right. Core Animation runs all of it: `container` carries the
/// fade, `line` the loop, and the main thread does nothing between a start, a resize and an end.
///
/// With Reduce Motion the line is still, as wide as the card, and breathes in opacity.
///
/// A view, not a bare layer: AppKit keeps its place above the page in the card, where it puts a bare layer behind the
/// views' own. Clicks go through it.
final class LoadingEdgeView: NSView {
  static let height: CGFloat = 2
  static let widthFraction: CGFloat = 0.34
  static let sweepDuration: CFTimeInterval = 1.4
  /// There and back.
  static let breatheDuration: CFTimeInterval = 1.6
  static let breatheLow: Float = 0.35
  static let fadeDuration: CFTimeInterval = PageLoadingModel.fadeOut
  /// Both loops run at an even 60 Hz. While the line swept at the default rate, a display link measured two to three
  /// times as many single late frames (20.83 ms), with the main thread idle; 80 to 120 did not clearly help (#649,
  /// #1134). The Reduce Motion loop has the same rate but was not measured.
  static let loopFrameRate = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
  static let loopKey = "loop"
  static let fadeKey = "fade"
  /// What VoiceOver says when the line appears, and the card's value while it shows.
  static let spoken = "Loading"

  let container = CALayer()
  let line = CALayer()
  private(set) var isShown = false
  /// When the running loop began, in `line`'s time; kept over a resize so the line does not jump back.
  private var loopStart: CFTimeInterval = 0
  private var reducesMotion = false
  /// Tests: how many times a loop was put on the line.
  private(set) var loopsStartedForTesting = 0

  init() {
    super.init(frame: .zero)
    wantsLayer = true
    autoresizingMask = []
    container.isHidden = true
    container.opacity = 0
    container.anchorPoint = .zero
    line.anchorPoint = .zero
    line.cornerRadius = Self.height / 2
    container.addSublayer(line)
    layer?.addSublayer(container)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  func setColor(_ color: CGColor) { withoutActions { line.backgroundColor = color } }

  /// Puts the line on the top edge of `bounds` (a view that is not flipped).
  func place(in bounds: CGRect) {
    let edge = CGRect(x: bounds.minX, y: bounds.maxY - Self.height, width: bounds.width, height: Self.height)
    guard frame != edge else { return }
    let widthChanged = frame.width != edge.width
    frame = edge
    withoutActions { container.frame = CGRect(origin: .zero, size: edge.size) }
    if widthChanged, !container.isHidden { runLoop() }
  }

  /// Fades the line in. A line on its way out turns back from the opacity it has; its loop runs on.
  func show(reduceMotion: Bool) {
    guard !isShown else { return }
    isShown = true
    if container.isHidden {
      withoutActions { container.isHidden = false }
      reducesMotion = reduceMotion
      loopStart = line.convertTime(CACurrentMediaTime(), from: nil)
      runLoop()
    }
    fade(to: 1)
  }

  /// Fades the line out; `takeDown()` ends it.
  func fadeOut() {
    guard isShown else { return }
    isShown = false
    fade(to: 0)
  }

  /// Takes the line off at once and stops its loop.
  func takeDown() {
    isShown = false
    guard !container.isHidden else { return }
    container.removeAllAnimations()
    line.removeAllAnimations()
    withoutActions {
      container.opacity = 0
      container.isHidden = true
    }
  }

  private func fade(to opacity: Float) {
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = container.presentation()?.opacity ?? container.opacity
    fade.toValue = opacity
    fade.duration = Self.fadeDuration
    fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
    withoutActions { container.opacity = opacity }
    container.add(fade, forKey: Self.fadeKey)
  }

  private func runLoop() {
    loopsStartedForTesting += 1
    let width = container.bounds.width * (reducesMotion ? 1 : Self.widthFraction)
    withoutActions { line.frame = CGRect(x: 0, y: 0, width: width, height: Self.height) }
    let loop: CABasicAnimation
    if reducesMotion {
      loop = CABasicAnimation(keyPath: "opacity")
      loop.fromValue = Self.breatheLow
      loop.toValue = Float(1)
      loop.autoreverses = true
      loop.duration = Self.breatheDuration / 2
      loop.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    } else {
      loop = CABasicAnimation(keyPath: "transform.translation.x")
      loop.fromValue = -width
      loop.toValue = 3 * width
      loop.duration = Self.sweepDuration
      loop.timingFunction = CAMediaTimingFunction(controlPoints: 0.45, 0, 0.55, 1)
    }
    loop.repeatCount = .infinity
    loop.preferredFrameRateRange = Self.loopFrameRate
    loop.beginTime = loopStart
    loop.isRemovedOnCompletion = false                     // else a trip to the background ends it
    line.add(loop, forKey: Self.loopKey)
  }

  private func withoutActions(_ body: () -> Void) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    body()
    CATransaction.commit()
  }
}
