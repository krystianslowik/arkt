import AppKit
import EngineAPI

/// Every browser window of one sidebar and engine (week-3 plan, W3-7 part C): the windows the shell opens itself
/// (launch, New Window, a Dock reopen under FakeEngine) and the windows it builds for the engine's own requests (a
/// Dock reopen under Chromium, `chrome.windows.create`, a startup URL). The composition root owns one set and
/// supplies the app's hooks through `configure`.
///
/// A window built for an engine request (`host(for:)`) runs inside the engine's window construction, so it calls
/// nothing on the engine and is neither shown nor adopted until the engine announces the window it was handed to
/// (`.windowOpened`). The engine does not tell a host its id; the set matches the announced window's host
/// (`hostLookup`) against the windows it is waiting for, so a shell window that creates its own engine window
/// meanwhile is never taken for one of them.
@MainActor
public final class ShellWindowSet {
  public enum WindowKind { case regular, blank, incognito }
  /// The host an engine window was created with (`ChromiumEngine.host(of:)`); nil for a window this engine does not
  /// list.
  public typealias HostLookup = @MainActor (EngineWindowID) -> (any EngineWindowHosting)?

  public let engine: any EngineClient
  public let sidebar: any SidebarSource
  public let toolbarSetting: ToolbarSetting
  /// The saved sidebar width and hidden state (#331); `make` hands it to every window, and the first window adopts
  /// the stored state.
  public let sidebarStateStore: SidebarWindowStateStore
  /// Where the main window's frame, Space and tabs are saved (#116); the session's first window restores them.
  public let sessionStore: WindowSessionStore
  /// The connected screens a saved frame is placed on; tests replace it.
  public var screens: @MainActor () -> [ScreenGeometry] = { ScreenGeometry.current() }
  public let commandBarSettings: CommandBarSettings
  /// Holding Command or Control alone (#561).
  private(set) lazy var keyHolds = KeyHolds { [weak self] in
    self?.controllers.first { $0.window === NSApp.keyWindow && !$0.isShowingOnboarding }
  }

  /// Holding Command and Shift and dragging on a page (#646).
  private(set) lazy var captureDrag = CaptureDrag { [weak self] event in
    guard let self, let window = event.window else { return nil }
    if let shell = self.controllers.first(where: { $0.window === window }) {
      return shell.captureTab(at: event.locationInWindow).map { (shell.capture, $0) }
    }
    guard let little = self.littleArkts.first(where: { $0.window === window }) else { return nil }
    return little.captureTab(at: event.locationInWindow).map { (little.capture, $0) }
  }
  /// Where every window saves its captures (#646). A temporary folder until the app sets its own.
  public var captureFolder = CaptureFolder(url: FileManager.default.temporaryDirectory.appending(path: "Captures"))

  /// Settings > Shortcuts > Hold a key.
  public func applyKeyHolds(_ settings: AppSettings) {
    var keys: Set<KeyHolds.Key> = []
    if settings.opensCommandBarOnCommandHold { keys.insert(.command) }
    if settings.searchesMenusOnControlHold { keys.insert(.control) }
    keyHolds.enabled = keys
    captureDrag.isOn = settings.capturesOnHeldDrag && engine.pageCapture != nil
  }
  /// The one-off Copy URL tip's state (BH-196, #404), shared by every window; the app sets its stored one.
  public var copyLinkEducation: CopyLinkEducation = .ephemeral()
  /// The app's hooks on a new window (archive, stamps, favicons, import); runs before the window is shown.
  public var configure: (@MainActor (ShellWindowController) -> Void)?
  /// The app's Downloads (#132): every window this set builds gets its Library button and popover. Nil for an engine
  /// with no downloads.
  public var downloads: DownloadsCenter? {
    didSet { downloads?.primaryWindow = { [weak self] in self?.primary } }
  }
  /// The user's Boosts (#645); nil while the engine applies none, and then no window offers them.
  public var boosts: BoostsCenter?
  /// The sidebar banner (#648): every window this set builds shows its notice. Nil: no banner.
  public var sidebarBanner: SidebarBannerCenter? {
    didSet {
      sidebarBanner?.restartLoss = { [weak self] in self?.restartLoss ?? RestartLoss() }
      sidebarBanner?.withdrawCloseQuestion = { [weak self] in self?.incognitoClose.withdraw() }
      incognitoClose.restart = sidebarBanner
    }
  }
  /// The question before the last Incognito window stops downloads (#557).
  public var incognitoClose = IncognitoCloseQuestion() {
    didSet { connectIncognitoClose() }
  }

  private let hostLookup: HostLookup?
  private let recoveryPageSource: (any RecoveryPageSource)?
  private let priorRecoveryPages: [ShellRecoveryPage]
  private var preservingUnansweredRecovery: Bool
  private var recoveryTabOrder: [TabID] = []
  private var recoveryRecordingStopped = false
  private var windows: [ShellWindowController] = []
  /// True once the first window adopted the saved sidebar state (#331).
  private var adoptedSavedSidebarState = false
  /// The window that restores and saves the session: the first one built, then the one that took over from it.
  private weak var sessionWindow: ShellWindowController?
  /// A quit has saved the session: no window takes it over, unless the quit is cancelled.
  private var sessionIsFrozen = false
  /// The saved session was applied (or looked for) once; a window that takes over later only saves.
  private var restoredSession = false
  /// The session window when a saved frame was applied to it: `place` leaves it where it is.
  private weak var restoredFrameWindow: ShellWindowController?
  // Tests replace these: real full screen takes over the display.
  var isFullScreen: @MainActor (NSWindow) -> Bool = { $0.styleMask.contains(.fullScreen) }
  var enterFullScreen: @MainActor (NSWindow) -> Void = { $0.toggleFullScreen(nil) }
  /// Built for an engine request, waiting for their window's `.windowOpened`.
  private var awaitingAdoption: [ShellWindowController] = []
  /// The hosts of refused windows, until the engine announces those.
  private var refusedHosts: [RefusedWindowHost] = []
  /// The launch window, while the default homepage may still open in it (#809): the first window built, opened by the
  /// shell to show a tab, when no session was saved. `openLaunchHomepage` clears it.
  weak var homepageWindow: ShellWindowController?
  /// Most recently main last.
  private var mainOrder: [ObjectIdentifier] = []
  private var mainObservers: [ObjectIdentifier: any NSObjectProtocol] = [:]
  private var windowObservation: EngineObservation?
  /// The post-install toast (#594), on the primary window; nil for an engine without extensions.
  /// One per profile that was open once (#610).
  var extensionInstallToasts: [EngineProfileID: ExtensionInstallToasts] = [:]
  /// The app's part of what follows a profile (#610): after it opened, and after it was deleted.
  public var onProfileOpened: (@MainActor (EngineProfileID) -> Void)?
  public var onProfileDeleted: (@MainActor (EngineProfileID) -> Void)?
  /// Little Arkt windows (#314), the frontmost last.
  private var littleArktWindows: [LittleArktWindowController] = []
  /// The size new Little Arkt windows get: the last one the user set (BH-142), for this session.
  private var littleArktSize = LittleArktLayout.defaultSize
  /// Reduce Motion for Little Arkt windows (tests set it).
  public var littleArktReduceMotion: @MainActor () -> Bool = {
    NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
  }
  /// Runs on each new Little Arkt window before it appears (tests step its motion by hand).
  var littleArktConfigure: (@MainActor (LittleArktWindowController) -> Void)?
  /// A Little Arkt window the user or the idle timer closed (#355): the app archives its page under the Little Arkt
  /// source and returns the entry's id, which Reopen Closed Tab takes back.
  public var onLittleArktArchive: (@MainActor (LittleArktClosedWindow) -> UUID?)?
  /// Reopen Closed Tab is about to bring a Little Arkt window back: its Archive entry goes. False when the entry
  /// cannot come back as a window (the user restored it from the Archive, so the page is a row now): that window is
  /// skipped.
  public var onLittleArktTakeBack: (@MainActor (UUID) -> Bool)?
  /// The clock of Little Arkt activity (tests set it).
  public var littleArktNow: @MainActor () -> Date = { Date() }
  /// Whether the user is in a Little Arkt window now: the key window of the active app. The idle timer never closes it.
  var littleArktIsInUse: @MainActor (LittleArktWindowController) -> Bool = { NSApp.isActive && $0.window.isKeyWindow }
  /// Closed Little Arkt windows for Reopen Closed Tab, the most recent last.
  var closedLittleArkts: [(closed: LittleArktClosedWindow, archiveID: UUID?, profile: EngineProfileID)] = []
  /// The Archive entries of the quit under way and the address each has, by the Little Arkt window's `id` (#1070).
  private var quitEntries: [UUID: (id: UUID, url: URL)] = [:]
  /// The last entry a quit made of each window's page, named in the recovery list. It stays after a cancelled quit:
  /// until the entry has left the disk, a crash must not offer the page as well.
  private var recoveryEntries: [UUID: UUID] = [:]
  /// How many closed Little Arkt windows Reopen Closed Tab can bring back. [I]
  static let closedLittleArktLimit = 50
  /// Closed blank and incognito windows for Reopen Closed Tab in a private window (#746), the most recent last. In
  /// memory only: nothing is written, and nothing is kept after quit.
  private var closedPrivateWindows: [ClosedPrivateWindow] = []
  private(set) var webNotifications: WebNotificationRouter?
  /// How many closed private windows Reopen Closed Tab can bring back. [I]
  static let closedPrivateWindowLimit = 20

