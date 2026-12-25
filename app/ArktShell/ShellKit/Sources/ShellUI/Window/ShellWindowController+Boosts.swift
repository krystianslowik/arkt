import AppKit
import EngineAPI

// Boosts in the shell window (#645). The address pill's menu opens the panel. Without a `BoostsCenter` (an engine that
// applies none), in a private window and on a page without a site there is no item, and nothing opens.
extension ShellWindowController {
  /// Whether the current page's site can have a Boost.
  public var canBoost: Bool { boosts?.site != nil && boostAnchor != nil }

  /// Opens the Boost panel for the current page's site under the address pill, or closes it.
  public func toggleBoostPanel() {
    if let anchor = boostAnchor { boosts?.togglePanel(anchoredTo: anchor) }
  }

  /// The address pill on screen: the sidebar's, else the Toolbar's.
  var boostAnchor: URLBarView? {
    if isSidebarVisible { return urlBar }
    return (pageControlsHost as? ContentCardView).flatMap { $0.showsToolbar ? $0.toolbar.urlBar : nil }
  }

  /// The engine tabs of this window's rows.
  var tabsWithRows: [TabID] { Array(nodeByTab.keys) }

  /// With the address and what covers the page: the menus follow, and what belongs to another site closes.
  func refreshBoosts() {
    guard let boosts else { return }
    let canBoost = canBoost
    let action: @MainActor () -> Void = { [weak self] in self?.toggleBoostPanel() }
    urlBar.onBoost = canBoost ? action : nil
    rootView.card.toolbar.urlBar.onBoost = canBoost ? action : nil
    boosts.pageDidChange()
  }
}
