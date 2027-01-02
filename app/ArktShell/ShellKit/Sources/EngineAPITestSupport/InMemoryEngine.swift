import AppKit
import struct ArcImport.ArcCookie
import struct ArcImport.BookmarkRecord
import struct ArcImport.ArcLogin
import EngineAPI

/// Pure in-memory engine for tests and previews. Loads complete only when `finishLoad` is called,
/// which makes event order fully deterministic. Every event is emitted synchronously.
///
/// Windows, activation and held closes follow contract rules 11-16; the engine-side test drivers
/// (`engineCreateTab`, `engineCloseTab`, `engineCloseWindow`, `engineActivate`, `holdClose`, `answerDialog`,
/// `openEngineWindow`, `engineQuit`, `setExtensionActions`) stand in for what a page, an extension or the user does in
/// a real engine.
@MainActor
public final class InMemoryEngine: EngineClient, EngineExtensions, EngineImporting, EngineDownloads {
  /// What `importCookies` and `importPasswords` received, deduped as the engine does (#512). No profile is written.
  public private(set) var imports = ImportRecording()

  public func importCookies(_ batch: [ArcCookie]) async -> ImportWriteResult { imports.record(batch) }
  public func importPasswords(_ batch: [ArcLogin]) async -> ImportWriteResult { imports.record(batch) }
  public func importHistory(_ batch: [ImportedHistoryEntry], after watermark: Date?) async -> ImportWriteResult {
    let held = imports.visits.count
    let result = imports.record(batch, after: watermark)
    pageHistory.record(imports.visits[held...])
    return result
  }
  public func importBookmarks(_ batch: [BookmarkRecord]) async -> ImportWriteResult { imports.record(batch) }
  public func bookmarks(matching text: String, limit: Int) async -> [BookmarkMatch] {
    imports.bookmarks(matching: text, limit: limit)
  }
  /// Pretend Web Store ids the stub reports as "not available from the Web Store" (#513).
  public var unavailableExtensionIDs: Set<String> = []
  /// Each newly installed id is reported as `.installed` with `.browserImport` (named by its id), as an install the
  /// user did not start from the Web Store (#594).
  public func installExtensionResults(ids: [String]) async -> [ExtensionInstallResult]? {
    let results = imports.record(extensions: ids, unavailable: unavailableExtensionIDs)
    for result in results ?? [] where result.outcome == .installed {
      installExtension(InstalledExtension(id: result.id, name: result.id, source: .browserImport))
    }
    return results
  }

  /// A close waiting on a leave-site dialog.
  private enum HeldClose {
    /// One tab, closed by the client or the engine, with the reason it will report.
    case tab(CloseReason)
    /// The tab's window is closing.
    case window(EngineWindowID, WindowCloseReason)
    /// The application is quitting (`engineQuit`).
    case quit
  }

  var snapshots: [TabID: TabSnapshot] = [:]
  private var views: [TabID: NSView] = [:]
  /// Per-tab history: entries behind and ahead of the current one (nearest last on each stack).
  private var history: [TabID: (back: [HistoryEntry], forward: [HistoryEntry])] = [:]
  let hub = EngineEventHub()
  public private(set) var tabIDs: [TabID] = []

  public private(set) var windowIDs: [EngineWindowID] = []
  private var hosts: [EngineWindowID: any EngineWindowHosting] = [:]
  private var activeTabs: [EngineWindowID: TabID] = [:]
  private var lastActiveWindow: EngineWindowID?
  private var heldCloses: [TabID: HeldClose] = [:]
  /// Profiles (#101, InMemoryEngine+Profiles.swift): the open ones, the profile of each window made for another one
  /// than Default, and the windows at the back.
  var openProfiles: Set<EngineProfileID> = [.default]
  var windowProfiles: [EngineWindowID: EngineProfileID] = [:]
  var backWindows: Set<EngineWindowID> = []
  var waitingProfiles: [EngineProfileID: [CheckedContinuation<Bool, Never>]] = [:]
  /// Profiles whose `openProfile` waits for `finishOpening`, and ones that cannot be opened.
  public var heldProfiles: Set<EngineProfileID> = []
  public var failingProfiles: Set<EngineProfileID> = []
  /// What `offersProfiles` answers, and the profiles `deleteProfile` deleted, in order. `keepsProfiles`: it deletes
  /// none.
  public var offersProfiles = false
  public internal(set) var deletedProfiles: [EngineProfileID] = []
  public var keepsProfiles = false
  /// Every `openProfile` call, and every `bringToFront` and `sendToBack` of a listed window, in order.
  public internal(set) var profileRequests: [EngineProfileID] = []
  public internal(set) var frontCalls: [FrontCall] = []
  /// Told of each client call that makes, places, shows or closes a window or a tab, before the engine acts on it. The
  /// test drivers are not client calls.
  public var onClientCall: (@MainActor (ClientCall) -> Void)?
  /// What each profile keeps for itself (#610), the profile the calls act in (`inProfile`), the objects handed out for
  /// profiles other than Default, and the profiles of their closed windows.
  var profileData: [EngineProfileID: ProfileData] = [:]
  var actingProfile = EngineProfileID.default
  var profileObjects: [EngineProfileID: InMemoryProfile] = [:]
  var closedWindowProfiles: [EngineWindowID: EngineProfileID] = [:]
  var actions: [EngineWindowID: [ExtensionAction]] = [:]
  /// Find sessions, the page selection and the hovered link of the tabs that have them (rules 22, 23).
  var finds: [TabID: FindSession] = [:]
  var pageSelections: [TabID: String] = [:]
  var hoveredLinks: [TabID: URL] = [:]
  var findRequestCounter = 0
  /// Downloads (rule 24): the list, what each started from (for Retry), the preference and the places files go. The
  /// default folder is a fresh temporary folder, so a test never writes to the real Downloads folder.
  var downloadItems: [DownloadItem] = []
  var downloadSpecs: [DownloadID: DownloadSpec] = [:]
  public var downloadSavePreference: DownloadSavePreference = .ask
  public var downloadDestinationChooser: DownloadDestinationChooser?
  public let downloadDefaultFolder: URL
  /// The clock for a download's start and end time.
  public var downloadClock: @MainActor () -> Date = { Date() }
  public internal(set) var openedDownloads: [DownloadID] = []
  public internal(set) var revealedDownloads: [DownloadID] = []
  /// The crashed-session prompt's state (#576, InMemoryEngine+TabState.swift).
  public let crashedSession = InMemorySessionRecovery()
  /// Page info (#582, InMemoryEngine+PageInfo.swift): each origin's permission exceptions, the connections and site
  /// data tests set, and each `openSiteSettings` call.
  var siteExceptions: [String: [SitePermissionKind: PermissionSetting]] {
    get { data.siteExceptions }
    set { data.siteExceptions = newValue }
  }
  /// Settings a policy or an extension decides, per origin (#781). They win over `siteExceptions`.
  var managedPermissions: [String: [SitePermissionKind: PermissionSetting]] {
    get { data.managedPermissions }
    set { data.managedPermissions = newValue }
  }
  /// Permissions the engine blocks for a week (`pausePermission(_:forOrigin:)`).
  var pausedPermissions: [String: Set<SitePermissionKind>] {
    get { data.pausedPermissions }
    set { data.pausedPermissions = newValue }
  }
  /// Test hook: the browser's default for Auto Picture in Picture (#651); nil for an engine without that setting.
  public var defaultAutoPictureInPicture: Bool?
  /// Whether `media` is there (#117); false stands in for an engine without it.
  public var offersMedia = true
  var autoPictureInPictureExceptions: [String: Bool] {
    get { data.autoPictureInPictureExceptions }
    set { data.autoPictureInPictureExceptions = newValue }
  }
  /// Sites with something that has no `SitePermissionKind` (`setOtherPermissions(forOrigin:)`).
  var otherPermissionOrigins: Set<String> {
    get { data.otherPermissionOrigins }
    set { data.otherPermissionOrigins = newValue }
  }
  var connectionOverrides: [TabID: (connection: PageConnection, certificate: CertificateSummary?)] = [:]
  var siteDataByOrigin: [String: SiteData?] = [:]
  /// Tabs whose page info changed a setting since their panel last closed: each gets the reload infobar on close.
  var pendingReloads: Set<TabID> = []
  public internal(set) var openedSiteSettings: [(origin: String, tab: TabID)] = []
  /// Test hook: an engine that reports full screen and hidden pointers (#613, #626), such as `InMemoryFullScreen`.
  public var fullScreen: (any EngineFullScreen)?
  /// Test hook: an engine that reports its pages' notifications (#627), such as `InMemoryWebNotifications`.
  public var webNotifications: (any EngineWebNotifications)?
  /// Test hook: true for an engine that tells what became of a page's shortcuts (#441).
  public var reportsPageKeys = false
  /// Test hook: false for an engine without page info, whose `siteSettings` is nil.
  public var offersSiteSettings = true
  /// Engine settings (#616, #628, #629): nil until a test sets an `InMemoryPreferences`.
  public var preferences: (any EnginePreferences)?
  /// Default's history (#631, contract rule 28); a test may seed it and set its clock.
  public let pageHistory = MemoryBrowsingHistory()
  /// Test hook: true for an engine whose history the shell can read. Off, as in Chromium until its half exists (#631).
  public var offersBrowsingHistory = false
  public var browsingHistory: (any EngineBrowsingHistory)? { offersBrowsingHistory ? pageHistory : nil }
  /// Test hook (#645, InMemoryBoosts.swift): true for an engine that applies Boosts. Off, as no real engine does yet.
  public var offersBoosts = false
  public private(set) lazy var inMemoryBoosts = InMemoryBoosts(engine: self)
  /// Test hook: true for loads that commit as Chromium's do. The address and the spinner change when one starts, the
  /// page only with `commitLoad(_:)` or `finishLoad`; `cancelLoad(_:)` leaves the page. Off: a load commits when it
  /// starts.
  public var holdsCommits = false
  /// The loads that have not committed: the tab as it was before.
  private var heldLoads: [TabID: (before: TabSnapshot, history: (back: [HistoryEntry], forward: [HistoryEntry]))] = [:]
  /// Clearing browsing data (#637): nil until a test sets an `InMemoryDataClearing`.
  public var dataClearing: (any EngineDataClearing)?
  /// The data of the profiles beside Default.
  public var dataClearingOfProfiles: [EngineProfileID: any EngineDataClearing] = [:]
  public func dataClearing(of profile: EngineProfileID) -> (any EngineDataClearing)? {
    profile == .default ? dataClearing : dataClearingOfProfiles[profile]
  }
  /// The histories of the other open profiles, each made on first use (`pageHistory(of:)`).
  var profileHistories: [EngineProfileID: MemoryBrowsingHistory] = [:]
  /// Tabs whose page info panel is open, from `pageInfoDidOpen(tab:)` until `pageInfoDidClose(tab:)` (#782).
  public internal(set) var openPageInfoPanels: Set<TabID> = []
  /// Docked tools (#996, InMemoryEngine+DockedTools.swift): the tools of the tabs that have them, and the tabs whose
  /// tools may not dock.
  var dockedToolsByTab: [TabID: InMemoryDockedTools] = [:]
  public internal(set) var dockingRefused: Set<TabID> = []
  /// Tabs whose tools are in a window of their own.
  var toolsInOwnWindow: Set<TabID> = []
  /// How often a page's view was asked for (tests of what an event costs).
  public private(set) var contentViewCount = 0
  /// Test hook: false for an engine whose tools never dock, whose `dockedTools` is nil.
  public var offersDockedTools = true
  /// View > Developer's site commands (#630): nil until a test sets an `InMemoryDeveloperCommands`.
  public var developerCommands: (any EngineDeveloperCommands)?
  /// Whose site data a window from `openEngineWindow` uses; every other window has the normal profile's.
  /// Not to be read from a host that says it is private: a Blank window is, and stays on the normal profile. A window
  /// from `createWindow` follows the engine's off-the-record flag once it has one (#557).
  private var dataOwners: [EngineWindowID: InMemoryDataOwner] = [:]
  public func dataOwner(of window: EngineWindowID) -> InMemoryDataOwner {
    dataOwners[window] ?? InMemoryDataOwner(profile: windowProfiles[window] ?? .default)
  }

