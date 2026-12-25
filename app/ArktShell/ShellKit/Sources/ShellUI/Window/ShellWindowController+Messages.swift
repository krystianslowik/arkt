import AppKit
import EngineAPI

extension ShellWindowController {
  /// A page's questions and messages stand over its page view while that is on screen: the card's page, a split pane's
  /// page, or the Peek's.
  func makeMessagePresenter() -> MessagePresenter {
    let presenter = MessagePresenter(engine: engine) { [weak self] tab in
      guard let view = self?.engine.contentView(for: tab), view.window != nil, !view.isHiddenOrHasHiddenAncestor else {
        return nil
      }
      return view
    }
    presenter.stripHeight = { [weak self] tab in self?.infobarStrips.height(of: tab) ?? 0 }
    presenter.findBarShows = { [weak self] tab in self?.tabUnderFindBar == tab }
    presenter.dialogAbove = { [weak self] tab in self?.javaScriptDialogs.panel(for: tab)?.panel }
    presenter.focusPage = { [weak self] tab in self?.engine.focusPage(of: tab) }
    presenter.focusPageAtEdge = { [weak self] tab, edge in
      // Shift-Tab before the first control: the strip stands above the card.
      if edge == .last, self?.infobarStrips.strip(for: tab)?.focusKeyboard(at: .last) == true { return }
      self?.engine.focusPage(of: tab, at: edge)
    }
    return presenter
  }

  /// The page the find bar is over.
  var tabUnderFindBar: TabID? { findBar.display == nil ? nil : findBar.visibleTab }

  /// Tab out of a page goes to what stands over it, top to bottom: the infobar strip, then the card; Shift-Tab the
  /// other way (#930).
  func focusMessages(leaving view: NSView, reverse: Bool) -> Bool {
    reverse
      ? messageCards.focusCard(leaving: view, reverse: true) || infobarStrips.focusStrip(leaving: view, reverse: true)
      : infobarStrips.focusStrip(leaving: view, reverse: false) || messageCards.focusCard(leaving: view, reverse: false)
  }
}
