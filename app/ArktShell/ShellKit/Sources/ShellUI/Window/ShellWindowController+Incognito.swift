import AppKit
import EngineAPI

extension ShellWindowController {
  /// File > New Blank Window (Ctrl-Cmd-N, BH-170): this window, with no sidebar items. The shared sidebar stays.
  public func makeBlank() {
    keepVisitsOutOfTheSharedSidebar()
    savesSession = false
    sidebarController.present(.blank)
    showPrivateChrome()
  }

  /// File > New Incognito Window (Cmd-Shift-N, BH-174): the same window, plus the sidebar label. A visit here is not
  /// written to the shared sidebar, which is what a relaunch restores.
  public func makeIncognito() {
    keepVisitsOutOfTheSharedSidebar()
    savesSession = false
    sidebarController.present(.incognito)
    showPrivateChrome()
  }

  /// Command bar and Paste and Go would add a Today tab on the shared sidebar. These windows load the page in a tab
  /// of their own instead, one without a row: the shown one, or a new one on top while a Peek covers that, as the page
  /// under the Peek must not change unseen. A tab the engine opens here (`engineDidCreateTab`) is one too (#559).
  private func keepVisitsOutOfTheSharedSidebar() {
    isPrivateWindow = true
    if let engineWindow { engine.boosts?.exclude(engineWindow) }
    onBecomingPrivate?()
    commandBar.onOpen = { [weak self] url, target in self?.openPrivatelyFromCommandBar(url, target, isSearch: false) }
    commandBar.onSearch = { [weak self] url, target in self?.openPrivatelyFromCommandBar(url, target, isSearch: true) }
    sidebarController.onPasteAndGo = { [weak self] url in
      guard let self else { return }
      self.openPrivately(url, inNewPage: self.peek.tabInFront != nil)
    }
    let pages = sidebarController.view.privatePages
    pages.onSelect = { [weak self] tab in self?.selectPrivatePage(tab) }
    pages.onClose = { [weak self] tab in self?.closePrivatePageFromRow(tab) }
    pages.onToggleMute = { [weak self] tab in self?.toggleMute(ofPrivatePage: tab) }
  }

  private func openPrivatelyFromCommandBar(_ url: URL, _ target: CommandBarController.OpenTarget, isSearch: Bool) {
    if target == .currentTab, peek.openFromAddressBar(url, isSearch: isSearch) { return }                   // #347
    openPrivately(url, inNewPage: peek.tabInFront != nil, fromAddressBar: true, isSearch: isSearch)
  }

  /// After `present(_:)`, whichever order the setup above runs in: no welcome card over the pages, and the Pages list.
  private func showPrivateChrome() {
    updateEmptyState()
    refreshPrivatePages()
  }

  /// Loads `url` in the shown private page: the first visit creates it, later ones navigate it. `inNewPage` (Paste
  /// URL as New Tab) makes a new private page instead, shown over the others, its row at the bottom of the Pages list
  /// or at `row` (a reopened page, #789). The tab has no sidebar node, so nothing is written to the shared sidebar. A
  /// page the engine closed is made again. `fromAddressBar`: the user typed `url` in the address field (Cmd-L, #784);
  /// `isSearch`: it is the web search for what they typed (#819).
  func openPrivately(_ url: URL, inNewPage: Bool = false, atRow row: Int? = nil, fromAddressBar: Bool = false,
                     isSearch: Bool = false) {
    if !inNewPage, let shown = privateTab, engine.snapshot(of: shown) != nil {
      if fromAddressBar {
        engine.navigateFromAddressBar(shown, to: url, isSearch: isSearch)
      } else {
        engine.navigate(shown, to: url)
      }
      showPrivatePage(shown)
      return
    }
    guard !privatePageOrder.isFull else {          // #668: the 21st page does not open
      showPrivatePageCapToast()
      return
    }
    let tab = engine.createTab(url: url, in: ensureEngineWindow())
    lifecycle.send(.pageOpened)
    privatePageOrder.insert(tab, at: row ?? privatePageOrder.pages.count)
    privateTabs.append(tab)
    showPrivatePage(tab)
    activateEngineTab(tab)
  }