  /// `hostLookup` is needed only for an engine that asks for windows of its own (a host provider); FakeEngine never
  /// does.
  public init(engine: any EngineClient, sidebar: any SidebarSource, toolbarSetting: ToolbarSetting = .ephemeral(),
              sidebarStateStore: SidebarWindowStateStore = .ephemeral(),
              sessionStore: WindowSessionStore = .ephemeral(),
              commandBarSettings: CommandBarSettings = .ephemeral(), hostLookup: HostLookup? = nil,
              recoveryPageSource: (any RecoveryPageSource)? = nil) {
    self.engine = engine
    self.sidebar = sidebar
    self.toolbarSetting = toolbarSetting
    self.sidebarStateStore = sidebarStateStore
    self.sessionStore = sessionStore
    self.commandBarSettings = commandBarSettings
    self.hostLookup = hostLookup
    self.recoveryPageSource = recoveryPageSource
    self.priorRecoveryPages = recoveryPageSource?.pages ?? []
    self.preservingUnansweredRecovery = engine.sessionRecovery?.lastSessionCrashed == true
    connectIncognitoClose()
    windowObservation = engine.observeWindows { [weak self] event in
      guard case .windowOpened(let id) = event, self?.closeRefused(id) == false else { return }
      self?.followExtensions(ofWindow: id)
      self?.windowOpened(id)
    }
    followExtensions(of: .default)
  }

  /// Every address in the back and forward lists of the engine's tabs (#612), with or without a sidebar row, but for
  /// those in private windows: what a deletion from History must reach.
  public func openPages(of profile: EngineProfileID) -> Set<URL> {
    let hidden = Set(windows.filter(\.isPrivateWindow).compactMap(\.engineWindow)
      + littleArktWindows.filter(\.isPrivate).compactMap(\.engineWindow))
    var pages: Set<URL> = []
    for tab in engine.tabIDs {
      let window = engine.snapshot(of: tab)?.window
      if let window, hidden.contains(window) { continue }
      guard engine.dataProfile(of: window.map(engine.profile(of:)) ?? .default) == profile else { continue }
      for entry in engine.historyList(of: tab)?.entries ?? [] { pages.insert(entry.url) }
    }
    return pages
  }

  /// The downloads a quit or restart would stop, over all windows (#722, #928).
  public var runningDownloadCount: Int { downloads?.model.runningCount ?? 0 }

  /// What a restart would stop or close for good (#722, #126), over all windows. Every other tab is in the sidebar and
  /// comes back.
  public var restartLoss: RestartLoss {
    var loss = RestartLoss(downloads: runningDownloadCount)
    for window in controllers where window.privatePageOrder.pages.contains(where: {
      engine.snapshot(of: $0)?.isClosing == false
    }) {
      switch window.sidebarController.presentation {
      case .standard: break
      case .blank: loss.blankWindows += 1
      case .incognito: loss.incognitoWindows += 1
      }
    }
    loss.incognitoWindows += littleArkts.count { $0.isPrivate }
    for tab in engine.tabIDs {
      guard let page = engine.snapshot(of: tab), !page.mediaUse.isEmpty, !page.isClosing else { continue }
      let host = page.url.flatMap(HostDisplay.host(of:))
      if let index = loss.sites.firstIndex(where: { $0.host == host }) {
        loss.sites[index].use.formUnion(page.mediaUse)
      } else {
        loss.sites.append(.init(host: host, use: page.mediaUse))
      }
    }
    return loss
  }

  private func connectIncognitoClose() {
    incognitoClose.runningDownloads = { [weak self] in self?.downloads?.model.runningIncognitoCount(of: $0) ?? 0 }
    incognitoClose.windows = { [weak self] in self?.controllers ?? [] }
    incognitoClose.restart = sidebarBanner
  }

  /// A window is open, also one in the Dock (#928): a browser window, Little Arkt, or another of `others` that can be
  /// closed (the Library, Settings).
  public func hasOpenWindow(others: [NSWindow]) -> Bool {
    !controllers.isEmpty || !littleArkts.isEmpty
      || others.contains { ($0.isVisible || $0.isMiniaturized) && $0.styleMask.contains(.closable) }
  }

  /// The open windows, in the order they were built (a closed window is never shown again).
  public var controllers: [ShellWindowController] {
    dropClosedWindows()
    return windows
  }

  /// Lets go of every closed window, its views and its observer.
  private func dropClosedWindows() {
    for closed in windows where closed.isClosed {
      let id = ObjectIdentifier(closed)
      if let observer = mainObservers.removeValue(forKey: id) { NotificationCenter.default.removeObserver(observer) }
      mainOrder.removeAll { $0 == id }
    }
    windows.removeAll { $0.isClosed }
  }

  /// The Library's board of Spaces, once it was made (#1271).
  weak var spacesSection: SpacesSectionController?

  /// The window app-level feedback goes to (toasts, the import summary): the one most recently main, else the first
  /// open one.
  public var primary: ShellWindowController? { mostRecent(of: controllers) }

  /// The one of `open` that was main last, else the first.
  func mostRecent(of open: [ShellWindowController]) -> ShellWindowController? {
    for id in mainOrder.reversed() {
      if let controller = open.first(where: { ObjectIdentifier($0) == id }) { return controller }
    }
    return open.first
  }

  /// The most recently main regular window, never a blank or incognito one: where every page of the shared sidebar
  /// goes (Open in, a link from another app, a tab picked elsewhere) and where Settings opens a browser link (#600).
  /// Nil when none is open.
  public var primaryRegular: ShellWindowController? {
    let open = controllers.filter { !$0.isPrivateWindow }
    for id in mainOrder.reversed() {
      if let controller = open.first(where: { ObjectIdentifier($0) == id }) { return controller }
    }
    return open.first
  }

  /// Shows the tab `node` in the regular window that shows it already, else in the most recent one, or in a new one
  /// when none is open. Nothing for a row that is gone, or one whose page is live in a private window: a private page
  /// never moves out.
  @discardableResult
  public func showInRegularWindow(_ node: NodeID) -> ShellWindowController? {
    guard sidebar.node(node) != nil,
          !controllers.contains(where: { $0.isPrivateWindow && $0.tabsByNode[node] != nil }) else { return nil }
    let recent = primaryRegular
    let shows = recent?.visibleNodes.contains(node) == true ? recent
      : controllers.first { !$0.isPrivateWindow && $0.visibleNodes.contains(node) }
    let window = shows ?? recent ?? openWindow(opensFirstTab: false)
    window.showWindow(nil)
    window.activate(node: node)
    return window
  }

