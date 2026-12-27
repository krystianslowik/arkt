import AppKit
import EngineAPI

extension ShellWindowController {
  /// A page's questions and messages stand over its page view while that is on screen: the card's page, a split pane's
  /// page, or the Peek's. The page under a Peek waits: its card would lie over the Peek and look like the Peek's.
  func makeMessagePresenter() -> MessagePresenter {
    let presenter = MessagePresenter(engine: engine) { [weak self] tab in
      guard let self, !peekHidesMessages(of: tab) else { return nil }
      return pageMessageAnchor(of: tab)
    }
    presenter.page = { [weak self] tab in self?.engine.contentView(for: tab) }
    presenter.stand(below: infobarStrips)
    presenter.stripHeight = { [weak self] tab in self?.infobarHeight(overPageOf: tab) ?? 0 }
    presenter.findBarShows = { [weak self] tab in self?.tabUnderFindBar == tab }
    presenter.dialogAbove = { [weak self] tab in self?.javaScriptDialogs.panel(for: tab)?.panel }
    presenter.focusPage = { [weak self] tab in self?.engine.focusPage(of: tab) }
    presenter.showSiteControls = { [weak self] tab in self?.showSiteControls(of: tab) }
    return presenter
  }

  private func peekHidesMessages(of tab: TabID) -> Bool {
    guard let session = peek.session else { return false }
    return session.source == tab || session.tab == tab && (session.phase == .closing || session.phase == .expanding)
  }

  /// The page the find bar is over.
  var tabUnderFindBar: TabID? { findBar.display == nil ? nil : findBar.visibleTab }
}