  /// Page prompts (#122, InMemoryEngine+PagePrompts.swift): what is open, what was answered, and what tests set.
  public var promptState = InMemoryPagePrompts()

  /// Capture (#646, InMemoryEngine+PageCapture.swift). Test hooks: false for an engine without capture, whose
  /// `pageCapture` is nil, or for one that captures only the visible page; how many parts a full page has; and whether
  /// each part waits for `finishFullPagePart()`.
  public var offersPageCapture = true
  public var capturesFullPage = true
  public var fullPageParts = 3
  public var holdsFullPageParts = false
  var fullPageGate: CheckedContinuation<Void, Never>?

  /// Whether a closed active tab's successor is already active when the close is reported. Activating it then changes
  /// nothing and reports nothing, as Chromium does when its own pick and the client's agree. Off: the successor is
  /// activated, and reported, after the close.
  public var activatesSuccessorBeforeReportingClose = false

  /// Builds hosts for `openEngineWindow(_:)`, as the app's provider does for a real engine.
  public var windowHostProvider: EngineWindowHostProvider?
  /// Commands that reached the engine through a host's `forward.execute`, in order.
  public private(set) var executedCommands: [(command: EngineCommand, disposition: EngineDisposition,
                                              window: EngineWindowID)] = []
  /// Actions run through `runExtensionAction`, in order.
  public private(set) var ranExtensionActions: [(id: String, window: EngineWindowID, anchor: NSView)] = []
  /// Extension pins, commands and context commands (#591; `InMemoryEngine+Extensions.swift`). Pins are profile-wide:
  /// one order for every window, kept when windows close.
  public internal(set) var pinnedExtensionIDs: [String] {
    get { data.pinnedExtensionIDs }
    set { data.pinnedExtensionIDs = newValue }
  }
  /// Extensions the engine has seen, through `setExtensionActions` or `installExtension`. Only these can be pinned; a
  /// driver action's `isPinned` seeds the pin the first time its extension is seen.
  var knownExtensionIDs: Set<String> {
    get { data.knownExtensionIDs }
    set { data.knownExtensionIDs = newValue }
  }
  public internal(set) var extensionCommands: [ExtensionCommand] {
    get { data.extensionCommands }
    set { data.extensionCommands = newValue }
  }
  /// Whether extension shortcuts are suspended (`setExtensionShortcutHandlingSuspended`, #597): the last value set.
  public internal(set) var isExtensionShortcutHandlingSuspended = false
  /// Global shortcuts another application or the system holds: `.global` with one of these is rejected.
  public var heldGlobalShortcuts: Set<ExtensionShortcut> = []
  /// Calls to `uninstallExtension`, in order, known ids or not (#720).
  public internal(set) var uninstalledExtensions: [ExtensionUninstall] {
    get { data.uninstalledExtensions }
    set { data.uninstalledExtensions = newValue }
  }
  /// The installed list (#600; `InMemoryEngine+InstalledExtensions.swift`), in install order. `setInstalledExtensions`
  /// sets it; `installExtension`, `uninstallExtension`, `setExtensionEnabled` and `loadUnpackedExtension` change it.
  public internal(set) var installedExtensions: [InstalledExtensionInfo] {
    get { data.installedExtensions }
    set { data.installedExtensions = newValue }
  }
  public internal(set) var isExtensionDeveloperModeEnabled: Bool {
    get { data.isExtensionDeveloperModeEnabled }
    set { data.isExtensionDeveloperModeEnabled = newValue }
  }
  /// Extensions whose uninstall fails in the engine: the call is recorded, nothing changes (#600).
  public var failingUninstallIDs: Set<String> = []
  /// Unpacked extensions developer mode locked (`canDisable` false until it is on again), and the ones of those it
  /// turned off, which it turns back on (#600).
  public internal(set) var developerModeLockedIDs: Set<String> {
    get { data.developerModeLockedIDs }
    set { data.developerModeLockedIDs = newValue }
  }
  public internal(set) var developerModeDisabledIDs: Set<String> {
    get { data.developerModeDisabledIDs }
    set { data.developerModeDisabledIDs = newValue }
  }
  /// The actions of turned-off extensions, by extension and window, restored when they are turned on again.
  var turnedOffActions: [String: [EngineWindowID: [ExtensionAction]]] {
    get { data.turnedOffActions }
    set { data.turnedOffActions = newValue }
  }
  /// Their commands with the saved shortcuts, which the engine lists only for enabled extensions (#1033).
  var turnedOffCommands: [String: [ExtensionCommand]] {
    get { data.turnedOffCommands }
    set { data.turnedOffCommands = newValue }
  }
  /// Extensions Chromium turned off for new permissions: turning one on answers `.needsPermissionApproval`.
  public var permissionApprovalIDs: Set<String> = []
  /// The reason the next unpacked loads fail with; nil: they load.
  public var unpackedLoadFailure: String?
  /// Folders passed to `loadUnpackedExtension(at:)` while developer mode was on, in order.
  public internal(set) var loadedUnpackedFolders: [URL] {
    get { data.loadedUnpackedFolders }
    set { data.loadedUnpackedFolders = newValue }
  }
  /// Extensions whose options page `openExtensionOptionsPage` opened, in order.
  public internal(set) var openedOptionsPages: [String] {
    get { data.openedOptionsPages }
    set { data.openedOptionsPages = newValue }
  }
  /// The extension's own action context items, by extension id (`setExtensionContextItems`, #915).
  var extensionContextItems: [String: [EngineMenuItem]] = [:]
  /// Context menu commands run through `performExtensionContextCommand`, in order.
  public internal(set) var performedExtensionContextCommands: [(command: EngineMenuCommand, actionID: String,
                                                                window: EngineWindowID)] = []