  /// Shows the tab a clicked web notification came from (#627). Called once the launch window is open: a click that
  /// started the app must find the restored Spaces.
  public func startWebNotifications() {
    guard webNotifications == nil, let source = engine.webNotifications else { return }
    webNotifications = WebNotificationRouter(notifications: source, windows: self)
  }

  // Test observation after initial recovery routing, before the caller can change the window.
  var didPresentPendingRecoveryForTesting: ((ShellWindowController) -> Void)?

  private var recoveryStarted = false
  private var pendingRecovery: RestorePagesModel?
  private weak var recoveryWindow: ShellWindowController?
  /// Restored pages whose profile is still opening (#101); they stay in the saved list until then. The `archiveEntry`
  /// of one is the entry a quit that is under way made of it.
  private var waitingRecoveryPages: [(page: ShellRecoveryPage, profile: EngineProfileID)] = []
  /// The Peeks a restore opened: the next one may take their place on screen.
  private var recoveredPeeks: Set<TabID> = []
  private weak var waitingRecoveryHost: ShellWindowController?
  /// Between a quit that was asked for and its cancellation; what the engine said about those profiles meanwhile.
  private var isQuitPending = false
  private var heldRecoveryAnswers: [(profile: EngineProfileID, isOpen: Bool)] = []

  /// Starts the launch decision once, including when the engine has not supplied a window yet.
  public func beginSessionRecovery(_ recovery: (any EngineSessionRecovery)?) {
    guard !recoveryStarted else { return }
    recoveryStarted = true
    guard let recovery else {
      preservingUnansweredRecovery = false
      recordRecoveryPages()
      return
    }
    preservingUnansweredRecovery = recovery.lastSessionCrashed
    let pages = eligibleRecoveryPages(priorRecoveryPages, sidebar: sidebar)
    let model = RestorePagesModel(recovery: recovery, pages: pages) { [weak self] pages in
      self?.restoreRecoveryPages(pages) ?? false
    }
    pendingRecovery = model
    model.onAnswer = { [weak self] in
      self?.pendingRecovery = nil
      self?.recoveryWindow = nil
      self?.preservingUnansweredRecovery = false
      self?.recordRecoveryPages()
    }
    // An empty offer is acknowledged in the model's initializer, before onAnswer is installed.
    switch model.presentation {
    case .offer: break // The answer callback releases the snapshot after a successful decision.
    case .none, .notice:
      preservingUnansweredRecovery = false
      recordRecoveryPages()
    }
    presentPendingRecovery()
  }

  /// A clean termination clears records unless the crash offer is unanswered; a cancelled quit resumes recording.
  /// `clearsPages` false: an Archive entry has not landed yet (#1128), so the records stay until the next call.
  public func finishSessionRecovery(cleanQuit: Bool, clearsPages: Bool = true) {
    if cleanQuit {
      recoveryRecordingStopped = true
      recoveryTabOrder = []
      if clearsPages, !preservingUnansweredRecovery, recoveryPageSource?.pages.isEmpty == false {
        recoveryPageSource?.pages = []
      }
    } else {
      recoveryRecordingStopped = false
      recordRecoveryPages()
    }
  }

  /// Rebuild from owned pages only; retain tab order across hide/restore and metadata changes.
  private func recordRecoveryPages() {
    guard !recoveryRecordingStopped, !preservingUnansweredRecovery, let source = recoveryPageSource else { return }
    var live: [TabID: ShellRecoveryPage] = [:]
    var discovered: [TabID] = []
    func add(_ tab: TabID, kind: ShellRecoveryPage.Kind, node: NodeID? = nil, entry: UUID? = nil,
             profile: EngineProfileID = .default) {
      guard let snapshot = engine.snapshot(of: tab), let url = snapshot.url else { return }
      if live[tab] == nil { discovered.append(tab) }
      live[tab] = ShellRecoveryPage(title: snapshot.title, url: url, kind: kind, sourceNode: node,
                                    archiveEntry: entry, profile: profile)
    }
    for window in windows where !window.isClosed && !window.isPrivateWindow {
      for (tab, node) in window.peek.recoveryTabs { add(tab, kind: .peek, node: node) }
    }
    for little in littleArktWindows where !little.isClosed && !little.isPrivate {
      if let tab = little.shownTab, let window = little.engineWindow, engine.snapshot(of: tab)?.window == window {
        add(tab, kind: .littleArkt, entry: recoveryEntries[little.id], profile: engine.profile(of: window))
      }
    }
    recoveryTabOrder.removeAll { live[$0] == nil }
    for tab in discovered where !recoveryTabOrder.contains(tab) { recoveryTabOrder.append(tab) }
    let pages = waitingRecoveryPages.map(\.page) + recoveryTabOrder.compactMap { live[$0] }
    if pages != source.pages { source.pages = pages }
  }

  /// The pages whose profile is open come back at once, or none of them does. The others follow when their profile
  /// has opened (#101).
  private func restoreRecoveryPages(_ pages: [ShellRecoveryPage]) -> Bool {
    guard let host = recoveryWindow else { return false }
    let routes = pages.map { (page: $0, profile: profile(of: $0)) }
    let isReady = { [engine] (profile: EngineProfileID) in profile == .default || engine.isProfileOpen(profile) }
    guard restoreRecoveryPages(routes.filter { isReady($0.profile) }.map(\.page), in: host) else { return false }
    waitingRecoveryHost = host
    waitingRecoveryPages = routes.filter { !isReady($0.profile) }.map { route in
      var page = route.page
      page.archiveEntry = nil                       // of the last quit, and not in the Archive: else it was not offered
      return (page, route.profile)
    }
    for profile in Set(waitingRecoveryPages.map(\.profile)).sorted(by: { $0.rawValue < $1.rawValue }) {
      openProfile(profile, onFailure: { [weak self] in self?.recoveryProfileAnswered(profile, isOpen: false) },
                  then: { [weak self] in self?.recoveryProfileAnswered(profile, isOpen: true) })
    }
    return true
  }

  /// Not during a quit, which a leave-site question can hold for long: the pages are in the Archive by then, and
  /// would be lost if they came back and the quit went on. A cancelled quit goes on here.
  private func recoveryProfileAnswered(_ profile: EngineProfileID, isOpen: Bool) {
    guard !isQuitPending else {
      heldRecoveryAnswers.append((profile, isOpen))
      return
    }
    endWaiting(for: profile) { page in
      if isOpen {
        // A page Peek has no place for is not lost: it gets a window of its own. So does one whose row went to
        // another profile meanwhile: it would open with other sign-ins there.
        if let host = waitingRecoveryHost, page.kind == .littleArkt || self.profile(of: page) == profile {
          hideRecoveredPeek(before: page, in: host)
          if restoreRecoveryPages([page], in: host) { return }
        }
        if openLittleArkt(url: page.url, profile: profile) != nil { return }
      }
      keepAsClosed(page, of: profile)       // Reopen Closed Tab brings it back, and tries the profile again
    }
  }

  /// Only in the window that takes `page`.
  private func hideRecoveredPeek(before page: ShellRecoveryPage, in host: ShellWindowController) {
    guard page.kind == .peek, let node = page.sourceNode else { return }
    let window = recoveryWindow(for: node, or: host)
    if let tab = window.peek.session?.tab, recoveredPeeks.contains(tab) { window.peek.hideRecoveryTab(tab) }
  }

  private func recoveryWindow(for node: NodeID, or host: ShellWindowController) -> ShellWindowController {
    controllers.first { !$0.isPrivateWindow && !$0.isWindowCloseRequested && $0.visibleNodes.contains(node) } ?? host
  }

  /// `body` for each page that waited for `profile`. They leave the list last: a crash in between still finds them.
  private func endWaiting(for profile: EngineProfileID, _ body: (ShellRecoveryPage) -> Void) {
    for waiting in waitingRecoveryPages where waiting.profile == profile { body(waiting.page) }
    waitingRecoveryPages.removeAll { $0.profile == profile }
    recordRecoveryPages()
  }

  private func profile(of page: ShellRecoveryPage) -> EngineProfileID {
    guard page.kind == .peek else { return page.profile }
    return page.sourceNode.flatMap { sidebar.profile(of: $0) }.map { EngineProfileID($0) } ?? .default
  }

