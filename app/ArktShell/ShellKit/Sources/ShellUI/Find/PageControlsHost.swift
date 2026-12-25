import AppKit

/// A card that can carry the window's find bar and zoom pill over its page: the single card, a split pane's, a Peek's.
@MainActor
protocol PageControlsHost: NSView {
  var findBarView: FindBarView? { get set }
  var zoomPillView: ZoomPillView? { get set }
  func layoutFindBar()
  func layoutZoomPill()
}

extension PageControlsHost {
  /// `view` took the place of `old`. A transfer moves the view to the next card first, so the card it left must not
  /// pull it back out.
  func hostPageControl(_ view: NSView?, instead old: NSView?, above sibling: NSView) {
    guard view !== old else { return }
    if old?.superview === self { old?.removeFromSuperview() }
    if let view, view.superview !== self { addSubview(view, positioned: .above, relativeTo: sibling) }
    needsLayout = true
  }
}
