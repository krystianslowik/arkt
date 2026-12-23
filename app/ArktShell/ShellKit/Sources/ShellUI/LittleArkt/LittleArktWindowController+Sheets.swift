import AppKit

extension LittleArktWindowController {
  /// A window-modal sheet on this window (the file chooser, an extension's sheet) starts below the infobar rows of its
  /// page (#950), as on the shell window (`SheetPlacement`); at the page's top without rows or in HTML fullscreen, and
  /// at the card's top while no page is on screen.
  public func window(_ window: NSWindow, willPositionSheet sheet: NSWindow, using rect: NSRect) -> NSRect {
    SheetPlacement.rect(rect, for: sheet, below: sheetTop(in: window))
  }

  /// AppKit asks during a window resize, before the content is laid out in the new size: the page would still be at its
  /// old place, and the sheet over its rows.
  private func sheetTop(in window: NSWindow) -> CGFloat? {
    rootView.layoutSubtreeIfNeeded()
    guard let tab = shownTab, let top = SheetPlacement.top(of: pageAnchor(tab), in: window) else {
      return SheetPlacement.top(of: card, in: window)
    }
    return top - infobarStrips.height(of: tab)
  }
}
