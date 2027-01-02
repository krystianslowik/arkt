import AppKit
import EngineAPI
import Motion

/// What one window's sidebar draws. The shared source stays as it is: blank and incognito draw no items of it.
public enum SidebarPresentation: Equatable, Sendable {
  case standard
  case blank
  case incognito
}

/// Owns the sidebar column for one window: Space pages, favorites, and the current / previous tab states.
/// Engine-agnostic: the window controller listens to `onActivate` to create engine tabs and fill the card,
/// and feeds titles back through the source and favicons through `setFavicon(_:for:)`.
@MainActor
public final class SidebarController {
  public let source: any SidebarSource
  /// The profile of the current Space (#101): the window shows its Favorites. Without a Space, the last one.
  public private(set) var profile: String
  /// What a blank or incognito window goes back to.
  private let initialProfile: String
  public let view: SidebarContainerView
  public private(set) var current: NodeID?
  /// The previously current tab (drawn at the 32% level).
  public private(set) var previous: NodeID?
  public private(set) var currentSpace: SpaceID?
  /// Blank and incognito windows draw no Spaces, tabs or Favorites. The source is shared with the other windows.
  public private(set) var presentation: SidebarPresentation = .standard

  /// A tab became current (fires on every activation, including re-activating the current tab).
  public var onActivate: (@MainActor (NodeID) -> Void)?
  /// A tab to show that this window must not: a blank or incognito window never shows a page of the shared sidebar.
  /// The window set shows it in a regular window.
  var onActivateElsewhere: (@MainActor (NodeID) -> Void)?
  /// A different Space has no tab to restore. The window detaches its pages without closing their engine tabs.
  public var onEmptySpace: (@MainActor () -> Void)?
  /// A row's hover close (X) button or VoiceOver close action (GS-043); the window closes the node as Cmd-W does.
  /// A pane row's X goes to `onRemovePane` instead (BH-121).
  public var onClose: (@MainActor (NodeID) -> Void)?
  /// Split row interactions of every Space page (S6), forwarded from `SidebarOutlineController`.
  public var onSeparateSplit: (@MainActor (NodeID) -> Void)?
  public var onRemovePane: (@MainActor (NodeID) -> Void)?
  public var onConvertSplit: (@MainActor (NodeID) -> Void)?
  public var onDuplicateSplit: (@MainActor (NodeID) -> Void)?
  public var onDuplicateIntoSplit: (@MainActor (NodeID) -> Void)?
  /// Opt-Cmd-click on a tab of every Space page (BH-132, #356), forwarded from `SidebarOutlineController`.
  public var onOpenInLittleArkt: (@MainActor (NodeID) -> Bool)?
  /// A tab row's drag of every Space page started and ended (S7), forwarded from `SidebarOutlineController`.
  public var onNodeDragBegan: (@MainActor (NodeID) -> Void)?
  public var onNodeDragEnded: (@MainActor () -> Void)?
  /// A sidebar drag settled on a location (BH-047): the Favorites band, or the Space page for a Favorite. The
  /// window moves the node; false means the move was refused.
  public var onSidebarDrop: (@MainActor (_ node: NodeID, _ location: SidebarLocation) -> Bool)?
  /// A drop on a Space page's outline (#104); the window performs it. False: refused.
  public var onSidebarDropRequest: (@MainActor (SidebarDropRequest) -> Bool)?
  /// Text or a link dropped on a Space page (GS-015): a new tab at `placement`. False: refused.
  public var onSidebarTextDrop: (@MainActor (_ url: URL, _ title: String, _ placement: SidebarDropPlacement)
    -> Bool)?
  /// A tab dragged out of the sidebar and released over no window (GS-013), at a screen point.
  public var onSidebarDragOut: (@MainActor (NodeID, NSPoint) -> Void)?
  /// The nodes of the sidebar drag in progress (the multi-selection, #105), empty between drags.
  public private(set) var dragNodes: [NodeID] = []
  /// A row's "Move To > Favorites" (BH-047); the window moves the node.
  public var onMoveToFavorites: (@MainActor (NodeID) -> Void)?
  /// Pin / Unpin Tab on a row's context menu (BH-055); the window moves the node.
  public var onPinToggle: (@MainActor (NodeID) -> Void)?
  /// Back to Pinned URL on a pinned row (BH-057).
  public var onResetPinned: (@MainActor (NodeID) -> Void)?
  /// Replace Pin with Current Page on a pinned row (BH-060).
  public var onReplacePin: (@MainActor (NodeID) -> Void)?
  /// Separate From Pinned Tab on a pinned row (BH-061).
  public var onSeparateFromPinned: (@MainActor (NodeID) -> Void)?
  /// A pinned row's favicon was clicked (GS-005), with the click's modifiers (BH-058).
  public var onPinnedFaviconClick: (@MainActor (NodeID, NSEvent.ModifierFlags) -> Void)?
  /// Whether a pinned tab sits away from its pinned URL (the window knows the live page's URL).
  public var pinnedNavigatedProvider: (@MainActor (NodeID) -> Bool)?
  /// The address a tab's open page shows, nil without one; the menus' Share goes by it (#362).
  var pageURLProvider: (@MainActor (NodeID) -> URL?)?
  /// Whether a tab's page plays or records (BH-076, #117), has open Developer Tools (#996) or would ask before it
  /// closes: such a Favorite stays loaded past the limit.
  var isPageInUse: (@MainActor (NodeID) -> Bool)?
  /// A row menu's Picture in Picture item (#117), as `SidebarOutlineController` asks.
  var pictureInPictureProvider: (@MainActor (NodeID) -> Bool?)?
  /// A loaded Favorite past the recency limit should unload (BH-049); the window closes its page like the X does.
  public var onFavoriteUnload: (@MainActor (NodeID) -> Void)?
  /// A context menu action of any Space page that has no callback of its own (#105); the window runs it.
  public var onMenuAction: (@MainActor (SidebarMenuAction) -> Void)?
  /// What the menu of a Space offers now (#1271); the window answers.
  var spaceMenuState: (@MainActor (SpaceID) -> SpaceMenuState)?
  /// A double-click on empty sidebar space of any Space page (BH-021).
  public var onEmptyAreaDoubleClick: (@MainActor () -> Void)?
  /// The "+" button in the bottom bar.
  public var onNewTab: (@MainActor () -> Void)?
  /// GS-035 (BH-108): the + button clicked in its "Paste and Go" state (hovered with Cmd held). The window
  /// opens the URL in a new tab.
  public var onPasteAndGo: (@MainActor (URL) -> Void)?
  /// The clipboard read behind GS-035; nil provider: the + button never offers Paste and Go.
  public var clipboardURLProvider: (@MainActor () -> URL?)?
  /// The current Space changed (swipe settle, `showSpace`, an activation crossing Spaces); the command bar
  /// refreshes its suggestions on it (BH-111).
  public var onCurrentSpaceChanged: (@MainActor (SpaceID) -> Void)?
  /// The pane to focus when a split row is activated (decision 7: the split's last focused pane). Nil, or a node
  /// that is not a pane of that split: its first pane.
  public var preferredPane: (@MainActor (NodeID) -> NodeID?)?
  /// Continuous pager position on every strip move (drives the window theme crossfade).
  public var onSpacePosition: (@MainActor (CGFloat) -> Void)?
  /// The current Space has another profile than the one before (#101): `profile` is set, and the pages of the old one
  /// are still on screen. `onEmptySpace` follows.
  var onProfileChanged: (@MainActor () -> Void)?
  /// The Space list changed (themes need refreshing).
  public var onSpacesChanged: (@MainActor ([SpaceID]) -> Void)?

