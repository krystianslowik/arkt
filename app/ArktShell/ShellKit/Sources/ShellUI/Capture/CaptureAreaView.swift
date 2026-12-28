import AppKit

/// The frame of a capture (#646): a white edge and eight round handles over the clear part of the scrim. It takes the
/// keyboard and is what VoiceOver adjusts; the overlay around it takes the pointer and the keys. Without a frame it
/// lies over the whole page and draws nothing.
@MainActor
final class CaptureAreaView: NSView {
  private let edge = CALayer()
  let handles = CaptureGeometry.Handle.all.map { _ in ShadowPathLayer() }
  /// The frame in the overlay; nil: none is drawn.
  private(set) var area: CGRect?
  /// VoiceOver's increment (true) and decrement.
  var onAdjust: @MainActor (Bool) -> Void = { _ in }

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.masksToBounds = false
    edge.borderColor = CGColor(gray: 1, alpha: 1)
    edge.borderWidth = 1
    layer?.addSublayer(edge)
    for handle in handles {
      handle.backgroundColor = CGColor(gray: 1, alpha: 1)
      handle.cornerRadius = CaptureGeometry.handleCorner
      handle.cornerCurve = .circular
      (handle.shadowColor, handle.shadowOpacity) = (CGColor(gray: 0, alpha: 1), 0.35)
      (handle.shadowRadius, handle.shadowOffset) = (1.5, CGSize(width: 0, height: 0.5))
      layer?.addSublayer(handle)
    }
    setAccessibilityElement(true)
    setAccessibilityRole(.slider)
    setAccessibilityLabel("Selected area")
    setAccessibilityIdentifier(AXID.Capture.area)
    show(nil, in: bounds)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }
  override var focusRingType: NSFocusRingType { get { .none } set {} }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  func show(_ area: CGRect?, in page: CGRect) {
    self.area = area
    ArchiveMotion.set {
      frame = area ?? page
      edge.isHidden = area == nil
      edge.frame = bounds
      for (layer, handle) in zip(handles, CaptureGeometry.Handle.all) {
        layer.isHidden = area == nil
        layer.bounds = CGRect(x: 0, y: 0, width: CaptureGeometry.handle, height: CaptureGeometry.handle)
        layer.position = handle.center(on: bounds)
      }
    }
    setAccessibilityValue(Self.spoken(area))
  }

  static func spoken(_ area: CGRect?) -> String {
    area.map { "\(Int($0.width)) by \(Int($0.height)) points" } ?? "The visible page"
  }

  override func accessibilityPerformIncrement() -> Bool {
    onAdjust(true)
    return true
  }

  override func accessibilityPerformDecrement() -> Bool {
    onAdjust(false)
    return true
  }
}

/// The frame's size, "400 × 190", in white on a dark plate.
@MainActor
final class CaptureReadoutView: NSView {
  private static let padding: CGFloat = 8
  private static let font = NSFont.monospacedDigitSystemFont(ofSize: ShellType.chip.size, weight: .medium)

  var text = "" { didSet { if text != oldValue { needsDisplay = true } } }

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    hideFromAccessibility()                  // the frame says its size
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  private var drawn: NSAttributedString {
    NSAttributedString(string: text, attributes: [.font: Self.font, .foregroundColor: NSColor.white])
  }

  var width: CGFloat { ceil(drawn.size().width) + 2 * Self.padding }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func draw(_ dirtyRect: NSRect) {
    ShellTokens.captureReadout.nsColor().setFill()
    ControlStyle.bezier(in: bounds, corner: ControlStyle.smallCorner).fill()
    let size = drawn.size()
    drawn.draw(at: NSPoint(x: Self.padding, y: ((bounds.height - size.height) / 2).rounded()))
  }
}
