import AppKit

/// Shows where a list that does not fit is scrolled to (design/look-2027/README.md, group 7): 4 wide in the space
/// beside the rows, shown whenever the list is longer than the bar. The system's scroller is wider than that space and
/// would lie on the rows. It only shows the place: no clicks, no drag, no fade.
@MainActor
final class CommandBarScrollerView: NSView {
  static let opacity: CGFloat = 0.7

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.cornerRadius = ShellRadius.pill(height: CommandBarGeometry.scrollerWidth)
    layer?.opacity = Float(Self.opacity)
    isHidden = true
    hideFromAccessibility()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  func apply(_ color: RGBA) {
    ArchiveMotion.set { layer?.backgroundColor = color.cgColor }
  }

  /// nil: the whole list shows.
  func place(_ rect: CGRect?) {
    ArchiveMotion.set {
      isHidden = rect == nil
      if let rect, frame != rect { frame = rect }
    }
  }
}
