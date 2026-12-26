import AppKit
import EngineAPI

extension ShellWindowController {
  /// What a page asks for hangs over its page view while that is on screen: the card's page, a split pane's page, or
  /// the Peek's (#122).
  func makePagePromptPresenter() -> PagePromptPresenter {
    let presenter = PagePromptPresenter(engine: engine) { [weak self] tab in
      guard let view = self?.engine.contentView(for: tab), view.window != nil, !view.isHiddenOrHasHiddenAncestor else {
        return nil
      }
      return view
    }
    belowInfobars(presenter.host)
    presenter.isPrivate = { [weak self] in self?.isPrivateWindow ?? false }
    presenter.showCards = { [weak self] tab, cards in self?.messageCards.show(cards, of: tab) }
    presenter.openLink = { [weak self] url in self?.open(url, inNewTab: true) }
    presenter.dialogIsUp = { [weak self] tab in self?.javaScriptDialogs.pending[tab] != nil }
    presenter.mayTakeKeyboard = { [weak self] tab in
      guard let self, let window, window.isKeyWindow, !commandBar.isVisible else { return false }
      return tab == peek.session?.tab ?? currentTab && !(window.firstResponder is NSText)
    }
    // A blank window's pages are of the normal profile, so they can share a process with this window's.
    presenter.tabTitle = { [weak self] tab in
      guard let self, !isPrivateTab(tab) else { return nil }
      return engine.snapshot(of: tab)?.title ?? ""
    }
    return presenter
  }

  /// The dialog or sheet over the page of `tab`: it lies above the cards.
  func dialogWindow(over tab: TabID) -> NSWindow? {
    javaScriptDialogs.panel(for: tab)?.panel ?? pagePrompts.sheet(for: tab)?.panel
  }
}
