import AppKit
import EngineAPI

extension ShellWindowController {
  /// A window-modal sheet on this window (an extension dialog, the file chooser, the shell's own sheets) starts below
  /// the infobar rows of the pages at the top of the content (#924), as a page dialog does (#581). Those are every page
  /// whose top is the highest: the card's page, each pane side by side, the top pane stacked. The cap is that top less
  /// the tallest of their strips (no height in HTML fullscreen); the card's top while no page is laid out. A Peek
  /// counts like what it covers (#952): over the whole content or a pane at the top, the cap is no higher than the
  /// bottom of the strip on its page; over the lower pane of a stacked split it changes nothing, as that pane does not.
  /// `SheetPlacement` turns the cap into the rect AppKit gets.
  public func window(_ window: NSWindow, willPositionSheet sheet: NSWindow, using rect: NSRect) -> NSRect {
    SheetPlacement.rect(rect, for: sheet, below: sheetTop(in: window))
  }

  /// The highest a sheet's top may sit, in `window`'s coordinates; nil while neither a page nor the card is on screen.
  private func sheetTop(in window: NSWindow) -> CGFloat? {
    let pages: [(tab: TabID, top: CGFloat)] = shownNodes.compactMap { node in
      guard let tab = engineTab(of: node),
            let top = SheetPlacement.top(of: engine.contentView(for: tab), in: window) else { return nil }
      return (tab, top)
    }
    let highest = pages.map(\.top).max()
    let topPages = pages.filter { $0.top >= (highest ?? 0) - 0.5 }.map(\.tab)
    let below = highest.map { $0 - (topPages.map { infobarStrips.height(of: $0) }.max() ?? 0) }
      ?? SheetPlacement.top(of: rootView.card, in: window)
    return [below, peekSheetTop(in: window, topPages: topPages)].compactMap { $0 }.min()
  }

  /// The bottom of the strip on the open Peek's page; nil without a Peek, and for one over a pane whose page is not one
  /// of `topPages`, the pages at the top of the content.
  private func peekSheetTop(in window: NSWindow, topPages: [TabID]) -> CGFloat? {
    guard let tab = peekCard?.tab, let source = peek.session?.source,
          let top = SheetPlacement.top(of: engine.contentView(for: tab), in: window),
          peek.currentGeometry().coverage == rootView.card.frame || topPages.contains(source) else { return nil }
    return top - infobarStrips.height(of: tab)
  }
}
