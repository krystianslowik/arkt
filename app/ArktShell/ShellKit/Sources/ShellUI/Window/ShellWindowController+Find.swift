import AppKit
import EngineAPI

// Find in page in the shell window (#134, design/find-in-page direction A). One bar per tab, drawn over the top trailing
// corner of the page while that tab is current. In a Split View the bar belongs to the focused pane (#493): it anchors
// to that pane, and an open query stays and is searched there when focus moves. Over an open Peek it belongs to the
// Peek's page and sits on the Peek's card. The commands are the shell's
// (`claim`), so Chromium's own find bar, which `CreateFindBar` must never show in an Arkt window, is never asked for.
//
// Cut from this change: Jump to Selection.
extension ShellWindowController {
  /// The presenter, the bar over the card and their wiring to the window: focus, the page's keyboard on close, the
  /// field's nudge and the spoken count.
  func makeFindBar() -> FindBarPresenter {
    let presenter = FindBarPresenter(engine: engine)
    let view = FindBarView(presenter: presenter)
    rootView.card.findBarView = view
    var under: TabID?
    presenter.onChange = { [weak self, weak view] in
      view?.refresh()
      // In a narrow page the cards stand below the bar (#1197).
      guard let self, under != tabUnderFindBar else { return }
      under = tabUnderFindBar
      messageCards.refresh()
    }
    presenter.onFocusRequested = { [weak view] in view?.focusField() }
    presenter.onNoMatches = { [weak view] in view?.nudgeField() }
    presenter.onAnnouncement = { [weak view] in view?.announce($0) }
    presenter.onClosed = { [weak self] in self?.returnFocusToPage() }
    return presenter
  }

  /// The tab Find acts on: an open Peek's page, the focused pane's page while a split shows, otherwise the current
  /// page. Nil when a split has no focused pane, or that pane has no page. The zoom pill follows the same tab (#579).
  var findTarget: TabID? {
    if let tab = peek.tabInFront { return tab }
    if splitState.split != nil {
      guard let focus = splitState.focus else { return nil }
      return engineTab(of: focus)
    }
    return currentTab
  }

  /// A page is showing and the first run is not covering the window. A split with no focused pane cannot find.
  private var canFind: Bool { findTarget != nil && onboarding == nil }

  /// True when `tab` is a pane of the split on screen.
  private func isShownPane(_ tab: TabID) -> Bool {
    guard let node = nodeByTab[tab] else { return false }
    return splitState.panes.contains(node)
  }

  /// The card the bar is drawn on: an open Peek's, the focused pane, or the single card when no split is showing. The
  /// zoom pill's and the Boost code pane's (#645) too.
  var pageControlsHost: any PageControlsHost {
    if peek.tabInFront != nil, let card = peek.overlay?.card { return card }
    if splitState.split != nil, let focus = splitState.focus, let index = splitState.panes.firstIndex(of: focus),
       rootView.split.paneCards.indices.contains(index) {
      return rootView.split.paneCards[index]
    }
    return rootView.card
  }

  /// Every card that can host the one find bar and the one zoom pill.
  private var pageControlsHosts: [any PageControlsHost] {
    let panes = rootView.split.subviews.compactMap { $0 as? ContentCardView }
    return [rootView.card] + panes + [peek.overlay?.card].compactMap { $0 }
  }

  /// Hosts the bar on `card`. Moving it inside the window does not replay the entrance; the card lays it out.
  private func anchorFindBar(to card: any PageControlsHost) {
    guard let host = pageControlsHosts.first(where: { $0.findBarView != nil }) else { return }
    if host !== card {
      card.findBarView = host.findBarView           // moves the view first, so the old card does not pull it out
      host.findBarView = nil
    }
    card.layoutSubtreeIfNeeded()
    card.layoutFindBar()                            // a Peek's card that is laid out already does not do it again
  }

  /// Hosts the zoom pill on `card`, like the bar.
  private func anchorZoomPill(to card: any PageControlsHost) {
    guard let host = pageControlsHosts.first(where: { $0.zoomPillView != nil }) else { return }
    if host !== card {
      card.zoomPillView = host.zoomPillView
      host.zoomPillView = nil
    }
    card.layoutZoomPill()
  }

  /// The page in front changed: the bar and the pill follow it to its card. The pill closes when another tab shows.
  func refreshPageControls() {
    refreshFindBar()
    zoomPill.shownTabChanged(findTarget)
    anchorZoomPill(to: pageControlsHost)
  }

  func claimFind(_ command: EngineCommand) -> CommandClaim {
    switch command {
    case .find: CommandClaim(isEnabled: canFind)
    default: CommandClaim(isEnabled: canFind && findBar.canFindAgain)    // Find Next, Find Previous
    }
  }

  func performFind(_ command: EngineCommand) -> Bool {
    // Claimed but disabled (no focused pane, the first run): handled, so nothing falls through to the engine's own find.
    guard claimFind(command).isEnabled else { return true }
    switch command {
    case .find: findBar.open()
    case .findNext: findBar.step(forward: true)
    default: findBar.step(forward: false)
    }
    return true
  }

  /// The content area changed. The bar follows the current tab, or the focused pane while a split shows. Moving
  /// between panes of that split keeps an open query and searches it in the pane that gained focus, unless that pane
  /// has an open search of its own (a Peek that became a pane).
  func refreshFindBar() {
    let target = findTarget
    if splitState.split != nil, let target, let previous = findBar.visibleTab, previous != target,
       isShownPane(previous), isShownPane(target), !findBar.isOpen(target) {
      findBar.moveOpenSearch(to: target)
    } else {
      findBar.shownTabChanged(target)
    }
    anchorFindBar(to: pageControlsHost)
  }
}