  /// Holds the temporary download folders of every engine in this process. The first download makes it; the end of the
  /// process removes it, also after a failed test or for an engine a test still holds.
  private nonisolated static let temporaryDownloads: URL = {
    atexit { try? FileManager.default.removeItem(at: InMemoryEngine.temporaryDownloads) }
    return FileManager.default.temporaryDirectory.appending(path: "arkt-in-memory-downloads-\(UUID().uuidString)")
  }()

  /// `downloadFolder`: where downloads go by default; when nil, a folder of its own under the temporary directory.
  public init(downloadFolder: URL? = nil) {
    downloadDefaultFolder = downloadFolder ?? Self.temporaryDownloads.appending(path: UUID().uuidString)
    downloadSavePreference = .folder(downloadDefaultFolder)
  }

  // MARK: - Tabs

  @discardableResult
  public func createTab(url: URL?) -> TabID {
    onClientCall?(.createTab(url, in: nil))
    let window = lastActiveWindow.flatMap { windowIDs.contains($0) ? $0 : nil }
    return insertTab(url: url, window: window, opener: nil, origin: .client, activate: false)
  }

  @discardableResult
  public func createTab(url: URL?, in window: EngineWindowID) -> TabID {
    precondition(windowIDs.contains(window), "createTab(url:in:) needs a listed window, got \(window)")
    onClientCall?(.createTab(url, in: window))
    lastActiveWindow = window
    return insertTab(url: url, window: window, opener: nil, origin: .client, activate: false)
  }

  /// Test hook: false for an engine that cannot open a tab with a list, as Chromium until its half of #612 exists.
  public var restoresTabHistory = true

  @discardableResult
  public func createTab(history list: TabHistoryList, in window: EngineWindowID) -> TabID? {
    precondition(windowIDs.contains(window), "createTab(history:in:) needs a listed window, got \(window)")
    guard restoresTabHistory, list.entries.indices.contains(list.current) else { return nil }
    lastActiveWindow = window
    let page = list.entries[list.current]
    let id = insertTab(url: nil, window: window, opener: nil, origin: .client, activate: false,
                       history: (Array(list.entries[..<list.current]),
                                 Array(list.entries[(list.current + 1)...].reversed())))
    if let initial = snapshots[id] { load(id, page.url, title: page.title, previous: initial) }
    return id
  }

  public func closeTab(_ id: TabID) { closeTab(id, mode: .honourUnloadHandlers) }

  public func closeTab(_ id: TabID, mode: CloseMode) {
    onClientCall?(.closeTab(id, mode))
    guard let current = snapshots[id], !current.isClosing else { return }
    if mode == .honourUnloadHandlers {
      closeAfterHandlers(current, reason: .client)
    } else {
      removeTab(id, reason: .client)
    }
  }

  /// Starts a load and commits it at once: url, loading, then (on a host change) the favicon reset. A new
  /// navigation drops the forward history; navigating to the URL the tab already shows leaves the history alone,
  /// like a reload.
  /// Test hook: addresses that send the browser on to another one, which is the page the tab gets.
  public var redirects: [URL: URL] = [:]

  public func navigate(_ id: TabID, to url: URL) {
    guard let previous = snapshots[id] else { return }
    if let target = redirects[url] {
      history(ofPageIn: id)?.record(url, isListed: false)
      return navigate(id, to: target)
    }
    holdLoad(id)
    if let current = previous.url, current != url {
      history[id, default: ([], [])].back.append(HistoryEntry(url: current, title: previous.title))
      history[id, default: ([], [])].forward.removeAll()
    }
    load(id, url, title: nil, previous: previous)
  }

  /// Address-bar navigations (#784), in order.
  public private(set) var addressBarNavigations: [(tab: TabID, url: URL, isSearch: Bool)] = []

  /// Loads as `navigate(_:to:)` does and records the call in `addressBarNavigations`. This engine has no history
  /// service and no debug URLs, so the transition changes nothing else: the same URL leaves the history alone either
  /// way (Chromium replaces the entry), a new one drops the forward list.
  public func navigateFromAddressBar(_ id: TabID, to url: URL) {
    navigateFromAddressBar(id, to: url, isSearch: false)
  }

  public func navigateFromAddressBar(_ id: TabID, to url: URL, isSearch: Bool) {
    guard snapshots[id] != nil else { return }
    addressBarNavigations.append((id, url, isSearch))
    navigate(id, to: url)
  }

  public func goBack(_ id: TabID) { goToHistory(id, offset: -1) }

  public func goForward(_ id: TabID) { goToHistory(id, offset: 1) }

  public func goToHistory(_ id: TabID, offset: Int) {
    guard offset != 0, let previous = snapshots[id] else { return }
    var stack = history[id] ?? ([], [])
    var current: HistoryEntry? = previous.url.map { HistoryEntry(url: $0, title: previous.title) }
    let target: HistoryEntry
    if offset < 0 {
      let steps = -offset
      guard stack.back.count >= steps else { return }
      var popped: HistoryEntry!
      for _ in 0..<steps {
        if let current { stack.forward.append(current) }
        popped = stack.back.popLast()
        current = popped
      }
      target = popped
    } else {
      let steps = offset
      guard stack.forward.count >= steps else { return }
      var popped: HistoryEntry!
      for _ in 0..<steps {
        if let current { stack.back.append(current) }
        popped = stack.forward.popLast()
        current = popped
      }
      target = popped
    }
    holdLoad(id)
    history[id] = stack
    load(id, target.url, title: target.title, previous: previous)
  }

  public func history(of id: TabID) -> TabHistory? {
    guard snapshots[id] != nil else { return nil }
    let stack = history[id] ?? ([], [])
    return TabHistory(back: Array(stack.back.reversed()), forward: Array(stack.forward.reversed()))
  }

