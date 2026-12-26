import AppKit
import EngineAPI

// Full screen's hint and Esc (#613, #626) in the main window.
extension ShellWindowController {
  func makeFullScreen() -> FullScreenPresenter {
    let presenter = FullScreenPresenter(window: window, engine: engine)
    presenter.engineWindow = { [weak self] in self?.engineWindow }
    presenter.page = { [weak self] tab in
      guard let self, let page = engine.contentView(for: tab), page.window === self.window,
            !page.isHiddenOrHasHiddenAncestor else { return nil }
      return page
    }
    presenter.isEscapeTaken = { [weak self] in self?.isEscapeTaken ?? false }
    (window as? ShellWindow)?.keepsFullScreenOnEscape = { [weak presenter] in presenter?.ownsEscape ?? false }
    return presenter
  }

  /// The owners that keep Esc from Stop keep it from full screen too, and so does a field being edited.
  private var isEscapeTaken: Bool {
    if window?.firstResponder is NSText || tabSwitcher.isOpen { return true }
    let tab = engineWindow.flatMap { engine.latestActiveTab(in: $0) }
    return !Self.escapeStopsLoading(
      isLoading: true, peekOpen: peek.session != nil, findBarOpen: tab.map(findBar.isOpen) ?? false,
      commandBarVisible: commandBar.isVisible, dialogShown: tab.map { javaScriptDialogs.pending[$0] != nil } ?? false,
      tabFullscreen: tab.flatMap { engine.snapshot(of: $0)?.isTabFullscreen } ?? false,
      sheetAttached: !(window?.sheets.isEmpty ?? true), windowFullScreen: false)
  }
}
