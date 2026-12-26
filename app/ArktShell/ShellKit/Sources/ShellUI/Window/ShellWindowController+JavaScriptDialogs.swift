import AppKit
import EngineAPI

extension ShellWindowController {
  /// A page's dialog points at the page view of its tab while that is on screen: the card's page, a split pane's
  /// page, or the Peek's.
  func makeJavaScriptDialogPresenter() -> JavaScriptDialogPresenter {
    let presenter = JavaScriptDialogPresenter(engine: engine) { [weak self] tab in
      self?.pageMessageAnchor(of: tab)
    }
    belowInfobars(presenter.host)
    return presenter
  }
}
