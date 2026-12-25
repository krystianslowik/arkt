import AppKit
import EngineAPI

// The zoom pill in the shell window (#579, design/extensions `surf-zoom`). One pill for the window, over the top
// trailing corner of the page the find bar would use (an open Peek, the focused pane while a split shows), below the
// find bar when both show; `refreshPageControls` moves both. The zoom commands stay the engine's: Cmd-+, Cmd-- and
// Cmd-0 are the main menu's page commands, which the window passes to the engine unclaimed, so the pill only listens
// to `.zoomChanged`.
extension ShellWindowController {
  /// The presenter, the pill over the card and their wiring.
  func makeZoomPill() -> ZoomPillPresenter {
    let presenter = ZoomPillPresenter(engine: engine)
    let view = ZoomPillView(presenter: presenter)
    rootView.card.zoomPillView = view
    presenter.onChange = { [weak view] in view?.refresh() }
    presenter.onAnnouncement = { [weak view] in view?.announce($0) }
    return presenter
  }
}
