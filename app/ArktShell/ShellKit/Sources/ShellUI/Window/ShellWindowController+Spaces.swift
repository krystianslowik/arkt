import AppKit

/// What the Delete Space confirmation says (#206). The wording is [I]: the parity spec has no Delete Space flow,
/// PARITY(NEEDS-RUNTIME-CHECK).
public struct SpaceRemovalPrompt: Equatable, Sendable {
  /// The Space the answer removes.
  public var space: SpaceID
  public var message: String
  public var information: String
  /// The confirming button; Cancel is the other one.
  public static let confirmTitle = "Delete Space"

  /// `hasItems`: the Space holds pinned or Today items, which go to the Archive (decision on #86). `closesFavoritesOf`:
  /// the name of the profile whose last Space this is, when a Favorite of it has an open page (#611).
  public init(space: SpaceID, title: String, hasItems: Bool, closesFavoritesOf profile: String? = nil) {
    self.space = space
    message = title.isEmpty ? "Delete this Space?" : "Delete the Space \u{201C}\(title)\u{201D}?"
    information = hasItems
      ? "Its pinned tabs, folders and Today tabs move to the Archive, where you can restore them."
      : "This cannot be undone."
    if let profile {
      information += " Open pages of the \(profile) profile's Favorites close, and text you typed in them is lost."
    }
  }

  /// "3 pinned tabs, 3 Today tabs": counts only, a part at zero left out; nil when both are zero (alerts design 3.4).
  public static func countsLine(pinnedTabs: Int, todayTabs: Int) -> String? {
    func count(_ n: Int, _ noun: String) -> String? { n > 0 ? "\(n) \(noun) \(n == 1 ? "tab" : "tabs")" : nil }
    let parts = [count(pinnedTabs, "pinned"), count(todayTabs, "Today")].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: ", ")
  }

  /// The shared Arkt sheet (decision 1): the Space's swatch and mark as the icon, the question, where the items go,
  /// the counts, then Cancel and a quiet red Delete Space without a key.
  public func dialogContent(pinnedTabs: Int, todayTabs: Int, theme: SpaceThemeInfo?,
                            icon: SpaceIconInfo?) -> DialogContent {
    var paragraphs = [DialogContent.Paragraph(information)]
    if let counts = Self.countsLine(pinnedTabs: pinnedTabs, todayTabs: todayTabs) {
      paragraphs.append(.init(counts, secondary: true))
    }
    let swatch = theme.map { DialogContent.Icon.spaceSwatch(colors: $0.baseColors, isDark: $0.isDark, mark: icon) }
    return DialogContent(title: message, icon: swatch ?? .spaceSwatch(colors: [], isDark: false, mark: icon),
                         paragraphs: paragraphs, primaryTitle: Self.confirmTitle, cancelTitle: "Cancel",
                         defaultButton: .none, isDestructive: true, primaryHelp: "Deletes the Space")
  }
}

// MARK: - Delete Space

extension ShellWindowController {
  /// Spaces menu > Delete Space (#206). Asks through `confirmSpaceRemoval` for every Space, empty ones included (the
  /// Space itself cannot be restored), then hands the Space it asked about to `onRemoveSpace`, unless that Space is
  /// already gone. Removing the last Space shows the empty state (decision on #86). Nothing happens while a sheet is
  /// open, so a second request cannot queue a second sheet.
  @objc public func deleteSpace(_ sender: Any?) {
    if let currentSpace { delete(space: currentSpace) }
  }

  /// The same for any Space: the menu of a Space acts on the clicked one (#1271).
  func delete(space: SpaceID) {
    guard canDeleteSpace, sidebar.space(space) != nil else { return }
    let hasItems = !sidebar.children(of: .pinned(space)).isEmpty || !sidebar.children(of: .today(space)).isEmpty
    let closes = profileMover.profileLosingItsLastSpace(space).flatMap {
      profileMover.openFavorites(of: $0).isEmpty ? nil : sidebar.shownProfileName($0)
    }
    let prompt = SpaceRemovalPrompt(space: space, title: sidebar.space(space)?.title ?? "", hasItems: hasItems,
                                    closesFavoritesOf: closes)
    confirmSpaceRemoval?(prompt) { [weak self] confirmed in
      guard confirmed, let self, self.sidebar.space(space) != nil else { return }
      let profile = self.profileMover.profileLosingItsLastSpace(space)
      // Another Delete meanwhile made this one close Favorites it did not name: ask again.
      if let profile, !self.profileMover.openFavorites(of: profile).isEmpty,
         self.sidebar.shownProfileName(profile) != closes { return self.delete(space: space) }
      self.onRemoveSpace?(space)
      if let profile, self.sidebar.space(space) == nil { self.profileMover.closeFavorites(of: profile) }
    }
  }

  /// The default `confirmSpaceRemoval`: the shared Arkt sheet on this window (decision 1), with the Space's swatch and
  /// mark and the counts of what goes to the Archive. Delete Space is a quiet red pill without a key, so a stray
  /// Return never deletes a Space; focus starts on Cancel and Escape answers Cancel.
  func presentSpaceRemovalSheet(_ prompt: SpaceRemovalPrompt, answer: @escaping @MainActor (Bool) -> Void) {
    guard let window else { return answer(false) }
    let info = sidebar.space(prompt.space)
    let count = { (location: SidebarLocation) in
      self.sidebar.children(of: location).reduce(0) { $0 + self.tabs(in: $1).count }
    }
    let content = prompt.dialogContent(pinnedTabs: count(.pinned(prompt.space)), todayTabs: count(.today(prompt.space)),
                                       theme: info?.theme, icon: info?.icon)
    let sheet = DialogSheet(content: content)
    sheet.onAnswer = { [weak self] response in
      self?.spaceRemovalSheet = nil
      answer(response == .primary)
    }
    spaceRemovalSheet = sheet
    sheet.begin(on: window)
  }