  /// The copy lands in the source's window, after the source in `tabIDs`, and does not take activation.
  @discardableResult
  public func duplicateTab(_ id: TabID) -> TabID? {
    onClientCall?(.duplicateTab(id))
    guard let source = snapshots[id] else { return nil }
    let copy = insertTab(url: nil, window: source.window, opener: nil, origin: .client, activate: false,
                         history: history[id] ?? ([], []))
    if let url = source.url, let initial = snapshots[copy] {
      load(copy, url, title: source.title, previous: initial, isVisit: false)
    } else {
      reportHistory(copy)
    }
    return copy
  }

  public func moveTab(_ id: TabID, to window: EngineWindowID) {
    onClientCall?(.moveTab(id, to: window))
    guard let moved = snapshots[id], !moved.isClosing, let source = moved.window, source != window,
          canMoveTab(id, to: window) else { return }
    if activeTabs[source] == id { activeTabs[source] = nil }
    endFindForMove(of: id)
    if !keepsPermissionPromptOnMove { endPermissionPrompt(of: id) }      // it asks again in the new window (rule 20)
    snapshots[id]?.window = window
    snapshots[id]?.isActive = false
    tabIDs.removeAll { $0 == id }
    tabIDs.append(id)
    hub.assign(id, to: window)
    setActive(id)
    let left = tabs(in: source)
    if left.isEmpty {
      finishWindowClose(source, reason: .lastTabClosed)
    } else if activeTabs[source] == nil, let successor = left.last {
      setActive(successor)
      lastActiveWindow = window
    }
  }

  /// Mute is engine state only: the in-memory page plays nothing.
  public func setMuted(_ id: TabID, muted: Bool) {
    guard let current = snapshots[id], current.isMuted != muted else { return }
    snapshots[id]?.isMuted = muted
    hub.emit(.mutedChanged(id, isMuted: muted))
  }

  public func reload(_ id: TabID) {
    guard let current = snapshots[id], current.url != nil, !current.isLoading else { return }
    prepareForLoad(id)              // #576: a crashed tab recovers
    holdLoad(id)
    snapshots[id]?.isLoading = true
    hub.emit(.loadingChanged(id, isLoading: true))
    pageReplaced(id)
  }

  public func snapshot(of id: TabID) -> TabSnapshot? { snapshots[id] }

  // MARK: - JavaScript dialogs (#400, contract rule 19)

  /// The pending dialog of each tab, with the host it names in its title.
  private var pendingDialogs: [TabID: JavaScriptDialog] = [:]
  /// Answers the shell gave, in order: what the page's `alert()`, `confirm()` or `prompt()` would return, and Leave
  /// (true) or Stay (false) for a leave-site prompt.
  public private(set) var dialogAnswers: [(id: DialogID, accepted: Bool, userInput: String?)] = []
  /// A held close raises a `.beforeUnload` dialog for the shell to draw (#584), as Chromium will once the engine
  /// reports it (#585). A window close or a quit holding several tabs prompts one tab at a time: the held tab is
  /// activated first (the shown tab, if it holds), and the next one is activated and prompted only after Leave.
  /// Off by default: the close is then held with `isClosing` alone, as Chromium keeping its own leave-site dialog,
  /// and only `answerDialog` ends it.
  public var reportsLeaveSiteDialogs = false

  /// Test driver: the page raises an `alert()`, `confirm()` or `prompt()`. Ends the tab's pending dialog first.
  /// Nil for an unknown or closed tab. The strings are Chromium's: "host says", OK, Cancel (an alert has OK only).
  /// A leave-site prompt comes from a held close instead (`reportsLeaveSiteDialogs`), never from here.
  @discardableResult
  public func raiseDialog(in tab: TabID, kind: JavaScriptDialog.Kind, message: String,
                          defaultPromptText: String? = nil) -> DialogID? {
    precondition(kind != .beforeUnload, "a leave-site prompt comes from a held close (reportsLeaveSiteDialogs)")
    guard let current = snapshots[tab], !current.isClosing else { return nil }
    endDialog(of: tab)
    let dialog = JavaScriptDialog(
      id: DialogID(), tab: tab, kind: kind, title: "\(current.url?.host() ?? "This page") says", message: message,
      defaultPromptText: kind == .prompt ? (defaultPromptText ?? "") : nil, acceptTitle: "OK",
      cancelTitle: kind == .alert ? nil : "Cancel")
    pendingDialogs[tab] = dialog
    hub.emit(.dialogRequested(dialog))
    return dialog.id
  }

  public func respond(to dialog: DialogID, accepted: Bool, userInput: String?) {
    guard let pending = pendingDialogs.first(where: { $0.value.id == dialog }) else { return }
    dialogAnswers.append((dialog, accepted, userInput))
    if pending.value.kind == .beforeUnload {
      answerDialog(pending.key, accept: accepted)       // ends the dialog, then closes or cancels
    } else {
      endDialog(of: pending.key)
    }
  }

  /// Chromium answers a hidden tab's `confirm()` or `prompt()` false or null (`kTabHidden`); an `alert()` stays
  /// pending, and so does a leave-site prompt, whose close stays held.
  private func endHiddenDialog(of tab: TabID) {
    guard let kind = pendingDialogs[tab]?.kind, kind == .confirm || kind == .prompt else { return }
    endDialog(of: tab)
  }

  /// Raises the leave-site prompt of a tab whose close was just held, with Chromium's strings.
  private func raiseLeaveSiteDialog(in tab: TabID) {
    guard reportsLeaveSiteDialogs else { return }
    endDialog(of: tab)
    let dialog = JavaScriptDialog(id: DialogID(), tab: tab, kind: .beforeUnload, title: "Leave site?",
                                  message: "Changes you made may not be saved.", defaultPromptText: nil,
                                  acceptTitle: "Leave", cancelTitle: "Stay")
    pendingDialogs[tab] = dialog
    hub.emit(.dialogRequested(dialog))
  }

  /// Reports the end of the tab's pending dialog, if any.
  private func endDialog(of tab: TabID) {
    guard let dialog = pendingDialogs.removeValue(forKey: tab) else { return }
    hub.emit(.dialogEnded(tab, dialog.id))
  }

  // MARK: - Permission requests (#400, contract rule 20)

  /// What a site asked for and has not had answered; the prompt for it shows while the tab is shown.
  private var permissionAsks: [TabID: [PermissionKind]] = [:]
  private var pendingPermissions: [TabID: PermissionRequest] = [:]
  /// Answers the shell gave, in order: what the site's call would have been told.
  public private(set) var permissionAnswers: [(id: PermissionRequestID, choice: PermissionChoice)] = []

  /// A page that moves to another window keeps its request, with its id and without an event, instead of asking again
  /// there.
  public var keepsPermissionPromptOnMove = false

  /// Test driver: the page asks for `kinds`. Replaces the tab's earlier ask. The prompt shows at once when the tab is
  /// shown (active in its window, or in none); otherwise it shows when the tab becomes active. Nil for an unknown or
  /// closed tab; else the request's id when shown, and a fresh id's request later.
  @discardableResult
  public func askPermission(in tab: TabID, kinds: [PermissionKind]) -> PermissionRequestID? {
    guard let current = snapshots[tab], !current.isClosing else { return nil }
    withdrawPermission(in: tab)
    permissionAsks[tab] = kinds
    return showPermission(of: tab)
  }

  /// The site withdraws its ask (or a navigation or the tab closing drops it): the prompt ends and the ask is gone.
  public func withdrawPermission(in tab: TabID) {
    permissionAsks[tab] = nil
    endPermissionPrompt(of: tab)
  }

  public func respond(toPermission request: PermissionRequestID, choice: PermissionChoice) {
    guard let tab = pendingPermissions.first(where: { $0.value.id == request })?.key else { return }
    permissionAnswers.append((request, choice))
    permissionAsks[tab] = nil
    endPermissionPrompt(of: tab)
  }

