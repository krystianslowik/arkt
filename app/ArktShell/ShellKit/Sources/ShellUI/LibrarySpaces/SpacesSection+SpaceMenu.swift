import AppKit

/// The menu of a Space at the head of its column (#1271, design/space-menu). A browser window runs what it can: the one
/// used last. The board works without one too, so then it asks the sidebar and hands archiving to the app itself.
/// Renaming and the question before Delete stay in the Library.
extension SpacesSectionController {
  func menuState(of space: SpaceID) -> SpaceMenuState {
    var state = browserWindow?()?.spaceMenuState(of: space, onBoard: true) ?? stateWithoutWindow(of: space)
    state.canDelete = onRemoveSpace != nil && board.window?.attachedSheet == nil
    return state
  }

  func spaceMenu(for space: SpaceID) -> NSMenu? {
    guard let info = source.space(space) else { return nil }
    let menu = SidebarContextMenu.menu(SpaceMenu.entries(for: space, state: menuState(of: space)), target: self,
                                       action: #selector(spaceActionChosen(_:)))
    menu.title = "Space Options"
    menu.setAccessibilityLabel("\(info.title), \(menu.title)")
    menu.setAccessibilityIdentifier(AXID.Sidebar.spaceMenu)
    return menu
  }

  @objc private func spaceActionChosen(_ sender: NSMenuItem) {
    guard case .space(let action, let space)? = sender.representedObject as? SidebarMenuAction else { return }
    perform(action, on: space)
  }

  func perform(_ action: SpaceMenuAction, on space: SpaceID) {
    guard source.space(space) != nil else { return }
    switch action {
    case .rename: column(of: space)?.beginRename()
    case .delete: delete(space)
    case .newTab, .newFolder, .newSpace:                      // these show their Space: a window comes to the front
      guard let window = browserWindow?() ?? openBrowserWindow?() else { return }
      window.showWindow(nil)
      window.perform(action, on: space)
    case .clearToday: clearToday(space)
    case .setPinnedCollapsed, .resetPinnedTabs, .copyAllLinks, .moveLeft, .moveRight:
      if let window = browserWindow?() { window.perform(action, on: space) } else { performWithoutWindow(action, space) }
    }
  }

  /// With a window, that one clears: it knows which pages are on screen, play or hold their close.
  private func clearToday(_ space: SpaceID) {
    if let window = browserWindow?() {
      window.clearToday(space) { [weak self] tabs, undo in self?.showCleared(tabs: tabs, undo: undo) }
      return
    }
    let rows = source.children(of: .today(space)), count = SidebarShare.tabs(in: rows, of: source).count
    guard !rows.isEmpty, let onArchive else { return }
    onArchive(rows)
    let returning = rows.map { ReturningRow(node: $0, location: .today(space), order: rows) }
    showCleared(tabs: count) { [weak self] in self?.onReopenArchived?(returning).isEmpty == false }
  }

  // MARK: No browser window

  /// No page is open, so no pinned tab has left its address and no Today tab is on screen or plays.
  private func stateWithoutWindow(of space: SpaceID) -> SpaceMenuState {
    var state = SpaceMenuState()
    let today = source.children(of: .today(space))
    state.isPinnedCollapsed = nil
    state.hasTabs = !tabs(of: space).isEmpty
    state.canClearToday = !today.isEmpty && onArchive != nil
    state.canMoveLeft = neighbour(of: space, by: -1) != nil
    state.canMoveRight = neighbour(of: space, by: 1) != nil
    state.hasMoreProfiles = Set(source.spaceOrder.compactMap { source.space($0)?.profile }).count > 1
    return state
  }

  private func performWithoutWindow(_ action: SpaceMenuAction, _ space: SpaceID) {
    switch action {
    case .copyAllLinks(let markdown):
      let links = tabs(of: space).compactMap { node -> SidebarLink? in
        guard case .tab(_, let url, let title)? = source.node(node) else { return nil }
        return SidebarLink(title: title, url: url.withoutLogin)
      }
      guard !links.isEmpty else { return }
      linkPasteboard.clearContents()
      linkPasteboard.setString(SidebarLink.text(for: links, markdown: markdown), forType: .string)
    case .moveLeft: move(space, by: -1)
    case .moveRight: move(space, by: 1)
    default: break
    }
  }

  private func tabs(of space: SpaceID) -> [NodeID] {
    SidebarShare.tabs(in: source.children(of: .pinned(space)) + source.children(of: .today(space)), of: source)
  }

  private func neighbour(of space: SpaceID, by offset: Int) -> SpaceID? {
    let profile = source.space(space)?.profile
    let spaces = source.spaceOrder.filter { source.space($0)?.profile == profile }
    guard let index = spaces.firstIndex(of: space), spaces.indices.contains(index + offset) else { return nil }
    return spaces[index + offset]
  }

  private func move(_ space: SpaceID, by offset: Int) {
    guard let neighbour = neighbour(of: space, by: offset),
          let target = source.spaceOrder.firstIndex(of: neighbour) else { return }
    source.moveSpace(space, to: offset > 0 ? target + 1 : target)
  }

  // MARK: Delete

  /// Always asks, on the Library window, as Delete Space does on a browser window.
  private func delete(_ space: SpaceID) {
    guard let window = board.window, window.attachedSheet == nil, onRemoveSpace != nil,
          let info = source.space(space) else { return }
    let pinned = source.children(of: .pinned(space)), today = source.children(of: .today(space))
    let prompt = SpaceRemovalPrompt(space: space, title: info.title, hasItems: !(pinned + today).isEmpty)
    let sheet = DialogSheet(content: prompt.dialogContent(
      pinnedTabs: SidebarShare.tabs(in: pinned, of: source).count, todayTabs: SidebarShare.tabs(in: today, of: source).count,
      theme: info.theme, icon: info.icon))
    sheet.onAnswer = { [weak self] answer in
      guard let self else { return }
      spaceRemovalSheet = nil
      if answer == .primary, source.space(space) != nil { onRemoveSpace?(space) }
    }
    spaceRemovalSheet = sheet
    sheet.begin(on: window)
  }
}
