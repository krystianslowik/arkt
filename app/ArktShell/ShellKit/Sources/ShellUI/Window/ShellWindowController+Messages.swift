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
    presenter.stand(below: infobarStrips)
    presenter.findBarShows = { [weak self] tab in self?.tabUnderFindBar == tab }
    presenter.dialogAbove = { [weak self] tab in self?.javaScriptDialogs.panel(for: tab)?.panel }
    presenter.focusPage = { [weak self] tab in self?.engine.focusPage(of: tab) }
    return presenter
  }

  /// The page the find bar is over.
  var tabUnderFindBar: TabID? { findBar.display == nil ? nil : findBar.visibleTab }
}