  /// The strings Chromium's bubble uses for a kind; the one-visit answers exist when every kind can be granted for a
  /// visit (location, camera, microphone).
  private static func permissionPhrase(_ kind: PermissionKind) -> String {
    switch kind {
    case .geolocation: "Know your location"
    case .notifications: "Show notifications"
    case .camera: "Use your camera"
    case .microphone: "Use your microphone"
    case .other: "Use a permission"
    }
  }

  private func showPermission(of tab: TabID) -> PermissionRequestID? {
    guard let kinds = permissionAsks[tab], pendingPermissions[tab] == nil, let current = snapshots[tab],
          current.window == nil || current.isActive else { return nil }
    let host = current.url?.host() ?? "This page"
    let oneTime = !kinds.contains { $0 == .notifications || $0 == .other }
    let request = PermissionRequest(
      id: PermissionRequestID(), tab: tab, origin: host, kinds: kinds, title: "\(host) wants to",
      items: kinds.map(Self.permissionPhrase), allowTitle: oneTime ? "Allow while visiting the site" : "Allow",
      allowThisTimeTitle: oneTime ? "Allow this time" : nil, blockTitle: oneTime ? "Never allow" : "Block")
    pendingPermissions[tab] = request
    hub.emit(.permissionRequested(request))
    return request.id
  }

  /// Reports the end of the tab's prompt, if any. The ask itself stays unless the caller dropped it.
  private func endPermissionPrompt(of tab: TabID) {
    guard let request = pendingPermissions.removeValue(forKey: tab) else { return }
    hub.emit(.permissionEnded(tab, request.id))
  }

  // MARK: - Infobars (#400, contract rule 21)

  /// The infobars of each tab in the order the engine shows them. Infobars belong to the tab: they stay while it is
  /// hidden or moved to another window.
  var infobars: [TabID: [Infobar]] = [:]
  /// What the shell did on infobars, in order: what the engine's delegates would have been told. A link keeps the
  /// infobar (a delegate whose `LinkClicked` returns false); the other actions remove it.
  public private(set) var infobarActions: [(id: InfobarID, action: InfobarAction)] = []

  /// Test driver: the engine adds an infobar to `tab` with OK and Cancel buttons (nil titles: none) and a close
  /// button. Reports the tab's new list. Nil for an unknown or closed tab.
  @discardableResult
  public func raiseInfobar(in tab: TabID, message: String, kind: InfobarKind = .other, okTitle: String? = "OK",
                           cancelTitle: String? = "Cancel", isCloseable: Bool = true,
                           messageLinks: [InfobarLink] = [],
                           surfaceControl: InfobarButton? = nil) -> InfobarID? {
    guard let current = snapshots[tab], !current.isClosing else { return nil }
    let infobar = Infobar(
      id: InfobarID(), tab: tab, kind: kind, message: message, messageLinks: messageLinks,
      ok: okTitle.map { InfobarButton(title: $0) }, cancel: cancelTitle.map { InfobarButton(title: $0) },
      closeLabel: isCloseable ? "Close" : nil, surfaceControl: surfaceControl)
    infobars[tab, default: []].append(infobar)
    hub.emit(.infobarsChanged(tab, infobars[tab] ?? []))
    return infobar.id
  }

  /// The engine drops the infobar (a navigation expired it, the page's extension detached). Nothing is reported for an
  /// infobar that is already gone.
  public func removeInfobar(_ id: InfobarID) {
    guard let tab = infobars.first(where: { $0.value.contains { $0.id == id } })?.key else { return }
    infobars[tab]?.removeAll { $0.id == id }
    hub.emit(.infobarsChanged(tab, infobars[tab] ?? []))
  }

  public func act(on infobar: InfobarID, action: InfobarAction) {
    guard infobars.values.contains(where: { $0.contains { $0.id == infobar } }) else { return }
    infobarActions.append((infobar, action))
    let reloads = action == .ok && infobars.values.joined().first { $0.id == infobar }?.kind == .reload
    let tab = infobars.first(where: { $0.value.contains { $0.id == infobar } })?.key
    switch action {
    case .link, .messageLink: break
    case .ok, .cancel, .close: removeInfobar(infobar)
    }
    if reloads, let tab { reload(tab) }          // the reload infobar's Reload (#582), as Chromium's delegate does
  }

  /// The tab's infobars go with it, reported before its `.tabClosed`.
  private func dropInfobars(of tab: TabID) {
    guard let list = infobars.removeValue(forKey: tab), !list.isEmpty else { return }
    hub.emit(.infobarsChanged(tab, []))
  }

  // MARK: - Selection (#404, BH-193)

  /// The page selection per tab, set by `setSelectedText`; a new document drops it.
  private var selections: [TabID: String] = [:]

  public func selectedText(of id: TabID) -> String? {
    snapshots[id] == nil ? nil : selections[id]
  }

  /// Test driver: the user selected `text` in the tab's page; nil or empty clears the selection.
  public func setSelectedText(_ id: TabID, _ text: String?) {
    guard snapshots[id] != nil else { return }
    selections[id] = text.flatMap { $0.isEmpty ? nil : $0 }
  }

  // MARK: - Page images (#370, #352, contract rule 18)

  /// The size of an in-memory page's frame: a 600 x 360 pt page at 2x.
  public static let framePixelSize = PixelSize(width: 1200, height: 720)
  /// Tabs whose frame cannot be copied (`setFrameAvailable`), as a hidden-and-evicted or discarded tab.
  var framesUnavailable: Set<TabID> = []
  /// Test hook: runs after the frame is copied and before the image is returned, as page events can arrive while a
  /// real engine encodes.
  public var beforePageImageReturns: (@MainActor () -> Void)?

  /// A deterministic image per URL (a fill derived from it), so tests need no engine: nil for an unknown or closed
  /// tab, one without a URL, and one whose frame is unavailable.
  public func pageImage(of id: TabID, _ request: PageImageRequest) async -> PageImage? {
    guard let url = snapshots[id]?.url, !framesUnavailable.contains(id),
          let frame = Self.syntheticFrame(for: url) else { return nil }
    let image = await PageImageEncoder.encode(frame, scale: 2, request)
    beforePageImageReturns?()
    return snapshots[id] == nil ? nil : image
  }

  /// Test driver: what a reader script answers in each tab; none for the others.
  public var pageAnswers: [TabID: String] = [:]
  /// Every reader script that ran: its tab and text.
  public private(set) var pageReads: [(tab: TabID, script: String)] = []

  public func readPage(of id: TabID, script: String, onHost host: String) async -> String? {
    guard snapshots[id]?.url?.host() == host else { return nil }
    pageReads.append((id, script))
    await Task.yield()
    return snapshots[id]?.url?.host() == host ? pageAnswers[id] : nil
  }

  /// Test driver: the tab has (true) or has no (false) frame to copy; the tab itself does not change.
  public func setFrameAvailable(_ id: TabID, _ available: Bool) {
    if available { framesUnavailable.remove(id) } else { framesUnavailable.insert(id) }
  }

