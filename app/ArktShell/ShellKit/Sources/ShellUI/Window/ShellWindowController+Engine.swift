import AppKit
import EngineAPI

/// A Today node archived once its pages have closed (week-3 Decision 11).
struct PendingArchive {
  /// The node's engine tabs that have not reported `.tabClosed` yet.
  var tabs: Set<TabID>
  /// The node held the current tab when the close was asked for; its successor becomes current afterwards.
  let heldCurrent: Bool
  /// The Space the close started in; a held close cannot restore a successor in another selected Space.
  let space: SpaceID?
}

// MARK: - Engine window

/// The window side of the engine's windows (week-3 plan, W3-7 A and B): one engine window per shell window, created on
/// the first tab or adopted from a host provider, its tab events routed by window (`observe(window:)`), engine tabs
/// turned into Today rows, activation kept in step both ways, and the commands the shell claims.
extension ShellWindowController {
  /// Default's engine window, created now when there is none yet (decision 4: on the first tab). Private windows, which
  /// have no other, and `ensureEngineWindow(in:)` use it.
  func ensureEngineWindow() -> EngineWindowID {
    let slot = self.slot(of: .default)
    if let window = slot.window { return window }
    let id = engine.createWindow(host: slot.host)
    attach(id, to: slot)
    return id
  }

  /// The engine window for the pages of `slot`'s profile, created now when there is none yet. Nil while the profile is
  /// not open; its pages never open in another one (#101).
  func ensureEngineWindow(in slot: EngineWindowSlot) -> EngineWindowID? {
    if let window = slot.window { return window }
    if slot.profile == .default {
      let id = ensureEngineWindow()
      if slot !== frontSlot { engine.sendToBack(id) }
      return id
    }
    guard let id = engine.createWindow(host: slot.host, profile: slot.profile) else { return nil }
    if slot.window == nil { attach(id, to: slot) }
    if slot !== frontSlot { engine.sendToBack(id) }     // a new one is in front when no other is
    return id
  }

  /// For a window built by an engine host provider: the engine window this controller's `engineHost` was handed to,
  /// once its `.windowOpened` arrived. Tabs the engine already put in it become Today rows, and its active tab is
  /// shown. The provider's owner pairs hosts with `.windowOpened` events; the engine does not tell a host its id.
  public func adopt(engineWindow id: EngineWindowID) {
    adopt(id, in: frontSlot)
  }

  func adopt(_ id: EngineWindowID, in slot: EngineWindowSlot) {
    guard slot.window == nil else { return }
    attach(id, to: slot)
    for tab in engine.tabIDs where nodeByTab[tab] == nil && engine.snapshot(of: tab)?.window == id {
      engineDidCreateTab(tab, in: slot)
    }
    if currentTab == nil, let active = engine.activeTab(in: id), let node = nodeByTab[active] {
      activate(node: node)
    }
  }

  private func attach(_ id: EngineWindowID, to slot: EngineWindowSlot) {
    slot.window = id
    if isPrivateWindow { engine.boosts?.exclude(id) }       // #645: before its first page
    slot.tabObservation = engine.observe(window: id) { [weak self, weak slot] event in self?.handle(event, in: slot) }
    slot.windowObservation = engine.observeWindows { [weak self, weak slot] event in
      guard let self, let slot, event.windowID == slot.window else { return }
      self.handleWindow(event, in: slot)
    }
    refreshExtensions()
  }