  /// A tab the engine opened in this window on its own (#559): a `target=_blank` link, `window.open` or
  /// `chrome.tabs.create`. It becomes a private page. One the engine made active, or the first page of an empty
  /// window, is shown; any other is queued just behind the shown page, so it is the next one shown when that page
  /// closes, unless the engine activates it first. Either way its row goes at the bottom of the Pages list (#668).
  /// Past the cap the tab is closed before it shows: the page's new tab never opens.
  func adoptPrivatePage(_ tab: TabID) {
    guard !privateTabs.contains(tab) else { return }
    let isActive = engineWindow.map { engine.latestActiveTab(in: $0) == tab } ?? false
    guard privatePageOrder.append(tab) else {
      refuseEngineTab(tab, wasActive: isActive)
      return
    }
    if isActive || currentTab == nil {
      privateTabs.append(tab)
      showPrivatePage(tab)
      if isActive { engineActiveTab = tab } else { activateEngineTab(tab) }
    } else {
      privateTabs.insert(tab, at: max(privateTabs.count - 1, 0))
      refreshPrivatePages()
    }
  }

  /// `tab`, a live tab of this window without a row (a Peek's page, a duplicate), becomes a private page and is shown.
  /// False past the cap, with the toast: the caller closes the tab.
  @discardableResult
  func showAsPrivatePage(_ tab: TabID) -> Bool {
    guard privatePageOrder.append(tab) else {
      showPrivatePageCapToast()
      return false
    }
    showPrivatePage(tab)
    activateEngineTab(tab)
    return true
  }

  /// Opens `url` as a private page behind the shown one, which stays (Cmd-click on Back or Forward, #1203).
  func openPrivatelyInBackground(_ url: URL) {
    guard !privatePageOrder.isFull else {
      showPrivatePageCapToast()
      return
    }
    let tab = engine.createTab(url: url, in: ensureEngineWindow())
    privatePageOrder.append(tab)
    privateTabs.insert(tab, at: max(privateTabs.count - 1, 0))
    if let frontPage { activateEngineTab(frontPage) }
    refreshPrivatePages()
  }

  /// Cmd-click on Reload (#1203): a copy of the private page `tab`, with its history, as another private page.
  func duplicatePrivatePage(_ tab: TabID) {
    guard !privatePageOrder.isFull else {
      showPrivatePageCapToast()
      return
    }
    if let copy = engine.duplicateTab(tab) { showAsPrivatePage(copy) }
  }

  /// A tab the engine opened past the cap: it closes without its unload handlers, the shown page stays shown (the
  /// engine's pick of a successor is answered with it), and the cap toast says why.
  private func refuseEngineTab(_ tab: TabID, wasActive: Bool) {
    if wasActive, currentTab != nil { expectEngineReactivation() }
    engine.closeTab(tab, mode: .skipUnloadHandlers)
    if wasActive, let shown = frontPage, let engineWindow, engine.latestActiveTab(in: engineWindow) != shown {
      activateEngineTab(shown)
    }
    if let engineWindow, engine.latestActiveTab(in: engineWindow) == frontPage {
      lifecycle.send(.reactivationEnded(generation: nil))
    }
    showPrivatePageCapToast()
  }

  /// Shows `tab`, one of this window's private pages, and makes it the one a command-bar visit navigates.
  func showPrivatePage(_ tab: TabID) {
    privateTabs.removeAll { $0 == tab }
    privateTabs.append(tab)
    hideSplit()
    currentTab = tab
    rootView.card.setContent(engine.contentView(for: tab))
    setShown([])
    refreshAddress()
    refreshPrivatePages()
  }

  /// A row of the Pages list was clicked: its page is shown. The list does not reorder.
  func selectPrivatePage(_ tab: TabID) {
    guard privateTabs.contains(tab), tab != currentTab else { return }
    showPrivatePage(tab)
    activateEngineTab(frontPage ?? tab)             // its Peek came back with it (#347)
  }

  /// Cmd-W on a private page (#668): the page closes (its leave-site prompt first) and the page shown before it comes
  /// back. False on the last page or without one, where Cmd-W closes the window as before.
  func closeShownPrivatePage() -> Bool {
    guard isPrivateWindow, let shown = currentTab, privateTabs.contains(shown) else { return false }
    return closePrivatePage(shown)
  }

  /// Closes `tab`, one of this window's private pages, unless it is the last one. False when it is not closed here. A
  /// page whose close is already held at its leave-site prompt is left to that prompt: true, and nothing is pushed. The
  /// same for the last open page while the question about Incognito downloads is up.
  @discardableResult
  func closePrivatePage(_ tab: TabID) -> Bool {
    guard privateTabs.contains(tab), privateTabs.count > 1 else { return false }
    guard engine.snapshot(of: tab)?.isClosing != true else { return true }
    guard incognitoClose?.allowsClose(of: self, page: tab) != false else { return true }                     // #557
    rememberPrivateClose(of: tab)                   // #746: Cmd-Shift-T brings it back in this window
    engine.closeTab(tab)
    return true
  }

