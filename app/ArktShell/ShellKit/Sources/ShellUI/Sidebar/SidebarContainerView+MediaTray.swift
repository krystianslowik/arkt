import AppKit

/// The media tray's place (#117): right above the bottom bar, as wide as a tab row. The row list ends above it, and so
/// does the notice row (#648), which comes and goes on top of it: neither covers rows or the other.
extension SidebarContainerView {
  /// What the tray takes from the row list, with its gap.
  var mediaTrayReservedHeight: CGFloat {
    let height = mediaTray.shownLayout.height
    return height > 0 ? height + MediaTrayLayout.gap : 0
  }

  /// Hands the tray its rows; empty takes it away.
  func setMediaTray(_ contents: [(row: MediaTrayRowContent, favicon: NSImage)], animated: Bool) {
    let wasShown = mediaTray.isUp
    let before = mediaTray.rowPositions(in: self)
    if !wasShown { mediaTray.flavor = flavor }
    if contents.isEmpty {
      guard wasShown else { return }
      mediaTray.setShown(false, animated: animated)               // fades with its rows still in it
      mediaTray.clear()
      relayoutTray()
      return
    }
    guard mediaTray.setContents(contents) else { return }
    if !wasShown { mediaTray.setShown(true, animated: animated) }
    relayoutTray()
    if wasShown, animated, window != nil { mediaTray.animateRows(from: before, in: self) }
  }

  /// "3 more" and "Show Less".
  func mediaTrayHeightChanged() {
    let before = mediaTray.rowPositions(in: self)
    relayoutTray()
    if window != nil { mediaTray.animateRows(from: before, in: self) }
  }

  private func relayoutTray() {
    needsLayout = true
    layoutSubtreeIfNeeded()
  }

  /// Called from `layout()` before the row list gets its height. `room`: from the row list's top to the bottom bar.
  func fitMediaTray(room: CGFloat) {
    guard !mediaTray.rows.isEmpty || mediaTray.shownLayout.pages > 0 else { return }
    let height = mediaTray.fit(room: room).height
    guard height > 0 else { return }                               // leaving: it fades where it was
    let padding = SidebarMetrics.horizontalPadding
    mediaTray.frame = NSRect(x: padding, y: bounds.height - SidebarMetrics.bottomBarHeight - height,
                             width: max(0, bounds.width - 2 * padding), height: height)
  }
}
