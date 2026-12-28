import AppKit
import EngineAPI

extension ShellWindowController {
  /// A window-modal sheet on this window (an extension dialog, the file chooser, the shell's own sheets) starts below
  /// the infobar rows of the pages at the top of the content (#924), as a page dialog does (#581). Those are every page
  /// whose top is the highest: the card's page, each pane side by side, the top pane stacked. The cap is that top less
  /// the tallest of their strips (no height in HTML fullscreen); the card's top while no page is laid out, or
  /// while the top pane of a stacked split is empty (#1046: its page closed), as the pane below it does not count. A
  /// Peek counts like what it covers (#952): over the whole content or a pane at the top, the cap is no higher than the
  /// bottom of the strip on its page; over the lower pane of a stacked split it changes nothing, as that pane does not.
  /// `SheetPlacement` turns the cap into the rect AppKit gets.
  public func window(_ window: NSWindow, willPositionSheet sheet: NSWindow, using rect: NSRect) -> NSRect {
    SheetPlacement.rect(rect, for: sheet, below: sheetTop(in: window))
  }

  /// A change of the pages on screen begins: another tab, Space or split, a Peek that comes or goes, or the
  /// Toolbar (#1046). Changes nest (a tab switch hides one Peek and brings back another), and a sheet that is up is
  /// placed once, at the end of the outermost, so it never stops at a place in between. Pair with `endPageChange()` in
  /// a `defer`.
  func beginPageChange() { pageChangeDepth += 1 }

  func endPageChange() {
    pageChangeDepth -= 1
    refreshEmptyPage()                                      // #1198: before a sheet is placed again
    placeSheetAgain()
  }

  /// Places a sheet that is up again, unless a change of pages is still under way. The content is laid out first: a
  /// pane card that just got its Toolbar moves its page down only then.
  func placeSheetAgain() {
    guard pageChangeDepth == 0, let window, window.attachedSheet != nil else { return }
    window.contentView?.layoutSubtreeIfNeeded()
    SheetPlacement.placeAgain(on: window)
  }

  /// The highest a sheet's top may sit, in `window`'s coordinates; nil while neither a page nor the card is on screen.
  private func sheetTop(in window: NSWindow) -> CGFloat? {
    let pages: [(tab: TabID, top: CGFloat)] = isTopPaneEmpty ? [] : shownPages.compactMap { tab in
      // Beside docked tools (#996) the page starts below its strip: the whole page area counts instead.
      SheetPlacement.top(of: card(showing: tab)?.pageAreaAnchor ?? engine.contentView(for: tab), in: window)
        .map { (tab, $0) }
    }
    let highest = pages.map(\.top).max()
    let topPages = pages.filter { $0.top >= (highest ?? 0) - 0.5 }.map(\.tab)
    let below = highest.map { $0 - (topPages.map { infobarStrips.height(of: $0) }.max() ?? 0) }
      ?? SheetPlacement.top(of: rootView.showsSplit ? rootView.split : rootView.card, in: window)
    return [below, peekSheetTop(in: window, topPages: topPages)].compactMap { $0 }.min()
  }

  /// The pages on screen. A private page has no sidebar row, so `shownNodes` is empty in its window (#1065).
  private var shownPages: [TabID] {
    isPrivateWindow ? currentTab.map { [$0] } ?? [] : shownNodes.compactMap { engineTab(of: $0) }
  }

  /// A stacked split whose top pane shows its placeholder.
  private var isTopPaneEmpty: Bool {
    guard rootView.showsSplit, rootView.split.axis == .stacked, let top = splitState.panes.first else { return false }
    return engineTab(of: top) == nil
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