  private func closedWindow(of page: ShellRecoveryPage) -> LittleArktClosedWindow {
    LittleArktClosedWindow(url: page.url, title: page.title, frame: nextLittleArktFrame(), isIdle: false,
                           profile: profile(of: page))
  }

  /// As if the page had been in a Little Arkt window that was closed: it is in the Archive too.
  private func keepAsClosed(_ page: ShellRecoveryPage, of profile: EngineProfileID) {
    let closed = closedWindow(of: page)
    rememberClosed(closed, archiveID: onLittleArktArchive?(closed), profile: profile)
  }

  private func restoreRecoveryPages(_ pages: [ShellRecoveryPage], in host: ShellWindowController) -> Bool {
    guard !host.isClosed, !host.isWindowCloseRequested, !host.isPrivateWindow else { return false }
    var routes: [(ShellRecoveryPage, ShellWindowController, NodeID)] = []
    for page in pages where page.kind == .peek {
      guard let node = page.sourceNode, case .tab? = sidebar.node(node), sidebar.parent(of: node) != nil else {
        return false
      }
      let target = recoveryWindow(for: node, or: host)
      // Handoff must not close a hidden Peek belonging to this source in another window.
      guard !controllers.contains(where: { window in
        guard let tab = window.engineTab(of: node) else { return false }
        return window.peek.hiddenPeeks[tab] != nil || window.peek.session?.source == tab
      }) else { return false }
      // Activating a source must not replace or restore an unrelated live Peek.
      guard target.peek.session == nil,
            target.engineTab(of: node).map({ target.peek.hiddenPeeks[$0] == nil }) ?? true else { return false }
      routes.append((page, target, node))
    }
    var created: [(ShellWindowController, TabID)] = []
    for (page, target, node) in routes {
      if target.currentNode != node { target.activate(node: node) }
      if let active = target.peek.session?.tab, created.contains(where: { $0.0 === target && $0.1 == active }) {
        target.peek.hideRecoveryTab(active)
      }
      guard let source = target.engineTab(of: node), target.peek.session == nil,
            target.peek.hiddenPeeks[source] == nil,
            target.peek.reopen(ClosedPeek(parked: nil, sourceNode: node, url: page.url, linkOffset: .zero),
                               over: source), let tab = target.peek.session?.tab else {
        for (window, tab) in created.reversed() { window.peek.removeRecoveryTab(tab) }
        return false
      }
      created.append((target, tab))
    }
    recoveredPeeks.formUnion(created.map(\.1))
    for page in pages where page.kind == .littleArkt && openLittleArkt(url: page.url, profile: page.profile) == nil {
      keepAsClosed(page, of: page.profile)
    }
    return true
  }

  private func presentPendingRecovery() {
    let eligible = controllers.filter { !$0.isPrivateWindow && !$0.isWindowCloseRequested }
    let window = primary.flatMap { candidate in eligible.first { $0 === candidate } } ?? eligible.first
    guard recoveryWindow == nil, let model = pendingRecovery, let window else { return }
    switch model.presentation {
    case .none:
      pendingRecovery = nil
    case .notice:
      window.presentRestorePages(model)
      pendingRecovery = nil
    case .offer:
      recoveryWindow = window
      window.presentRestorePages(model)
    }
  }

  // MARK: Shell-created windows

  // MARK: Full screen (BH-171, #613)

  /// A window opened from a full screen window opens full screen too, whatever its kind. A window with a place or size
  /// of its own (a popup, a tab dragged out) does not.
  private func opensFullScreen(from opener: NSWindow?) -> Bool { opener.map(isFullScreen) ?? false }

  /// Builds, wires and shows a window. `opensFirstTab` shows the current Space's tab at once (launch); New Window
  /// passes false, so the new window gets its engine window with the first tab the user picks (decision 4) and no
  /// row is shown in two windows. A window without a first tab opens on the Space of the most recently main window.
  @discardableResult
  public func openWindow(opensFirstTab: Bool = true, kind: WindowKind = .regular) -> ShellWindowController {
    let opener = primary
    let anchor = opener?.window
    // `adoptedSavedSidebarState` is set by the first window built, whoever asked for it.
    let mayShowHomepage = opensFirstTab && kind == .regular && !adoptedSavedSidebarState && sessionStore.load() == nil
    let controller = make(opensFirstTab: opensFirstTab, origin: .shell, kind: kind)
    if mayShowHomepage { homepageWindow = controller }
    // New Window opens on the Space the window it was pressed in shows (BH-170); a launch window opens a tab of the
    // first Space instead.
    if !opensFirstTab, let space = opener?.currentSpace ?? primaryRegular?.currentSpace {
      controller.sidebarController.showSpace(space)
    }
    place(controller, near: anchor)
    let opensFullScreen = opensFullScreen(from: anchor)
    controller.showWindow(nil)
    if opensFullScreen, let window = controller.window { enterFullScreen(window) }
    return controller
  }

  /// New Window, from the menu bar or the Dock menu. The Dock menu opens over any app, so Arkt comes forward with it.
  public func openNewWindow() {
    let opensFullScreen = opensFullScreen(from: primary?.window)
    let controller = openWindow(opensFirstTab: false)
    NSApp.comeForward()
    // macOS can leave the window behind the app that was active before; this orders it in front whether Arkt is
    // active yet or not. A window on its way into full screen gets a desktop of its own.
    if !opensFullScreen { controller.window?.orderFrontRegardless() }
  }

  /// Dock reopen without an engine that asks for windows (FakeEngine; #241): the primary window comes back, or a new
  /// one when every window closed.
  @discardableResult
  public func reopen() -> ShellWindowController {
    if let primary {
      primary.showWindow(nil)
      return primary
    }
    return openWindow()
  }

  /// GS-013: a new window whose top-left corner is at `point` (screen coordinates), showing `node`. The page moves
  /// over from the window that had it, without a reload (#300).
  @discardableResult
  public func openWindow(showing node: NodeID, at point: NSPoint) -> ShellWindowController {
    let controller = make(opensFirstTab: false, origin: .dragOut)
    controller.showWindow(nil)
    controller.window?.setFrameTopLeftPoint(point)   // after showing: the first show places a window itself
    controller.activate(node: node)
    return controller
  }

  // MARK: Engine-initiated windows

  /// The engine's host provider (`EngineWindowHostProvider`). A Dock reopen, and a link from another app (#328), reuse
  /// an open window that has no engine window yet (no tab was shown, so the engine counts no window); every other
  /// request gets a new window in the
  /// opener's Space, else the primary window's, with the requested frame. A request for a page of a blank or
  /// incognito window, or one the engine keeps off the record, gets a private window instead (#669).
  /// A window of a profile that is not open is refused (#610), and a message says so: its page
  /// would get the sign-ins of another one.
  public func host(for request: EngineWindowRequest) -> any EngineWindowHosting {
    if engine.offersProfiles, !engine.isProfileOpen(request.profile) {
      let refusal = RefusedWindowHost()
      refusedHosts.append(refusal)
      tellThatWindowWasRefused(request.profile)
      return refusal
    }
    if let presentation = privatePresentation(for: request) { return makePrivate(presentation, for: request) }
    if LittleArktRouting.opensInLittleArkt(request) { return makeLittleArkt(for: request).engineHost }
    let profile = engine.isProfileOpen(request.profile) ? request.profile : .default
    if request.opensLikeADockReopen, let reusable = controllers.first(where: { candidate in
      candidate.engineWindows.isEmpty && !awaitingAdoption.contains { $0 === candidate }
    }) {
      awaitingAdoption.append(reusable)
      return reusable.slot(of: profile).host
    }
    let space = targetSpace(for: request, profile: profile)
    let anchor = primary?.window
    let controller = make(opensFirstTab: false, origin: SessionWindowPolicy.origin(for: request))
    if let space { controller.sidebarController.showSpace(space) }
    if let bounds = request.bounds {
      controller.window?.setFrame(bounds, display: false)
    } else {
      place(controller, near: anchor)
      if opensFullScreen(from: anchor) { controller.opensInFullScreen = true }
    }
    awaitingAdoption.append(controller)
    return controller.slot(of: profile).host
  }