  /// A row's close button: the page closes as Cmd-W closes it, the window with the last page.
  func closePrivatePageFromRow(_ tab: TabID) {
    guard privateTabs.contains(tab) else { return }
    if !closePrivatePage(tab) { window?.performClose(nil) }
  }

  /// A row's mute button: mutes the page, or unmutes a muted one. The page keeps playing; the shown page stays.
  func toggleMute(ofPrivatePage tab: TabID) {
    guard privateTabs.contains(tab), let snapshot = engine.snapshot(of: tab) else { return }
    engine.setMuted(tab, muted: !snapshot.isMuted)
  }

  // MARK: The Pages list and the cap (#668)

  /// Hands the Pages list its rows: every private page in open order, the shown one current.
  func refreshPrivatePages() {
    guard isPrivateWindow else { return }
    let rows = privatePageOrder.pages.compactMap { tab -> PrivatePageRowContent? in
      guard let snapshot = engine.snapshot(of: tab) else { return nil }
      return PrivatePageRowContent(tab: tab, title: snapshot.title, url: snapshot.url, favicon: snapshot.faviconData,
                                   isShown: tab == currentTab,
                                   audio: TabAudio(isAudible: snapshot.isAudible, isMuted: snapshot.isMuted),
                                   mediaUse: snapshot.mediaUse)
    }
    sidebarController.view.privatePages.setPages(rows)
    privatePageURLs = rows.reduce(into: [:]) { urls, row in urls[row.tab] = row.url }    // #746
  }

  /// The page Close Oldest would close now: the earliest-opened page that is neither shown nor playing sound, has no
  /// open Developer Tools (#996), and would not ask before it closes, nor would its hidden Peek.
  var privatePageToCloseOldest: TabID? {
    privatePageOrder.oldestClosable(shown: currentTab, isSpared: {
      self.playsMedia($0) || self.hasOpenTools($0) || self.pageHoldsClose($0)
    })
  }

  /// The toast for a page refused at the cap, with Close Oldest while a page can be closed. Close Oldest picks again
  /// when pressed (a page may have started playing since) and does not open the refused page.
  func showPrivatePageCapToast() {
    let toast = PrivatePageOrder.capToast(canCloseOldest: privatePageToCloseOldest != nil)
    guard toast.actionTitle != nil else {
      toasts.show(toast)
      return
    }
    toasts.show(toast) { [weak self] in self?.closeOldestPrivatePage() }
  }

  func closeOldestPrivatePage() {
    guard let oldest = privatePageToCloseOldest else { return }
    closeUnlessItAsks([oldest]) { closePrivatePage(oldest) }
  }

  /// The events of the private pages, which have no row to route them through. The address bar and the Back and
  /// Forward state follow the shown page; an engine activation shows its page. When the engine closes the shown page
  /// (a script, an extension), the page shown before it comes back, over the engine's own pick; with none left the
  /// window is empty, and the next visit makes a new one.
  func handlePrivateTabEvent(_ event: EngineEvent, in slot: EngineWindowSlot) -> Bool {
    let tab = event.tabID
    guard privateTabs.contains(tab) else { return false }
    switch event {
    case .urlChanged, .historyChanged:
      if tab == currentTab { refreshAddress() }
      refreshPrivatePages()
    case .titleChanged, .faviconChanged, .audibleChanged, .mutedChanged:
      refreshPrivatePages()
    case .activeTabChanged:
      engineDidActivate(tab, in: slot) { showPrivatePage(tab) }
    case .tabClosed(_, let reason):
      privateTabClosed(tab, reason: reason)
    case .closeCancelled:
      // The user stayed on the page: its place on the reopen stack is off too (#746).
      forgetPrivateClose(of: tab)
    default:
      return false
    }
    return true
  }

  private func privateTabClosed(_ tab: TabID, reason: CloseReason) {
    if reason == .windowClosing { pageClosedWithWindow() }       // #746: also the engine's own Close Window
    privateTabs.removeAll { $0 == tab }
    privatePageOrder.remove(tab)
    if tab == engineActiveTab { engineActiveTab = nil }
    guard currentTab == tab else {
      refreshPrivatePages()
      return
    }
    let windowIsClosing = isWindowCloseRequested || isClosed || reason == .windowClosing || reason == .appTerminating
    if !windowIsClosing, let next = privateTab {
      // The engine picks a successor of its own; the shell's choice is the page before this one.
      expectEngineReactivation()
      showPrivatePage(next)
      activateEngineTab(frontPage ?? next)
      return
    }
    beginPageChange()
    defer { endPageChange() }                                       // #1065: a sheet that is up
    currentTab = nil
    rootView.card.setContent(nil)
    refreshAddress()
    refreshPrivatePages()
  }
}
