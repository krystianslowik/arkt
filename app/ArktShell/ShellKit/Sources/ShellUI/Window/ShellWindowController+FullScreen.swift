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
    presenter.hintChanged = { [weak self] in self?.messageCards.refresh() }
    presenter.strips = { [weak self] host in self?.infobarStrips.areas(in: host) ?? [] }
    (window as? ShellWindow)?.keepsFullScreenOnEscape = { [weak presenter] in presenter?.ownsEscape ?? false }
    return presenter
  }

  /// The owners that keep Esc from Stop keep it from full screen too, and so do a field being edited, a sidebar popover
  /// and the sidebar while it has the keyboard, where Esc gives it back to the page.
  private var isEscapeTaken: Bool {
    let focused = window?.firstResponder
    if FullScreenPresenter.isEditing(focused) || tabSwitcher.isOpen || sidebarController.themeCreator != nil
        || sidebarController.editPin != nil || capture.isCapturing
        || boosts?.picker != nil { return true }
    if focused is SidebarOutlineView || focused is TodayClearButton { return true }
    // AppKit starts every new window's keyboard in the Favorites grid: only its cursor says that the user went there.
    if let grid = focused as? FavoritesCollectionView, grid.keyboardCursor?() != nil { return true }
    let tab = engineWindow.flatMap { engine.latestActiveTab(in: $0) }
    return !Self.escapeStopsLoading(
      isLoading: true, peekOpen: peek.session != nil, findBarOpen: tab.map(findBar.isOpen) ?? false,
      commandBarVisible: commandBar.isVisible,
      dialogShown: tab.map { javaScriptDialogs.pending[$0] != nil || pagePrompts.sheet(for: $0) != nil } ?? false,
      tabFullscreen: tab.flatMap { engine.snapshot(of: $0)?.isTabFullscreen } ?? false,
      sheetAttached: !(window?.sheets.isEmpty ?? true), windowFullScreen: false)
  }
}