  private func handleWindow(_ event: EngineWindowEvent, in slot: EngineWindowSlot) {
    switch event {
    case .windowOpened:
      break
    case .extensionActionsChanged:
      if slot === frontSlot { refreshExtensions() }
    case .exclusiveAccessChanged(_, let access):
      slot.exclusiveAccess = access                                 // #613, #626
      if slot === frontSlot { fullScreen.accessChanged(access) }
    case .windowClosed(_, let given):
      // Its tabs reported `.tabClosed` already (contract rule 11). A window whose last page moved to another window
      // (#300) or closed (#386) stays open without an engine window when the engine closed the emptied window
      // (`.lastTabClosed`); the next page it shows makes a new one. Every other close takes the window with it: the
      // user's (close button, Close Window), an extension's (`chrome.windows.remove`, #401) and quitting.
      // With an engine window of another profile left, only this one's pages are gone (#101).
      // One that this window closed because it was empty (#610) counts as emptied, not as the user's close.
      let isLast = engineWindows.count <= 1, reason = slot.isClosingEmpty ? .lastTabClosed : given
      if slot.isClosingEmpty { lifecycle.send(.lastPageLeft, in: slot.profile) }
      let effect = lifecycle.send(isLast ? .engineWindowClosed(reason) : .oneEngineWindowClosed(reason),
                                  in: slot.profile)
      slot.engineWindowClosed()
      if slot === frontSlot { fullScreen.accessChanged(nil) }
      // Its pages are gone, so no archive waits for them any more.
      pendingArchives = pendingArchives.filter { $0.value.tabs.contains { engine.snapshot(of: $0) != nil } }
      refreshExtensions()
      switch effect {
      case .closeWindow:
        window?.close()
      case .closeNextEngineWindow:
        closeNextEngineWindow()
      case .showAgain(let node):
        // A page opened in the closing window went with it (#386): the row still current shows it again.
        if sidebar.node(node) != nil, sidebarController.current == nil { activate(node: node) }
        refreshEmptyPage()                                            // #1198: nothing came back
      case .stampShownTabs, nil:
        refreshEmptyPage()
      }
    }
  }

  // MARK: Engine tabs

  /// A tab the engine opened on its own in this window (`window.open`, a link with `target=_blank`,
  /// `chrome.tabs.create`) becomes a Today tab in the current Space, or in the last one of the engine window's profile
  /// when another profile is on screen (#101); in a blank or incognito window, a private page (#559). Tabs this window
  /// created (origin `.client`) are mapped by the call that created them. A tab the sidebar refuses is closed, so no
  /// live tab is left without a row.
  func engineDidCreateTab(_ tab: TabID, in slot: EngineWindowSlot) {
    guard let snapshot = engine.snapshot(of: tab), snapshot.origin == .engine,
          snapshot.window != nil, snapshot.window == slot.window else { return }
    lifecycle.send(.reactivationEnded(generation: nil), in: slot.profile)
    guard !isWindowCloseRequested, !isClosed else {       // the window is going away: no row that would outlive it
      engine.closeTab(tab, mode: .skipUnloadHandlers)
      return
    }
    if isPrivateWindow {                                  // #559: a page of its own, never a row on the shared sidebar
      adoptPrivatePage(tab)
      return
    }
    if let opener = snapshot.opener, nodeByTab[opener] != nil || opener == peek.session?.tab {
      // Opened by a tab of this window (#345): a `target=_blank` link can become a Peek. Its URL and activation
      // arrive as their own events after the creation, in the same batch, so the window decides one turn later.
      DispatchQueue.main.async { [weak self, weak slot] in
        if let slot { self?.placeOpenedTab(tab, in: slot) }
      }
      return
    }
    addTodayRow(for: tab, snapshot: snapshot, in: slot)
  }

  /// An engine tab opened by another tab of this window, once its first events are in: the Peek takes it, or it
  /// becomes a Today row, selected when the engine made it the active tab.
  private func placeOpenedTab(_ tab: TabID, in slot: EngineWindowSlot) {
    guard nodeByTab[tab] == nil, peek.session?.tab != tab, let snapshot = engine.snapshot(of: tab),
          snapshot.window != nil, snapshot.window == slot.window else { return }
    guard !isWindowCloseRequested, !isClosed else {
      engine.closeTab(tab, mode: .skipUnloadHandlers)
      return
    }
    if peek.adoptOpenedTab(snapshot) { return }
    addTodayRow(for: tab, snapshot: snapshot, in: slot)
    if let node = nodeByTab[tab], let window = slot.window, engine.latestActiveTab(in: window) == tab {
      follow(node, in: slot)
    }
  }

  /// The engine selected the page of `node`: it is shown, or, while its profile is at the back, only when its Space is
  /// shown next (#101). A page of another profile never takes the screen on its own.
  func follow(_ node: NodeID, in slot: EngineWindowSlot) {
    if slot === frontSlot {
      activate(node: node)
    } else if let space = sidebar.spaceID(containing: node) {
      sidebarController.select(node, whenShown: space)
    }
  }

