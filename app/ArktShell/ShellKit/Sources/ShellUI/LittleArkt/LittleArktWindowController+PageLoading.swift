import EngineAPI

// The loading line in a Little Arkt window (#1173, design/page-loading/README.md): the main window's, on the one card.
extension LittleArktWindowController {
  func makePageLoadingPresenter() -> PageLoadingPresenter {
    PageLoadingPresenter(isLoading: { [weak self] tab in self?.engine.snapshot(of: tab)?.isLoading ?? false },
                         placements: { [weak self] in
      guard let self, phaseName != .pending, phaseName != .closed, let tab = shownTab, let page = card.contentView,
            page.isDescendant(of: card) else { return [] }
      return [.init(card: card, tab: tab, isLeaving: !isOpen)]
    })
  }
}