  private var pages: [SpaceID: SpacePageView] = [:]
  private var pagedSpaces: [SpaceID] = []
  /// Theme last shown per Space. A change of the current Space's theme asks the window to crossfade; the first
  /// time a Space is seen does not.
  private var shownThemes: [SpaceID: SpaceThemeInfo] = [:]
  private var themeCrossfadePending = false
  /// Flavor per paged Space, cached so a swipe frame does no source lookups.
  private var pagedFlavors: [ThemeFlavor] = []
  /// Last active tab per Space, restored when the Space becomes current again (BH-036).
  private var lastActive: [SpaceID: NodeID] = [:]
  /// The Space each profile showed last in this window (#101).
  private var lastSpaces: [String: SpaceID] = [:]
  /// Decoded favicons by node; kept while the node exists in the source (its engine tab may close and reopen),
  /// dropped when the node leaves it (`.structure` and `.spaceRemoved` changes, `deactivate(node:)`).
  private(set) var favicons: [NodeID: NSImage] = [:]
  /// Decodes favicon bytes off the main actor (#605), so no row decodes its image at first draw.
  private let faviconLoader = FaviconImageLoader<NodeID>()
  /// Tests: how favicons are decoded (production: off the main actor).
  var faviconDecoder: FaviconDecoder {
    get { faviconLoader.decoder }
    set { faviconLoader.decoder = newValue }
  }
  /// Tests: the decoded-image cache (production: shared by the whole process).
  var faviconImageCache: NSCache<NSData, NSImage> {
    get { faviconLoader.decoded }
    set { faviconLoader.decoded = newValue }
  }
  /// Tabs whose page is loaded in this window: every activation shows the tab, which creates its page; pages the
  /// window creates without an activation (the other panes of a split) are added through `markLoaded(node:)`, and
  /// the window calls `deactivate(node:)` when any page closes; nodes that leave the source are dropped like
  /// favicons. Decides whether a Favorite tile (#82) or a pinned row (#601) shows its X.
  private(set) var loadedNodes: Set<NodeID> = []
  /// Loaded Favorites, least to most recently used (BH-049); activations append, closes and removals drop.
  private var favoriteLoadOrder: [NodeID] = []
  /// The current Favorite captured on the first arrival frame (#465). A Favorite that becomes current later does
  /// not start fading. `captured` stays set, with a nil node, when that frame had no current Favorite.
  private var favoriteFade: (captured: Bool, node: NodeID?) = (false, nil)
  /// The drop overlay over the Favorites band and the Space page, shown during a sidebar drag (BH-047).
  private(set) var dropOverlay: FavoritesDropOverlayView?
  /// Tabs the window shows besides the current one (the other panes of a shown split), drawn as `.contentVisible`.
  public var visible: Set<NodeID> = [] {
    didSet { if visible != oldValue { applyRowStates() } }
  }
  private var observation: SidebarObservation?
  private var archivingObservation: SidebarObservation?
  private let buttonTarget = ButtonTarget()

  /// The appearance and Increase Contrast setting the Space themes are drawn for (#410). The window keeps it current;
  /// a change redraws every Space through `ThemeContrast`.
  public var themeContext = ThemeContext(appearance: .light) {
    didSet { if themeContext != oldValue { refreshSpaceDetails() } }
  }
  /// A theme drawn in place of a Space's stored one while the theme creator drags a control (#410). Not stored.
  private(set) var themePreview: (space: SpaceID, theme: SpaceThemeInfo)?
  /// The window draws a previewed theme at once, without a crossfade: the paged index and the drawn theme.
  public var onThemePreview: (@MainActor (Int, SpaceThemeInfo) -> Void)?
  /// The open theme creator, if any (#410).
  var themeCreator: ThemeCreatorController?
  /// The theme creator's haptics and Reduce Motion. Tests count haptics through an injected performer.
  var makeThemeHaptics: @MainActor () -> ThemeHaptics = { ThemeHaptics() }
  var themeCreatorReducesMotion: @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
  /// The open Edit Pin popover, if any (#363).
  private(set) var editPin: EditPinController?
  /// The Edit Pin popover's Reduce Motion and VoiceOver announcements. Tests replace them.
  var editPinReducesMotion: @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
  var editPinAnnounce: AXAnnouncement.Poster = { AXAnnouncement.post($0, priority: $1) }
  /// The Edit Pin popover opened (true) or closed (false). The window holds a hover-revealed sidebar out meanwhile.
  public var onEditPinChange: (@MainActor (Bool) -> Void)?

  public init(source: any SidebarSource, profile: String = "default",
              topBarHeight: CGFloat = ShellMetrics.standard.sidebarTopBarHeight) {
    self.source = source
    self.profile = profile
    self.initialProfile = profile
    self.view = SidebarContainerView(source: source, profile: profile, topBarHeight: topBarHeight)
    view.favorites.onActivate = { [weak self] id in self?.activate(node: id) }
    view.favorites.onOpenInLittleArkt = { [weak self] id in self?.onOpenInLittleArkt?(id) ?? false }
    view.favorites.faviconProvider = { [weak self] id in self?.favicons[id] }
    view.favorites.onClose = { [weak self] id in self?.onClose?(id) }
    view.favorites.onMenuAction = { [weak self] action in self?.onMenuAction?(action) }
    view.favorites.mediaUseProvider = { [weak self] id in self?.mediaUse[id] ?? [] }
    view.favorites.pageLoadedProvider = { [weak self] id in self?.loadedNodes.contains(id) ?? false }
    view.favorites.pageURLProvider = { [weak self] id in self?.pageURLProvider?(id) }
    view.favorites.onNodeDragBegan = { [weak self] id in self?.nodeDragBegan(id) }
    view.favorites.onNodeDragEnded = { [weak self] in self?.nodeDragEnded() }
    view.favorites.onTileHover = { [weak self] id, hovered in self?.sitePreview.hoverChanged(id, hovered: hovered) }
    view.favorites.previewProvider = { [weak self] id in self?.previewAction(for: id) }
    view.spaceDots.onSelect = { [weak self] index in self?.goToSpace(at: index) }
    view.spaceDots.menuProvider = { [weak self] index in
      guard let self, self.spaces.indices.contains(index) else { return nil }
      return self.pages[self.spaces[index]]?.makeOptionsMenu()
    }
    view.pager.onPosition = { [weak self] position in self?.pagerMoved(to: position) }
    view.pager.onSettle = { [weak self] index in self?.pagerSettled(on: index) }
    buttonTarget.onNewTab = { [weak self] in self?.newTabClicked() }
    view.onNewTabHover = { [weak self] hovered in self?.newTabHoverChanged(hovered) }
    view.newTabButton.target = buttonTarget
    view.newTabButton.action = #selector(ButtonTarget.newTab(_:))
    observation = source.observe { [weak self] change in self?.apply(change) }
    archivingObservation = source.observeArchiving { [weak self] nodes in
      for page in self?.pages.values.map(\.self) ?? [] { page.outlineController.commitRename(within: nodes) }
    }
    if let first = spaces.first { showSpace(first) }
  }

  /// `id`'s Space as the window draws it: the source's info with its theme (or the creator's preview) passed through
  /// the automatic contrast rule (`ThemeContrast`). The source keeps the stored colors.
  public func drawnSpace(_ id: SpaceID) -> SidebarSpaceInfo? {
    guard var info = source.space(id) else { return nil }
    let stored = themePreview?.space == id ? themePreview?.theme ?? info.theme : info.theme
    info.theme = ThemeContrast.drawn(stored, in: themeContext)
    return info
  }

