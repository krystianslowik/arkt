import AppKit

/// The menu of a Space (#1271, design/space-menu): what it offers for a Space, which need not be the current one, and
/// what its items do.
extension ShellWindowController {
  func spaceMenuState(of space: SpaceID, onBoard: Bool = false) -> SpaceMenuState {
    var state = SpaceMenuState()
    let rows = spaceRows(space)
    state.isCurrent = !onBoard && space == currentSpace
    state.isPinnedCollapsed = onBoard ? nil : page(of: space)?.isPinnedCollapsed ?? false
    state.hasPinned = !sidebar.children(of: .pinned(space)).isEmpty
    state.hasTabs = rows.contains { !tabs(in: $0).isEmpty }
    state.canResetPinned = canResetPinnedTabs(in: space)
    state.canClearToday = canClearToday(in: space)
    state.canMoveLeft = neighbour(of: space, by: -1) != nil
    state.canMoveRight = neighbour(of: space, by: 1) != nil
    state.canDelete = canDeleteSpace
    state.profiles = profileMover.choices(for: space)
    return state
  }

  /// Runs an item on `space`. Only what needs its page on screen goes there first: a new tab, and a name to type.
  func perform(_ action: SpaceMenuAction, on space: SpaceID) {
    guard sidebarController.spaces.contains(space) else { return }
    switch action {
    case .newTab:
      showForMenu(space)
      newTab(nil)
    case .newFolder:
      showForMenu(space)
      page(of: space)?.setPinnedCollapsed(false)          // the new folder's row, whose name opens, is in Pinned
      newFolder(in: space)
    case .newSpace: newSpace(after: space)
    case .rename:
      showForMenu(space)
      page(of: space)?.beginRename()
    case .setProfile(let profile): profileMover.chooseProfile(profile, for: space, on: window)
    case .setPinnedCollapsed(let collapsed): page(of: space)?.setPinnedCollapsed(collapsed)
    case .resetPinnedTabs: resetPinnedTabsInEveryWindow(in: space)
    case .clearToday: clearToday(space)
    case .copyAllLinks(let markdown): copyLinks(spaceRows(space), markdown: markdown)
    case .moveLeft: move(space: space, by: -1)
    case .moveRight: move(space: space, by: 1)
    case .delete: delete(space: space)
    }
  }

  private func showForMenu(_ space: SpaceID) {
    if space != currentSpace { sidebarController.showSpace(space) }
  }

  /// The top-level rows of a Space, pinned ones first.
  private func spaceRows(_ space: SpaceID) -> [NodeID] {
    sidebar.children(of: .pinned(space)) + sidebar.children(of: .today(space))
  }
}
