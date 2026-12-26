import AppKit
import EngineAPI

extension LittleArktWindowController {
  /// What the page asks for hangs over it while the window is open (#122). The anchor holds the controller weakly.
  func makePagePromptPresenter() -> PagePromptPresenter {
    let presenter = PagePromptPresenter(engine: engine) { [weak self] tab in self?.pageAnchor(tab) }
    presenter.host.topInset = { [weak self] tab in self?.infobarStrips.height(of: tab) ?? 0 }
    presenter.isPrivate = { [weak self] in self?.isPrivate ?? false }
    presenter.showCards = { [weak self] tab, cards in self?.messageCards.show(cards, of: tab) }
    presenter.openLink = { [weak self] url in self?.openPromptLink(url) }
    presenter.dialogIsUp = { [weak self] tab in self?.javaScriptDialogs.pending[tab] != nil }
    presenter.mayTakeKeyboard = { [weak self] _ in
      guard let window = self?.window else { return false }
      return window.isKeyWindow && !(window.firstResponder is NSText)
    }
    presenter.tabTitle = { [weak self] tab in
      guard let self, !isPrivateTab(tab) else { return nil }
      return engine.snapshot(of: tab)?.title ?? ""
    }
    return presenter
  }

  /// The dialog or sheet over the page: it lies above the cards.
  func dialogWindow(over tab: TabID) -> NSWindow? {
    javaScriptDialogs.panel(for: tab)?.panel ?? pagePrompts.sheet(for: tab)?.panel
  }
}