  private func addTodayRow(for tab: TabID, snapshot: TabSnapshot, in slot: EngineWindowSlot) {
    let url = snapshot.url ?? Self.blankPage
    let title = snapshot.title.isEmpty ? HostDisplay.savedTitle(for: url) : snapshot.title
    let node: NodeID
    do {
      guard let space = sidebarController.space(for: slot.profile.rawValue) ?? createFirstSpace(for: slot) else {
        engine.closeTab(tab, mode: .skipUnloadHandlers)
        return
      }
      node = try sidebar.addTab(url: url, title: title, in: .today(space))
    } catch {
      onError?(.addTab, error)
      engine.closeTab(tab, mode: .skipUnloadHandlers)
      return
    }
    hasOutsideTab = true
    tabsByNode[node] = tab
    nodeByTab[tab] = node
    sidebarController.markLoaded(node: node)
    replay(snapshot, into: node)
    announceCreation(.tab)                                          // BH-006
  }

  /// The first Space, created for an engine tab on a first run (#327). Showing the new, still empty Space runs
  /// `showEmptySpace()`, which takes the engine's latest selection as acknowledged so a late report cannot leave a
  /// Space the user picked. Here nobody picked anything: the latest selection is this batch's own tab, whose
  /// `.activeTabChanged` is still queued, and it must show the page. The acknowledgement from before is kept.
  /// Only Default gets one: a new Space has that profile.
  private func createFirstSpace(for slot: EngineWindowSlot) -> SpaceID? {
    guard slot.profile == .default else { return nil }
    let acknowledged = slot.activeTab
    defer { slot.activeTab = acknowledged }
    return createSpace()
  }

  /// The row of an engine tab whose first URL is not known yet; the tab's `.urlChanged` replaces it.
  // A constant literal that always parses.
  static let blankPage = URL(string: "about:blank")!

  /// Ignore the engine's next pick of an active tab other than the shell's, for `reactivationGrace`.
  func expectEngineReactivation(in slot: EngineWindowSlot? = nil) {
    let profile = (slot ?? frontSlot).profile
    lifecycle.send(.reactivationExpected, in: profile)
    let generation = lifecycle.reactivationGeneration
    scheduleReactivationLapse(Self.reactivationGrace) { [weak self] in
      self?.lifecycle.send(.reactivationEnded(generation: generation), in: profile)
    }
  }

  /// How long after its active tab closed an engine activation is taken for the engine's own pick. [I]
  static let reactivationGrace: TimeInterval = 1

  /// The page in front, which the engine's active tab follows: an open Peek's, else the current tab's.
  var frontPage: TabID? { peek.session?.tab ?? currentTab }

  /// Remember the request before calling: events can arrive synchronously. Always forward, even when a cached
  /// selection agrees; the native selection may already differ and activation also carries focus semantics.
  func activateEngineTab(_ tab: TabID) {
    slot(ofTab: tab).activeTab = tab
    engine.activateTab(tab)
  }

  /// Shows the page a hidden Peek belongs to, a row's or a private window's; the Peek comes back over it (#117). An
  /// open Peek over a split's other pane makes way first. While its profile is at the back, both come only when their
  /// Space is shown next (`follow`, #101).
  func showPage(ofHiddenPeek source: TabID, in slot: EngineWindowSlot) {
    if slot !== frontSlot, let node = nodeByTab[source] { return follow(node, in: slot) }
    beginPageChange()
    defer { endPageChange() }                         // #1046: the page and its Peek come as one change
    peek.makeWay(for: source)
    if let node = nodeByTab[source] { activate(node: node) } else { selectPrivatePage(source) }
    peek.shownTabsDidChange()
  }

