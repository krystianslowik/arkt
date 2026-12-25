import AppKit
import EngineAPI

extension ShellWindowController {
  /// A tab's infobars sit flush with the top of its page view while that is on screen in this window: the card's page, a
  /// split pane's page, or the Peek's. The engine reserves the strip's height at the top of the tab's container, so the
  /// page lies below it.
  func makeInfobarPresenter() -> InfobarPresenter {
    let presenter = InfobarPresenter(engine: engine) { [weak self] tab in
      guard let self, let view = engine.contentView(for: tab), let window = view.window, window === self.window,
            !view.isHiddenOrHasHiddenAncestor else { return nil }
      return view
    }
    presenter.focusPage = { [weak self] tab in self?.engine.focusPage(of: tab) }
    presenter.focusPageAtEdge = { [weak self] tab, edge in
      // Tab past the last control: the card stands below the strip.
      if edge == .first, self?.messageCards.focusCard(of: tab, at: .first) == true { return }
      self?.engine.focusPage(of: tab, at: edge)
    }
    presenter.heightDidChange = { [weak self] in
      self?.refreshInfobarHeights()
      self?.placeSheetAgain()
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

  /// An F6 the page did not use puts the keyboard in what waits over that page: the card, else the infobar strip
  /// (#478); false when it shows neither.
  func focusInfobarStrip(_ event: NSEvent, in tab: TabID?) -> Bool {
    guard InfobarPanel.isStripShortcut(event) else { return false }
    let responder = window?.firstResponder
    return messageCards.focusCard(of: tab, holding: responder) || infobarStrips.focusStrip(of: tab, holding: responder)
  }

  /// A page's dialogs point at the page below the infobar strip, not at the strip.
  func belowInfobars(_ host: AnchoredPanelHost) {
    host.topInset = { [weak self] tab in self?.infobarStrips.height(of: tab) ?? 0 }
  }
}
