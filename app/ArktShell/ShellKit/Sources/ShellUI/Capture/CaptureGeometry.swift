import CoreGraphics

/// Where the parts of a capture go (#646, design/capture): the frame, its handles, the size readout, the dock and the
/// pixels the frame stands for. Everything is in the overlay's own points, from its top left corner.
enum CaptureGeometry {
  /// The least a frame can be on either side; a smaller drag is a click.
  static let minimumSide: CGFloat = 8
  static let handle: CGFloat = 10
  /// Half its size: the handles are round.
  static let handleCorner: CGFloat = 5
  /// How far from a handle's center a press still takes it.
  static let handleReach: CGFloat = 12
  static let readoutHeight: CGFloat = 22
  /// From the readout's top to the frame's top edge.
  static let readoutLift: CGFloat = 28
  static let dockGap: CGFloat = 12
  static let dockHeight = ControlStyle.barHeight
  /// What stays free between the dock or the readout and the page's edge.
  static let margin: CGFloat = 8

  /// The eight handles, by the edges they move: -1 leading or top, 1 trailing or bottom, 0 neither.
  struct Handle: Hashable, Sendable {
    var x: Int
    var y: Int

    static let all: [Handle] = [-1, 0, 1].flatMap { y in [-1, 0, 1].map { Handle(x: $0, y: y) } }
      .filter { $0.x != 0 || $0.y != 0 }

    func center(on frame: CGRect) -> CGPoint {
      CGPoint(x: frame.midX + CGFloat(x) * frame.width / 2, y: frame.midY + CGFloat(y) * frame.height / 2)
    }
  }

  /// The handle at `point`; the nearest one where a small frame's handles are close together.
  static func handle(at point: CGPoint, on frame: CGRect) -> Handle? {
    let near = Handle.all.map { handle -> (Handle, CGFloat) in
      let center = handle.center(on: frame)
      return (handle, hypot(center.x - point.x, center.y - point.y))
    }.min { $0.1 < $1.1 }
    guard let near, near.1 <= handleReach else { return nil }
    return near.0
  }

  /// The frame between two points, on whole points and inside `bounds`.
  static func frame(from start: CGPoint, to end: CGPoint, in bounds: CGRect) -> CGRect {
    let (a, b) = (clamped(start, to: bounds), clamped(end, to: bounds))
    return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
  }

  static func isUsable(_ frame: CGRect) -> Bool { frame.width >= minimumSide && frame.height >= minimumSide }

  /// `frame` with `handle` dragged by `offset`: its edges follow, never closer than `minimumSide` to the other side.
  static func resized(_ frame: CGRect, _ handle: Handle, by offset: CGSize, in bounds: CGRect) -> CGRect {
    func span(_ low: CGFloat, _ high: CGFloat, _ edge: Int, _ offset: CGFloat, _ limit: ClosedRange<CGFloat>)
      -> (CGFloat, CGFloat) {
      switch edge {
      case ..<0: (min(max(low + offset.rounded(), limit.lowerBound), high - minimumSide), high)
      case 1...: (low, max(min(high + offset.rounded(), limit.upperBound), low + minimumSide))
      default: (low, high)
      }
    }
    let x = span(frame.minX, frame.maxX, handle.x, offset.width, bounds.minX...bounds.maxX)
    let y = span(frame.minY, frame.maxY, handle.y, offset.height, bounds.minY...bounds.maxY)
    return CGRect(x: x.0, y: y.0, width: x.1 - x.0, height: y.1 - y.0)
  }

  /// `frame` moved by `offset`, kept whole inside `bounds`.
  static func moved(_ frame: CGRect, by offset: CGSize, in bounds: CGRect) -> CGRect {
    var frame = frame
    frame.origin.x = min(max(frame.minX + offset.width.rounded(), bounds.minX),
                         max(bounds.minX, bounds.maxX - frame.width))
    frame.origin.y = min(max(frame.minY + offset.height.rounded(), bounds.minY),
                         max(bounds.minY, bounds.maxY - frame.height))
    return frame
  }