  /// How a window built for `request` is drawn when it must stay private (#669): as its opener when that is a blank
  /// or incognito window, else incognito when the engine keeps it off the record. Nil for a normal window.
  private func privatePresentation(for request: EngineWindowRequest) -> SidebarPresentation? {
    if let opener = request.openerWindow,
       let source = controllers.first(where: { $0.engineWindows.contains(opener) }), source.isPrivateWindow {
      return source.sidebarController.presentation
    }
    return request.isOffTheRecord ? .incognito : nil
  }

  /// A blank or incognito window for an engine request (#669), never Little Arkt (its Open in writes a row) and never
  /// a reused normal window. Every page the engine puts in it is a private page, and it never saves the session.
  private func makePrivate(_ presentation: SidebarPresentation,
                           for request: EngineWindowRequest) -> any EngineWindowHosting {
    let anchor = primary?.window
    let controller = makePrivateWindow(presentation, bounds: request.bounds, near: anchor)
    if request.bounds == nil, opensFullScreen(from: anchor) { controller.opensInFullScreen = true }
    awaitingAdoption.append(controller)
    return controller.engineHost
  }

  /// A link a blank or incognito window would open in Little Arkt (Opt-Cmd-click, #710): a new private window of the
  /// opener's kind shows it instead, as an engine popup of that window would (#669). The window makes its own engine
  /// window and page, so it is not awaiting adoption.
  @discardableResult
  func openPrivateWindow(_ url: URL, as presentation: SidebarPresentation,
                         near anchor: NSWindow?) -> ShellWindowController {
    let controller = makePrivateWindow(presentation, bounds: nil, near: anchor)
    let opensFullScreen = opensFullScreen(from: anchor)
    controller.showWindow(nil)
    if opensFullScreen, let window = controller.window { enterFullScreen(window) }
    controller.openPrivately(url)
    return controller
  }

  /// A blank or incognito window, built as an engine-requested one so it never takes over saving the session.
  private func makePrivateWindow(_ presentation: SidebarPresentation, bounds: CGRect?,
                                 near anchor: NSWindow?) -> ShellWindowController {
    let controller = make(opensFirstTab: false, origin: .engineRequested,
                          kind: presentation == .blank ? .blank : .incognito)
    if let bounds {
      controller.window?.setFrame(bounds, display: false)
    } else {
      place(controller, near: anchor)
    }
    return controller
  }

  private func targetSpace(for request: EngineWindowRequest, profile: EngineProfileID) -> SpaceID? {
    let open = controllers
    if let opener = request.openerWindow, let source = open.first(where: { $0.engineWindows.contains(opener) }) {
      return source.sidebarController.space(for: profile.rawValue)
    }
    return primaryRegular?.sidebarController.space(for: profile.rawValue)
  }

  /// True for a window that was refused: it closes a turn later, as the engine is still opening it.
  private func closeRefused(_ id: EngineWindowID) -> Bool {
    guard !refusedHosts.isEmpty, let host = hostLookup?(id),
          let index = refusedHosts.firstIndex(where: { $0 === host }) else { return false }
    refusedHosts.remove(at: index)
    Task { [engine] in engine.closeWindow(id) }
    return true
  }

  private func windowOpened(_ id: EngineWindowID) {
    awaitingAdoption.removeAll { $0.isClosed }
    if let host = hostLookup?(id), let little = littleArktWindows.first(where: { $0.engineHost === host }) {
      little.adopt(engineWindow: id)
      return
    }
    guard let host = hostLookup?(id),
          let index = awaitingAdoption.firstIndex(where: { $0.slot(with: host) != nil }) else { return }
    let controller = awaitingAdoption.remove(at: index)
    if let slot = controller.slot(with: host) { controller.adopt(id, in: slot) }
    controller.showWindow(nil)
    if controller.opensInFullScreen, let window = controller.window {
      enterFullScreen(window)
    }
  }

  // MARK: Session (#116)

  /// A quit started: writes every restored window's final state, then freezes saving, so the tabs the engine closes
  /// while shutting down cannot overwrite it.
  public func saveSessionsForTermination() {
    sessionIsFrozen = true
    for controller in controllers {
      controller.settlePendingClear()                // #413: a Clear mid-exit is saved archived
      controller.saveSession()
      controller.savesSession = false
    }
  }

  /// The quit was cancelled: saving continues at once, in another window when the one that saved has closed meanwhile.
  public func resumeSessions() {
    sessionIsFrozen = false
    if let sessionWindow {
      sessionWindow.savesSession = true
      sessionWindow.saveSession()
      sessionWindow.saveSidebarState()
    }
    handOverSession()
  }

  /// The window that saves the session has closed: the open window used last takes over and saves at once, so what a
  /// relaunch restores does not stay that of a window closed long ago. A window on its way out is the last choice.
  private func handOverSession() {
    guard !sessionIsFrozen, sessionWindow?.isClosed != false else { return }
    let open = controllers.filter { $0.canTakeOverSession && !$0.isPrivateWindow }
    guard let next = mostRecent(of: open.filter { !$0.isWindowCloseRequested }) ?? mostRecent(of: open) else { return }
    sessionWindow = next
    next.savesSession = true
    next.saveSession()
    next.saveSidebarState()                          // #331: the sidebar of the same window
  }

  // MARK: Little Arkt (#314)

  /// The Dock menu's and the Window menu's Little Arkt rows (#356); their items target it.
  public private(set) lazy var littleArktMenus = LittleArktMenus(windows: { [weak self] in self?.littleArkts ?? [] })

  /// The open Little Arkt windows, the frontmost last.
  public var littleArkts: [LittleArktWindowController] {
    littleArktWindows.removeAll { $0.isClosed }
    return littleArktWindows
  }

  /// Built inside the engine's window construction: placed, wired and kept until its window is announced. A popup
  /// gets the frame its page asked for; otherwise the remembered size at the top-right, cascaded from the frontmost
  /// Little Arkt window.
  private func makeLittleArkt(for request: EngineWindowRequest) -> LittleArktWindowController {
    let screen = NSScreen.main ?? NSScreen.screens.first
    let visible = screen?.visibleFrame ?? CGRect(origin: .zero, size: LittleArktLayout.defaultSize)
    let frame = request.bounds.map { LittleArktLayout.frame(forRequestedPage: $0, in: visible) }
      ?? LittleArktLayout.placement(size: littleArktSize, frontmost: littleArkts.last?.window.frame, in: visible)
    let little = makeLittleArkt(isPopup: request.isPopup || request.kind == .page, frame: frame)
    little.profile = engine.isProfileOpen(request.profile) ? request.profile : .default
    little.isPrivate = privatePresentation(for: request) != nil      // `host(for:)` sends those elsewhere (#669)
    return little
  }

  /// The quick lookup bar's result (#354, KB-044): a new Little Arkt window on `url`. The shell builds it rather than
  /// the engine, so it creates the engine window itself and adopts it; placement and wiring are the engine's own
  /// windows' (`makeLittleArkt`). `frame` places it there instead (Reopen Closed Tab).
  @discardableResult
  public func openLittleArkt(url: URL, frame: CGRect? = nil) -> LittleArktWindowController {
    let little = makeLittleArkt(isPopup: false, frame: frame ?? nextLittleArktFrame())
    let id = engine.createWindow(host: little.engineHost)
    little.adopt(engineWindow: id)              // no-op when the engine announced and adopted it already
    engine.createTab(url: url, in: id)
    return little
  }

  /// The same for a page of `profile` (#101): a link or a row of one of its Spaces. Nil while that profile is not open;
  /// the page never opens in another one.
  @discardableResult
  func openLittleArkt(url: URL, frame: CGRect? = nil, profile: EngineProfileID) -> LittleArktWindowController? {
    if profile == .default { return openLittleArkt(url: url, frame: frame) }
    guard engine.isProfileOpen(profile) else { return nil }
    let little = makeLittleArkt(isPopup: false, frame: frame ?? nextLittleArktFrame())
    little.profile = profile
    guard let id = engine.createWindow(host: little.engineHost, profile: profile) else {
      little.window.close()
      return nil
    }
    little.adopt(engineWindow: id)
    engine.createTab(url: url, in: id)
    return little
  }