  /// The engine made `tab` its active tab. The shell follows (an extension's `chrome.tabs.update`, an engine tab
  /// opened in the foreground), except for the engine's own pick after the current tab closed: the shell has chosen
  /// the successor, and the engine is told again. `follow` shows the tab: its row, or a private window's page.
  func engineDidActivate(_ tab: TabID, in slot: EngineWindowSlot, follow: () -> Void) {
    guard let window = slot.window, engine.latestActiveTab(in: window) == tab else { return }
    let isExpected = lifecycle.side(of: slot.profile).reactivation != nil
    if tab == slot.activeTab {
      // An in-process engine can still report its automatic successor after this acknowledgement in the same
      // delivery. Retire the expectation after delivery, rather than swallowing a later activation for a full grace
      // period. Duplicate reports must not reopen a page after the user selected an empty Space.
      if isExpected {
        let generation = lifecycle.reactivationGeneration
        DispatchQueue.main.async { [weak self, weak slot] in
          guard let self, let slot, slot.activeTab == tab else { return }
          self.lifecycle.send(.reactivationEnded(generation: generation), in: slot.profile)
        }
      }
      return
    }
    slot.activeTab = tab
    if isExpected {
      lifecycle.send(.reactivationEnded(generation: nil), in: slot.profile)
      if slot === frontSlot, let frontPage { activateEngineTab(frontPage) }
      return
    }
    follow()
  }

  // MARK: Held closes (Decision 11)

  /// Rows whose close the engine holds behind a leave-site prompt show their closing state. A blank or incognito
  /// window's private page has no row (`nodeByTab`), so it is skipped here and never shows a closing state.
  func markHeldCloses(_ tabs: [TabID]) {
    for tab in tabs {
      guard let node = nodeByTab[tab], engine.snapshot(of: tab)?.isClosing == true else { continue }
      sidebarController.setClosing(node, true)
    }
    // An unheld close of the current tab has run the engine's reactivation already when `closeTab` returns
    // (in-process engines); nothing more will come.
    for slot in slots.values where lifecycle.side(of: slot.profile).reactivation != nil {
      guard let window = slot.window, let active = slot.activeTab,
            engine.latestActiveTab(in: window) == active else { continue }
      lifecycle.send(.reactivationEnded(generation: nil), in: slot.profile)
    }
  }

  /// The user stayed on the page: the tab stays, and the archive that waited for it is dropped. A tab whose row was
  /// removed while the prompt was up (Delete Space, an import merge) closes now without a prompt, so no live tab is
  /// left without a row.
  func closeWasCancelled(_ tab: TabID, node: NodeID) {
    sidebarController.setClosing(node, false)
    forgetClose(of: node)                                           // nothing to reopen (#346)
    if splitState.reflowAfterClose?.pane == node { splitState.reflowAfterClose = nil }   // #892: the pane stayed
    for (target, pending) in pendingArchives where pending.tabs.contains(tab) {
      pendingArchives[target] = nil
      for index in reportedClears.indices { reportedClears[index].rows.removeAll { $0 == target } }
      for other in pending.tabs { if let node = nodeByTab[other] { sidebarController.setClosing(node, false) } }
    }
    if sidebar.node(node) == nil { engine.closeTab(tab, mode: .skipUnloadHandlers) }
  }

  /// Closes a page that nobody can be asked about: its row is gone, or it is a Peek that goes with its page. One that
  /// only listens for its end closes in the normal way, so what it saves then is saved; the engine gives its handlers a
  /// moment and no question comes of it. Any other page, and one under inspection, whose tools could ask, closes at
  /// once.
  func closeWithoutAsking(_ tab: TabID) {
    guard !closingWithoutAsking.contains(tab) else { return }
    guard let page = engine.snapshot(of: tab), page.wouldHoldClose, !page.mayAskBeforeClosing,
          !hasOpenTools(tab) else {
      engine.closeTab(tab, mode: .skipUnloadHandlers)
      return
    }
    closingWithoutAsking.insert(tab)
    engine.closeTab(tab, mode: .honourUnloadHandlers)
  }

  /// Keeps the promise of `closeWithoutAsking`: a page that asks after all (it changed in between) is told to leave,
  /// so its handlers still run. True when `event` was that question.
  func endedWithoutAsking(_ event: EngineEvent) -> Bool {
    switch event {
    case .tabClosed(let tab, _):
      closingWithoutAsking.remove(tab)
    case .closeCancelled(let tab) where closingWithoutAsking.remove(tab) != nil:
      engine.closeTab(tab, mode: .skipUnloadHandlers)
    case .dialogRequested(let dialog) where closingWithoutAsking.contains(dialog.tab):
      engine.respond(to: dialog.id, accepted: dialog.kind == .beforeUnload, userInput: nil)
      return true
    default: break
    }
    return false
  }

