import AppKit

/// The window side of Favorites add and remove (BH-046, BH-047): "Move To > Favorites", the sidebar drop, and
/// the BH-049 unload. Every add lands appended; a refusal reports `.moveNode` ("Favorites are full." on a full
/// section).
extension ShellWindowController {
  /// Wires the sidebar's Favorites entry points.
  func wireFavorites() {
    sidebarController.onMoveToFavorites = { [weak self] node in
      guard let self else { return }
      self.move(node, to: .favorites(profile: self.sidebarController.profile))
    }
    sidebarController.onSidebarDrop = { [weak self] node, location in   // the band: the whole dragged set (#105)
      guard let self else { return false }
      let dragged = self.sidebarController.dragNodes
      let nodes = dragged.contains(node) ? Self.moveTargets(dragged, in: self.sidebar) : [node]
      return self.movingAcrossProfiles(nodes, to: location) { [weak self] in
        guard let self else { return false }
        return self.move(nodes, to: location, at: self.sidebar.children(of: location).count)
      }
    }
    sidebarController.isPageInUse = { [weak self] node in self?.pageIsInUse(node) ?? false }
    sidebarController.onFavoriteUnload = { [weak self] node in
      guard let self else { return }
      closeUnlessItAsks(tabs(in: node).compactMap(engineTab)) { self.close(node: node) }
    }
  }

  /// Moves `node` to `location` at `index` (nil appends). False when the model refused; the failure reports
  /// `.moveNode`. A node arriving in Today from another section (an unpin, a Favorite dragged down) becomes an
  /// ordinary Today item: see `didEnterToday(_:)`.
  @discardableResult
  func move(_ node: NodeID, to location: SidebarLocation, at index: Int? = nil) -> Bool {
    let enteringToday = Self.isToday(location) && !Self.isToday(sidebar.section(containing: node))
    do {
      try sidebar.moveNode(node, to: location, at: index ?? sidebar.children(of: location).count)
    } catch {
      onError?(.moveNode, error)
      return false
    }
    if enteringToday { didEnterToday(node) }
    return true
  }

  /// Moves a dragged set (#104) as one source write: `nodes` land together at `index` (measured before removal).
  /// Every node arriving in Today from another section goes through `didEnterToday(_:)`, as one moved alone does.
  @discardableResult
  func move(_ nodes: [NodeID], to location: SidebarLocation, at index: Int) -> Bool {
    enteringToday(nodes) {
      do {
        try sidebar.moveNodes(nodes, to: location, at: index)
        return true
      } catch {
        onError?(.moveNode, error)
        return false
      }
    }
  }

  /// Runs `write`, then sends each of `nodes` that it brought into Today from another section, directly or inside a
  /// folder or a split, through `didEnterToday(_:)`. Returns what `write` returns.
  func enteringToday(_ nodes: [NodeID], _ write: () -> Bool) -> Bool {
    let outside = nodes.filter { !Self.isToday(sidebar.section(containing: $0)) }
    guard write() else { return false }
    for node in outside where Self.isToday(sidebar.section(containing: node)) { didEnterToday(node) }
    return true
  }

  /// A pinned or Favorite node never ages (BH-054, BH-048) and keeps its pinned URL on navigation (BH-057), so
  /// once in Today it could be archived on the next idle pass, or come back at the pinned URL after a relaunch.
  /// For every tab it holds (a split's panes), the node takes the loaded page's URL and its idle clock restarts,
  /// through the same stamp a tab leaving the content area gets (decision 10). The page can be in another window.
  /// `SpacesMover` does the same for the Library's board: a change here belongs there too.
  private func didEnterToday(_ node: NodeID) {
    for tab in tabs(in: node) {
      if case .tab(_, let stored, _)? = sidebar.node(tab),
         let live = pageURL(of: tab) ?? otherWindows?().lazy.compactMap({ $0.pageURL(of: tab) }).first,
         live != stored {
        sidebar.updateTab(tab, url: live, title: nil)
      }
      onTabHidden?(tab)
    }
  }

  /// `node` itself when it is a tab, else every tab below it (a split's panes, a folder's tabs).
  func tabs(in node: NodeID) -> [NodeID] {
    SidebarShare.tabs(in: [node], of: sidebar)
  }

  private static func isToday(_ location: SidebarLocation?) -> Bool {
    if case .today? = location { true } else { false }
  }
}