  static func syntheticFrame(for url: URL, pages: Int = 1) -> CGImage? {
    var hash: UInt64 = 0xCBF2_9CE4_8422_2325
    for byte in url.absoluteString.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01B3 }
    let size = PixelSize(width: framePixelSize.width, height: framePixelSize.height * pages)
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                    | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
    let channel = { (shift: UInt64) in Double((hash >> shift) & 0xFF) / 255 }
    context.setFillColor(red: channel(0), green: channel(8), blue: channel(16), alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height))
    context.setFillColor(red: channel(24), green: channel(32), blue: channel(40), alpha: 1)
    context.fill(CGRect(x: 0, y: size.height - 120, width: size.width, height: 120))
    return context.makeImage()
  }

  /// URLs whose synthetic page view is unavailable, for presentation failure tests.
  public var unavailableContentURLs: Set<URL> = []

  public func contentView(for id: TabID) -> NSView? {
    contentViewCount += 1
    guard let snapshot = snapshots[id],
          !(snapshot.url.map { unavailableContentURLs.contains($0) } ?? false) else { return nil }
    if let view = views[id] { return view }
    let view = InMemoryPageView()
    view.identifier = NSUserInterfaceItemIdentifier("in-memory-tab-\(id)")
    views[id] = view
    return view
  }

  public func observe(_ handler: @escaping @MainActor (EngineEvent) -> Void) -> EngineObservation {
    hub.add(handler)
  }

  // MARK: - Windows

  @discardableResult
  public func createWindow(host: any EngineWindowHosting) -> EngineWindowID {
    onClientCall?(.createWindow(.default))
    return insertWindow(host: host, profile: .default)
  }

  func insertWindow(host: any EngineWindowHosting, profile: EngineProfileID) -> EngineWindowID {
    let id = EngineWindowID()
    windowIDs.append(id)
    hosts[id] = host
    if profile != .default { windowProfiles[id] = profile }
    if windowsSharing(with: id).contains(where: isInFront) { backWindows.insert(id) }
    lastActiveWindow = id
    host.onCloseRequested = { [weak self] in self?.closeWindow(id) }
    host.forward = EngineCommandForwarding(
      validate: { _ in true },
      execute: { [weak self] command, disposition in self?.executedCommands.append((command, disposition, id)) }
    )
    hub.emit(.windowOpened(id))
    return id
  }

  /// A window close already waiting on a dialog is not started again.
  public func closeWindow(_ id: EngineWindowID) {
    onClientCall?(.closeWindow(id))
    closeWindow(id, reason: .userClose)
  }

  private func closeWindow(_ id: EngineWindowID, reason: WindowCloseReason) {
    guard windowIDs.contains(id) else { return }
    let tabs = tabs(in: id)
    guard !tabs.contains(where: { heldCloses[$0] != nil }) else { return }
    let holding = tabs.filter { snapshots[$0]?.mayAskBeforeClosing == true }
    guard holding.isEmpty else {
      for tab in holding { hold(tab, .window(id, reason)) }
      promptNextHeldTab(in: id)
      return
    }
    finishWindowClose(id, reason: reason)
  }

  public func activateTab(_ id: TabID) {
    onClientCall?(.activateTab(id))
    setActive(id)
  }

  public func activeTab(in window: EngineWindowID) -> TabID? { activeTabs[window] }

  public func observeWindows(_ handler: @escaping @MainActor (EngineWindowEvent) -> Void) -> EngineObservation {
    hub.addWindowObserver(handler)
  }

  public func observe(window: EngineWindowID,
                      _ handler: @escaping @MainActor (EngineEvent) -> Void) -> EngineObservation {
    hub.add(window: window, handler)
  }

  /// The host of a listed window.
  public func host(of window: EngineWindowID) -> (any EngineWindowHosting)? { hosts[window] }

  // MARK: - Extensions

  public func extensionActions(in window: EngineWindowID) -> [ExtensionAction] {
    inProfile(profile(of: window)) { inPinOrder(actions[window] ?? []) }
  }

  public func runExtensionAction(_ id: String, in window: EngineWindowID, anchor: NSView) {
    guard actions[window]?.contains(where: { $0.id == id }) == true else { return }
    ranExtensionActions.append((id, window, anchor))
  }

  // MARK: - Test drivers

  /// Test hook: the page started or stopped playing sound (rule 17). A muted page stays audible, as in Chromium.
  public func setAudible(_ id: TabID, _ audible: Bool) {
    guard let current = snapshots[id], current.isAudible != audible else { return }
    snapshots[id]?.isAudible = audible
    hub.emit(.audibleChanged(id, isAudible: audible))
  }

  /// Test hook: the page changed `document.title` after loading.
  public func setDocumentTitle(_ id: TabID, _ title: String) {
    guard let current = snapshots[id], current.title != title else { return }
    snapshots[id]?.title = title
    noteInHistory(id, title: title)
    hub.emit(.titleChanged(id, title))
  }

  /// A load that starts while another one is held takes its place; the page is still the one before both.
  private func holdLoad(_ id: TabID) {
    guard holdsCommits, heldLoads[id] == nil, let current = snapshots[id] else { return }
    heldLoads[id] = (current, history[id] ?? ([], []))
  }

  /// Test hook (`holdsCommits`): the page that was loading is the tab's page now.
  public func commitLoad(_ id: TabID) {
    guard heldLoads.removeValue(forKey: id) != nil else { return }
    if let url = snapshots[id]?.url { history(ofPageIn: id)?.record(url, title: "") }
    pageReplaced(id)
  }

  /// Test hook (`holdsCommits`): the load became a download, had no answer or was stopped. The page stays, and the tab
  /// shows its address again.
  public func cancelLoad(_ id: TabID) {
    guard let held = heldLoads.removeValue(forKey: id), let current = snapshots[id] else { return }
    history[id] = held.history
    snapshots[id]?.url = held.before.url
    snapshots[id]?.isLoading = false
    if current.url != held.before.url { hub.emit(.urlChanged(id, held.before.url)) }
    if current.isLoading { hub.emit(.loadingChanged(id, isLoading: false)) }
    reportHistory(id)
  }

  /// The address of the page on screen: until a held load commits, the one before.
  func pageURL(of id: TabID) -> URL? { heldLoads[id].map(\.before.url) ?? snapshots[id]?.url }

  /// Rule 36: only an engine with Boosts tells.
  private func pageReplaced(_ id: TabID) {
    if offersBoosts, heldLoads[id] == nil { hub.emit(.pageReplaced(id)) }
  }

  /// Test hook: completes the pending load the way a real engine would.
  public func finishLoad(_ id: TabID, title: String, favicon: Data? = nil) {
    commitLoad(id)
    guard let current = snapshots[id] else { return }
    noteInHistory(id, title: title, favicon: favicon)
    if current.title != title {
      snapshots[id]?.title = title
      hub.emit(.titleChanged(id, title))
    }
    if let favicon {
      snapshots[id]?.faviconData = favicon
      hub.emit(.faviconChanged(id, favicon))
    }
    if current.isLoading {
      snapshots[id]?.isLoading = false
      hub.emit(.loadingChanged(id, isLoading: false))
    }
  }

  /// Test driver: the engine opens a tab on its own (`window.open`, `chrome.tabs.create`), origin `.engine`.
  @discardableResult
  public func engineCreateTab(url: URL? = nil, in window: EngineWindowID, opener: TabID? = nil,
                              active: Bool = true) -> TabID {
    precondition(windowIDs.contains(window), "engineCreateTab needs a listed window, got \(window)")
    return insertTab(url: url, window: window, opener: opener, origin: .engine, activate: active)
  }

  /// Test driver: the page (`window.close()`, reason `.page`) or an extension (`.extension`) closes the tab. A page
  /// with a `beforeunload` handler holds the close until `answerDialog`.
  public func engineCloseTab(_ id: TabID, reason: CloseReason = .page) {
    guard let current = snapshots[id], !current.isClosing else { return }
    closeAfterHandlers(current, reason: reason)
  }

  /// A page that may ask is held until `answerDialog`. One that only listens for its end closes a turn later, after
  /// its handlers, without a question; any other closes now.
  private func closeAfterHandlers(_ page: TabSnapshot, reason: CloseReason) {
    if page.mayAskBeforeClosing { return hold(page.id, .tab(reason)) }
    guard page.wouldHoldClose else { return removeTab(page.id, reason: reason) }
    snapshots[page.id]?.isClosing = true
    if leavingHandlersHang { return }
    Task { if snapshots[page.id] != nil { removeTab(page.id, reason: reason) } }
  }

  /// Test driver: the engine closes the window on its own, with `reason` (#401): an extension (`.extension`,
  /// `chrome.windows.remove`), quitting (`.appQuit`), the engine's own Close Window (`.userClose`), or the window
  /// emptied by its last tab (`.lastTabClosed`, as Chromium closes a `Browser` with its last tab). Unload processing
  /// first, as `closeWindow`; its tabs close with `.extension`, `.appTerminating` or `.windowClosing`.
  public func engineCloseWindow(_ id: EngineWindowID, reason: WindowCloseReason) {
    closeWindow(id, reason: reason)
  }

  /// Test driver: the engine ends the window at once with `reason`, unload processing skipped and any leave-site
  /// prompt in it left unanswered (Chromium quitting while a prompt is up).
  public func engineEndWindow(_ id: EngineWindowID, reason: WindowCloseReason) {
    guard windowIDs.contains(id) else { return }
    for tab in tabs(in: id) { heldCloses[tab] = nil }
    finishWindowClose(id, reason: reason)
  }

  /// Test driver: the engine activates the tab (an extension's `chrome.tabs.update`).
  public func engineActivate(_ id: TabID) { setActive(id) }

  /// Test driver: the user activates a link to `url` in the page of `tab` (#313). The tab's window host decides, as a
  /// real engine asks before it navigates; `.navigate` navigates the tab (a `.currentTab` disposition only), `.cancel`
  /// leaves it as it was. A tab without a window host navigates.
  @discardableResult
  public func simulateLinkActivation(in tab: TabID, url: URL, modifiers: EngineLinkModifiers = [],
                                     disposition: EngineDisposition = .currentTab) -> EngineLinkDecision {
    guard let snapshot = snapshots[tab] else { return .navigate }
    let activation = EngineLinkActivation(url: url, sourceTab: tab, sourceURL: snapshot.url, modifiers: modifiers,
                                          disposition: disposition)
    let decision = snapshot.window.flatMap { hosts[$0] }?.decideLinkActivation(activation) ?? .navigate
    if decision == .navigate, disposition == .currentTab { navigate(tab, to: url) }
    return decision
  }

  /// Test driver: the page of `tab` did not handle the key down `event` (an Esc it does not use), which goes to the
  /// tab's window host. True when the host took it.
  @discardableResult
  public func simulateUnhandledKeyDown(_ event: NSEvent, in tab: TabID) -> Bool {
    guard let window = snapshots[tab]?.window, let host = hosts[window] else { return false }
    return host.handleUnhandledKeyDown(event, in: tab)
  }

  /// Test driver: a shortcut goes to the page of `tab`, which uses it or not (rule 40, #441).
  public func pressPageKey(_ event: NSEvent, in tab: TabID, used: Bool) {
    guard reportsPageKeys, event.isPageShortcut,
          let host = snapshots[tab]?.window.flatMap({ hosts[$0] }) else { return }
    if used {
      host.keyDownUsedByPage(event, in: tab)
    } else if event.modifierFlags.contains(.command) {
      _ = NSApp?.mainMenu?.performKeyEquivalent(with: event)
    } else {
      _ = host.handleUnhandledKeyDown(event, in: tab)
    }
  }

  /// Test driver: the page registers a `beforeunload` handler with sticky user activation. `wouldHoldClose` stays
  /// true after a cancelled close, as the handler stays registered.
  public func holdClose(_ id: TabID) {
    guard snapshots[id] != nil else { return }
    snapshots[id]?.wouldHoldClose = true
    snapshots[id]?.mayAskBeforeClosing = true
  }

  /// Test driver: the page has nothing to lose any more; its handlers stay.
  public func stopAsking(_ id: TabID) { snapshots[id]?.mayAskBeforeClosing = false }

  /// Test driver: the page registers a `pagehide` handler and no `beforeunload` one, as analytics do: its close is held
  /// for the moment the handler runs and never asks. A window close and a quit run such handlers at once here.
  public func listenForLeaving(_ id: TabID) { snapshots[id]?.wouldHoldClose = true }

  /// Test hook: such a handler does not end on its own, until the engine gives up on it (`giveUpOnHandlers`).
  public var leavingHandlersHang = false

  /// Test driver: the engine's limit for the handlers of a closing page is over.
  public func giveUpOnHandlers(of id: TabID) {
    if snapshots[id]?.isClosing == true { removeTab(id, reason: .client) }
  }

  /// Test driver: answers the tab's leave-site dialog, as the user would in Chromium's own dialog; the shell's panel
  /// answers through `respond(to:)`, which comes here. False when no close is held there. A reported leave-site
  /// dialog ends first. Accepting the last held tab of a closing window closes the window; cancelling any of them
  /// cancels the window close and reports `.closeCancelled` for every tab of the window that was closing, each after
  /// the end of its own prompt.
  @discardableResult
  public func answerDialog(_ id: TabID, accept: Bool) -> Bool {
    guard let held = heldCloses.removeValue(forKey: id) else { return false }
    endDialog(of: id)
    switch (held, accept) {
    case (.tab(let reason), true):
      removeTab(id, reason: reason)
    case (.tab, false):
      snapshots[id]?.isClosing = false
      hub.emit(.closeCancelled(id))
    case (.window(let window, let reason), true):
      let waiting = heldCloses.values.contains { if case .window(window, _) = $0 { true } else { false } }
      if waiting { promptNextHeldTab(in: window) } else { finishWindowClose(window, reason: reason) }
    case (.window(let window, _), false):
      for tab in tabs(in: window) where snapshots[tab]?.isClosing == true {
        heldCloses[tab] = nil
        endDialog(of: tab)
        snapshots[tab]?.isClosing = false
        hub.emit(.closeCancelled(tab))
      }
    case (.quit, true):
      if !promptNextQuitTab() { finishQuit() }
    case (.quit, false):
      for tab in tabIDs where snapshots[tab]?.isClosing == true {
        heldCloses[tab] = nil
        endDialog(of: tab)
        snapshots[tab]?.isClosing = false
        hub.emit(.closeCancelled(tab))
      }
    }
    return true
  }

  /// Test driver: the application quits as Chromium does (`BrowserCloseManager`): every leave-site question of every
  /// window first, one at a time in the order the windows were made, and only then the windows close (`.appQuit`).
  /// Staying at any of them ends the quit, and nothing has closed.
  public func engineQuit() {
    for tab in tabIDs where snapshots[tab]?.mayAskBeforeClosing == true {
      heldCloses[tab] = .quit
      snapshots[tab]?.isClosing = true
    }
    if !promptNextQuitTab() { finishQuit() }
  }

  /// Asks for the next page a quit waits for; false when it waits for none.
  private func promptNextQuitTab() -> Bool {
    let held = tabIDs.filter { if case .quit? = heldCloses[$0] { true } else { false } }
    guard !held.isEmpty else { return false }
    guard reportsLeaveSiteDialogs, !held.contains(where: { pendingDialogs[$0]?.kind == .beforeUnload }) else {
      return true
    }
    for window in windowIDs {
      let mine = held.filter { snapshots[$0]?.window == window }
      guard let next = mine.first(where: { $0 == activeTabs[window] }) ?? mine.first else { continue }
      setActive(next)
      raiseLeaveSiteDialog(in: next)
      return true
    }
    return true
  }

  private func finishQuit() {
    for window in windowIDs where windowIDs.contains(window) { finishWindowClose(window, reason: .appQuit) }
  }

  /// Test driver: the engine asks for a window of its own (Dock reopen, `chrome.windows.create`). Builds the host
  /// through `windowHostProvider` and opens `initialURL` in an engine tab; nil without a provider. A request for a
  /// profile that is not open gets a window of Default while the engine has no other; with profiles the shell refuses it.
  @discardableResult
  public func openEngineWindow(_ request: EngineWindowRequest) -> EngineWindowID? {
    guard let provider = windowHostProvider else { return nil }
    let profile = offersProfiles || isProfileOpen(request.profile) ? request.profile : .default
    let window = insertWindow(host: provider(request), profile: profile)
    if request.isOffTheRecord || request.openerWindow.map(inMemoryBoosts.excludedWindows.contains) == true {
      inMemoryBoosts.exclude(window)
    }
    dataOwners[window] = InMemoryDataOwner(profile: profile, isPrivate: request.isOffTheRecord)
    if let url = request.initialURL {
      insertTab(url: url, window: window, opener: nil, origin: .engine, activate: true)
    }
    return window
  }

  /// Test driver: the window's extension actions changed.
  public func setExtensionActions(_ list: [ExtensionAction], in window: EngineWindowID) {
    guard windowIDs.contains(window) else { return }
    inProfile(profile(of: window)) { seedPins(from: list) }
    actions[window] = list
    hub.emit(.extensionActionsChanged(window))
  }

  // MARK: - Internals

  private func tabs(in window: EngineWindowID) -> [TabID] { tabIDs.filter { snapshots[$0]?.window == window } }

  @discardableResult
  private func insertTab(url: URL?, window: EngineWindowID?, opener: TabID?, origin: TabOrigin, activate: Bool,
                         history copied: (back: [HistoryEntry], forward: [HistoryEntry])? = nil) -> TabID {
    let id = TabID()
    snapshots[id] = TabSnapshot(id: id, window: window, opener: opener, origin: origin)
    tabIDs.append(id)
    if let copied { history[id] = copied }
    hub.assign(id, to: window)
    hub.emit(.tabCreated(id))
    if let window, activate || activeTabs[window] == nil { setActive(id) }
    if let url { navigate(id, to: url) }
    return id
  }

  /// `isVisit` false: a copy of a loaded page, which no history lists.
  private func load(_ id: TabID, _ url: URL, title: String?, previous: TabSnapshot, isVisit: Bool = true) {
    prepareForLoad(id)              // #576: a crashed tab recovers, HTML fullscreen ends
    endDialog(of: id)       // Chromium closes the dialog when a navigation starts
    withdrawPermission(in: id)      // and drops the site's ask
    endPagePromptsOfPage(in: id)    // and everything else the page asks for
    endFindAndHover(of: id)         // and the page's find and hover go with the old document
    selections[id] = nil            // and its selection
    snapshots[id]?.url = url
    if let title, !title.isEmpty { snapshots[id]?.title = title }
    snapshots[id]?.isLoading = true
    if isVisit, heldLoads[id] == nil { history(ofPageIn: id)?.record(url, title: title ?? "") }
    hub.emit(.urlChanged(id, url))
    if !previous.isLoading { hub.emit(.loadingChanged(id, isLoading: true)) }
    if previous.url?.host() != url.host(), previous.faviconData != nil {
      snapshots[id]?.faviconData = nil
      hub.emit(.faviconChanged(id, nil))
    }
    reportHistory(id)
    pageReplaced(id)
  }

  /// The history of its window's profile (rule 42); nil for a page of a private window (rule 28).
  private func history(ofPageIn id: TabID) -> MemoryBrowsingHistory? {
    guard let window = snapshots[id]?.window, hosts[window]?.isPrivate == false else { return nil }
    return pageHistory(of: profile(of: window))
  }

  /// The page's title or icon for its visits.
  private func noteInHistory(_ id: TabID, title: String? = nil, favicon: Data? = nil) {
    guard let history = history(ofPageIn: id), let url = snapshots[id]?.url else { return }
    if let title { history.setTitle(title, of: url) }
    if let favicon { history.setFavicon(favicon, of: url) }
  }

  /// Syncs `canGoBack` / `canGoForward` with the history and emits `.historyChanged` only on a change (rule 8).
  private func reportHistory(_ id: TabID) {
    guard let current = snapshots[id] else { return }
    let back = !(history[id]?.back.isEmpty ?? true)
    let forward = !(history[id]?.forward.isEmpty ?? true)
    guard back != current.canGoBack || forward != current.canGoForward else { return }
    snapshots[id]?.canGoBack = back
    snapshots[id]?.canGoForward = forward
    hub.emit(.historyChanged(id, canGoBack: back, canGoForward: forward))
  }

  private func setActive(_ id: TabID) {
    guard let window = snapshots[id]?.window else { return }
    lastActiveWindow = window
    let previous = activeTabs[window]
    guard previous != id else { return }
    if let previous {
      snapshots[previous]?.isActive = false
      endHiddenDialog(of: previous)
      endPermissionPrompt(of: previous)         // the ask stays pending; the tab asks again when shown
    }
    snapshots[id]?.isActive = true
    activeTabs[window] = id
    hub.emit(.activeTabChanged(id))
    _ = showPermission(of: id)
  }

  /// Holds the tab's close. A tab's own close prompts at once; a window's close prompts its tabs one at a time
  /// (`promptNextHeldTab`).
  private func hold(_ id: TabID, _ close: HeldClose) {
    heldCloses[id] = close
    snapshots[id]?.isClosing = true
    if case .tab = close { raiseLeaveSiteDialog(in: id) }
  }

  /// Prompts the next tab whose window close is held and not yet answered, as Chromium does: one prompt at a time,
  /// on a shown tab. The window's active tab goes first when it holds; another is activated before its prompt.
  private func promptNextHeldTab(in window: EngineWindowID) {
    guard reportsLeaveSiteDialogs else { return }
    let held = tabs(in: window).filter { if case .window(window, _)? = heldCloses[$0] { true } else { false } }
    guard !held.contains(where: { pendingDialogs[$0]?.kind == .beforeUnload }) else { return }
    let active = activeTabs[window]
    guard let next = held.first(where: { $0 == active }) ?? held.first else { return }
    setActive(next)
    raiseLeaveSiteDialog(in: next)
  }

  /// Removes the tab and reports it. A window's active tab is replaced by its right neighbour, else its left one,
  /// unless the whole window is closing.
  private func removeTab(_ id: TabID, reason: CloseReason, reactivate: Bool = true) {
    framesUnavailable.remove(id)
    guard let removed = snapshots[id] else { return }
    dropDockedTools(of: id)
    endDialog(of: id)
    withdrawPermission(in: id)
    endPagePrompts(of: id)
    dropInfobars(of: id)
    finds[id] = nil
    pageSelections[id] = nil
    hoveredLinks[id] = nil
    var successor: TabID?
    if let window = removed.window, activeTabs[window] == id {
      activeTabs[window] = nil
      let siblings = tabs(in: window)
      if reactivate, let index = siblings.firstIndex(of: id) {
        if siblings.indices.contains(index + 1) {
          successor = siblings[index + 1]
        } else if index > 0 {
          successor = siblings[index - 1]
        }
      }
    }
    snapshots[id] = nil
    heldLoads[id] = nil
    tabIDs.removeAll { $0 == id }
    views[id]?.removeFromSuperview()
    views[id] = nil
    history[id] = nil
    heldCloses[id] = nil
    connectionOverrides[id] = nil
    pendingReloads.remove(id)
    openPageInfoPanels.remove(id)
    selections[id] = nil
    if activatesSuccessorBeforeReportingClose, let next = successor, let window = removed.window {
      activeTabs[window] = next
      snapshots[next]?.isActive = true
      successor = nil
    }
    hub.emit(.tabClosed(id, reason: reason))
    if let successor { setActive(successor) }
  }

  private func finishWindowClose(_ id: EngineWindowID, reason: WindowCloseReason) {
    let tabReason: CloseReason = switch reason {
    case .extension: .extension
    case .appQuit: .appTerminating
    case .userClose, .lastTabClosed: .windowClosing
    }
    for tab in tabs(in: id) { removeTab(tab, reason: tabReason, reactivate: false) }
    windowIDs.removeAll { $0 == id }
    activeTabs[id] = nil
    actions[id] = nil
    closedWindowProfiles[id] = windowProfiles.removeValue(forKey: id) ?? .default
    backWindows.remove(id)
    dataOwners[id] = nil
    if let host = hosts.removeValue(forKey: id) {
      host.onCloseRequested = nil
      host.forward = nil
    }
    if lastActiveWindow == id { lastActiveWindow = windowIDs.last }
    hub.emit(.windowClosed(id, reason: reason))
  }
}

/// The page view of an in-memory tab. It accepts first responder like a real engine's page, so focus tests can
/// check where the window put it.
@MainActor
final class InMemoryPageView: NSView {
  override var acceptsFirstResponder: Bool { true }
}