  /// `frame` larger (or smaller) by `step` on both sides about its center, for VoiceOver's increment and decrement.
  static func grown(_ frame: CGRect, by step: CGFloat, in bounds: CGRect) -> CGRect {
    let (width, height) = (min(max(frame.width + step, minimumSide), bounds.width),
                           min(max(frame.height + step, minimumSide), bounds.height))
    let grown = CGRect(x: (frame.midX - width / 2).rounded(), y: (frame.midY - height / 2).rounded(), width: width,
                       height: height)
    return moved(grown, by: .zero, in: bounds)
  }

  /// The frame the arrow keys start from when none is drawn: the middle of the page, half as wide and as high.
  static func initialFrame(in bounds: CGRect) -> CGRect {
    bounds.insetBy(dx: (bounds.width / 4).rounded(), dy: (bounds.height / 4).rounded()).integral
  }

  /// `frame` after the page changed its size: whole inside the new bounds, smaller only when it no longer fits.
  static func fitted(_ frame: CGRect, in bounds: CGRect) -> CGRect {
    var frame = frame
    frame.size = CGSize(width: min(frame.width, bounds.width), height: min(frame.height, bounds.height))
    return moved(frame, by: .zero, in: bounds)
  }

  /// Under the frame at its leading edge; above it when there is no room below, and inside at its bottom when there is
  /// none above either.
  static func dockFrame(for frame: CGRect, width: CGFloat, in bounds: CGRect) -> CGRect {
    let x = min(max(frame.minX, bounds.minX + margin), max(bounds.minX + margin, bounds.maxX - margin - width))
    let y = switch dockPlace(for: frame, in: bounds) {
    case .below: frame.maxY + dockGap
    case .above: frame.minY - dockGap - dockHeight
    case .inside: frame.maxY - dockGap - dockHeight
    }
    return CGRect(x: x, y: y, width: width, height: dockHeight)
  }

  /// Where the dock is while no frame is drawn: in the middle at the page's bottom.
  static func dockFrame(width: CGFloat, in bounds: CGRect) -> CGRect {
    CGRect(x: max(bounds.minX + margin, (bounds.midX - width / 2).rounded()),
           y: bounds.maxY - dockGap - dockHeight, width: width, height: dockHeight)
  }

  enum DockPlace { case below, above, inside }

  static func dockPlace(for frame: CGRect, in bounds: CGRect) -> DockPlace {
    if frame.maxY + dockGap + dockHeight + margin <= bounds.maxY { return .below }
    return frame.minY - dockGap - dockHeight - margin >= bounds.minY ? .above : .inside
  }

  /// Over the frame's top edge at its leading side; inside the frame when the page ends there or the dock is there.
  static func readoutFrame(for frame: CGRect, width: CGFloat, in bounds: CGRect) -> CGRect {
    let fits = frame.minY - readoutLift >= bounds.minY && dockPlace(for: frame, in: bounds) != .above
    let y = fits ? frame.minY - readoutLift : frame.minY + margin
    let x = min(max(frame.minX + (fits ? 0 : margin), bounds.minX), max(bounds.minX, bounds.maxX - width))
    return CGRect(x: x, y: y, width: width, height: readoutHeight)
  }

  /// The part of an image of the page that `frame` stands for; the image has its own size, so by proportion. Whole
  /// pixels, all of them inside the image. Nil for a frame outside the page.
  static func pixels(of frame: CGRect, page: CGSize, image: CGSize) -> CGRect? {
    guard page.width > 0, page.height > 0 else { return nil }
    let (x, y) = (image.width / page.width, image.height / page.height)
    let scaled = CGRect(x: (frame.minX * x).rounded(), y: (frame.minY * y).rounded(),
                        width: (frame.width * x).rounded(), height: (frame.height * y).rounded())
    let part = scaled.intersection(CGRect(origin: .zero, size: image))
    return part.isNull || part.width < 1 || part.height < 1 ? nil : part
  }

  private static func clamped(_ point: CGPoint, to bounds: CGRect) -> CGPoint {
    CGPoint(x: min(max(point.x.rounded(), bounds.minX), bounds.maxX),
            y: min(max(point.y.rounded(), bounds.minY), bounds.maxY))
  }
}
