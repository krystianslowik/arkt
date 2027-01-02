import AppKit
internal import ArktEngineABI
import EngineAPI

/// `EngineClient` and `EngineExtensions` over the engine facade (`arkt_engine.h`; week-3 plan, Task W3-6).
///
/// Main thread only: every facade protocol is `NS_SWIFT_UI_ACTOR`, and on macOS Chromium's UI thread is the main
/// thread (Decision 3). The facade delivers its events in batches from a posted task, one task after the call that
/// caused them, so:
/// - The synchronous parts of the contract stay here (Decision 4): `createTab`, `duplicateTab` and `createWindow`
///   announce `.tabCreated` / `.windowOpened` themselves, and a `closeTab` the facade answers `closed` emits
///   `.tabClosed(reason: .client)` at once. The facade's later events for those calls are dropped.
/// - `snapshot(of:)`, `tabIDs`, `activeTab(in:)` and `windowIDs` read tables kept current from facade events, so a
///   snapshot agrees with the last event a handler saw. Three values have no facade event and are read from the tab
///   handle when asked: `isClosing`, `wouldHoldClose` and the back and forward entries of `history(of:)`.
/// - `latestActiveTab(in:)` reads the browser's live selection without advancing those tables or adopting a handle.
///
/// Instance scoping: an instance lists only the windows it created (`createWindow(host:)`) or was handed through its
/// `windowHostProvider`, and only their tabs. Several instances over one facade (the in-app contract runner) never
/// see each other's tabs. A tab moved into another instance's window ends here with `.tabClosed(reason:
/// .extension)` (only extensions move tabs between windows this week).
///
/// Nested run loops: the facade defers mutators called inside a nested loop (`close` answers `held`, `createTab`
/// returns a handle that is inserted later). Nothing here runs a modal or a nested loop, and batch handling makes no
/// assumption that the shell is idle (Decision 3).
@MainActor
public final class ChromiumEngine: EngineClient, EngineExtensions, EngineDownloads {
  struct TabRecord {
    let handle: any ArktTabHandle
    /// Fields from events. `isClosing` and `wouldHoldClose` are overlaid from the handle in `snapshot(of:)`.
    var snapshot: TabSnapshot
    var lifecycle = TabLifecycle.live
    /// Set for a client tab created without a URL until its first page load ends (`ChromiumEngine+Batches`).
    var initialBlank: InitialBlank?
  }

  /// Where this client's own close of a listed tab stands (#585, from #877). A close the engine started, or a window
  /// close or a quit, shows in the handle's `isClosing` instead.
  enum TabLifecycle: Equatable {
    /// No close of this client's is held.
    case live
    /// This client's close answered `held` (a leave-site prompt, an unload handler, a nested loop), until
    /// `.tabClosed` or `.closeCancelled`. A second close that honours unload handlers does nothing;
    /// `.skipUnloadHandlers` still closes the tab, whatever close holds it.
    case closeHeld
  }

  /// A tab created without a URL loads Chromium's `about:blank` first. Its load start arrives before the first
  /// navigation's URL and its commit after it, so the shell would see loading before the URL (contract rule 2) and
  /// the URL fall back to `about:blank` for a moment (W3-9 contract runner, run 1). A tab whose first navigation is to
  /// `about:blank` itself, or fails before another URL is reported, stays `.blank`: its loading events stay unreported
  /// until a URL other than `about:blank` arrives.
  enum InitialBlank {
    /// Only the initial `about:blank` so far: its URL and loading events are not reported.
    case blank
    /// The first page's URL was reported (with the load start); `about:blank` URLs are not reported until it loads.
    case navigating
  }

  struct WindowRecord {
    let browser: any ArktBrowserHandle
    let adapter: WindowHostAdapter
    var activeTab: TabID?
    var newTabPage = NewTabPageSlot.none
  }

  /// Chromium's New Tab page in a Dock reopen's or startup window (#299), neither listed nor announced: the shell
  /// shows an empty window. It keeps the `Browser` open (a `Browser` closes with its last tab) until another tab joins
  /// the window, then closes; a navigation away from it lists it (`ChromiumEngine+NewTabPage`).
  enum NewTabPageSlot {
    /// Any other window, or one whose first tab has arrived and was not kept.
    case none
    /// A Dock reopen's or startup window until its first tab arrives: a New Tab page as that tab is kept.
    case awaitingFirstTab
    /// The kept page.
    case kept(any ArktTabHandle)