  /// Shows `theme` for `space` without storing it (nil ends the preview): the window background, the page and the
  /// sidebar chrome follow at once, with no animation. The creator stores the theme through the source when a drag
  /// ends; the window then sees the same drawn theme and does not crossfade.
  func previewTheme(_ theme: SpaceThemeInfo?, for space: SpaceID) {
    themePreview = theme.map { (space, $0) }
    guard theme != nil, let info = drawnSpace(space), let index = pagedSpaces.firstIndex(of: space) else { return }
    pages[space]?.refresh(from: info)
    if pagedFlavors.indices.contains(index) { pagedFlavors[index] = info.theme.flavor }
    if space == currentSpace, view.flavor != info.theme.flavor { view.setFlavor(info.theme.flavor) }
    onThemePreview?(index, info.theme)
  }

  /// The theme creator opened or closed (#410). The window switches its theme crossfade to `firm` while it is open.
  public var onThemeCreatorChange: (@MainActor (Bool) -> Void)?

  /// Theme > Edit Theme...: opens the theme creator for `id`, anchored to its Space name (#410). The Space becomes
  /// current first. A creator open for another Space closes.
  public func openThemeCreator(for id: SpaceID) {
    if let open = themeCreator {
      if open.spaceID == id { return }
      closeThemeCreator(animated: false)
    }
    guard source.space(id) != nil, let host = view.window?.contentView else { return }
    if id != currentSpace { showSpace(id) }
    sitePreview.hide(animated: false)
    guard let page = pages[id] else { return }
    host.layoutSubtreeIfNeeded()
    let title = page.titleLabel
    let anchor = title.convert(NSPoint(x: title.bounds.midX, y: title.bounds.midY), to: host)
    let edge = view.convert(view.bounds, to: host).maxX
    let creator = ThemeCreatorController(spaceID: id, sidebar: self, haptics: makeThemeHaptics(),
                                         reducesMotion: themeCreatorReducesMotion)
    creator.onClose = { [weak self, weak creator] in
      guard let self, self.themeCreator === creator else { return }
      self.themeCreator = nil
      self.onThemeCreatorChange?(false)
    }
    creator.passThroughViews = [page.optionsButton]
    themeCreator = creator
    onThemeCreatorChange?(true)
    creator.show(in: host, anchor: anchor, edge: edge)
  }

  /// Closes the theme creator, keeping its changes.
  public func closeThemeCreator(animated: Bool = true) {
    themeCreator?.close(animated: animated)
  }

  public var isThemeCreatorOpen: Bool { themeCreator != nil }

  /// The Spaces of all profiles, in sidebar order (#101, #611). Empty for a blank or incognito window (BH-170, BH-174).
  public var spaces: [SpaceID] {
    guard presentation == .standard else { return [] }
    return source.spaceOrder.filter { source.space($0) != nil }
  }

  /// Draws this window's sidebar as a normal, blank or incognito window. Does not change the shared source. Blank and
  /// incognito are one-way: only `makeBlank` and `makeIncognito` call this, once, and a private window never goes
  /// back to `.standard`.
  public func present(_ presentation: SidebarPresentation) {
    guard presentation != self.presentation else { return }
    self.presentation = presentation
    let hidesItems = presentation != .standard
    if hidesItems {
      current = nil
      previous = nil
      currentSpace = nil
      visible = []
      view.setCurrent(page: nil)
      showProfile(initialProfile)
      onEmptySpace?()
    }
    let pagesBefore = pagedSpaces
    syncPages()
    view.favorites.isHidden = hidesItems
    view.spaceDots.isHidden = hidesItems
    view.pager.isHidden = hidesItems
    view.setPrivateKind(presentation)
    // The neutral backdrop's flavor and the window's themes; `syncPages` has refreshed them when it dropped pages.
    if hidesItems, pagesBefore.isEmpty { refreshSpaceDetails() }
    if presentation == .standard, let first = spaces.first { showSpace(first) }
  }

  /// A blank or incognito window's neutral backdrop (#766) as the window draws it in `themeContext`; nil in a normal
  /// window. These windows show no Spaces, so no Space's theme says anything about them.
  var privateBackdrop: SpaceThemeInfo? {
    guard presentation != .standard else { return nil }
    return ThemeContrast.drawn(PrivateBackdrop.theme(for: themeContext.appearance), in: themeContext)
  }

  /// True once, after the current Space's theme changed. The window consumes it in `refreshThemes`.
  public func consumeThemeCrossfade() -> Bool {
    let pending = themeCrossfadePending
    themeCrossfadePending = false
    return pending
  }

  public var currentPage: SpacePageView? { currentSpace.flatMap { pages[$0] } }

  /// The outline of the Space that holds `node`, shown or not: Little Arkt's arrival belongs to the row's Space even
  /// when the window shows another one mid-flight (#455). Nil when no page has the node.
  func outline(containing node: NodeID) -> SidebarOutlineController? {
    guard let space = source.spaceID(containing: node) else { return nil }
    return pages[space]?.outlineController
  }

  public var resolver: TabRowState.Resolver {
    TabRowState.Resolver(current: current, visible: visible.union(current.map { [$0] } ?? []), previous: previous)
  }

  public func rowState(for id: NodeID) -> TabRowState { resolver.state(for: id) }

  // MARK: Spaces

  /// Makes `id` the current Space now and shows its page without animating (activation, launch).
  public func showSpace(_ id: SpaceID) {
    guard presentation == .standard else { return }
    guard let info = source.space(id) else { return }
    syncPages()
    guard let index = pagedSpaces.firstIndex(of: id) else { return }
    commit(space: id, info: info, index: index)
    view.pager.jump(to: index)
  }

  /// Animates to the Space at `index` (dots, Ctrl-1..9); it becomes current when the pager settles.
  public func goToSpace(at index: Int) {
    guard presentation == .standard else { return }
    syncPages()
    guard pagedSpaces.indices.contains(index) else { return }
    view.pager.go(to: index)
  }

  /// KB-033, GS-002: Cmd-Opt-Right and mouse button 4. Counts from the Space a running switch heads to, or the
  /// one a swipe shows (#1167); stops at the last Space [I], PARITY(NEEDS-RUNTIME-CHECK #78: whether Arc wraps at
  /// the ends).
  public func nextSpace() { goToSpace(at: min(view.pager.switchOrigin + 1, pagedSpaces.count - 1)) }
  /// KB-034, GS-002: Cmd-Opt-Left and mouse button 3. Stops at the first Space [I], PARITY(NEEDS-RUNTIME-CHECK #78).
  public func previousSpace() { goToSpace(at: max(view.pager.switchOrigin - 1, 0)) }

  /// Each Space's selected tab (its last active tab), saved with the window's session (#116).
  public var selectedTabs: [SpaceID: NodeID] { lastActive }

  /// Seeds the last active tabs from a saved session, keeping the pairs whose Space exists and still holds a tab with
  /// that id (a deleted or moved tab falls back to the Space's first tab).
  public func restoreSelections(_ saved: [SpaceID: NodeID]) {
    for (space, tab) in saved where source.space(space) != nil && source.spaceID(containing: tab) == space {
      if case .tab? = source.node(tab) { lastActive[space] = tab }
    }
  }