  /// One page of a pending archive closed; the node is archived after its last one. False when no archive waited
  /// for `tab`.
  func pendingArchiveTabClosed(_ tab: TabID) -> Bool {
    guard let target = pendingArchives.first(where: { $0.value.tabs.contains(tab) })?.key,
          var pending = pendingArchives[target] else { return false }
    pending.tabs.remove(tab)
    guard pending.tabs.isEmpty else {
      pendingArchives[target] = pending
      return true
    }
    pendingArchives[target] = nil
    if sidebar.node(target) != nil {                 // gone: nothing to archive
      archive(target, heldCurrent: pending.heldCurrent && pending.space == currentSpace)
    }
    tellReportedClears()
    return true
  }

  /// Whether closing the page of `node`, or the Peek it keeps hidden, would ask first or is asking now.
  func pageHoldsClose(_ node: NodeID) -> Bool {
    guard let tab = tabsByNode[node] else { return false }
    return pageHoldsClose(tab)
  }

  /// The same for a tab, as a private page has no row.
  func pageHoldsClose(_ tab: TabID) -> Bool {
    holdsClose(tab) || hiddenPeekHoldsClose(tab)
  }

  /// The same for the hidden Peek alone: it closes with its page, without a question.
  func hiddenPeekHoldsClose(_ node: NodeID) -> Bool {
    guard let tab = tabsByNode[node] else { return false }
    return hiddenPeekHoldsClose(tab)
  }

  private func hiddenPeekHoldsClose(_ tab: TabID) -> Bool {
    peek.hiddenPeeks[tab].map { holdsClose($0.tab) } ?? false
  }

  private func holdsClose(_ tab: TabID) -> Bool {
    engine.snapshot(of: tab).map { $0.mayAskBeforeClosing || $0.isClosing } ?? false
  }

  /// Nodes auto-archive must skip this pass (Decision 11): a tab whose close, or that of the Peek it keeps hidden,
  /// may show a leave-site prompt, or is held now, and the split it is a pane of. The next pass tries again.
  public var nodesHoldingClose: Set<NodeID> {
    var result: Set<NodeID> = []
    for node in tabsByNode.keys where pageHoldsClose(node) {
      result.insert(node)
      if case .split(let split)? = sidebar.parent(of: node) { result.insert(split) }
    }
    return result
  }

  /// Loaded tabs whose page or hidden Peek plays media, and the split a playing pane belongs to (BH-076). Same rule as
  /// Clear (`pagePlaysMedia`): sound, also of a muted page that still plays, a camera, microphone or shared screen,
  /// or a video in its own window (#117). Mute alone does not count. A page that is not loaded has no snapshot,
  /// so it is never exempt.
  var nodesPlayingMedia: Set<NodeID> {
    var result: Set<NodeID> = []
    for node in tabsByNode.keys where pagePlaysMedia(node) {
      result.insert(node)
      if case .split(let split)? = sidebar.parent(of: node) { result.insert(split) }
    }
    return result
  }

  // MARK: Commands (Decision 9)

  /// The commands the shell implements (week-3 results, W3-8 step 3): New Tab opens the command bar, Close Tab
  /// archives or closes the current tab, New Window opens a shell window, Close Window asks the engine through the
  /// close button's path. Every other command is the engine's.
  func claim(_ command: EngineCommand) -> CommandClaim? {
    switch command {
    case .newTab: CommandClaim(isEnabled: true)
    case .closeTab: CommandClaim(isEnabled: currentNode != nil)
    case PendingEngineCommands.newWindow: CommandClaim(isEnabled: onNewWindow != nil)
    case .closeWindow: CommandClaim(isEnabled: window != nil)
    case .find, .findNext, .findPrevious: claimFind(command)         // #134
    case .downloads, .history:                                         // #132: the native Library
      onShowLibrary.map { _ in CommandClaim(isEnabled: true) }
    default: nil
    }
  }

