import AppKit
import EngineAPI

extension ShellWindowController {
  /// The loading line sits on the card that shows the loading page: the single card, or a split pane's (#649).
  func makePageLoadingPresenter() -> PageLoadingPresenter {
    PageLoadingPresenter { [weak self] in
      guard let self else { return [] }
      let tabs = shownNodes.compactMap(engineTab(of:)) + privateTabs
      return pageCards.compactMap { card in
        guard let page = card.contentView, page.isDescendant(of: card),
              let tab = tabs.first(where: { self.engine.contentView(for: $0) === page }) else { return nil }
        return .init(card: card, tab: tab, isLoading: engine.snapshot(of: tab)?.isLoading ?? false)
      }
    }
  }
}