    var page: (any ArktTabHandle)? {
      if case .kept(let page) = self { page } else { nil }
    }
  }

  let facade: any ArktEngine
  let hub = EngineEventHub()
  /// Per tab handle, the `zoomIsUserInitiated` of the last `ZoomChanged` in the batch being received (#577).
  var batchZoomInitiator: [ObjectIdentifier: Bool] = [:]
  /// The crashed-session prompt over the facade (#577), one object for the engine's life.
  lazy var chromiumSessionRecovery = ChromiumSessionRecovery(facade: facade)
  /// Downloads (#132, `ChromiumEngine+Downloads.swift`): the list kept from the facade's download events, and the
  /// shell's save-location choice, pushed to the profile's download prefs.
  var downloadTable: [DownloadID: DownloadItem] = [:]
  var downloadOrder: [DownloadID] = []
  public var downloadSavePreference: DownloadSavePreference {
    didSet { applySavePreference(downloadSavePreference) }
  }
  public var downloadDestinationChooser: DownloadDestinationChooser?
  /// Install events (#592, `ChromiumEngine+ExtensionInstalls.swift`): ids of an `installExtensionResults` batch whose
  /// `.installed` is still to come, reported as `.browserImport`.
  var importBatchExtensionIDs: Set<String> = []
  private var sinkToken: (any NSObjectProtocol)?

  public internal(set) var tabIDs: [TabID] = []
  var tabs: [TabID: TabRecord] = [:]
  var tabByHandle: [ObjectIdentifier: TabID] = [:]
  /// Handles whose terminal `.tabClosed` this instance already emitted (a client close answered `closed`). Every
  /// later facade event for them is dropped; the entry goes when the facade's own `TabClosed` arrives.
  var retired: [ObjectIdentifier: any ArktTabHandle] = [:]

  public internal(set) var windowIDs: [EngineWindowID] = []
  var windows: [EngineWindowID: WindowRecord] = [:]
  var windowByBrowser: [ObjectIdentifier: EngineWindowID] = [:]
  /// Hosts handed out by `host(for:)`, waiting for the facade's `WindowOpened` with that host.
  var pendingHosts: [ObjectIdentifier: PendingHost] = [:]
  struct PendingHost {
    let id: EngineWindowID
    let adapter: WindowHostAdapter
    let kind: EngineWindowRequestKind
  }

  /// The window that last got `createWindow`, `createTab(url:in:)` or an activation (contract rule 15).
  var recentWindow: EngineWindowID?

  /// A JavaScript dialog the shell has been told about and nothing has ended yet (#400, contract rule 19).
  struct PendingDialog {
    let id: DialogID
    let tab: TabID
    let handle: any ArktJavaScriptDialog
  }
  var pendingDialogs: [DialogID: PendingDialog] = [:]
  var dialogByHandle: [ObjectIdentifier: DialogID] = [:]

  /// A permission request the shell has been told about and nothing has ended yet (#400, contract rule 20).
  struct PendingPermission {
    let id: PermissionRequestID
    let tab: TabID
    let handle: any ArktPermissionRequest
  }
  var pendingPermissions: [PermissionRequestID: PendingPermission] = [:]
  var permissionByHandle: [ObjectIdentifier: PermissionRequestID] = [:]

  /// An infobar the shell has been told about and the facade has not dropped from its tab's list (#400, contract rule
  /// 21). The list per tab is in the engine's order.
  struct PendingInfobar {
    let id: InfobarID
    let tab: TabID
    let handle: any ArktInfobar
  }
  var infobarHandles: [InfobarID: PendingInfobar] = [:]
  var infobarIDByHandle: [ObjectIdentifier: InfobarID] = [:]
  var infobarsByTab: [TabID: [InfobarID]] = [:]

  /// Builds the shell window for a window the engine creates on its own (Decision 2). Must not call the engine; the
  /// window is usable after its `.windowOpened`.
  public var windowHostProvider: EngineWindowHostProvider?