  /// The tab to show when `space` becomes current: its last active tab (BH-036), else its first tab,
  /// Pinned before Today. PARITY(NEEDS-RUNTIME-CHECK): what Arc shows in a never-visited Space.
  public func tabToRestore(in space: SpaceID) -> NodeID? {
    if let last = lastActive[space], source.spaceID(containing: last) == space { return last }
    return (source.children(of: .pinned(space)) + source.children(of: .today(space)))
      .lazy.compactMap { self.source.firstTab(at: $0) }.first
  }

  /// Where a page of `profile` belongs in this window (#101): the current Space when it has that profile, else the one
  /// that profile showed last, else its first. Nil when it has none, and in a blank or incognito window.
  func space(for profile: String) -> SpaceID? {
    guard presentation == .standard else { return nil }
    return [currentSpace, lastSpaces[profile]].compactMap { $0 }.first { source.space($0)?.profile == profile }
      ?? source.spaceOrder.first { source.space($0)?.profile == profile }
  }

  /// `node` became the selected tab of its Space while another Space is on screen (#101): the Space opens on it.
  func select(_ node: NodeID, whenShown space: SpaceID) { lastActive[space] = node }

  private func commit(space id: SpaceID, info: SidebarSpaceInfo, index: Int) {
    guard let page = pages[id] else { return }
    let changed = currentSpace != id
    // A popover leaving with the page does not give the keyboard back to a row on that page (#696).
    let leaving = changed ? currentSpace.flatMap { pages[$0] } : nil
    if changed, let creator = themeCreator, creator.spaceID != id {                 // #410
      creator.close(animated: true, leaving: leaving)
    }
    if changed, let old = currentSpace { pages[old]?.outlineController.clearSelection() }   // design 6
    if changed { folderPreview.hide(animated: false) }                              // BH-093: the page left
    if changed { sitePreview.hide(animated: false) }                                // #650
    if changed { editPin?.close(animated: false, leaving: leaving) }                // #363: its row left
    // The page leaving the screen ends its folder springs, so no closed folder's rows wait there for its return.
    if changed, let old = currentSpace { pages[old]?.outlineController.folderMotion.settleNow() }
    currentSpace = id
    lastSpaces[info.profile] = id
    let hadPage = current != nil
    // Another profile's page never stays on screen, not even until the Space's own is there (#101).
    let hasOtherProfile = showProfile(info.profile)
    if hasOtherProfile || changed && tabToRestore(in: id) == nil {
      previous = current
      current = nil
      visible = []
      applyRowStates()
      onEmptySpace?()
    }
    if hasOtherProfile, hadPage { activateRestoredTabLater(in: id) }     // when the caller activates none
    page.outlineController.setRowStates(resolver)
    // BH-065: a collapsed Pinned section bolds the Space title while one of its tabs is shown [I].
    page.setCurrentTabInPinned(current.flatMap { source.section(containing: $0) } == .pinned(page.spaceID))
    view.setCurrent(page: page)
    view.setFlavor(drawnSpace(id)?.theme.flavor ?? info.theme.flavor)
    view.spaceDots.selectedIndex = index
    if changed { onCurrentSpaceChanged?(id) }        // BH-111
  }

  /// The Favorites and `profile` become those of `new`. True when it was another one.
  @discardableResult
  private func showProfile(_ new: String) -> Bool {
    guard new != profile else { return false }
    profile = new
    if view.favorites.show(profile: new) { view.needsLayout = true }
    onProfileChanged?()
    return true
  }

  /// The current Space got another profile (#101): the window follows, one main-queue turn later, as the stamps of the
  /// tabs that leave the screen write to the source, which is still delivering the change.
  private func followProfileLater() {
    DispatchQueue.main.async { [weak self] in self?.followProfileOfSpace() }
  }

  /// The same at once, for the one that changed the profile, when the source has delivered the change.
  func followProfileOfSpace() {
    guard let id = currentSpace, let info = source.space(id), info.profile != profile,
          let index = pagedSpaces.firstIndex(of: id) else { return }
    commit(space: id, info: info, index: index)
  }

  // MARK: New Tab button (GS-035)

  private var newTabHovered = false
  private var newTabFlagsMonitor: Any?

  /// The + button's click: in the GS-035 state (hovered with Cmd held, a URL on the clipboard) it pastes and
  /// goes; otherwise it is the plain New Tab.
  private func newTabClicked() {
    if view.newTabOffersPasteAndGo, let url = clipboardURLProvider?() { onPasteAndGo?(url) } else { onNewTab?() }
  }

  /// The Cmd monitor goes with the controller, not only with the pointer leaving the button.
  isolated deinit {
    if let monitor = newTabFlagsMonitor { NSEvent.removeMonitor(monitor) }
  }

