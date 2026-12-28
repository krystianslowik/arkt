import AppKit
import EngineAPI

extension ShellWindowController {
  /// A tab's infobars sit flush with the top of its page view while that is on screen in this window: the card's page, a
  /// split pane's page, or the Peek's; with docked tools at the top of the whole page area. The engine reserves the
  /// strip's height at the top of the tab's container, so the page lies below it; beside docked tools it reserves none,
  /// and the card places page and tools below the strip.
  func makeInfobarPresenter() -> InfobarPresenter {
    let presenter = InfobarPresenter(engine: engine) { [weak self] tab in
      guard let self, let view = engine.contentView(for: tab), let window = view.window, window === self.window,
            !(view.superview?.isHiddenOrHasHiddenAncestor ?? true) else { return nil }
      // Over the page and its docked tools (#996), so it is never narrow, and stays when they hide the page.
      if let area = card(showing: tab)?.pageAreaAnchor { return area }
      return view.isHidden ? nil : view
    }
    presenter.page = { [weak self] tab in self?.engine.contentView(for: tab) }
    presenter.focusPage = { [weak self] tab in self?.engine.focusPage(of: tab) }
    presenter.showSiteControls = { [weak self] tab in self?.showSiteControls(of: tab) }
    presenter.heightDidChange = { [weak self] in
      self?.refreshInfobarHeights()
      self?.placeSheetAgain()
      self?.fullScreen.place()
    }
    return presenter
  }

  /// Tells each card the height of the strip over its page (#1193), so what the card draws at the top of the page
  /// starts below it. Every card each time: a pane card is used again for other pages.
  func refreshInfobarHeights() {
    let isSplit = splitState.split != nil
    rootView.card.infobarHeight = isSplit ? 0 : currentTab.map { infobarStrips.height(of: $0) } ?? 0
    for (card, pane) in zip(rootView.split.paneCards, splitState.panes) {
      card.infobarHeight = engineTab(of: pane).map { infobarStrips.height(of: $0) } ?? 0
    }
  }

  /// An F6 the page did not use (`MessagePresenter.focus(with:in:holding:)`).
  func focusInfobarStrip(_ event: NSEvent, in tab: TabID?) -> Bool {
    (InfobarPanel.isStripShortcut(event) && (tab ?? currentTab).map(pagePrompts.focusSheet) == true)
      || messageCards.focus(with: event, in: tab, holding: window?.firstResponder)
  }

  /// A page's dialogs point at the page below the infobar strip, not at the strip.
  func belowInfobars(_ host: AnchoredPanelHost) {
    host.topInset = { [weak self] tab in self?.infobarHeight(overPageOf: tab) ?? 0 }
  }

  /// How much of the top of what the messages of `tab` point at (`pageMessageAnchor(of:)`) its infobar strip covers.
  func infobarHeight(overPageOf tab: TabID) -> CGFloat {
    if let card = card(showing: tab), card.dockedTools != nil, card.pageMessageAnchor == nil { return 0 }
    return infobarStrips.height(of: tab)
  }
}