  init(facade: any ArktEngine) {
    self.facade = facade
    downloadSavePreference = facade.downloadPromptsForLocation ? .ask : .folder(facade.downloadDirectory)
    // `didSet` does not run in init: the persisted `.ask` still needs its panel handler.
    if downloadSavePreference == .ask { installDestinationHandler() }
    sinkToken = facade.addEventSink { [weak self] batch in
      self?.receive(batch)
    }
    // Downloads the profile held before this engine listened (found at launch, or started meanwhile).
    for item in facade.downloads.map(DownloadItem.init(facade:)) where downloadTable[item.id] == nil {
      downloadTable[item.id] = item
      downloadOrder.append(item.id)
    }
  }

  isolated deinit {
    if let sinkToken { facade.removeEventSink(sinkToken) }
  }

  // MARK: - Tabs

  @discardableResult
  public func createTab(url: URL?) -> TabID {
    guard let window = recentWindow, windows[window] != nil else {
      preconditionFailure("ChromiumEngine.createTab(url:) needs a window: call createWindow(host:) first")
    }
    return createTab(url: url, in: window)
  }

  @discardableResult
  public func createTab(url: URL?, in window: EngineWindowID) -> TabID {
    guard let record = windows[window] else {
      preconditionFailure("createTab(url:in:) needs a window of this engine, got \(window)")
    }
    recentWindow = window
    let first = !tabIDs.contains { tabs[$0]?.snapshot.window == window }
    let handle = record.browser.createTab(url: url, active: first)
    let id = announceClientTab(handle, in: window)
    if url == nil, tabs[id] != nil {
      tabs[id]?.initialBlank = .blank
      tabs[id]?.snapshot.isLoading = false
    }
    closeNewTabPage(in: window)
    return id
  }

  public func closeTab(_ id: TabID) { closeTab(id, mode: .honourUnloadHandlers) }

  public func closeTab(_ id: TabID, mode: CloseMode) {
    // A close under way answers a second one, except `.skipUnloadHandlers`: a tab the shell drops while its close is
    // held (its own, its window's, a quit's) must still close, or a Stay would leave a live tab with no row (W3-7 B,
    // W3-9, #585). The facade closes it under `ScopedSkipUnloadHandlers`, ending its leave-site dialog.
    guard let record = tabs[id] else { return }
    if mode == .honourUnloadHandlers {
      guard record.lifecycle == .live, !record.handle.isClosing else { return }
    }
    switch record.handle.close(mode: mode.facade) {
    case .closed:
      retired[ObjectIdentifier(record.handle)] = record.handle
      removeTab(id)
      hub.emit(.tabClosed(id, reason: .client))
    case .held:
      tabs[id]?.lifecycle = .closeHeld
    @unknown default:
      tabs[id]?.lifecycle = .closeHeld
    }
  }

  public func navigate(_ id: TabID, to url: URL) { tabs[id]?.handle.navigate(to: url) }
  /// #784: TYPED | FROM_ADDRESS_BAR (`navigateFromAddressBarToURL:` in the facade header). A search goes the same way
  /// through the default of `navigateFromAddressBar(_:to:isSearch:)`: the facade has no GENERATED call yet (#819).
  public func navigateFromAddressBar(_ id: TabID, to url: URL) { tabs[id]?.handle.navigate(fromAddressBarTo: url) }
  public func reload(_ id: TabID) { tabs[id]?.handle.reload() }
  public func goBack(_ id: TabID) { tabs[id]?.handle.goBack() }
  public func goForward(_ id: TabID) { tabs[id]?.handle.goForward() }

  public func goToHistory(_ id: TabID, offset: Int) {
    guard offset != 0 else { return }
    tabs[id]?.handle.goToHistory(offset: offset)
  }

  /// Read from the handle: the facade has no event for entry changes.
  public func history(of id: TabID) -> TabHistory? {
    guard let handle = tabs[id]?.handle else { return nil }
    return TabHistory(back: handle.backEntries.map(HistoryEntry.init(facade:)),
                      forward: handle.forwardEntries.map(HistoryEntry.init(facade:)))
  }

  @discardableResult
  public func duplicateTab(_ id: TabID) -> TabID? {
    guard let record = tabs[id], let window = record.snapshot.window, let copy = record.handle.duplicate() else {
      return nil
    }
    return announceClientTab(copy, in: window)
  }

