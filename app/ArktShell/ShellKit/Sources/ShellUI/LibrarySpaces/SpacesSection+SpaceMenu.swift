import AppKit

/// The menu of a Space at the head of its column (#1271, design/space-menu). A browser window runs what it can: the one
/// used last. The board works without one too, so then it asks the sidebar and hands archiving to the app itself.
/// Renaming and the questions before Delete and before another profile stay in the Library.
extension SpacesSectionController {
  func menuState(of space: SpaceID) -> SpaceMenuState {
    var state = window(for: space)?.spaceMenuState(of: space, onBoard: true) ?? stateWithoutWindow(of: space)
    state.canResetPinned = regularWindows.contains { !$0.resettablePinnedTabs(in: space).isEmpty }
    state.profiles = profileMover?.choices(for: space) ?? []
    state.canChangeProfile = board.window?.attachedSheet == nil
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
    case .setProfile(let profile): profileMover?.chooseProfile(profile, for: space, on: board.window)
    case .newTab, .newFolder, .newSpace:                      // these show their Space: a window comes to the front
      guard let window = window(for: space) ?? openBrowserWindow?() else { return }
      window.showWindow(nil)
      window.perform(action, on: space)
    case .clearToday: clearToday(space)
    case .resetPinnedTabs:                                    // whichever window has the page
      for window in regularWindows { window.resetPinnedTabs(in: space) }
    case .setPinnedCollapsed, .copyAllLinks, .moveLeft, .moveRight:
      guard let window = window(for: space) else { return performWithoutWindow(action, space) }
      window.perform(action, on: space)
    }
  }

  private var regularWindows: [ShellWindowController] { browserWindows?() ?? [] }

  /// The browser window used last, else any other, that has this Space.
  private func window(for space: SpaceID) -> ShellWindowController? {
    ([browserWindow?()].compactMap { $0 } + regularWindows).first { $0.sidebarController.spaces.contains(space) }
  }

  /// With a window, that one clears: it knows which pages are on screen, play or hold their close. It also takes the
  /// Clear back, with the pages' history, while it is open; after that the Archive does.
  private func clearToday(_ space: SpaceID) {
    let order = source.children(of: .today(space))
    let counts = Dictionary(uniqueKeysWithValues: order.map { ($0, SidebarShare.tabs(in: [$0], of: source).count) })
    let show = { [weak self] (id: UUID, gone: [NodeID], window: ShellWindowController?) in
      let rows = gone.map { ReturningRow(node: $0, location: .today(space), order: order) }
      let undo: @MainActor () -> Bool? = { [weak self, weak window] in
        guard let self else { return nil }
        if let window, regularWindows.contains(where: { $0 === window }) {
          if window.reopenStack.contains(batch: id) { return window.undo(batch: id) }
          return window.reopenStack.hasDropped(batch: id) ? false : nil     // nil: taken back already
        }
        return onReopenArchived?(rows).isEmpty == false
      }
      self?.showCleared(id, rows: Set(gone), tabs: gone.reduce(0) { $0 + (counts[$1] ?? 0) }, undo: undo)
    }
    if let window = window(for: space) {
      window.clearToday(space) { [weak window] batch, gone in show(batch, gone, window) }
      return
    }
    guard !order.isEmpty, let onArchive else { return }
    onArchive(order)
    show(UUID(), order, nil)
  }

  // MARK: No browser window for the Space

  /// None of its pages is open, so no pinned tab has left its address and no Today tab is on screen or plays.
  private func stateWithoutWindow(of space: SpaceID) -> SpaceMenuState {
    var state = SpaceMenuState()
    let today = source.children(of: .today(space))
    state.isPinnedCollapsed = nil
    state.hasTabs = !tabs(of: space).isEmpty
    state.canClearToday = !today.isEmpty && onArchive != nil
    state.canMoveLeft = neighbour(of: space, by: -1) != nil
    state.canMoveRight = neighbour(of: space, by: 1) != nil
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
    let spaces = source.spaceOrder.filter { source.space($0) != nil }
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
    let closes = profileMover?.profileLosingItsLastSpace(space).flatMap {
      profileMover?.openFavorites(of: $0).isEmpty == false ? source.shownProfileName($0) : nil
    }
    let prompt = SpaceRemovalPrompt(space: space, title: info.title, hasItems: !(pinned + today).isEmpty,
                                    closesFavoritesOf: closes)
    let sheet = DialogSheet(content: prompt.dialogContent(
      pinnedTabs: SidebarShare.tabs(in: pinned, of: source).count,
      todayTabs: SidebarShare.tabs(in: today, of: source).count,
      theme: info.theme, icon: info.icon))
    sheet.onAnswer = { [weak self] answer in
      guard let self else { return }
      spaceRemovalSheet = nil
      guard answer == .primary, source.space(space) != nil else { return }
      let profile = profileMover?.profileLosingItsLastSpace(space)
      // Another Delete meanwhile made this one close Favorites it did not name: ask again.
      if let profile, profileMover?.openFavorites(of: profile).isEmpty == false,
         source.shownProfileName(profile) != closes { return delete(space) }
      onRemoveSpace?(space)
      if let profile, source.space(space) == nil { profileMover?.closeFavorites(of: profile) }
    }
    spaceRemovalSheet = sheet
    sheet.begin(on: window)
  }
}
