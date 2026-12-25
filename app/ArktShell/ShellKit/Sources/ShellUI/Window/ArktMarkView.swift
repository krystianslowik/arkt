import AppKit

/// The Arkt mark on the welcome page (design/look-2027/README.md, "The Arkt mark"), in its own colors. Its frame is
/// the drawn part. A view of its own, so the animation picked later takes its place; for now nothing moves. It never
/// flips, takes no clicks and is no accessibility element: the title says "Welcome to Arkt".
@MainActor
final class ArktMarkView: NSView {
  /// The file's canvas and the part of it that is drawn, from its top left.
  static let canvas: CGFloat = 456
  static let drawnPart = CGRect(x: 61, y: 83, width: 327, height: 310)

  static let artwork = Bundle.module.url(forResource: "arkt-mark", withExtension: "svg")
    .flatMap { NSImage(contentsOf: $0) }

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layerContentsRedrawPolicy = .duringViewResize
    hideFromAccessibility()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { false }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func draw(_ dirtyRect: NSRect) {
    let scale = bounds.width / Self.drawnPart.width
    let side = Self.canvas * scale
    Self.artwork?.draw(in: NSRect(x: -Self.drawnPart.minX * scale, y: bounds.maxY - side + Self.drawnPart.minY * scale,
                                  width: side, height: side))
  }
}