  /// Opt-Cmd-click on a Today tab (#356, BH-132): a new Little Arkt window takes `tab`, a page another window let go
  /// of, with its history and state (`moveTab`, no reload); its pending dialog and question come with it. Nil when its
  /// profile gets no window: the page never opens in another one.
  @discardableResult
  func openLittleArkt(moving tab: TabID, dialog: JavaScriptDialog?,
                      question: PermissionRequest? = nil,
                      prompts: [PagePrompt] = []) -> LittleArktWindowController? {
    let little = makeLittleArkt(isPopup: false, frame: nextLittleArktFrame())
    // The page's own profile, which is open as the page is: it can only move there (#610).
    let profile = engine.snapshot(of: tab)?.window.map { engine.profile(of: $0) } ?? .default
    little.profile = profile
    guard let id = engine.createWindow(host: little.engineHost, profile: profile) else {
      little.window.close()
      return nil
    }
    little.adopt(engineWindow: id)
    if let dialog { little.javaScriptDialogs.adopt(dialog) }
    guard engine.canMoveTab(tab, to: id) else {              // #610: its address opens instead
      engine.createTab(url: engine.snapshot(of: tab)?.url, in: id)
      engine.closeTab(tab, mode: .skipUnloadHandlers)
      return little
    }
    if let question { little.messageCards.adopt(question) }
    little.pagePrompts.adopt(prompts)
    engine.moveTab(tab, to: id)
    little.showMovedTab(tab)                    // when the engine's activation did not mount it already
    return little
  }

  /// The Today row `node` leaves for Little Arkt: the page moves from whichever window has it, else a new page opens
  /// on `url`. The row then leaves the sidebar without an Archive entry (the page is archived when its Little Arkt
  /// window closes), and every window that was left on the row's handoff placeholder moves on. False when its close
  /// is held behind a leave-site prompt (it stays).
  private func moveToLittleArkt(_ node: NodeID, url: URL) -> Bool {
    let holder = controllers.first { $0.engineTab(of: node) != nil }
    let wasShown = holder?.currentNode == node
    switch releaseLiveTab(of: node, for: nil) {
    case .held:
      return false
    case .released(let tab, let dialog, let question, let prompts):
      if openLittleArkt(moving: tab, dialog: dialog, question: question, prompts: prompts) == nil {
        holder?.splitState.closedPanes.remove(node)
        _ = holder?.adoptHandedOffTab(tab, for: node, dialog: dialog, question: question, prompts: prompts)
        if wasShown { holder?.activate(node: node) }
        return false
      }
    case .notLive:
      let profile = sidebar.profile(of: node).map { EngineProfileID($0) } ?? .default
      guard profile == .default || engine.isProfileOpen(profile) else {
        openProfile(profile) { [weak self] in
          // It can have been pinned or moved meanwhile: only a Today tab leaves the sidebar for Little Arkt.
          guard let self, sidebar.profile(of: node) == profile.rawValue,
                case .today? = sidebar.section(containing: node) else { return }
          _ = moveToLittleArkt(node, url: url)
        }
        return true
      }
      guard openLittleArkt(url: url, profile: profile) != nil else { return false }
    }
    let followUps = controllers.compactMap { $0.afterRowLeaves(node) }
    sidebar.removeNode(node)
    followUps.forEach { $0() }
    return true
  }

  /// The remembered size at the top-right, cascaded from the frontmost Little Arkt window.
  private func nextLittleArktFrame() -> CGRect {
    let screen = NSScreen.main ?? NSScreen.screens.first
    let visible = screen?.visibleFrame ?? CGRect(origin: .zero, size: LittleArktLayout.defaultSize)
    return LittleArktLayout.placement(size: littleArktSize, frontmost: littleArkts.last?.window.frame, in: visible)
  }

  /// Whether `tab` is in a private window; true for one no window of the set has.
  private func isPrivate(_ tab: TabID) -> Bool {
    guard let window = engine.snapshot(of: tab)?.window else { return true }
    if let shell = controllers.first(where: { $0.engineWindows.contains(window) }) { return shell.isPrivateWindow }
    return littleArktWindows.first { $0.engineWindow == window }?.isPrivate ?? true
  }

  /// A new main window with `tab` in `space` (nil: the one the window shows). False when it cannot take the page: then
  /// no empty window is left behind.
  private func receiveInNewWindow(_ tab: TabID, in space: SpaceID?, dialog: JavaScriptDialog?,
                                  question: PermissionRequest?, prompts: [PagePrompt]) -> Bool {
    let opened = openWindow(opensFirstTab: false)
    guard opened.receiveMovedTab(tab, in: space, dialog: dialog, question: question, prompts: prompts) else {
      opened.window?.performClose(nil)
      return false
    }
    return true
  }

  /// The Space "Open in" goes to: the one the most recent regular window shows, else the one a new window opens on.
  /// Nil without a Space: the page's new window makes one.
  func openInSpace() -> SidebarSpaceInfo? {
    if let window = primaryRegular { return window.littleArktTargetSpace }
    let saved = restoredSession ? nil : sessionStore.load()?.space
    return [primary?.currentSpace, saved, sidebar.spaceOrder.first].lazy.compactMap { $0 }
      .compactMap { [sidebar] in sidebar.space($0) }.first
  }

  /// Places, wires and records a Little Arkt window; shared by the engine's requests and the lookup's result.
  private func makeLittleArkt(isPopup: Bool, frame: CGRect) -> LittleArktWindowController {
    let little = LittleArktWindowController(engine: engine, isPopup: isPopup, frame: frame)
    little.capture.folder = captureFolder
    little.reduceMotion = { [weak self] in self?.littleArktReduceMotion() ?? false }
    little.isPrivateTab = { [weak self] tab in self?.isPrivate(tab) ?? true }
    little.openPromptLink = { [weak self, weak little] url in
      guard let self, let little else { return }
      if little.isPrivate {
        openPrivateWindow(url, as: .incognito, near: little.window)
        return
      }
      let target = primaryRegular ?? openWindow(opensFirstTab: false)
      target.window?.makeKeyAndOrderFront(nil)
      target.open(url, inNewTab: true)
    }
    little.targetSpace = { [weak self] in self?.primaryRegular?.littleArktTargetSpace }
    little.spaces = { [weak self] in
      guard let self else { return [] }
      return self.sidebar.spaceOrder.compactMap { self.sidebar.space($0) }
    }
    // What the page asks stays with `little` until the page has moved, so a refused move keeps it there.
    little.onOpenIn = { [weak self, weak little] tab, space, dialog in
      guard let self else { return false }
      let question = little?.messageCards.pending[tab], prompts = little?.pagePrompts.pending(tab) ?? []
      if let open = self.primaryRegular {
        return open.receiveMovedTab(tab, in: space, dialog: dialog, question: question, prompts: prompts)
      }
      return self.receiveInNewWindow(tab, in: space, dialog: dialog, question: question, prompts: prompts)
    }
    little.prepareOpenIn = { [weak self, weak little] space, go in
      guard let self, let little else { return }
      prepareOpenIn(space, from: little, go: go)
    }
    little.onOpenInNewWindow = { [weak self, weak little] tab, space, dialog in       // the chooser's (#356)
      self?.receiveInNewWindow(tab, in: space, dialog: dialog, question: little?.messageCards.pending[tab],
                               prompts: little?.pagePrompts.pending(tab) ?? []) ?? false
    }
    little.flightDestination = { [weak self] in self?.primaryRegular }  // #352: an open main window only
    little.onResize = { [weak self] size in self?.littleArktSize = size }
    little.onClosed = { [weak self] closed in
      self?.littleArktWindows.removeAll { $0 === closed }
      self?.recoveryEntries[closed.id] = nil
      self?.recordRecoveryPages()
    }
    little.onRecoveryPageChanged = { [weak self] in self?.recordRecoveryPages() }
    little.onArchiveClose = { [weak self, weak little, id = little.id] closed in
      self?.littleArktClosed(closed, window: id, profile: little?.profile ?? .default)
    }
    little.onHandedOff = { [weak self, id = little.id] in self?.takeBackQuitEntry(of: id) }
    little.onReopenClosed = { [weak self] in self?.reopenClosedLittleArkt() }
    little.canReopenClosed = { [weak self] in self?.canReopenClosedLittleArkt ?? false }
    little.now = { [weak self] in self?.littleArktNow() ?? Date() }
    littleArktWindows.append(little)
    littleArktConfigure?(little)
    return little
  }

