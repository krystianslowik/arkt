import AppKit

/// Where a window-modal sheet may start on a window whose pages carry infobar rows. Shared by the shell window (#924)
/// and Little Arkt windows (#950); each works out its own `cap`, the highest a sheet's top may sit in the window's
/// coordinates.
///
/// AppKit (macOS 27) centers a sheet in the window and takes the delegate's rect only as the highest its top may sit,
/// so a short sheet stays centered. It asks when a sheet begins and when the window resizes; `placeAgain` makes it ask
/// when the rows change or another page shows.
@MainActor
enum SheetPlacement {
  /// The answer to `window(_:willPositionSheet:using:)`: never above AppKit's own `rect`, and never so low that the
  /// sheet would pass the window's bottom edge. The horizontal place stays the one AppKit passed in.
  static func rect(_ rect: NSRect, for sheet: NSWindow, below cap: CGFloat?) -> NSRect {
    guard let cap else { return rect }
    return NSRect(x: rect.minX, y: min(rect.maxY, max(cap, sheet.frame.height)), width: rect.width, height: 0)
  }

  /// Places a sheet that is up again, as the infobar rows change under it (#951) or another page comes to the front
  /// (#1046). AppKit asks the delegate again when a sheet is given a frame, even the one it has, and then puts it in its
  /// place itself. It moves at once, as when the window resizes: nothing animates, so Reduce Motion changes nothing.
  static func placeAgain(on window: NSWindow?) {
    guard let sheet = window?.attachedSheet else { return }
    sheet.setFrame(sheet.frame, display: false)
  }

  /// The top of `view` (a page, the card) while it is laid out and on screen in `window`.
  static func top(of view: NSView?, in window: NSWindow) -> CGFloat? {
    guard let view, view.window === window, !view.isHiddenOrHasHiddenAncestor, view.bounds.height > 0 else {
      return nil
    }
    return view.convert(view.bounds, to: nil).maxY
  }
}
