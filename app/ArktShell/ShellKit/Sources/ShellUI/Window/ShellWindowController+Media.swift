import EngineAPI

// What the pages of this window use and play (#117, BH-183 to BH-189).
extension ShellWindowController {
  /// `.mediaUseChanged` or `.playbackChanged` for a page of this window: a row's, a hidden or open Peek's, or a
  /// private page. A private page is listed in the Pages list, which is drawn again.
  func mediaChanged(_ tab: TabID) {
    if privateTabs.contains(tab) { refreshPrivatePages() }
  }
}