  public func snapshot(of id: TabID) -> TabSnapshot? {
    guard let record = tabs[id] else { return nil }
    var snapshot = record.snapshot
    snapshot.isClosing = record.lifecycle == .closeHeld || record.handle.isClosing
    snapshot.wouldHoldClose = record.handle.wouldHoldClose
    snapshot.mayAskBeforeClosing = snapshot.wouldHoldClose    // the facade cannot tell the two apart yet
    return snapshot
  }

  /// The handle's stable container (Decision 6): the same view across contents replacement and moves.
  public func contentView(for id: TabID) -> NSView? { tabs[id]?.handle.containerView }

  /// The container is not the page: the facade focuses the tab's contents (`WebContents::Focus`).
  public func focusPage(of id: TabID) { tabs[id]?.handle.focus() }
  public func focusPage(of id: TabID, at edge: PageFocusEdge) {
    tabs[id]?.handle.focusThroughTabTraversal(reverse: edge == .last)
  }

  /// The facade moves the tab's model between the two Browsers; its `TabMoved` (same handle) reassigns the tab here
  /// and its `ActiveTabChanged` follows. Chromium closes the emptied Browser (`WindowClosed`).
  public func moveTab(_ id: TabID, to window: EngineWindowID) {
    guard let record = tabs[id], !record.snapshot.isClosing, !record.handle.isClosing,
          let source = record.snapshot.window, source != window,
          let target = windows[window]?.browser else { return }
    recentWindow = window
    record.handle.move(to: target)
  }

  /// The facade mutes the contents (`WebContents::SetAudioMuted`); its `MutedChanged` updates the snapshot.
  public func setMuted(_ id: TabID, muted: Bool) { tabs[id]?.handle.setMuted(muted) }

  /// The facade runs `FindTabHelper::StartFinding`; its replies arrive as `FindResult` events (#134).
  public func findInPage(_ id: TabID, text: String, forward: Bool, matchCase: Bool) {
    tabs[id]?.handle.findInPage(text: text, forward: forward, matchCase: matchCase)
  }

  public func stopFinding(_ id: TabID, action: FindStopAction) {
    tabs[id]?.handle.stopFinding(action: action.facade)
  }

  public func observe(_ handler: @escaping @MainActor (EngineEvent) -> Void) -> EngineObservation {
    hub.add(handler)
  }

  // MARK: - Windows

  @discardableResult
  public func createWindow(host: any EngineWindowHosting) -> EngineWindowID {
    let adapter = makeAdapter(host: host)
    let browser = facade.createBrowser(host: adapter)
    let id = EngineWindowID()
    register(browser, adapter: adapter, as: id)
    recentWindow = id
    hub.emit(.windowOpened(id))
    return id
  }

  public func closeWindow(_ id: EngineWindowID) { windows[id]?.browser.close() }

  public func activateTab(_ id: TabID) {
    guard let record = tabs[id] else { return }
    recentWindow = record.snapshot.window ?? recentWindow
    record.handle.activate()
  }

  public func activeTab(in window: EngineWindowID) -> TabID? { windows[window]?.activeTab }

  public func latestActiveTab(in window: EngineWindowID) -> TabID? {
    guard let handle = windows[window]?.browser.activeTab else { return nil }
    return tabByHandle[ObjectIdentifier(handle)]
  }

  /// The host of a listed window.
  public func host(of window: EngineWindowID) -> (any EngineWindowHosting)? { windows[window]?.adapter.host }

  public func observeWindows(_ handler: @escaping @MainActor (EngineWindowEvent) -> Void) -> EngineObservation {
    hub.addWindowObserver(handler)
  }

  public func observe(window: EngineWindowID,
                      _ handler: @escaping @MainActor (EngineEvent) -> Void) -> EngineObservation {
    hub.add(window: window, handler)
  }

  // MARK: - Extensions

  public func extensionActions(in window: EngineWindowID) -> [ExtensionAction] {
    guard let browser = windows[window]?.browser else { return [] }
    return facade.extensionActions(in: browser).map(ExtensionAction.init(facade:))
  }

  public func runExtensionAction(_ id: String, in window: EngineWindowID, anchor: NSView) {
    guard let browser = windows[window]?.browser else { return }
    facade.runExtensionAction(id, in: browser, anchor: anchor)
  }

  // MARK: - Engine-initiated windows