  var canDeleteSpace: Bool { onRemoveSpace != nil && window?.attachedSheet == nil }
}

// MARK: - New, rename, reorder (#106)

extension ShellWindowController {
  /// A Space without a restorable tab shows a blank card. Keep loaded pages and per-Space focus for the return trip.
  func showEmptySpace() {
    profileWait = nil
    engineActiveTab = engineWindow.flatMap { engine.latestActiveTab(in: $0) }
    hideSplit()
    currentTab = nil
    rootView.card.setContent(nil)
    setShown([])
    refreshAddress()
  }

  /// New Space (BH-037; Spaces menu, empty state, the "+" button's menu): "Space N" right after the current Space,
  /// shown at once (a direct response to a command, so the pager jumps) with its title open for editing (decision on
  /// #106).
  @objc public func newSpace(_ sender: Any?) { newSpace(after: currentSpace) }

  /// New Space right after `neighbour`: the clicked one in the menu of a Space (#1271).
  func newSpace(after neighbour: SpaceID?) {
    guard let space = createSpace(after: neighbour) else { return }
    sidebarController.showSpace(space)
    // A hidden sidebar has no header to type into: the toast says the Space exists instead (BH-006).
    guard isSidebarVisible else { return announceCreation(.space) }
    page(of: space)?.beginRename()
  }

  /// Spaces > Rename Space: opens the current Space's title in its header (BH-038).
  @objc public func renameSpace(_ sender: Any?) {
    guard let space = currentSpace else { return }
    page(of: space)?.beginRename()
  }

  /// Spaces > Move Space Left / Right (BH-039 by menu [I]; dragging the header calls the same `moveSpace`): the
  /// current Space swaps places with its neighbour and stays current. Ctrl-1 ... Ctrl-9
  /// follow the new order.
  @objc public func moveSpaceLeft(_ sender: Any?) { moveCurrentSpace(by: -1) }
  @objc public func moveSpaceRight(_ sender: Any?) { moveCurrentSpace(by: 1) }

  /// "Space N", N the smallest number no Space holds yet (decision on #106).
  func nextSpaceTitle() -> String {
    SpaceNaming.nextTitle(base: Self.newSpaceTitle, taken: sidebar.spaceOrder.compactMap { sidebar.space($0)?.title })
  }

  /// The bottom bar's "+" keeps Cmd-T on a click; its context menu adds New Space [I]
  /// (PARITY(NEEDS-RUNTIME-CHECK): what Arc's "+" offers).
  func wireSpaceEntryPoints() {
    let menu = NSMenu(title: "New")
    for (title, action) in [("New Tab", #selector(newTab(_:))), ("New Space", #selector(newSpace(_:)))] {
      let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
      item.target = self
      menu.addItem(item)
    }
    sidebarController.view.newTabButton.menu = menu
  }

  /// What the Spaces menu lists for this window (#387): the Spaces in sidebar order, the order
  /// `goToSpace(_:)` indexes.
  public var spaceMenuEntries: [SpacesMenu.Entry] {
    sidebarController.spaces.map { SpacesMenu.Entry(id: $0, title: sidebar.space($0)?.title ?? "") }
  }

  func page(of space: SpaceID) -> SpacePageView? {
    pager.pages.lazy.compactMap { $0 as? SpacePageView }.first { $0.spaceID == space }
  }

  /// The Space `offset` places from `space` in sidebar order, if any.
  func neighbour(of space: SpaceID, by offset: Int) -> SpaceID? {
    let spaces = sidebarController.spaces
    guard let index = spaces.firstIndex(of: space), spaces.indices.contains(index + offset) else { return nil }
    return spaces[index + offset]
  }

  private func moveCurrentSpace(by offset: Int) {
    if let currentSpace { move(space: currentSpace, by: offset) }
  }

  /// `space` swaps places with its neighbour; the current Space stays current.
  func move(space: SpaceID, by offset: Int) {
    guard let neighbour = neighbour(of: space, by: offset),
          let target = sidebar.spaceOrder.firstIndex(of: neighbour) else { return }
    // Measured before the Space is removed: right lands just after the neighbour, left just before it.
    sidebar.moveSpace(space, to: offset > 0 ? target + 1 : target)
  }

  /// Validates the Spaces menu's Space items; nil for other items. New Space works without a Space (empty state);
  /// Rename needs one; a move needs a neighbour on that side; Delete Space needs an app that removes Spaces and no
  /// open sheet.
  func validateSpaceMenuItem(_ item: NSMenuItem) -> Bool? {
    switch item.action {
    case #selector(newSpace(_:)): true
    case #selector(renameSpace(_:)): currentSpace != nil
    case #selector(moveSpaceLeft(_:)): currentSpace.flatMap { neighbour(of: $0, by: -1) } != nil
    case #selector(moveSpaceRight(_:)): currentSpace.flatMap { neighbour(of: $0, by: 1) } != nil
    case #selector(deleteSpace(_:)): canDeleteSpace && currentSpace != nil
    default: nil
    }
  }
}
