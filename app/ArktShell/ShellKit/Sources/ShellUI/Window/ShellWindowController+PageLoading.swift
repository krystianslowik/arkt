import AppKit
import EngineAPI

extension ShellWindowController {
  /// The loading line sits on the card that shows the loading page: the single card, a split pane's (#649), or the
  /// open Peek's (#1173). The card under a Peek keeps its own line for its own page.
  func makePageLoadingPresenter() -> PageLoadingPresenter {
    PageLoadingPresenter(isLoading: { [weak self] tab in
      if let wait = self?.profileWait, wait.loading == tab { return !wait.hasFailed }      // #101
      return self?.engine.snapshot(of: tab)?.isLoading ?? false
    }, placements: { [weak self] in
      guard let self else { return [] }
      if let profileWait { return [.init(card: rootView.card, tab: profileWait.loading)] }
      let tabs = shownNodes.compactMap(engineTab(of:)) + privateTabs
      let cards: [PageLoadingPresenter.Placement] = pageCards.compactMap { card in
        guard let page = card.contentView, page.isDescendant(of: card),
              let tab = tabs.first(where: { self.engine.contentView(for: $0) === page }) else { return nil }
        return .init(card: card, tab: tab)
      }
      guard let session = peek.session, let card = peek.overlay?.card, card.page != nil else { return cards }
      return cards + [.init(card: card, tab: session.tab,
                            isLeaving: session.phase == .closing || session.phase == .expanding)]
    })
  }
}