  /// The facade asks for a host inside `Browser` construction (`-hostForEngineWindowRequest:`). Builds the shell's
  /// window through `windowHostProvider` and keeps its adapter until the facade's `WindowOpened` names the browser.
  func host(for request: any ArktWindowRequest) -> any ArktWindowHost {
    guard let provider = windowHostProvider else {
      preconditionFailure("ChromiumEngine has no windowHostProvider for an engine window request")
    }
    let engineRequest = engineRequest(from: request)
    let adapter = makeAdapter(host: provider(engineRequest))
    pendingHosts[ObjectIdentifier(adapter)] = PendingHost(id: EngineWindowID(), adapter: adapter,
                                                          kind: engineRequest.kind)
    return adapter
  }

  /// An adapter that maps the facade's tab handles to this instance's ids (#313).
  private func makeAdapter(host: any EngineWindowHosting) -> WindowHostAdapter {
    let adapter = WindowHostAdapter(host: host)
    adapter.resolveTab = { [weak self] handle in self?.tabByHandle[ObjectIdentifier(handle)] }
    adapter.engine = self
    return adapter
  }

  /// `isOffTheRecord` stays false: the facade's request does not carry it yet (#705).
  func engineRequest(from request: any ArktWindowRequest) -> EngineWindowRequest {
    EngineWindowRequest(
      kind: EngineWindowRequestKind(facade: request.kind),
      openerWindow: request.opener.flatMap { windowByBrowser[ObjectIdentifier($0)] },
      bounds: request.hasBounds ? request.bounds : nil,
      profile: EngineProfileID(request.profileId),
      initialURL: request.initialURL,
      isPopup: request.isPopup)
  }

  // MARK: - Tables

  /// The tab handle of a listed tab (the test API and tests).
  func handle(of id: TabID) -> (any ArktTabHandle)? { tabs[id]?.handle }

  func register(_ browser: any ArktBrowserHandle, adapter: WindowHostAdapter, as id: EngineWindowID) {
    windowIDs.append(id)
    windows[id] = WindowRecord(browser: browser, adapter: adapter)
    windowByBrowser[ObjectIdentifier(browser)] = id
  }

  /// A tab this client created: listed and announced now (contract rule 1), with the window the caller named (a
  /// handle deferred inside a nested loop has no browser yet).
  private func announceClientTab(_ handle: any ArktTabHandle, in window: EngineWindowID) -> TabID {
    let snapshot = initialSnapshot(of: handle, id: TabID(), window: window, origin: .client)
    insert(handle, snapshot: snapshot)
    hub.emit(.tabCreated(snapshot.id))
    return snapshot.id
  }

  func initialSnapshot(of handle: any ArktTabHandle, id: TabID, window: EngineWindowID,
                       origin: TabOrigin) -> TabSnapshot {
    TabSnapshot(id: id, url: handle.url, title: handle.title, faviconData: handle.faviconPNG,
                isLoading: handle.isLoading, canGoBack: handle.canGoBack, canGoForward: handle.canGoForward,
                window: window, opener: handle.opener.flatMap { tabByHandle[ObjectIdentifier($0)] },
                origin: origin, isAudible: handle.isAudible, isMuted: handle.isMuted,
                crash: TabTerminationStatus(facade: handle.terminationStatus), zoom: Self.zoom(of: handle),
                isTabFullscreen: handle.isTabFullscreen)
  }

  func insert(_ handle: any ArktTabHandle, snapshot: TabSnapshot) {
    tabIDs.append(snapshot.id)
    tabs[snapshot.id] = TabRecord(handle: handle, snapshot: snapshot)
    tabByHandle[ObjectIdentifier(handle)] = snapshot.id
    hub.assign(snapshot.id, to: snapshot.window)
  }

  func removeTab(_ id: TabID) {
    guard tabs[id] != nil else { return }
    endDialogs(of: id)             // contract rule 19: before the tab's `.tabClosed`
    endPermissions(of: id)         // contract rule 20: likewise
    endInfobars(of: id)            // contract rule 21: the list empties before the tab closes
    guard let record = tabs.removeValue(forKey: id) else { return }
    tabIDs.removeAll { $0 == id }
    tabByHandle[ObjectIdentifier(record.handle)] = nil
    if let window = record.snapshot.window, windows[window]?.activeTab == id { windows[window]?.activeTab = nil }
  }
}