  // MARK: Little Arkt archive and reopen (#355)

  private func littleArktClosed(_ closed: LittleArktClosedWindow, window: UUID, profile: EngineProfileID) {
    if let entry = quitEntries[window], entry.url != closed.url { takeBackQuitEntry(of: window) }
    let archiveID = quitEntries.removeValue(forKey: window)?.id ?? onLittleArktArchive?(closed)
    rememberClosed(closed, archiveID: archiveID, profile: profile)
  }

  private func rememberClosed(_ closed: LittleArktClosedWindow, archiveID: UUID?, profile: EngineProfileID) {
    closedLittleArkts.append((closed, archiveID, profile))
    if closedLittleArkts.count > Self.closedLittleArktLimit {
      closedLittleArkts.removeFirst(closedLittleArkts.count - Self.closedLittleArktLimit)
    }
  }

  /// An open Little Arkt window has a page a quit would archive, or a restored page waits for its profile (#101).
  public var hasPagesLostByQuit: Bool {
    !waitingRecoveryPages.isEmpty || littleArkts.contains { $0.pageLostByQuit != nil }
  }

  /// A quit was asked for, and again as it starts (#1070, #1128): the page of every open Little Arkt window goes to the
  /// Archive now, while the engine still has it. The engine closes the windows after the quit's blocking save, and at a
  /// logout never reports them. A page keeps the entry it has, unless it went to another address meanwhile. The
  /// recovery list names the entries, so call this before its writes are suspended.
  public func archiveLittleArktsForTermination() {
    isQuitPending = true
    for little in littleArkts {
      if little.phaseName == .flying { takeBackQuitEntry(of: little.id) }      // it has its Today row already
      guard let page = little.pageLostByQuit, quitEntries[little.id]?.url != page.url else { continue }
      takeBackQuitEntry(of: little.id)
      guard let entry = onLittleArktArchive?(page) else { continue }
      quitEntries[little.id] = (entry, page.url)
      recoveryEntries[little.id] = entry
    }
    for index in waitingRecoveryPages.indices where waitingRecoveryPages[index].page.archiveEntry == nil {
      waitingRecoveryPages[index].page.archiveEntry = onLittleArktArchive?(
        closedWindow(of: waitingRecoveryPages[index].page))
    }
    recordRecoveryPages()
  }

  /// The quit was cancelled: the entries it made go. The entry of a window that closed meanwhile stays, as its page is
  /// gone.
  public func takeBackLittleArktsAfterCancelledQuit() {
    for little in littleArkts where little.pageLostByQuit != nil || little.phaseName == .flying {
      takeBackQuitEntry(of: little.id)
    }
    quitEntries = [:]
    for index in waitingRecoveryPages.indices {
      if let entry = waitingRecoveryPages[index].page.archiveEntry { _ = onLittleArktTakeBack?(entry) }
      waitingRecoveryPages[index].page.archiveEntry = nil
    }
    isQuitPending = false
    let answers = heldRecoveryAnswers
    heldRecoveryAnswers = []
    for answer in answers { recoveryProfileAnswered(answer.profile, isOpen: answer.isOpen) }
  }

  private func takeBackQuitEntry(of window: UUID) {
    if let entry = quitEntries.removeValue(forKey: window) { _ = onLittleArktTakeBack?(entry.id) }
  }

  /// A Little Arkt window the user or the idle timer closed can come back.
  public var canReopenClosedLittleArkt: Bool { closedLittleArkts.contains { profileMover.exists($0.profile) } }

  /// Reopen Closed Tab (Cmd-Shift-T): the last closed Little Arkt window comes back on its page and its Archive entry
  /// goes. It opens at its last frame, moved onto a screen when that frame is on none now (a display was removed).
  /// A window whose entry the user restored from the Archive is skipped, and so is one whose profile was deleted: its
  /// page stays in the Archive. Nil when none can come back, and while a profile that is not open yet opens (#611).
  @discardableResult
  public func reopenClosedLittleArkt() -> LittleArktWindowController? {
    while let last = closedLittleArkts.popLast() {
      guard profileMover.exists(last.profile) else { continue }
      guard last.profile == .default || engine.isProfileOpen(last.profile) else {
        openProfile(last.profile, onFailure: { [weak self] in self?.closedLittleArkts.append(last) }) { [weak self] in
          self?.closedLittleArkts.append(last)
          self?.reopenClosedLittleArkt()
        }
        return nil
      }
      if let archiveID = last.archiveID, let takeBack = onLittleArktTakeBack, !takeBack(archiveID) { continue }
      let frame = LittleArktLayout.frame(reopening: last.closed.frame, on: screens())
      return openLittleArkt(url: last.closed.url, frame: frame, profile: last.profile)
    }
    return nil
  }

  // MARK: Private window reopen (#746)

  private func privateWindowClosed(_ closed: ClosedPrivateWindow) {
    closedPrivateWindows.append(closed)
    if closedPrivateWindows.count > Self.closedPrivateWindowLimit {
      closedPrivateWindows.removeFirst(closedPrivateWindows.count - Self.closedPrivateWindowLimit)
    }
  }

  /// A blank or incognito window closed with pages this session.
  public var canReopenClosedPrivateWindow: Bool { !closedPrivateWindows.isEmpty }

  /// Reopen Closed Tab in a private window with nothing of its own (#746): the last closed private window comes back,
  /// as the same kind, at its last frame (moved onto a screen when that frame is on none now), with its pages in their
  /// order and the one it showed shown. Its pages' history did not survive the close. Nil when none closed.
  @discardableResult
  public func reopenClosedPrivateWindow() -> ShellWindowController? {
    guard let closed = closedPrivateWindows.popLast() else { return nil }
    let controller = makePrivateWindow(closed.presentation, bounds: nil, near: primary?.window)
    if let window = controller.window {
      let frame = WindowFramePlacement.restoredFrame(saved: closed.frame, savedScreen: nil, screens: screens(),
                                                     minSize: window.minSize) ?? closed.frame
      window.setFrame(frame, display: false)
    }
    controller.showWindow(nil)
    controller.restorePages(of: closed)
    return controller
  }

  /// The open Little Arkt windows the idle timer may close (BH-137), with the last time the user was in each. A window
  /// the user is in, a page playing sound (BH-076), a page that would ask before leaving and one with open Developer
  /// Tools (#996) count as active now: they are left out, and their idle time starts again when that ends.
  public func littleArktIdleCandidates() -> [(id: UUID, lastActiveAt: Date)] {
    littleArkts.compactMap { little in
      guard little.isOpenForIdle else { return nil }
      if littleArktIsInUse(little) || little.pageKeepsWindowOpen {
        little.touch()
        return nil
      }
      return (little.id, little.lastActiveAt)
    }
  }

  /// The idle timer's pass picked these windows: each closes as a user close would, archived as idle.
  public func closeIdleLittleArkts(_ ids: [UUID]) {
    let ids = Set(ids)
    for little in littleArkts where ids.contains(little.id) && little.isOpenForIdle && !little.pageKeepsWindowOpen {
      little.closeForIdle()
    }
  }

  // MARK: Tab Handoff (#300, BH-066)

  /// The other window that has `node`'s page lets go of it for `taker`. Little Arkt windows have no rows.
  private func releaseLiveTab(of node: NodeID, for taker: ShellWindowController?) -> LiveTabHandoff {
    guard let holder = controllers.first(where: { $0 !== taker && $0.engineTab(of: node) != nil }) else {
      return .notLive
    }
    return holder.releaseLiveTab(of: node)
  }

  // MARK: Unions over the open windows