  func perform(_ command: EngineCommand, disposition: EngineDisposition) -> Bool {
    switch command {
    case .newTab:
      newTab(nil)
      return true
    case .closeTab:
      closeTab(nil)
      return true
    case PendingEngineCommands.newWindow:
      guard let onNewWindow else { return false }
      onNewWindow()
      return true
    case .closeWindow:
      guard let window else { return false }
      window.performClose(nil)                            // windowShouldClose: the engine decides
      return true
    case .find, .findNext, .findPrevious:
      return performFind(command)
    case .downloads, .history:
      guard let onShowLibrary else { return false }
      onShowLibrary(command == .downloads ? .downloads : .history)
      return true
    default:
      return false
    }
  }

  // MARK: Extensions (Decision 10)

  /// The Extensions control and its panel (#595), only for an engine that runs extensions.
  func wireExtensions() {
    guard engine is any EngineExtensions else { return }
    let button = ExtensionsButton()
    let panel = ExtensionsPanelController(extensions: { [weak self] in self?.shownExtensions }, button: button) {
      [weak self] in self?.engineWindow
    }
    panel.onManage = { [weak self] extensionID in self?.onManageExtensions?(extensionID) }
    panel.onBrowseWebStore = { [weak self] in self?.open(OnboardingController.Options.chromeWebStore, inNewTab: true) }
    panel.onRemove = { [weak panel] action in panel?.presentRemoveSheet(for: action) }    // #720
    panel.cycleAnchor = { [weak self] in self?.extensionCycleAnchor }                    // #599
    panel.cycleAllowed = { [weak self] in self?.onboarding == nil }
    panel.isPrivateWindow = { [weak self] in                                             // #917; not a blank window
      self?.isPrivateWindow == true && self?.sidebarController.presentation == .incognito
    }
    panel.startCycleRouting()
    (window as? ShellWindow)?.keyEquivalentHandler = { [weak self] event in self?.takeCycleKey(event) ?? false }
    extensionsButton = button
    extensionsPanel = panel
    followShownExtensions()
    sidebarController.view.extensionsButton = button
  }

  /// Cmd-E (KB-047, #599): the next pinned extension's popup. Not `NSWindow`'s selector (#373). The View menu's
  /// hidden item names it for the shortcut recorders but takes no key; the window hands Cmd-E here.
  @objc public func cyclePinnedExtensions(_ sender: Any?) {
    extensionsPanel?.cyclePinnedExtensions()
  }

  /// Cmd-E before the focused page, only while an extension is pinned, no sheet is up and no first run covers the
  /// window; otherwise the page keeps it (maintainer, #599). The menu is not asked: its item would swallow the key even
  /// disabled.
  func takeCycleKey(_ event: NSEvent) -> Bool {
    guard ExtensionsPanelController.cycleKey.matches(event), let panel = extensionsPanel,
          panel.canCyclePinnedExtensions else { return false }
    panel.cyclePinnedExtensions()
    return true
  }

  /// The Extensions button while the sidebar shows it, docked or revealed over the page; with the sidebar hidden the
  /// button is off screen, so the page card.
  var extensionCycleAnchor: NSView? {
    let sidebarShows = isSidebarVisible || rootView.sidebarOverlay.isRevealed
    if sidebarShows, let button = extensionsButton, button.window != nil, !button.isHiddenOrHasHiddenAncestor {
      return button
    }
    return rootView.card
  }

  /// Opens `url` in a new tab, as Cmd-T would: Settings > Extensions' Open Chrome Web Store (#600).
  public func openInNewTab(_ url: URL) { open(url, inNewTab: true) }

  /// Opens a page of the Library's History (#631) with the sign-ins it was visited with: in the Space of `profile`
  /// that is in front, else the one shown last, else its first. The Space in front when that profile has none, or for
  /// nil, while there is only one profile (#101).
  public func openFromHistory(_ url: URL, title: String, of profile: EngineProfileID?, inBackground: Bool) {
    let space = profile.flatMap { sidebarController.space(for: $0.rawValue) }
    if inBackground {
      openHistoryEntryInBackgroundTab(HistoryEntry(url: url, title: title), in: space)
    } else {
      open(url, inNewTab: true, in: space)
    }
  }

  /// The window's actions changed, or the engine window came or went: the open panel follows.
  func refreshExtensions() {
    followShownExtensions()                           // #610: of another profile now, or of one that opened
    commandBarExtensionsCache = nil                   // the command bar asks again on its next keystroke
    extensionsPanel?.refresh()
  }
}