  /// Cmd presses and releases while the pointer rests on the + button toggle its GS-035 state.
  private func newTabHoverChanged(_ hovered: Bool) {
    newTabHovered = hovered
    if hovered, newTabFlagsMonitor == nil {
      newTabFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
        MainActor.assumeIsolated { self?.refreshNewTabButton() }
        return event
      }
    } else if !hovered, let monitor = newTabFlagsMonitor {
      NSEvent.removeMonitor(monitor)
      newTabFlagsMonitor = nil
    }
    refreshNewTabButton()
  }

  private func refreshNewTabButton() {
    updateNewTabButton(hovered: newTabHovered,
                       commandHeld: NSEvent.modifierFlags.contains(.command))
  }

  /// GS-035: the + button offers "Paste and Go" while hovered with Cmd held and a URL on the clipboard.
  func updateNewTabButton(hovered: Bool, commandHeld: Bool) {
    view.newTabOffersPasteAndGo = hovered && commandHeld && clipboardURLProvider?() != nil
  }

  private func pagerMoved(to position: CGFloat) {
    view.spaceDots.position = position
    view.bannerPagerMoved()
    // The chrome around the pages takes the flavor of the Space nearest the fingers.
    let nearest = min(max(Int(position.rounded()), 0), max(pagedFlavors.count - 1, 0))
    if pagedFlavors.indices.contains(nearest), pagedFlavors[nearest] != view.flavor {
      view.setFlavor(pagedFlavors[nearest])
    }
    onSpacePosition?(position)
  }

  private func pagerSettled(on index: Int) {
    guard pagedSpaces.indices.contains(index) else { return }
    let id = pagedSpaces[index]
    guard let info = source.space(id) else { return }
    if id != currentSpace {
      commit(space: id, info: info, index: index)
      if let tab = tabToRestore(in: id) { activate(node: tab) }
    } else {
      view.spaceDots.selectedIndex = index
      view.setFlavor(drawnSpace(id)?.theme.flavor ?? info.theme.flavor)
    }
  }

  /// Creates pages for new Spaces and hands the ordered list to the pager when it changed, then refreshes Space
  /// details (which fires `onSpacesChanged` unless `notify` is false).
  private func syncPages(notify: Bool = true) {
    let order = spaces
    guard order != pagedSpaces else { return }
    for id in order where pages[id] == nil { makePage(id) }
    for id in pages.keys where !order.contains(id) { pages[id] = nil }
    pagedSpaces = order
    let currentIndex = currentSpace.flatMap { order.firstIndex(of: $0) }
    view.setPages(order.compactMap { pages[$0] }, index: currentIndex ?? 0)
    if let currentIndex { view.spaceDots.selectedIndex = currentIndex }   // the current Space moved or shifted
    refreshSpaceDetails(notify: notify)
  }

  /// Re-reads every paged Space: live pages (title, flavor), dot titles, cached flavors and the current chrome,
  /// then tells the window once (themes) unless `notify` is false. Called after any Space list or Space field change.
  private func refreshSpaceDetails(notify: Bool = true) {
    let drawn = pagedSpaces.map(drawnSpace)
    for (id, info) in zip(pagedSpaces, drawn) { pages[id]?.refresh(from: info) }
    pagedFlavors = drawn.map { $0?.theme.flavor ?? .light }
    view.spaceDots.titles = pagedSpaces.map { source.space($0)?.title ?? "" }
    view.spaceDots.icons = pagedSpaces.map { source.space($0)?.icon }
    if let id = currentSpace, let info = drawnSpace(id) {
      setChromeFlavor(info.theme.flavor)
    } else if let backdrop = privateBackdrop {
      setChromeFlavor(backdrop.flavor)
    }
    noteCurrentTheme()
    themeCreator?.sourceDidChange()
    if notify { onSpacesChanged?(pagedSpaces) }
  }

  /// The sidebar chrome's flavor. While the theme creator is open, a tone flip that is not a live drag (a preset,
  /// adding or removing a colour) cross-fades the sidebar 0.2 s (#410); Reduce Motion flips at once.
  func setChromeFlavor(_ flavor: ThemeFlavor) {
    if flavor != view.flavor, themeCreator != nil, !themeCreatorReducesMotion(),
       let layer = view.layer {
      let fade = CATransition()
      fade.type = .fade
      fade.duration = ThemeCreatorMotion.toneFlipDuration
      fade.timingFunction = MotionCurve.strongEaseOut.timingFunction
      layer.add(fade, forKey: kCATransition)
    }
    view.setFlavor(flavor)
  }

  /// Sets `themeCrossfadePending` only when the current Space's theme value changed, matched by id so a reorder
  /// (the pager jumps before this runs) does not look like a theme edit.
  private func noteCurrentTheme() {
    var next: [SpaceID: SpaceThemeInfo] = [:]
    next.reserveCapacity(pagedSpaces.count)
    for id in pagedSpaces {
      if let theme = source.space(id)?.theme { next[id] = theme }
    }
    if let current = currentSpace, let before = shownThemes[current], let after = next[current], before != after {
      themeCrossfadePending = true
    }
    shownThemes = next
  }

  @discardableResult
  private func makePage(_ id: SpaceID) -> SpacePageView {
    let page = SpacePageView(source: source, spaceID: id)
    page.outlineController.onActivate = { [weak self] node in self?.activate(node: node) }
    page.outlineController.onClose = { [weak self] node in self?.onClose?(node) }
    page.outlineController.onSeparateSplit = { [weak self] node in self?.onSeparateSplit?(node) }
    page.outlineController.onRemovePane = { [weak self] node in self?.onRemovePane?(node) }
    page.outlineController.onConvertSplit = { [weak self] node in self?.onConvertSplit?(node) }
    page.outlineController.onDuplicateSplit = { [weak self] node in self?.onDuplicateSplit?(node) }
    page.outlineController.onDuplicateIntoSplit = { [weak self] node in self?.onDuplicateIntoSplit?(node) }
    page.outlineController.onOpenInLittleArkt = { [weak self] node in self?.onOpenInLittleArkt?(node) ?? false }
    page.outlineController.onMoveToFavorites = { [weak self] node in self?.onMoveToFavorites?(node) }
    page.outlineController.onPinToggle = { [weak self] node in self?.onPinToggle?(node) }
    page.outlineController.onResetPinned = { [weak self] node in self?.onResetPinned?(node) }
    page.outlineController.onReplacePin = { [weak self] node in self?.onReplacePin?(node) }
    page.outlineController.onSeparateFromPinned = { [weak self] node in self?.onSeparateFromPinned?(node) }
    page.outlineController.onPinnedFaviconClick = { [weak self] node, modifiers in
      self?.onPinnedFaviconClick?(node, modifiers)
    }
    page.outlineController.pinnedNavigatedProvider = { [weak self] node in
      self?.pinnedNavigatedProvider?(node) ?? false
    }
    page.outlineController.onMenuAction = { [weak self] action in self?.onMenuAction?(action) }
    page.outlineController.onEmptyAreaDoubleClick = { [weak self] in self?.onEmptyAreaDoubleClick?() }
    page.outlineController.onNodeDragBegan = { [weak self] node in self?.nodeDragBegan(node) }
    page.outlineController.onNodeDragEnded = { [weak self] in self?.nodeDragEnded() }
    let drop = page.outlineController.drop
    drop.onDrop = { [weak self] request in self?.onSidebarDropRequest?(request) ?? false }
    drop.onTextDrop = { [weak self] url, title, placement in
      self?.onSidebarTextDrop?(url, title, placement) ?? false
    }
    drop.onEdgeDwell = { [weak self] step in step > 0 ? self?.nextSpace() : self?.previousSpace() }
    drop.onDragOut = { [weak self] node, point in self?.onSidebarDragOut?(node, point) }
    page.outlineController.faviconProvider = { [weak self] node in self?.favicons[node] }
    page.outlineController.closingProvider = { [weak self] node in self?.closingNodes.contains(node) ?? false }
    page.outlineController.audioProvider = { [weak self] node in self?.audio[node] ?? .silent }
    page.outlineController.pictureInPictureProvider = { [weak self] node in self?.pictureInPictureProvider?(node) }
    page.outlineController.mediaUseProvider = { [weak self] node in self?.mediaUse[node] ?? [] }
    page.outlineController.loadedProvider = { [weak self] node in self?.loadedNodes.contains(node) ?? false }
    page.outlineController.pageURLProvider = { [weak self] node in self?.pageURLProvider?(node) }
    page.outlineController.onFolderHover = { [weak self, weak page] folder, hovered in
      guard let self, page === self.currentPage else { return }
      self.folderPreview.folderHoverChanged(folder, hovered: hovered)
    }
    page.outlineController.onTabHover = { [weak self, weak page] tab, hovered in
      guard let self, page === self.currentPage else { return }
      self.sitePreview.hoverChanged(tab, hovered: hovered)
    }
    page.outlineController.previewProvider = { [weak self] node in self?.previewAction(for: node) }
    page.outlineController.onFoldersChanged = { [weak self] in self?.folderPreview.folderStatesChanged() }
    page.menuState = { [weak self] space in self?.spaceMenuState?(space) ?? SpaceMenuState() }
    page.onEditTheme = { [weak self] page in self?.openThemeCreator(for: page.spaceID) }
    page.outlineController.setRowStates(resolver)
    if let info = drawnSpace(id) { page.refresh(from: info) }
    pages[id] = page
    return page
  }

  // MARK: Selection and rename (#105)

  /// The current Space page's multi-selection, in display order (BH-028).
  public var selectedNodes: [NodeID] { currentPage?.outlineController.selectedNodes ?? [] }

  /// Opens the rename field on `node` in the current Space page (BH-026). False when that page does not show it.
  @discardableResult
  public func beginRename(node: NodeID) -> Bool {
    currentPage?.outlineController.beginRename(node) ?? false
  }

  /// The rows whose name field is open, on any page.
  public var renamingNodes: Set<NodeID> { Set(pages.values.compactMap(\.outlineController.renamingNode)) }

  // MARK: Edit Pin (#363)

  /// Opens the Edit Pin popover on `node` (design/edit-pin): anchored to its row in the current Space page when it
  /// is a pinned tab, to its tile when it is a Favorite. `currentPage` is the address the tab shows now, for Use
  /// Current Page. One at a time: an open popover closes first. False when the node has no row or
  /// tile on screen.
  @discardableResult
  public func openEditPin(node: NodeID, focus: EditPinFocus, currentPage: URL?) -> Bool {
    editPin?.close(animated: false)
    sitePreview.hide(animated: false)
    guard let host = view.window?.contentView else { return false }
    host.layoutSubtreeIfNeeded()
    let kind: EditPinKind
    let anchor: EditPinController.Anchor
    switch source.section(containing: node) {
    case .favorites?:
      guard let tile = view.favorites.tile(for: node) else { return false }
      kind = .favorite
      anchor = .tile(tile.convert(tile.bounds, to: host))
    case .pinned?:
      guard let row = editPinRowFrame(node, in: host) else { return false }
      kind = .pinnedTab
      anchor = .row(row)
    default:
      return false
    }
    guard let controller = EditPinController(nodeID: node, kind: kind, focus: focus, currentPage: currentPage,
                                             source: source, reducesMotion: editPinReducesMotion,
                                             announce: editPinAnnounce) else { return false }
    controller.onClose = { [weak self, weak controller] in
      guard let self, self.editPin === controller else { return }
      self.editPin = nil
      self.onEditPinChange?(false)
    }
    editPin = controller
    onEditPinChange?(true)
    controller.show(in: host, anchor: anchor)
    return true
  }

  /// The pinned row's frame in `host`, its trailing edge held to the sidebar's.
  private func editPinRowFrame(_ node: NodeID, in host: NSView) -> NSRect? {
    guard let outline = currentPage?.outlineController else { return nil }
    let row = outline.row(for: node)
    guard row >= 0 else { return nil }
    let rect = outline.outlineView.convert(outline.outlineView.rect(ofRow: row), to: host)
    let sidebar = view.convert(view.bounds, to: host)
    return NSRect(x: rect.minX, y: rect.minY, width: max(min(rect.maxX, sidebar.maxX) - rect.minX, 0),
                  height: rect.height)
  }

  // MARK: Folders (#109)

  /// Collapse All Folders / Expand All Folders (BH-097): every folder of every Space page in this window (each window
  /// keeps its own, BH-098). Only the page on screen moves; the others change at once.
  public func setAllFolders(open: Bool) {
    for page in pages.values {
      page.outlineController.setAllFolders(open: open, animated: page === currentPage)
    }
  }

  /// Whether the current Space has a folder (the Collapse / Expand All items' enabled state).
  public var currentSpaceHasFolders: Bool { currentPage?.outlineController.hasFolders ?? false }

  /// This window's Folder Preview (BH-093): a closed folder of the current page shows its tabs on hover.
  private(set) lazy var folderPreview: FolderPreviewController = makeFolderPreview()

  private func makeFolderPreview() -> FolderPreviewController {
    let preview = FolderPreviewController(source: source)
    preview.host = { [weak self] in self?.view.window?.contentView }
    preview.anchor = { [weak self] folder in self?.folderRowFrame(folder) }
    preview.isClosed = { [weak self] folder in
      guard let outline = self?.currentPage?.outlineController else { return false }
      return !outline.isFolderOpen(folder) && outline.row(for: folder) >= 0
    }
    preview.favicon = { [weak self] node, title, url in
      if let image = self?.favicons[node] { return image }
      let scale = self?.view.shellBackingScale ?? 2
      return SidebarGlyphs.letter(for: title, url: url, flavor: self?.currentFlavor ?? .light,
                                  size: SidebarMetrics.faviconSize, scale: scale)
    }
    preview.flavor = { [weak self] in self?.currentFlavor ?? .light }
    preview.onChoose = { [weak self] node in self?.activate(node: node) }
    return preview
  }

  /// The folder row's frame in the window's root view, stretched to the sidebar's right edge.
  private func folderRowFrame(_ folder: NodeID) -> NSRect? {
    guard let outline = currentPage?.outlineController, let host = view.window?.contentView else { return nil }
    let row = outline.row(for: folder)
    guard row >= 0 else { return nil }
    let rect = outline.outlineView.convert(outline.outlineView.rect(ofRow: row), to: host)
    let sidebar = view.convert(view.bounds, to: host)
    return NSRect(x: rect.minX, y: rect.minY, width: max(sidebar.maxX - rect.minX, 0), height: rect.height)
  }

  /// This window's previews of pinned sites and Favorites (#650). The window gives it the engine.
  private(set) lazy var sitePreview: SitePreviewController = makeSitePreview()

  private func makeSitePreview() -> SitePreviewController {
    let preview = SitePreviewController()
    preview.host = { [weak self] in self?.view.window?.contentView }
    preview.anchor = { [weak self] node in self?.previewAnchor(node) }
    preview.icon = { [weak self] node in
      guard let self else { return nil }
      if let icon = self.source.nodeIcon(node) {
        return SidebarGlyphs.customIcon(icon, flavor: self.currentFlavor, size: SidebarMetrics.faviconSize,
                                        scale: self.view.shellBackingScale)
      }
      if let image = self.favicons[node] { return image }
      guard case .tab(_, let url, let title)? = self.source.node(node) else { return nil }
      return SidebarGlyphs.letter(for: title, url: url, flavor: self.currentFlavor, size: SidebarMetrics.faviconSize,
                                  scale: self.view.shellBackingScale)
    }
    preview.flavor = { [weak self] in self?.currentFlavor ?? .light }
    preview.returnFocus = { [weak self] node in self?.focusKeyboard(onPreviewed: node) }
    return preview
  }

  /// What VoiceOver's Show Preview does on `node`; nil: it has no preview now.
  private func previewAction(for node: NodeID) -> (@MainActor (NodeID) -> Void)? {
    guard sitePreview.subject(node) != nil else { return nil }
    return { [weak self] node in self?.sitePreview.showWithKeyboard(node) }
  }

  /// The row or tile of `node` in the window's root view, stretched to the sidebar's trailing edge.
  private func previewAnchor(_ node: NodeID) -> NSRect? {
    guard case .favorites? = source.section(containing: node) else { return folderRowFrame(node) }
    guard let host = view.window?.contentView, let tile = view.favorites.tile(for: node) else { return nil }
    let rect = tile.convert(tile.bounds, to: host)
    let sidebar = view.convert(view.bounds, to: host)
    return NSRect(x: rect.minX, y: rect.minY, width: max(sidebar.maxX - rect.minX, 0), height: rect.height)
  }

  /// The row or tile with the keyboard focus (Ctrl-Space, arrows); nil while it is not in the sidebar.
  var keyboardFocusedNode: NodeID? {
    if let tile = view.favorites.keyboardFocusID { return tile }
    guard let outline = currentPage?.outlineController else { return nil }
    return outline.outlineView.keyboardFocusRow.flatMap(outline.nodeID(atRow:))
  }

  /// The card closed with Esc: its row or tile has the keyboard again.
  private func focusKeyboard(onPreviewed node: NodeID) {
    guard let window = view.window else { return }
    if case .favorites? = source.section(containing: node) {
      view.favorites.focusKeyboard(on: node)
      window.makeFirstResponder(view.favorites.collectionView)
    } else if let outline = currentPage?.outlineController, outline.row(for: node) >= 0 {
      outline.focusKeyboard(on: outline.row(for: node))
      window.makeFirstResponder(outline.outlineView)
    }
  }

  private var currentFlavor: ThemeFlavor {
    currentSpace.flatMap { drawnSpace($0)?.theme.flavor } ?? .light
  }

  // MARK: Activation

  /// Makes `node` current. A split activates its `preferredPane`, else its first pane; folders and unknown nodes
  /// are ignored. Activating a tab in another Space switches to that Space, and a Favorite of another profile to the
  /// Space that profile showed last; without a Space it cannot be shown (#101).
  public func activate(node: NodeID) {
    if case .folder? = source.node(node) { return }       // folders expand in place, they never activate
    sitePreview.hide(animated: true)                      // #650: a click on the row opens the tab itself
    guard let tab = paneToFocus(in: node) ?? source.firstTab(at: node) else { return }
    guard presentation == .standard else {
      onActivateElsewhere?(tab)
      return
    }
    let space = source.spaceID(containing: tab)
    if let space, space != currentSpace { showSpace(space) }
    if space == nil, let owner = source.profile(of: tab), owner != profile {
      guard let home = self.space(for: owner) else { return }
      showSpace(home)
    }
    if let space { lastActive[space] = tab }
    let loadedNow = loadedNodes.insert(tab).inserted
    if loadedNow { loadedChanged(tab) }
    let isFavorite = source.section(containing: tab).map {
      if case .favorites = $0 { true } else { false }
    } ?? false
    if isFavorite {
      favoriteLoadOrder.removeAll { $0 == tab }
      favoriteLoadOrder.append(tab)
    }
    if tab != current {
      // Another tab coming forward (a Favorite click, Ctrl-Tab, the command bar) ends a multi-selection, so a later
      // Cmd-W closes the tab on screen rather than rows chosen earlier (design 6, BH-072).
      for page in pages.values { page.outlineController.clearSelection() }
      previous = current
      current = tab
      applyRowStates()                          // the favorites refresh their visible tiles, a newly loaded one too
    } else if loadedNow {
      view.favorites.reload(node: tab)
    }
    onActivate?(tab)
    if isFavorite { unloadOverflowFavorites() }
  }

  /// Clears the previous role without changing the current one: Little Arkt's arrival already faded the old
  /// selection out, so the old row must not pop back to the 32% previous fill when the page lands (#455).
  public func clearPrevious() {
    guard previous != nil else { return }
    previous = nil
    applyRowStates()
  }

  /// One frame of the arrival's room spring. When the current tab is a Favorite, its tile's selection fill fades
  /// with `room` (1 at the start, 0 when the room has opened). The flight's room value is the only clock.
  func fadeCurrentFavoriteSelection(room: Double) {
    if !favoriteFade.captured {
      let node = current.flatMap { source.section(containing: $0) == .favorites(profile: profile) ? $0 : nil }
      favoriteFade = (true, node)
    }
    guard let node = favoriteFade.node else { return }
    let alpha = 1 - CGFloat(min(max(room, 0), 1))
    view.favorites.setSelectionFade(alpha, for: node)
  }

  /// The arrival ended: the tile draws its fill at full opacity again (the selection itself changes with the row
  /// state, on the landing or when the page never arrives).
  func endFavoriteSelectionFade() {
    guard favoriteFade.captured else { return }
    favoriteFade = (false, nil)
    view.favorites.setSelectionFade(1, for: nil)
  }

  /// The window created `node`'s page without activating it (a background pane of a shown split, #156 review).
  public func markLoaded(node: NodeID) {
    guard loadedNodes.insert(node).inserted else { return }
    view.favorites.reload(node: node)
    loadedChanged(node)
  }

  /// A page opened or closed: pinned rows show their X only while they have one (#601).
  private func loadedChanged(_ node: NodeID) {
    for page in pages.values { page.outlineController.loadedChanged(node: node) }
  }

  /// Rows whose page close is held behind a leave-site prompt (week-3 Decision 11).
  public private(set) var closingNodes: Set<NodeID> = []

  /// Shows or clears a row's closing state: dimmed, without its X, until the close ends either way. Only that row
  /// is reconfigured.
  public func setClosing(_ node: NodeID, _ closing: Bool) {
    let changed = closing ? closingNodes.insert(node).inserted : closingNodes.remove(node) != nil
    guard changed else { return }
    for page in pages.values { page.outlineController.reload(node: node) }
  }

  /// The sound of tabs whose page plays or is muted (#364); a silent tab has no entry.
  public private(set) var audio: [NodeID: TabAudio] = [:]

  /// Shows a row's sound (#364): only that row's audio button changes, in place, and only when the state changed.
  public func setAudio(_ state: TabAudio, for node: NodeID) {
    guard (audio[node] ?? .silent) != state else { return }
    audio[node] = state == .silent ? nil : state
    for page in pages.values { page.outlineController.audioChanged(node: node) }
  }

  /// What each tab's page uses now (#117); a page that uses nothing has no entry.
  private(set) var mediaUse: [NodeID: TabMediaUse] = [:]

  func setMediaUse(_ use: TabMediaUse, for node: NodeID) {
    guard (mediaUse[node] ?? []) != use else { return }
    mediaUse[node] = use.isEmpty ? nil : use
    for page in pages.values { page.outlineController.mediaUseChanged(node: node) }
    view.favorites.reload(node: node)
  }

  /// Forgets a node that no longer has a tab (engine tab closed): its loaded state, any current/previous role, its
  /// closing state and sound, and its favicon only when the node itself is gone from the source.
  public func deactivate(node: NodeID) {
    setClosing(node, false)
    setAudio(.silent, for: node)
    setMediaUse([], for: node)
    if source.node(node) == nil {
      faviconLoader.cancel(node)
      favicons[node] = nil
    }
    favoriteLoadOrder.removeAll { $0 == node }
    let wasLoaded = loadedNodes.remove(node) != nil
    if wasLoaded { loadedChanged(node) }
    guard node == current || node == previous else {
      if wasLoaded { view.favorites.reload(node: node) }   // a background Favorite drops its X
      return
    }
    if node == current { current = nil }
    if node == previous { previous = nil }
    applyRowStates()
  }

  /// `preferredPane` for a split node, when it names one of that split's panes.
  private func paneToFocus(in node: NodeID) -> NodeID? {
    guard case .split? = source.node(node), let pane = preferredPane?(node),
          source.parent(of: pane) == .split(node) else { return nil }
    return pane
  }

  private func applyRowStates() {
    let states = resolver
    for page in pages.values {
      page.outlineController.setRowStates(states)
      // BH-065: a collapsed Pinned section bolds the Space title while one of its tabs is shown [I].
      page.setCurrentTabInPinned(current.flatMap { source.section(containing: $0) } == .pinned(page.spaceID))
    }
    view.favorites.setRowStates(states)       // refreshes the visible tiles, this one's X included
  }

  // MARK: Sidebar drag and drop (BH-047)

  private func nodeDragBegan(_ id: NodeID) {
    let payload = pages.values.lazy.compactMap { $0.outlineController.drop.sourcePayload }.first
    dragNodes = payload.map(\.nodes) ?? [id]
    folderPreview.hide(animated: false)                                             // BH-093: a drag ends it
    sitePreview.hide(animated: false)
    showDropOverlay(for: id)
    onNodeDragBegan?(id)
  }

  private func nodeDragEnded() {
    dragNodes = []
    dropOverlay?.end()
    dropOverlay?.removeFromSuperview()
    dropOverlay = nil
    onNodeDragEnded?()
  }

  /// Covers the Favorites band only, for the drag: the rows below are the page outline's drop target (#104), which
  /// takes a Favorite dropped on the page where its indicator stands. The band resolves through `FavoritesDrop` and
  /// the drop itself is the window's (`onSidebarDrop`).
  private func showDropOverlay(for id: NodeID) {
    let overlay = FavoritesDropOverlayView()
    overlay.onTarget = { [weak self] node, point, band, bounds in
      // Panes stay out: `moveNode` would leave their split with one pane; splits own that path (`addToSplit`).
      guard let self, case .tab? = self.source.node(node) else { return nil }
      if case .split? = self.source.parent(of: node) { return nil }
      return FavoritesDrop.target(at: point, band: band, bounds: bounds,
                                  section: self.source.section(containing: node),
                                  profile: self.profile, currentSpace: self.currentSpace)
    }
    overlay.onDrop = { [weak self] node, location in self?.onSidebarDrop?(node, location) ?? false }
    let band = FavoritesDrop.band(favoritesFrame: view.favorites.frame)
    overlay.frame = NSRect(x: 0, y: band.minY, width: view.bounds.width, height: band.height)
    overlay.autoresizingMask = []
    view.addSubview(overlay, positioned: .above, relativeTo: view.pager)
    overlay.begin(node: id, band: CGRect(x: band.minX, y: 0, width: band.width, height: band.height))
    dropOverlay = overlay
  }

  // MARK: Unloading (BH-049)

  /// After an activation loaded a Favorite past the recency limit, asks the window to unload the least recently
  /// used ones. The current tab, visible panes, held closes and pages in use (`isPageInUse`) never unload. Entries
  /// that left Favorites since they loaded (dropped on the page, moved into a split) are dropped first, so only
  /// Favorites are ever closed; held closes are already on their way out and do not count toward the limit.
  private func unloadOverflowFavorites() {
    favoriteLoadOrder.removeAll { id in
      if case .favorites? = source.section(containing: id) { false } else { true }
    }
    let counted = favoriteLoadOrder.filter { !closingNodes.contains($0) }
    var exempt = visible
    if let current { exempt.insert(current) }
    if counted.count > FavoritesUnloadPolicy.maximumLoadedFavorites {
      exempt.formUnion(counted.filter { isPageInUse?($0) == true })
    }
    for id in FavoritesUnloadPolicy.evictions(loadedOrder: counted, exempt: exempt) {
      onFavoriteUnload?(id)
    }
  }

  // MARK: Updates

  /// Sets a favicon (nil = back to the letter placeholder at once) and refreshes only that row or tile. The bytes are
  /// decoded off the main actor; until they are, the row keeps what it shows (its old favicon or the letter), so a
  /// new favicon replaces the old one without a flash. Bytes that are not an image show the letter.
  public func setFavicon(_ data: Data?, for node: NodeID) {
    guard let data else {
      faviconLoader.cancel(node)
      guard favicons.removeValue(forKey: node) != nil else { return }
      reloadFavicon(of: node)
      return
    }
    setFavicons([node: data])
  }

  /// Sets a batch of favicons (for example the ones loaded after launch or an import): decoded off the main actor in
  /// one job, then each affected row or tile refreshes once. Ids the source does not know are ignored.
  public func setFavicons(_ batch: [NodeID: Data]) {
    let known = batch.filter { source.node($0.key) != nil }
    guard !known.isEmpty else { return }
    faviconLoader.load(known) { [weak self] images in self?.applyFavicons(images) }
  }

  /// Stores decoded favicons of nodes still in the source and refreshes the ones that changed.
  private func applyFavicons(_ images: [NodeID: NSImage?]) {
    for (node, image) in images where source.node(node) != nil && favicons[node] !== image {
      favicons[node] = image
      reloadFavicon(of: node)
    }
  }

  /// A favicon was decoded or dropped (the media tray shows some of them, #117).
  var onFaviconDrawn: (@MainActor () -> Void)?

  private func reloadFavicon(of node: NodeID) {
    for page in pages.values { page.outlineController.reload(node: node) }
    view.favorites.reload(node: node)
    onFaviconDrawn?()
  }

  /// Tests: returns once every favicon set so far is decoded and shown.
  func settleFaviconDecodes() async { await faviconLoader.settle() }

  /// Drops cached favicons and loaded state of nodes that left the source. O(cached favicons + loaded nodes), on
  /// structure and Space changes only.
  private func pruneRemovedNodes() {
    for node in favicons.keys where source.node(node) == nil { favicons[node] = nil }
    faviconLoader.cancel { source.node($0) == nil }
    loadedNodes = loadedNodes.filter { source.node($0) != nil }
    audio = audio.filter { source.node($0.key) != nil }
    mediaUse = mediaUse.filter { source.node($0.key) != nil }
    favoriteLoadOrder = favoriteLoadOrder.filter { source.node($0) != nil }
    editPin?.sourceDidChange()                                                       // #363: its node went away
  }

  private func apply(_ change: SidebarChange) {
    switch change {
    case .structure(let location):
      pruneRemovedNodes()
      if case .favorites = location {
        if view.favorites.apply(structure: location) { view.needsLayout = true }
      } else {
        for page in pages.values {
          page.outlineController.apply(structure: location)
          if case .pinned = location { page.refreshCollapseAffordance() }
        }
      }
    case .node(let id):
      for page in pages.values { page.outlineController.reload(node: id) }
      view.favorites.reload(node: id)
    case .spaceRemoved:
      pruneRemovedNodes()                           // a removed Space's nodes emit no structure change
      applySpaceChange()
    case .spaceAdded, .spaceMoved, .spaceChanged:
      applySpaceChange()
    }
  }

  /// Settles pages and the current Space first, then tells the window once, so `onSpacesChanged` never sees a nil
  /// current Space after an add or a removed one after a removal. One mutation may report several Space events;
  /// the first brings the pages up to date and the rest only refresh details.
  private func applySpaceChange() {
    let before = pagedSpaces
    if spaces == pagedSpaces {
      refreshSpaceDetails(notify: false)            // same list: a title, theme or other Space field changed
    } else {
      syncPages(notify: false)                      // creates/drops/reorders pages, then the same refresh
    }
    let currentIsShown = currentSpace.map { spaces.contains($0) } ?? false
    if !currentIsShown {
      if let next = neighbour(of: currentSpace, in: before) ?? spaces.first {
        let replacesRemoved = currentSpace != nil
        showSpace(next)
        if replacesRemoved { activateRestoredTabLater(in: next) }
      } else if currentSpace != nil {               // the last Space went away
        currentSpace = nil
        view.setCurrent(page: nil)
      }
    }
    if let currentSpace, let info = source.space(currentSpace), info.profile != profile { followProfileLater() }
    onSpacesChanged?(pagedSpaces)
  }

  /// The Space to show after `removed` left `order`: the first one after it that is still shown, which slides into
  /// its place, else the nearest one before it [I] (PARITY(NEEDS-RUNTIME-CHECK): which Space Arc shows).
  private func neighbour(of removed: SpaceID?, in order: [SpaceID]) -> SpaceID? {
    guard let removed, let index = order.firstIndex(of: removed) else { return nil }
    let shown = Set(spaces)
    return order[(index + 1)...].first { shown.contains($0) } ?? order[..<index].last { shown.contains($0) }
  }
}

extension SidebarController {
  /// After the current Space was removed and `space` took its place, shows its tab the way a settled swipe does.
  /// Deferred one main-queue turn: activating fills the card, which writes titles back to the source, and a
  /// source must not be mutated while it is still delivering the change that removed the Space.
  private func activateRestoredTabLater(in space: SpaceID) {
    DispatchQueue.main.async { [weak self] in
      guard let self, self.currentSpace == space else { return }
      if let current = self.current, self.source.spaceID(containing: current) == space { return }
      if let tab = self.tabToRestore(in: space) { self.activate(node: tab) }
    }
  }
}

/// `NSButton` target (the controller itself is not an NSObject).
@MainActor
private final class ButtonTarget: NSObject {
  var onNewTab: (@MainActor () -> Void)?
  @objc func newTab(_ sender: Any?) { onNewTab?() }
}