  /// The tabs any window shows (quit stamps them, decision 10).
  public var visibleNodes: Set<NodeID> {
    controllers.reduce(into: []) { $0.formUnion($1.visibleNodes) }
  }

  /// The tabs whose close a leave-site prompt would hold, in any window (Decision 11).
  public var nodesHoldingClose: Set<NodeID> {
    controllers.reduce(into: []) { $0.formUnion($1.nodesHoldingClose) }
  }

  /// The closed rows any window, or the Library's board, can still take back from the Archive, for
  /// `ArchiveCoordinator.heldForReopen` (#1072).
  public var archivedRowsToReopen: Set<NodeID> {
    controllers.reduce(into: spacesSection?.archivedRowsToReopen ?? []) { $0.formUnion($1.archivedRowsToReopen) }
  }

  /// What auto-archive skips this pass: every window's visible tabs, the tabs that would hold their close,
  /// loaded tabs the engine reports as audible (BH-076), including a muted page that still plays, tabs with open
  /// Developer Tools (#996), and the rows whose name is being typed (#1153).
  public var autoArchiveExempt: Set<NodeID> {
    controllers.reduce(into: []) { result, controller in
      result.formUnion(controller.sidebarController.resolver.visible)
      result.formUnion(controller.nodesHoldingClose)
      result.formUnion(controller.nodesPlayingMedia)
      result.formUnion(controller.nodesWithOpenTools)
      result.formUnion(controller.sidebarController.renamingNodes)
    }
  }

  // MARK: Building

  /// Moves rows to a Space with another profile, whichever window has their pages (#101).
  private(set) lazy var profileMover: ProfileMover = {
    let mover = ProfileMover(source: sidebar, engine: engine) { [weak self] in self?.controllers ?? [] }
    mover.didOpen = { [weak self] in self?.profileOpened($0) }                                 // #610
    return mover
  }()

  private func make(opensFirstTab: Bool, origin: SessionWindowOrigin,
                    kind: WindowKind = .regular) -> ShellWindowController {
    // #116: the first main window the shell opens restores the saved frame, Space and tabs and keeps them saved;
    // when it closes, another takes over saving (without restoring again). Never a blank or incognito window:
    // while it was open, no normal window would save. One built during a quit (a link from another app) saves only
    // when the quit is cancelled (`resumeSessions`): the state written at the quit stays.
    let isRestored = kind == .regular
      && SessionWindowPolicy.takesSession(origin, ownerIsAlive: sessionWindow.map { !$0.isClosed } ?? false)
    let session = isRestored && !restoredSession ? sessionStore.load() : nil
    if isRestored { restoredSession = true }
    let controller = ShellWindowController(engine: engine, sidebar: sidebar, toolbarSetting: toolbarSetting,
                                           sidebarStateStore: sidebarStateStore, sessionStore: sessionStore,
                                           restoring: session, savesSession: isRestored && !sessionIsFrozen,
                                           commandBarSettings: commandBarSettings, opensFirstTab: opensFirstTab)
    switch kind {
    case .regular: break
    case .blank: controller.makeBlank()
    case .incognito: controller.makeIncognito()
    }
    controller.copyLinkEducation = copyLinkEducation
    controller.isPrivateTab = { [weak self] tab in self?.isPrivate(tab) ?? true }
    controller.capture.folder = captureFolder
    controller.incognitoClose = incognitoClose
    if isRestored { sessionWindow = controller }
    controller.canTakeOverSession = SessionWindowPolicy.canTakeOver(origin)
    if let session, controller.applySavedFrame(session, screens: screens()) { restoredFrameWindow = controller }
    controller.profileMover = profileMover                                              // #101
    controller.onNewWindow = { [weak self] in self?.openWindow(opensFirstTab: false) }
    controller.onTakeOverLiveTab = { [weak self, weak controller] node in
      self?.releaseLiveTab(of: node, for: controller) ?? .notLive
    }
    controller.sidebarController.onActivateElsewhere = { [weak self] node in self?.showInRegularWindow(node) }
    controller.onDragOutToNewWindow = { [weak self] node, point in self?.openWindow(showing: node, at: point) }
    controller.onOpenLinkInLittleArkt = { [weak self, weak controller] url, privateKind in                  // #356
      guard let self else { return }
      if let privateKind {                        // #710: decided at the click, so a closed opener still fails closed
        self.openPrivateWindow(url, as: privateKind, near: controller?.window)
      } else {
        let profile = controller?.frontProfile ?? .default                                // #101: the link's own
        self.openProfile(profile, onFailure: {}) { [weak self] in self?.openLittleArkt(url: url, profile: profile) }
      }
    }
    controller.onMoveToLittleArkt = { [weak self] node, url in self?.moveToLittleArkt(node, url: url) ?? false }
    controller.reopenLittleArkt = { [weak self] in self?.reopenClosedLittleArkt() }      // #355
    controller.canReopenLittleArkt = { [weak self] in self?.canReopenClosedLittleArkt ?? false }
    controller.onPrivateWindowClosed = { [weak self] closed in self?.privateWindowClosed(closed) }    // #746
    controller.reopenPrivateWindow = { [weak self] in self?.reopenClosedPrivateWindow() }
    controller.canReopenPrivateWindow = { [weak self] in self?.canReopenClosedPrivateWindow ?? false }
    controller.otherWindowsVisibleNodes = { [weak self, weak controller] in
      (self?.controllers ?? []).filter { $0 !== controller }.reduce(into: []) { $0.formUnion($1.visibleNodes) }
    }
    controller.otherWindows = { [weak self, weak controller] in
      (self?.controllers ?? []).filter { $0 !== controller }
    }
    controller.otherWindowsKeepPage = { [weak controller] node in
      (controller?.otherWindows?() ?? []).contains { $0.pageIsInUse(node) }
    }
    windows.append(controller)
    controller.peek.onRecoveryPagesChanged = { [weak self] in self?.recordRecoveryPages() }
    controller.onRecoveryWindowClosed = { [weak self, weak controller] in
      guard let self else { return }
      self.dropClosedWindows()                                  // now, not when the list is next read
      self.handOverSession()                                                            // #116
      self.recordRecoveryPages()
      guard self.recoveryWindow === controller else { return }
      self.recoveryWindow = nil
      self.presentPendingRecovery()
    }
    controller.onRecoveryEligibilityChanged = { [weak self] in self?.presentPendingRecovery() }
    controller.onBecomingPrivate = { [weak self, weak controller] in
      guard let self, let controller else { return }
      self.recordRecoveryPages()
      guard self.recoveryWindow === controller else { return }
      controller.rootView.subviews.filter { $0 is RestorePagesView }.forEach { $0.removeFromSuperview() }
      self.recoveryWindow = nil
      self.presentPendingRecovery()
    }
    trackMain(controller)
    configure?(controller)
    presentPendingRecovery()
    didPresentPendingRecoveryForTesting?(controller)
    downloads?.attach(to: controller)
    sidebarBanner?.attach(to: controller)
    if let boosts { controller.boosts = WindowBoosts(center: boosts, owner: controller) }
    // #331: the first window, and any that saves the session because no normal window is open, opens on the saved
    // sidebar state. A window next to another keeps the defaults.
    if !adoptedSavedSidebarState || isRestored {
      adoptedSavedSidebarState = true
      controller.adoptSavedSidebarState()
    }
    return controller
  }

  /// Centred when it is the first window, else cascaded from `anchor`.
  private func place(_ controller: ShellWindowController, near anchor: NSWindow?) {
    guard let window = controller.window, controller !== restoredFrameWindow else { return }
    guard let anchor, anchor.isVisible else {
      window.center()
      return
    }
    window.setFrameTopLeftPoint(anchor.cascadeTopLeft(from: NSPoint(x: anchor.frame.minX, y: anchor.frame.maxY)))
  }

  private func trackMain(_ controller: ShellWindowController) {
    guard let window = controller.window else { return }
    let id = ObjectIdentifier(controller)
    mainObservers[id] = NotificationCenter.default.addObserver(
      forName: NSWindow.didBecomeMainNotification, object: window, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.mainOrder.removeAll { $0 == id }
        self.mainOrder.append(id)
      }
    }
  }
}
