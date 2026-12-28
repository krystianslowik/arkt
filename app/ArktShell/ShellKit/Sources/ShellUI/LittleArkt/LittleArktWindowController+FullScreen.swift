import AppKit
import EngineAPI

// Full screen's hint and Esc (#613, #626) in a Little Arkt window: its page can take the screen or hide the pointer
// too.
extension LittleArktWindowController {
  func makeFullScreen() -> FullScreenPresenter {
    let presenter = FullScreenPresenter(window: window, engine: engine)
    presenter.engineWindow = { [weak self] in self?.engineWindow }
    presenter.page = { [weak self] tab in self?.pageAnchor(tab) }
    presenter.isEscapeTaken = { [weak self] in
      guard let self else { return false }
      return capture.isCapturing || !Self.escapeStopsLoading(
        isLoading: true,
        dialogShown: shownTab.map { javaScriptDialogs.pending[$0] != nil || pagePrompts.sheet(for: $0) != nil }
          ?? false,
        tabFullscreen: shownTab.flatMap { engine.snapshot(of: $0)?.isTabFullscreen } ?? false,
        sheetAttached: !window.sheets.isEmpty, menuOpen: isChooserOpen, windowFullScreen: false)
        || FullScreenPresenter.isEditing(window.firstResponder)
    }
    presenter.hintChanged = { [weak self] in self?.messageCards.refresh() }
    presenter.strips = { [weak self] host in self?.infobarStrips.areas(in: host) ?? [] }
    window.keepsFullScreenOnEscape = { [weak presenter] in presenter?.ownsEscape ?? false }
    return presenter
  }
}
