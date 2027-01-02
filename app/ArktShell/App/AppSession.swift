import AppKit
import ArcImport
import Archive
import CoreBridge
import EngineAPI
import Persistence
import ShellUI
import SidebarModel
import os

/// The open data: the database, the autosaver, backups and the browser windows. `AppComposition` builds it once the
/// data folder loaded. Only the app target imports `Persistence`.
@MainActor
final class AppSession {
  static let log = Logger(subsystem: "dev.arkt.shell", category: "session")
  /// Rolling backups while the sidebar changed (decision 5).
  static let backupInterval: TimeInterval = 30 * 60

  let location: DatabaseLocation
  let database: ArktDatabase
  let source: ModelSidebarSource
  let autosaver: SidebarAutosaver
  /// Every browser window: the launch window, New Window, a Dock reopen after the last one closed (#241), and the
  /// windows the engine asks for (Chromium: a Dock reopen, `chrome.windows.create`, a startup URL). A closed window is
  /// never shown again.
  let windows: ShellWindowSet
  private let shortcutEditor: ShortcutEditorModel
  private let recoveryPages: RecoveryPages
  /// One instance for every window, so Show / Hide Toolbar reaches all of them.
  let toolbarSetting = ToolbarSetting(defaults: AppEnvironment.userDefaults)
  /// The app-level settings the Settings window edits (#307), over the same defaults and Toolbar setting; every
  /// browser window applies them.
  private(set) lazy var settings = AppSettings(defaults: AppEnvironment.userDefaults, toolbar: toolbarSetting)
  /// Crash reporting (#129): capture behind the Settings > Privacy switch, local reports, the one-time ask.
  private(set) lazy var crashCapture = CrashCapture(directory: location.directory, settings: settings)
  /// Search suggestions and the BH-113 notice dismissal, shared by every window's command bar (#112).
  let commandBarSettings = CommandBarSettings(defaults: AppEnvironment.userDefaults)
  let archiveStore: ArchiveStore
  let settingsStore: SettingsStore
  /// The engine, for the import's writes (`EngineImporting`) next to what `windows` does with it.
  let engine: any EngineClient
  /// The pages the command bar's History group searches, by profile; nil for an engine without a history (#631).
  private lazy var historySuggestions = ProfileHistorySuggestions(engine: engine)
  /// The tabs' back and forward lists (#612); nil for an engine that cannot restore them, or without their file.
  private let tabHistories: TabHistoryKeeper?
  /// Clears browsing data, per profile (#637).
  private let browsingDataClearers: BrowsingDataClearers
  let importer: ArcImportCoordinator
  /// Archive and restore: the model first, then an outbox to `archiveStore` (decision 11).
  let archive: ArchiveCoordinator
  /// The open Little Arkt pages in a quit (#1128).
  private let littleArktQuit: LittleArktQuit
  /// The auto-archive pass every minute (E5d).
  let autoArchive: AutoArchiveTimer
  /// The archive thresholds Settings edits (#448): each change reaches `autoArchive` at once and is stored. Little
  /// Arkt reads its threshold here (`littleArktThreshold`, 6 hours by default).
  let archiveSettings: ArchiveSettingsModel
  /// The profiles in Settings (#611).
  let profiles: ProfilesModel
  /// The archive held an item, or a copy from before an update was kept (#1087), at the last check (Window > Clear
  /// Archive... is enabled then); refreshed off the main actor each time the menu is validated, like
  /// `isArcImportAvailable`.
  private(set) var canClearArchive = false
  private var archiveCountCheck: Task<Void, Never>?
  /// Arc's folder; read only when the user asks for an import.
  let arcFiles = ArcSourceFiles(directory: AppEnvironment.arcDirectory)
  /// A browser to import from was there at the last check (existence only, off the main actor): at launch and again
  /// each time the File menu is validated (`refreshArcImportAvailability`). It decides what offers the import by
  /// itself: the empty state, the first page and the first run.
  private(set) var isArcImportAvailable = false
  /// The availability check in flight; at most one at a time.
  private var availabilityCheck: Task<Void, Never>?
  /// The import sheet's model while the sheet shows (#514); one at a time.
  private var browserDataImport: BrowserDataImportPicker? {
    didSet { for window in windows.controllers { window.browserDataImportRuns(browserDataImport != nil) } }
  }
  private var profileImporterStorage: (any ProfileImporting)?
  /// nil when the favicon folder was refused (it never is for Arkt's own data folder).
  private let faviconStore: FaviconStore?
  private var faviconWriter: FaviconWriter?
  /// Stores the user's Boosts (#645); nothing changes them while the engine applies none.
  private let boostSaver: BoostSaver
  private var backupTimer: Timer?
  private var changedSinceBackup = false
  private var saveMoments: SaveMoments?
  /// The latest backup task; the DEBUG smoke phases await it before printing and quitting (E6), so a quick quit
  /// cannot race the launch backup.
  private(set) var lastBackup: Task<Void, Never>?
  /// The first run's saved state, loaded with the data folder (`AppComposition.start`); see `AppOnboarding.swift`.
  var onboardingRecord = OnboardingRecord.defaultValue
  /// The profiles that had a Space in the loaded sidebar. The first run is decided by these: a link that started Arkt
  /// may already have made a Space by then (#1098).
  let profilesWithSpacesAtLaunch: Set<String>
  /// One writer for the whole session: Help > Welcome cannot replace a writer whose completion save is pending (#344).
  private(set) lazy var onboardingRecords = OnboardingRecordStore(record: onboardingRecord) {
    [settingsStore] value in
    try await settingsStore.save(value, at: .now)     // a failure goes to the store, which tries again (#1136)
  }

  /// `hostLookup` pairs the engine's own windows with the windows built for them (`ChromiumEngine.host(of:)`); nil
  /// for an engine that never asks for a window (FakeEngine). `boosts`: the stored ones; nil when they could not be
  /// read, and then none are offered, so none of them is overwritten (#645).
  init(state: LaunchState, recoveryState: RecoveryPageState, location: DatabaseLocation, engine: any EngineClient,
       tabHistory: (store: TabHistoryStore, lists: [NodeID: SavedTabHistory])?,
       faviconStore: FaviconStore?, shortcutEditor: ShortcutEditorModel, boosts: [SiteBoost]?,
       updates: UpdateCenter? = nil, hostLookup: ShellWindowSet.HostLookup? = nil) {
    self.shortcutEditor = shortcutEditor
    shortcutEditor.pagesReturnAllKeys = engine.reportsPageKeys                                 // #441
    self.location = location
    self.database = state.database
    self.updates = updates
    copyBeforeUpdateFailed = state.copyBeforeUpdateFailed
    self.engine = engine
    let source = ModelSidebarSource(sidebar: state.sidebar ?? SidebarModel.Sidebar())
    self.source = source
    tabHistories = tabHistory.map { saved in
      TabHistoryKeeper(lists: saved.lists, saving: saved.store, sidebar: { source.sidebar })
    }
    tabHistories?.onFailure = { Self.log.error("tab lists not saved") }
    profilesWithSpacesAtLaunch = Set(source.sidebar.spaces.values.map(\.profile))
    // Toolbar on / off is an app-level setting in the user defaults (`topBarURLEnabled`; Debug test runs use the
    // `ARKT_DEFAULTS_SUITE` suite), not in the database: see ToolbarSetting.
    let recoveryPages = RecoveryPages(state: recoveryState, store: SettingsStore(database: state.database))
    self.recoveryPages = recoveryPages
    let windows = ShellWindowSet(engine: engine, sidebar: source, toolbarSetting: toolbarSetting,
                                 sidebarStateStore: SidebarWindowStateStore(defaults: AppEnvironment.userDefaults),
                                 sessionStore: WindowSessionStore(defaults: AppEnvironment.userDefaults),
                                 commandBarSettings: commandBarSettings, hostLookup: hostLookup,
                                 recoveryPageSource: recoveryPages)
    // BH-196: the one-off Copy URL tip remembers what it showed (#404).
    windows.copyLinkEducation = CopyLinkEducation(defaults: AppEnvironment.userDefaults)
    windows.captureFolder = CaptureFolder(url: AppEnvironment.captureDirectory(in: location))         // #646
    self.windows = windows
    tabHistories?.owner = { [engine] in engine.dataProfile(of: EngineProfileID($0)).rawValue }   // #101
    tabHistories?.openPages = { [weak windows] in windows?.openPages(of: EngineProfileID($0)) ?? [] }   // #612
    if let history = engine.browsingHistory { tabHistories?.follow(history) }
    let browsingDataClearers = BrowsingDataClearers(
      engine: engine, note: RunningClearingNote(defaults: AppEnvironment.userDefaults))
    self.browsingDataClearers = browsingDataClearers
    tabHistories?.follow(browsingDataClearers, atMost: Self.tabListFlushTimeout)                // #637
    let archiveStore = ArchiveStore(database: state.database)
    let settingsStore = SettingsStore(database: state.database)
    self.archiveStore = archiveStore
    self.settingsStore = settingsStore
    let autosaver = SidebarAutosaver(store: SidebarStore(database: state.database),
                                     delay: AppEnvironment.autosaveDelay)
    self.autosaver = autosaver
    self.importer = ArcImportCoordinator(
      source: source, archive: archiveStore, archiveState: settingsStore, importRecord: settingsStore,
      persistSidebar: { await autosaver.flush() })     // the import record waits for the merged sidebar on disk
    let boostSaver = BoostSaver(store: BoostStore(database: state.database))
    self.boostSaver = boostSaver
    let archive = ArchiveCoordinator(source: source, store: archiveStore)
    self.archive = archive
    littleArktQuit = LittleArktQuit(windows: windows, archive: archive)
    autosaver.beforeSave = { [weak archive] in await archive?.flushPendingAdds() ?? true }
    // #1071: a restored item leaves the archive only once a saved sidebar has it.
    autosaver.onSaveStarted = { [weak archive] in archive?.sidebarSaveStarted($0) }
    autosaver.onSaveSucceeded = { [weak archive] in archive?.sidebarSaveSucceeded($0) }
    autosaver.restoredIDs = { [weak archive] in archive?.restoredInStore ?? [] }   // #1079
    archive.heldForReopen = { [weak windows] in windows?.archivedRowsToReopen ?? [] }   // #1072
    archive.saveSidebar = { [weak autosaver] in await autosaver?.flush() ?? false }
    let autoArchive = AutoArchiveTimer(coordinator: archive, state: settingsStore)
    self.autoArchive = autoArchive
    let archiveSettings = ArchiveSettingsModel(
      state: settingsStore, profiles: { source.sidebar.profiles.map(\.id) })
    archiveSettings.onChange = { [weak autoArchive] in autoArchive?.apply($0) }
    self.archiveSettings = archiveSettings
    profiles = ProfilesModel(source: source, archive: archive, times: archiveSettings, engine: engine, windows: windows)
    self.faviconStore = faviconStore
    source.onStructureChange = { [weak self] in
      guard let self else { return }
      tabHistories?.sidebarChanged()                              // #612
      crashCapture.updateRedactions(from: source.sidebar)         // #129: the names reports must not carry
    }
    source.onDidChange = { [weak self] _ in
      guard let self else { return }
      autosaver.scheduleSave { [source] in source.sidebar }       // every model change
      changedSinceBackup = true
    }
    source.onPassingChange = { [weak self] in
      guard let self else { return }
      autosaver.scheduleQuietSave { [source] in source.sidebar }  // titles and when a tab was last used
      changedSinceBackup = true
    }
    saveMoments = SaveMoments(
      onBackground: { [weak self] in self?.saveWhatWaits() },
      onSleep: { [weak self] in
        guard let self, needsFlush else { return }
        faviconWriter?.saveNow()                                  // the next line leaves the icons out
        _ = flushBlocking()
      })
    windows.configure = { [weak self] controller in self?.wire(controller) }
    windows.archiveLittleArkt(in: archive)
    // Boosts (#645): only for an engine that applies them.
    windows.boosts = boosts.flatMap { BoostsCenter(engine: engine, boosts: $0) }
    windows.boosts?.onChange = { [weak self, weak boostSaver] site, boost in
      boostSaver?.changed(site, to: boost)
      self?.changedSinceBackup = true
    }
    // Downloads (#132) and the Archive (#1199): the Library button, popover and window, for an engine that has
    // downloads.
    windows.downloads = DownloadsCenter(engine: engine, settings: settings, archive: { [weak self] in
      self?.makeArchiveSection()
    }, spaces: { [weak self] in
      self?.makeSpacesSection()
    }, history: { [weak self] in
      self?.makeHistorySection()
    }, boosts: { [weak self] in
      self?.makeBoostsSection()
    })
    windows.downloads?.onChangeLocation = { [weak self] in self?.showSettings(pane: .general) }
    // #648: the sidebar banner. The updater (#126) is its notice source; without one a Debug build shows the sample
    // notice `ARKT_SIDEBAR_NOTICE` names, and an action withdraws it.
    let banner = SidebarBannerModel(source: updates ?? AppEnvironment.sidebarNoticeSource(),
                                    dismissals: SidebarNoticeDismissals(defaults: AppEnvironment.userDefaults))
    windows.sidebarBanner = SidebarBannerCenter(model: banner)
    // #1069: the sidebar, the archive's entries, its thresholds or the Boosts keep failing to save.
    let updateSaveFailure: @MainActor (Bool) -> Void = {
      [weak banner, weak autosaver, weak archive, weak archiveSettings, weak boostSaver] _ in
      banner?.isSaveFailing = autosaver?.isFailing == true || archive?.isFailing == true
        || archiveSettings?.isFailing == true || boostSaver?.isFailing == true
    }
    archive.onFailingChange = updateSaveFailure
    autosaver.onFailingChange = updateSaveFailure
    archiveSettings.onFailingChange = updateSaveFailure
    boostSaver.onFailingChange = updateSaveFailure
    settings.addObserver(self)
    ReorderHapticGate.bind(settings)
  }

  /// `defersWindows`: the launch window and auto-archive wait for `finishLaunch(opensWindow:)` (the Chromium engine
  /// calls it after `embedderReady`, when the windows it queued exist). `links` started the app (#1040; FakeEngine
  /// only) and open in the launch window.
  func start(outcome: OpenOutcome, links: [URL] = [], defersWindows: Bool = false) {
    crashCapture.updateRedactions(from: source.sidebar)
    crashCapture.start()                              // #129: before anything else can crash
    startFavicons(prune: outcome == .opened)          // before a window can create engine tabs
    engine.preferences?.setPageColorScheme(settings.websiteColorScheme)   // #628: before the first page
    launchNotice = Self.notice(for: outcome, copyFailed: copyBeforeUpdateFailed)
    if let notice = launchNotice {
      // The notice case only: `OpenOutcome` carries file names, which never go to the log.
      Self.log.notice("launch outcome \(String(describing: notice), privacy: .public)")
    }
    if !defersWindows { finishLaunch(opensWindow: true, links: links) }
    refreshArcImportAvailability()
    refreshCanClearArchive()
    syncLittleArktHotKey()                            // #354: off by default, so usually nothing is registered
    windows.applyKeyHolds(settings)                   // #561: off by default, so usually nothing listens
    switch outcome {
    case .opened, .restoredFromBackup: backUp()
    case .created, .recreatedEmpty: break           // nothing to back up; never seed (decision 3)
    }
    backupTimer = Timer.scheduledTimer(withTimeInterval: Self.backupInterval, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, self.changedSinceBackup else { return }
        self.backUp()
      }
    }
    #if DEBUG
    if let phase = AppEnvironment.smokePhase { runSmoke(phase, outcome: outcome) }
    #endif
  }

  /// The recovery notice of this launch; shown in the launch window.
  private var launchNotice: RecoveryNotice?
  private let copyBeforeUpdateFailed: Bool
  /// Nil in a build without an updater (#126).
  let updates: UpdateCenter?

  /// Opens the launch window (with the launch's recovery notice), then starts auto-archive, so its first pass sees
  /// the shown tab. The Chromium engine passes false when the windows it queued before ready (a startup URL, an
  /// extension's `chrome.windows.create`) opened one already; then the default homepage stays out too (#809).
  func finishLaunch(opensWindow: Bool, links: [URL] = []) {
    extensionShortcutChecks = ExtensionShortcutChecks(windows: windows, engine: engine, editor: shortcutEditor)
    let window = opensWindow ? windows.openWindow() : windows.primary
    let homepage = opensWindow ? AppEnvironment.homepage : nil
    if let window {
      presentOnboardingIfNeeded(on: window)
    }
    windows.openLaunchPages(links: links, homepage: homepage)
    askAboutCrashIfNeeded()
    if let window { presentLaunchNotice(on: window) }
    windows.beginSessionRecovery(engine.sessionRecovery)
    windows.startWebNotifications()                  // #627: a click that started the app waited for this
    startAutoArchive()
    windows.openProfilesOfSpaces()                   // #610: in the background
    updates?.start()                                 // #126
  }

  /// The launch's one-time crash report ask (#129), on the primary window unless a first run covers it.
  private func askAboutCrashIfNeeded() {
    crashCapture.askAgain = { [weak self] in self?.askAboutCrashIfNeeded() }
    crashCapture.askIfNeeded { [weak self] in
      guard let window = self?.windows.primary, !window.isShowingOnboarding else { return nil }
      return window.window
    }
  }

  private func presentLaunchNotice(on window: ShellWindowController) {
    guard let notice = launchNotice else { return }
    launchNotice = nil
    window.toasts.show(notice.toast) { [location] in
      NSWorkspace.shared.activateFileViewerSelecting([location.directory])
    }
  }

  /// The app's hooks on every browser window, before it is shown. Its stored favicons load off the main actor
  /// (each window has its own sidebar views); ids the engine reports meanwhile keep the newer one (#91).
  private func wire(_ window: ShellWindowController) {
    presentLaunchNotice(on: window)
    window.onImportFromArc = { [weak self] in self?.importFromArc() }
    window.onImportFromFirstPage = { [weak self, weak window] in self?.importFromArc(firstPageOf: window) }     // #1050
    window.isSetupShowingAnywhere = { [weak self] in
      self?.windows.controllers.contains(where: \.isShowingOnboarding) ?? false
    }
    window.onArchive = { [weak self] ids in self?.archive.archive(ids, reason: .manual) }      // Cmd-W, BH-071
    window.onReopenArchived = { [weak self, weak window] rows in                              // Cmd-Shift-T, BH-074
      guard let self else { return [:] }
      let nodes = self.archive.restoreRecent(rows, fallbackSpace: window?.currentSpace).mapValues(\.nodeID)
      self.loadFavicons(of: Array(nodes.values))
      return nodes
    }
    window.onRemoveSpace = { [weak self] id in self?.archive.removeSpace(id) }                 // #206, decision on #86
    window.onManageExtensions = { [weak self, weak window] id in                               // #600, #610
      self?.showSettings(pane: .extensions, extensionID: id, profile: window?.profileOfExtensions)
    }
    window.onEditShortcut = { [weak self] id in self?.editShortcut(id) }                         // BH-195, #441
    window.onTabHidden = { [weak self] id in self?.source.markInactive([id], at: .now) }       // decision 10
    window.onFaviconChanged = { [weak self] id, data in
      self?.faviconWriter?.record(data, for: id)
      self?.windows.downloads?.faviconChanged(data, of: id)
    }
    window.tabHistories = tabHistories                                                          // #612
    window.isArcImportAvailable = isArcImportAvailable
    // Settings (#307): Cmd-1 ... Cmd-9 counting, and the Peek link switches read from the app's defaults suite.
    window.tabNavigationSettings = settings.tabNavigation
    window.peek.linkSettings = { [weak self] in self?.settings.peekLinks ?? PeekLinkSettings() }
    window.opensLittleArktOnOptionCommandClick = { [weak self] in                                // #356, BH-132
      self?.settings.opensLittleArktOnOptionCommandClick ?? true
    }
    window.showsSitePreviews = { [weak self] in self?.settings.showsSitePreviews($0) ?? true }      // #650, BH-030
    if let historySuggestions { window.suggestHistory(from: historySuggestions) }              // #993, #631
    guard let writer = faviconWriter else { return }
    let load = writer.loadStored(Set(source.sidebar.nodes.keys))
    Task { [weak window] in
      let loaded = await load.value
      window?.sidebarController.setFavicons(loaded)
    }
  }

  /// Dock reopen without a browser window on screen (#241: closing the last window keeps the app running), FakeEngine
  /// only (Chromium sends a `.reopen` window request instead): fronts the primary window, or builds a new one.
  func reopenWindow() { windows.reopen() }

  /// Every open window and the Library's board show `batch` (imported or restored favicons).
  private func setFavicons(_ batch: [NodeID: Data]) {
    for window in windows.controllers { window.sidebarController.setFavicons(batch) }
    windows.downloads?.setFavicons(batch)
  }

  /// The browser window for app-level feedback (the import summary, restore and import toasts): the primary one, built
  /// again first when every window closed (#241), so the feedback is never shown in a closed window.
  private func shownWindow() -> ShellWindowController {
    windows.primary ?? windows.openWindow()
  }

  /// E5d: the visible tab is exempt (BH-076 media-playing tabs join once the engine reports audio state), each
  /// pass that archived something shows the BH-085 toast, and an Arc import that adds a Space restarts the clock for
  /// the running timer before the merged tabs appear (plan decision 7).
  private func startAutoArchive() {
    // A tab whose close a leave-site prompt would hold is skipped too, and retried on the next pass (week-3
    // Decision 11).
    autoArchive.exempt = { [weak self] in self?.windows.autoArchiveExempt ?? [] }   // every window's
    // One undo unit on the primary window: Cmd-Z or the toast's Undo restores the pass; the toast shows only for two
    // or more tabs (alerts design, decision 3).
    autoArchive.onArchived = { [weak self] archived in
      self?.windows.primaryRegular?.rememberAutoArchived(archived.map(\.id),
                                                         toast: ToastText.autoArchiveToast(count: archived.count))
    }
    importer.onAutoArchiveClockReset = { [weak self] date in self?.autoArchive.clockDidReset(to: date) }
    // #355, BH-137: idle Little Arkt windows close and archive after "Archive Little Arkts after:" (the archive
    // settings' Little Arkt threshold, 6 hours by default; the Settings row, #448, updates it live).
    autoArchive.littleArkts = { [weak self] in
      (self?.windows.littleArktIdleCandidates() ?? []).map {
        LittleArcWindowActivity(id: $0.id, lastActiveAt: $0.lastActiveAt)
      }
    }
    autoArchive.onLittleArktsIdle = { [weak self] ids in self?.windows.closeIdleLittleArkts(ids) }
    Task { [archiveSettings] in await archiveSettings.load() }
    resumeAutoArchive()
  }

  /// A quit started and was not cancelled: auto-archive stays stopped.
  private(set) var isTerminating = false

  /// Starts the timer (at launch, and again after a cancelled quit stopped it), unless a quit is under way. A start
  /// while the first one still loads keeps that load going (`AutoArchiveTimer.start`).
  private func resumeAutoArchive() {
    guard !isTerminating else { return }
    Task { [autoArchive] in
      do { try await autoArchive.start() } catch {
        Self.log.error("auto-archive unavailable \(String(describing: type(of: error)), privacy: .public)")
      }
    }
  }

  static func notice(for outcome: OpenOutcome, copyFailed: Bool) -> RecoveryNotice? {
    switch outcome {
    case .created, .opened: copyFailed ? .updatedWithoutCopy : nil
    case .restoredFromBackup(_, let quarantined):
      .restoredFromBackup(liveFileWasDamaged: quarantined != nil, copyFailed: copyFailed)
    case .recreatedEmpty(let quarantined):
      .recreatedEmpty(liveFileWasDamaged: quarantined != nil, copyFailed: copyFailed)
    }
  }

  /// `makeBackup` is `@concurrent` and returns nil while the database is empty, so this never blocks the main thread.
  /// A failed backup marks the sidebar changed again, so the next timer tick retries it. When the stored sidebar turned
  /// out to be damaged, the one in memory is saved first (#1080).
  private func backUp() {
    changedSinceBackup = false
    let (database, location) = (database, location)
    lastBackup = Task { [weak self, autosaver, source] in
      do {
        _ = try await autosaver.makeBackup(of: database, in: location, now: .now) { source.sidebar }
      } catch {
        Self.log.error("backup failed \(String(describing: type(of: error)), privacy: .public)")
        self?.changedSinceBackup = true
      }
    }
  }

  // MARK: - Favicons

  /// Decision 8 plus the launch rules: the prune runs once, at launch, with the node ids loaded from the database
  /// and the ids of every archived node (E5c, `FaviconRetention`), and every favicon write (engine or import) is queued behind it, so the prune can never remove a favicon written
  /// after launch. It runs only when the database opened normally (`prune`): after a restore from backup or an empty
  /// re-creation the loaded sidebar is not the one the favicons were written for, and pruning against it would
  /// delete favicons of nodes the user may get back. The stored favicons are loaded once, without waiting for the
  /// prune (it keeps every sidebar id); ids the engine reported meanwhile keep the newer one (#91).
  private func startFavicons(prune: Bool) {
    guard let store = faviconStore else { return }
    let ids = Set(source.sidebar.nodes.keys)
    // Archived nodes count as kept (E5c), so a restore under the same id gets its favicon back; an unreadable
    // archive skips the prune.
    let pruning: Task<Void, Never>? = prune ? Task { [archiveStore] in
      guard let kept = await FaviconRetention.keptIDs(sidebar: ids, archive: archiveStore) else { return }
      await store.prune(keeping: kept)
    } : nil
    faviconWriter = FaviconWriter(store: store, after: pruning)   // each window loads the stored ones (`wire`)
  }

  // MARK: - Archive (E5c), in the Library

  /// Window > Show Archive: the Library on its Archive section.
  func showArchive() { windows.downloads?.showLibrary(section: .archive) }

  /// The Library's Archive, made with its window.
  private func makeArchiveSection() -> ArchiveSectionController {
    let model = ArchiveListModel(source: source, store: archiveStore, coordinator: archive, banner: settingsStore,
                                 archiveState: settingsStore, keptCopies: archiveStore)
    // Archived ids keep their stored favicons (`FaviconRetention`), so the rows show them.
    model.faviconLoader = { [weak self] ids in await self?.faviconWriter?.loadStored(ids).value ?? [:] }
    // The source Space wins; when it is gone the item lands in the Space on screen (BH-157 routing comes later).
    model.currentSpaceProvider = { [weak self] in self?.windows.primaryRegular?.currentSpace }
    model.onRestored = { [weak self] restored, text in self?.didRestore(restored, toast: text) }
    model.onRestoredSeveral = { [weak self] restored, text in
      if let text { self?.shownWindow().toasts.show(Toast(text: text, glyph: ToastText.restoredGlyph)) }
      self?.loadFavicons(of: restored.map(\.nodeID))
    }
    model.onRestoreFailed = { [weak self] text in self?.shownWindow().toasts.show(Toast(text: text, kind: .error)) }
    let section = ArchiveSectionController(dataSource: model)
    section.onOpenSettings = { [weak self] in self?.showSettings(pane: .spaces) }   // the education banner
    return section
  }

  /// The Library's board of Spaces (#635), made with its window.
  private func makeSpacesSection() -> SpacesSectionController {
    let section = windows.makeSpacesSection()
    section.onTabEnteredToday = { [weak self] id in self?.source.markInactive([id], at: .now) }
    section.onArchive = { [weak self] ids in self?.archive.archive(ids, reason: .manual) }
    section.onReopenArchived = { [weak self] rows in
      guard let self else { return [:] }
      let nodes = self.archive.restoreRecent(rows, fallbackSpace: self.source.spaceOrder.first).mapValues(\.nodeID)
      self.loadFavicons(of: Array(nodes.values))
      return nodes
    }
    section.onRemoveSpace = { [weak self] id in self?.archive.removeSpace(id) }
    section.storedFavicons = { [weak self] ids in await self?.faviconWriter?.loadStored(ids).value ?? [:] }
    return section
  }

  /// The Library's History (#631), made with its window; nil for an engine without one to read. Its Clear browsing data
  /// link clears the profile shown (#637); it is hidden while the engine cannot clear.
  private func makeHistorySection() -> HistorySectionController? {
    guard let history = engine.browsingHistory else { return nil }
    let section = HistorySectionController(
      history: tabHistories.map { ListForgettingHistory(history, keeper: $0) } ?? history)
    section.profiles = profiles.forHistory(lists: tabHistories)                        // #101
    section.onOpen = { [weak self, weak section] visit, inBackground in
      guard let self else { return }
      let open = self.windows.primaryRegular
      let window = open ?? self.windows.openWindow(opensFirstTab: false)
      let isBehind = inBackground && open != nil                 // a new window shows its page
      if !isBehind { window.showWindow(nil) }
      window.openFromHistory(visit.url, title: visit.title, of: section?.shownProfile?.id, inBackground: isBehind)
    }
    section.clearBrowsingData(with: browsingDataClearers)
    return section
  }

  private func makeBoostsSection() -> BoostsSectionController? {
    guard let center = windows.boosts else { return nil }
    let section = BoostsSectionController(center: center)
    section.onOpenSite = { [weak self] url in self?.shownWindow().openInNewTab(url) }
    return section
  }

  /// Window > Clear Archive... (BH-087): shows the Archive and asks there once its count is loaded, so the
  /// question, the empty list and the cleared toast are seen in one place (design open question 3).
  func clearArchive() {
    showArchive()
    guard let section = windows.downloads?.library.archive else { return }
    Task { [weak section] in
      var load: Task<Void, Never>?
      repeat {                                                 // a newer load can overtake the one awaited
        load = section?.pendingLoad
        await load?.value
      } while section?.pendingLoad != load
      section?.confirmClearArchive()
    }
  }

  /// Re-checks off the main actor whether the archive holds anything (stored or still in the outbox) or a copy was
  /// kept, unless a check is already running. The menu validation that calls it returns the cached answer.
  func refreshCanClearArchive() {
    guard archiveCountCheck == nil else { return }
    let pending = !archive.pendingItems.isEmpty
    archiveCountCheck = Task { [weak self, archiveStore] in
      let stored = ((try? await archiveStore.count(matching: ArchiveFilter())) ?? 0) > 0
      let kept = ((try? await archiveStore.keptCopies()) ?? []).isEmpty == false
      guard let self else { return }
      self.canClearArchive = pending || stored || kept
      self.archiveCountCheck = nil
    }
  }

  /// BH-086: the restore toast in the browser window; "View" focuses the restored item. The item's favicons come
  /// back from the favicon folder (the sidebar dropped them when the item left); ids the engine reports meanwhile
  /// keep the newer one (#91).
  private func didRestore(_ restored: RestoredItem, toast text: String) {
    let window = shownWindow()
    window.toasts.show(Toast(text: text, glyph: ToastText.restoredGlyph, actionTitle: "View")) { [weak self] in
      self?.windows.showInRegularWindow(restored.nodeID)
    }
    loadFavicons(of: [restored.nodeID])
  }

  /// The favicons of restored items come back from the favicon folder (the sidebar dropped them when the items left).
  private func loadFavicons(of nodes: [NodeID]) {
    let snapshots = nodes.compactMap { source.sidebar.snapshot(of: $0) }
    guard let writer = faviconWriter, !snapshots.isEmpty else { return }
    let load = writer.loadStored(Set(snapshots.flatMap(FaviconRetention.ids)))
    Task { [weak self] in
      let loaded = await load.value
      self?.setFavicons(loaded)
    }
  }

  // MARK: - Little Arkt lookup (#354)

  /// One lookup bar per app, built on first use: it outlives any window (the system-wide hotkey reaches it with no
  /// browser window open).
  private var lookupBar: LittleArktLookupController?
  /// The system-wide ⌥⌘N (KB-045), created on the first sync; nil until then.
  private var littleArktHotKey: LittleArktHotKeyMonitor?
  /// An extension turned on again does not take a key back from Arkt (#1033).
  private var extensionShortcutChecks: ExtensionShortcutChecks?

  /// File > New Little Arkt Window (Cmd-Opt-N, KB-044) and the system-wide hotkey (KB-045): the quick lookup bar over
  /// the current desktop. Return opens the result in a new Little Arkt window.
  func showLittleArktLookup() {
    let bar = lookupBar ?? makeLittleArktLookup()
    lookupBar = bar
    bar.show(on: NSScreen.main)                            // the screen with the keyboard focus
  }

  private func makeLittleArktLookup() -> LittleArktLookupController {
    let bar = LittleArktLookupController()
    bar.onOpen = { [weak self] url in self?.windows.openLittleArkt(url: url) }
    bar.onSwitch = { [weak self] node in self?.windows.showInRegularWindow(node) }
    // Open tabs as suggestions, from the window used last. One that another window shows opens there.
    bar.openTabsProvider = { [weak self] in
      guard let self, let window = self.windows.primaryRegular, let space = window.currentSpace else { return [] }
      return CommandBarResults.openTabs(in: window.sidebar, space: space)
    }
    return bar
  }

  /// Applies Settings > Links to the hotkey. Off by default (decision 2026-10-25), so a fresh launch registers
  /// nothing; the monitor ignores a repeated value, so an observer call cannot register twice.
  private func syncLittleArktHotKey() {
    let monitor: LittleArktHotKeyMonitor
    if let littleArktHotKey {
      monitor = littleArktHotKey
    } else {
      monitor = LittleArktHotKeyMonitor()
      monitor.onPress = { [weak self] in self?.showLittleArktLookup() }
      monitor.onStateChange = { [weak self] state in self?.settings.applyLittleArktHotKeyState(state) }
      littleArktHotKey = monitor
    }
    monitor.setEnabled(settings.opensLittleArktWithHotKey)
    shortcutEditor.setLittleArktHotKey(isOn: settings.opensLittleArktWithHotKey)
  }

  // MARK: - Library window (#132)

  /// An engine without downloads has no Library, and its menu items are disabled.
  var hasLibrary: Bool { windows.downloads != nil }

  /// Window > Show Library (Cmd-Shift-L): the Library on the section used last.
  func showLibrary() { windows.downloads?.showLibrary() }

  // MARK: - Settings window (#307)

  private var settingsWindow: SettingsWindowController?

  /// Arkt > Settings... (Cmd-,): creates the window on first use, then fronts it, on `pane` or the last one shown.
  /// `extensionID`: Manage Extension... (#600), Extensions with that extension's details open.
  /// `profile`: the one whose extensions it shows (#610).
  func showSettings(pane: SettingsPane? = nil, extensionID: String? = nil, profile: EngineProfileID? = nil) {
    let controller = settingsController()
    if let extensionID {
      controller.show(extensionID: extensionID, profile: profile)
    } else {
      controller.show(pane: pane, profile: profile)
    }
  }

  /// Arkt > Check for Updates... (#126)
  func checkForUpdates() {
    showSettings(pane: .general)
    updates?.check()
  }

  private func editShortcut(_ id: ShortcutActionID) { settingsController().show(shortcut: id) }

  private func settingsController() -> SettingsWindowController {
    if let settingsWindow { return settingsWindow }
    let controller = SettingsWindowController(settings: settings, services: settingsServices())
    settingsWindow = controller
    return controller
  }

  /// What Settings asks the app for: the default browser (LaunchServices; `ARKT_DEFAULT_BROWSER` in Debug runs), the
  /// import (File > Import Browser Data...), the data folder and the Spaces.
  private func settingsServices() -> SettingsServices {
    var services = SettingsServices()
    services.shortcutEditor = shortcutEditor
    services.extensions = engine as? any EngineExtensions                               // #597
    services.siteSettings = engine.siteSettings                                        // #629
    services.dataProfiles = profiles.forSettings()                                     // #610
    services.openInBrowser = { [weak self] url in self?.openInBrowserTab(url) }       // #600
    services.openWebStore = { [weak self] in self?.openInBrowserTab(OnboardingController.Options.chromeWebStore) }
    services.offersCapture = engine.pageCapture != nil                                // #646
    services.openLibrary = { [weak self] in self?.showLibrary() }                     // #132
    services.isDefaultBrowser = { DefaultBrowser.isDefault() }
    services.makeDefaultBrowser = { await DefaultBrowser.makeDefault() }
    services.canImportBrowserData = { [weak self] in self?.canImportFromArc ?? false }
    services.importBrowserData = { [weak self] in self?.importFromArc() }
    services.updates = updates                                                         // #126
    services.restartToUpdate = { [weak windows] in windows?.sidebarBanner?.restartToUpdate(from: $0) }
    services.showDataFolder = { [location] in NSWorkspace.shared.activateFileViewerSelecting([location.directory]) }
    services.crashReportCount = { [weak self] in self?.crashCapture.storedCount ?? 0 }     // #129
    services.sendCrashReport = { [weak self] in self?.crashCapture.sendNewest() }
    services.passwordPage = { [engine] in engine.pagePrompts?.passwordPage }               // #632
    services.spaces = { [weak self] in self.map { SettingsSpaceSummary.list(from: $0.source) } ?? [] }
    services.archiveRows = archiveSettings.settingsRows                                // #448
    services.browsingDataTarget = browsingDataClearers.target(in: profiles.forHistory())   // #637
    services.profiles = profiles                                                       // #611
    services.enginePreferences = engine.preferences                                    // #616, #628, #629
    return services
  }

  /// The links of Settings (#600) and About (#71) into a browser window.
  func openInBrowserTab(_ url: URL) { windows.openInBrowserTab(url) }

  // MARK: - Arc import (E4c)

  /// Safari's file can always be chosen, so it needs no browser on this Mac (#654).
  /// Off while a first run covers a window: it runs its own import, and a second one would collide with it.
  var canImportFromArc: Bool {
    !importer.isRunning && browserDataImport == nil
      && !windows.controllers.contains(where: \.isShowingOnboarding)
  }

  /// Re-checks whether a browser to import from is on this Mac, off the main actor, unless a check is already
  /// running. The menu validation calls it; the empty state's button follows right away.
  func refreshArcImportAvailability() {
    guard availabilityCheck == nil else { return }
    availabilityCheck = Task { [weak self, arcFiles] in
      let available = await Self.hasBrowser(arcFiles)
      guard let self else { return }
      self.availabilityCheck = nil
      self.arcImportAvailabilityFound(available)
    }
  }

  /// A look for browsers ended: here, or in the first run and on its first page (#1050).
  func arcImportAvailabilityFound(_ available: Bool) {
    guard isArcImportAvailable != available else { return }
    isArcImportAvailable = available
    for window in windows.controllers { window.isArcImportAvailable = available }
  }

  /// File > Import Browser Data... and the empty state's button: the consent, progress and result sheet (#514) on the
  /// window the user is in, or on `firstPageWindow`, whose first page asked (#1050).
  func importFromArc(firstPageOf firstPageWindow: ShellWindowController? = nil) {
    guard canImportFromArc else { return }
    let model = makeBrowserDataImport()
    browserDataImport = model
    model.onFinish = { [weak self, weak firstPageWindow] outcome in
      // The result first: when the page hears that no import runs, its row is done and the focus goes on (#1050).
      for window in self?.windows.controllers ?? [] {
        window.browserDataImportEnded(outcome, startedHere: window === firstPageWindow)
      }
      self?.browserDataImport = nil
      Self.log.notice("browser data import finished imported \(outcome.importedAnything, privacy: .public)")
    }
    let window = firstPageWindow ?? windows.primaryRegular ?? windows.openWindow()
    if window.presentBrowserDataImport(source: model) == nil { browserDataImport = nil }
  }

  /// The import from the browser with Spaces: the sidebar part (Spaces, tabs, Favorites) through
  /// the existing coordinator, the rest (history, bookmarks, cookies, passwords, extensions) through the one
  /// `ProfileImportCoordinator`. `knownSidebar` is a count the caller already has (the first run's), so the sidebar
  /// file is counted once.
  func makeSidebarBrowserImport(knownSidebar: SpacesAndTabsCount? = nil) -> BrowserDataImportModel {
    let spaces = SpacesAndTabsStep(
      count: { [arcFiles] in
        if let knownSidebar { return knownSidebar }
        var last: ArcImportCounts?
        do { for try await counts in ArcImportCounter.counts(arcFiles) { last = counts } } catch { return nil }
        return last.map { SpacesAndTabsCount(items: $0.pinnedTabs + $0.favorites, spaces: $0.spaces) }
      },
      run: { [weak self] in
        guard let outcome = await self?.performImport(showsFailureToast: false) else {
          return SpacesAndTabsResult(items: 0, skipped: 0, failed: true, importedSpaces: [])
        }
        return SpacesAndTabsResult(outcome.summary, importedSpaces: outcome.importedSpaces)
      })
    let model = BrowserDataImportModel(
      coordinator: profileImporter, root: arcFiles.directory.appendingPathComponent("User Data", isDirectory: true),
      spaces: spaces, after: lastSidebarImport)
    lastSidebarImport = model
    return model
  }

  /// Alive as long as its run is, also after its sheet closed.
  private weak var lastSidebarImport: BrowserDataImportModel?

  /// One coordinator for the session: a second run is refused while one is going.
  private var profileImporter: any ProfileImporting {
    if let existing = profileImporterStorage { return existing }
    let made: any ProfileImporting
    if let importing = engine as? any EngineImporting {
      made = ProfileImportCoordinator(engine: importing, importRecord: settingsStore,
                                      keyProvider: KeychainSafeStorageKeyProvider(),
                                      configuration: .init(scratchParent: AppEnvironment.scratchDirectory))
    } else {
      made = UnavailableProfileImporter()
    }
    profileImporterStorage = made
    return made
  }

  /// Runs the import and applies its favicons; nil when it was already running or failed (the failure toast is
  /// shown here unless the first run shows the failure itself).
  func performImport(showsFailureToast: Bool = true) async -> ArcImportOutcome? {
    do {
      let outcome = try await importer.run(arcFiles)
      faviconWriter?.save(outcome.favicons)
      setFavicons(outcome.favicons)
      let summary = outcome.summary
      // Counts only, never titles, URLs or paths.
      let (spaces, existing, removed) = (summary.spaces, summary.existingSpaces, summary.previouslyImportedSpaces)
      let (tabs, favorites) = (summary.tabs, summary.favorites)
      let (archived, archiveFailed) = (summary.archiveImported ?? -1, summary.archiveFailed)
      Self.log.notice("arc import spaces \(spaces, privacy: .public) existing \(existing, privacy: .public)")
      Self.log.notice("arc import spaces removed in Arkt \(removed, privacy: .public)")
      Self.log.notice("arc import tabs \(tabs, privacy: .public)")
      Self.log.notice(
        "arc import favorites \(favorites, privacy: .public) archive \(archived, privacy: .public)")
      if archiveFailed { Self.log.error("arc import archive failed") }
      if summary.recordFailed { Self.log.error("arc import record not saved") }
      return outcome
    } catch ArcImportCoordinatorError.alreadyRunning {
      return nil
    } catch {
      let (errorType, code) = (String(describing: type(of: error)), (error as NSError).code)
      Self.log.error("arc import failed \(errorType, privacy: .public) \(code, privacy: .public)")
      if showsFailureToast { shownWindow().toasts.show(Toast(text: ToastText.importFailed, kind: .error)) }
      return nil
    }
  }

  // MARK: - Termination

  /// A sidebar change, an archived entry, an archive threshold or a Boost (#645) is not on disk yet (#1069). An entry
  /// counts by itself: a Little Arkt page has no row, so no sidebar change waits with it. A page still open there
  /// counts too: the quit makes its entry (#1128).
  var hasUnsavedChanges: Bool {
    autosaver.needsFlush || littleArktQuit.hasUnsavedEntries || archiveSettings.hasUnsavedChanges
      || boostSaver.hasUnsavedChanges
  }

  /// Before a quit is decided (#1069): archives the open Little Arkt pages (#1128; `quitDeclined` takes them back),
  /// then makes one more attempt to save, bounded by the flush timeouts. True when changes are still unsaved because
  /// saving failed. A save that is only slow is left to the termination flush; one exception: a sidebar save held back
  /// by slow entries whose rows left the sidebar counts as failed, so the user is asked. A slow Little Arkt entry holds
  /// no save back (#1138), so it asks nothing.
  func savingFailsBeforeQuit() async -> Bool {
    let thresholds = Task { [archiveSettings] in await archiveSettings.flush(atMost: Self.thresholdFlushTimeout) }
    let boosts = Task { [boostSaver] in await boostSaver.flush(atMost: Self.thresholdFlushTimeout) }
    await littleArktQuit.saveBeforeQuestion()         // before the sidebar, as in `flush()`
    _ = await autosaver.flush()
    _ = await thresholds.value
    _ = await boosts.value
    return autosaver.hasFailedSave || archive.hasFailedSave || archiveSettings.hasFailedSave
      || boostSaver.hasFailedSave
  }

  /// The quit did not start: the user chose Cancel, or the engine's own question kept it from starting. The entries
  /// made for it go. Nothing while a quit runs (a logout during the question).
  func quitDeclined() {
    if !isTerminating { littleArktQuit.cancelled() }
  }

  /// True while a sidebar change is unsaved or being written, an archived entry is not yet in the archive store, a
  /// favicon batch is pending, or the onboarding record (#344, #1136), an archive threshold (#1069) or a Boost
  /// (#645) is not stored.
  var needsFlush: Bool {
    autosaver.needsFlush || archive.hasPendingWrites || (faviconWriter?.needsFlush ?? false)
      || onboardingRecords.needsFlush || recoveryPages.needsFlush || archiveSettings.hasUnsavedChanges
      || (tabHistories?.needsFlush ?? false)
      || boostSaver.hasUnsavedChanges
  }

  /// Runs before the termination flush: stops the auto-archive timer, archives the pages of the open Little Arkt
  /// windows (#1070), then stamps every window's visible tabs (decision 10).
  func prepareForTermination() {
    isTerminating = true
    autoArchive.stop()  // stop first: no auto-archive pass may run between the sidebar write and the outbox write
    windows.archiveLittleArktsForTermination()        // before the suspension: the recovery list names the entries
    recoveryPages.suspendWrites() // Window teardown can still be cancelled; keep the pre-quit snapshot.
    source.markInactive(windows.visibleNodes, at: .now)
    windows.saveSessionsForTermination()              // #116: before the engine closes the tabs
  }

  func finishSessionRecovery(cleanQuit: Bool) {
    recoveryPages.resumeWrites()
    littleArktQuit.finishSessionRecovery(cleanQuit: cleanQuit)
  }

  /// The quit was cancelled (Chromium: a held leave-site prompt, or the user): auto-archive runs again, and the Little
  /// Arkt pages that are still open leave the Archive. The visible tabs keep the stamp `prepareForTermination` wrote;
  /// they are stamped again when they stop being visible.
  func terminationCancelled() {
    isTerminating = false
    littleArktQuit.cancelled()
    finishSessionRecovery(cleanQuit: false)
    windows.resumeSessions()
    resumeAutoArchive()
  }

  /// Writes what is pending: the archive outbox first (#213: the on-disk sidebar never gets ahead of the archive
  /// store; a Little Arkt entry that is slow or fails does not hold it back, #1138), then the sidebar, each bounded by
  /// its own flush timeout (1 s, decision 11); favicons, the onboarding record, the archive thresholds, Boosts and the
  /// tabs' lists flush concurrently, each with its own bound (#344, #1069, #612). Not part of the result: the favicons,
  /// the tabs' lists and, last, the entries of restored items the sidebar now has, which leave the archive (#1071).
  func flush() async -> Bool {
    let favicons = Task { [faviconWriter] in
      if let faviconWriter { await faviconWriter.flush() }
    }
    let onboarding = Task { [onboardingRecords] in
      await onboardingRecords.flush(atMost: Self.onboardingFlushTimeout)
    }
    let thresholds = Task { [archiveSettings] in await archiveSettings.flush(atMost: Self.thresholdFlushTimeout) }
    let tabLists = Task { [tabHistories] in await tabHistories?.flush(atMost: Self.tabListFlushTimeout) }
    let boosts = Task { [boostSaver] in await boostSaver.flush(atMost: Self.thresholdFlushTimeout) }
    let archived = await archive.flush()
    littleArktQuit.entriesFlushed()                     // #1128: a clean quit's recovery list goes once they landed
    let sidebar = archived || !archive.holdsBackSidebar ? await autosaver.flush() : false
    await Self.wait(for: favicons, atMost: Self.faviconFlushTimeout)
    let onboardingSaved = await onboarding.value
    let thresholdsSaved = await thresholds.value
    let boostsSaved = await boosts.value
    let recoverySaved = await recoveryPages.flush()
    _ = await tabLists.value                            // #612: not part of the result
    if sidebar { await archive.flush() }                // #1071: last, as one that fails only stays as a duplicate
    return sidebar && archived && onboardingSaved && thresholdsSaved && boostsSaved && recoverySaved
  }

  /// Starts to write what waits for a quiet time.
  private func saveWhatWaits() {
    autosaver.saveNow()
    faviconWriter?.saveNow()
  }

  /// `flush()` for a quit whose main thread never runs again (#298: Chromium's SIGTERM path blocks the main thread
  /// right after the quit-start seam, then exits). The recovery pages first, as they name the entries the quit made
  /// (#1070); then the archive outbox (#213, #1138: as in `flush()`), the sidebar, the archive thresholds (#1069), the
  /// Boosts (#645), the onboarding record (#1136), the tabs' lists (#612) and the archive entries of restored items
  /// (#1071). Each is bounded by its flush timeout while this thread waits; the thresholds, Boosts, the record and the
  /// lists are written side by side and share one (`QuitSaves`). Favicons are skipped (the engine fetches them again).
  func flushBlocking() -> Bool {
    let recoverySaved = recoveryPages.flushBlocking()
    let archived = archive.flushBlocking()
    let sidebar = archived || !archive.holdsBackSidebar ? autosaver.flushBlocking() : false
    // One second for all four: a logout does not wait for long.
    let smallSaved = QuitSaves(thresholds: archiveSettings, boosts: boostSaver, onboarding: onboardingRecords,
                               tabLists: tabHistories).flushBlocking(atMost: Self.thresholdFlushTimeout)
    if sidebar { archive.flushRemovalsBlocking() }      // #1071, last, as in `flush()`
    return archived && sidebar && recoverySaved && smallSaved
  }

  static let faviconFlushTimeout: Duration = .seconds(1)
  static let onboardingFlushTimeout: Duration = .seconds(1)
  static let thresholdFlushTimeout: Duration = .seconds(1)
  static let tabListFlushTimeout: Duration = .seconds(1)

  private static func wait(for task: Task<Void, Never>, atMost timeout: Duration) async {
    await withTaskGroup(of: Void.self) { group in
      group.addTask { await task.value }
      group.addTask { try? await Task.sleep(for: timeout) }
      await group.next()
      group.cancelAll()
    }
  }
}

#if DEBUG
// MARK: - End-to-end data smoke (E6, Debug builds only)

extension AppSession {
  /// `ARKT_SMOKE=import|verify`: waits for the launch backup (so a quick quit cannot race it), imports on the
  /// `import` phase (no summary sheet), prints one line of counts and case names, then quits through
  /// `NSApp.terminate` like the Quit menu item, so the quit takes the real `applicationShouldTerminate` and flush
  /// path.
  fileprivate func runSmoke(_ phase: AppEnvironment.SmokePhase, outcome: OpenOutcome) {
    Task { [weak self] in
      guard let self else { return }
      await self.lastBackup?.value
      var summary: ArcImportSummary?
      if phase == .import {
        summary = await self.performImport()?.summary
      }
      let archive: String
      do {
        archive = String(try await self.archiveStore.items(limit: nil).items.count)
      } catch {
        archive = "failed"
      }
      // The recovery notice is the only toast a launch shows; persistent means the toast is up (decision 4).
      let toast = self.windows.primary?.toasts.current.map { $0.isPersistent ? "persistent" : "timed" } ?? "none"
      let counts = Self.smokeCounts(self.source.sidebar)
      let imported: (added: String, existing: String, archiveAdded: String) = switch (phase, summary) {
      case (.verify, _): ("-", "-", "-")
      case (.import, nil): ("failed", "failed", "failed")
      case (.import, let summary?):
        (String(summary.spaces), String(summary.existingSpaces),
         summary.archiveFailed ? "failed" : summary.archiveImported.map(String.init) ?? "none")
      }
      print([
        "ARKT_SMOKE phase=\(phase.rawValue) outcome=\(Self.caseName(outcome))",
        "spaces=\(counts.spaces) tabs=\(counts.tabs) folders=\(counts.folders) splits=\(counts.splits)",
        "favorites=\(counts.favorites) archive=\(archive)",
        "added=\(imported.added) existing=\(imported.existing) archiveAdded=\(imported.archiveAdded)",
        "toast=\(toast)",
      ].joined(separator: " "))
      fflush(stdout)
      // From the run loop, not from this main-actor job: with `.terminateLater`, `terminate` waits in a nested run
      // loop for the flush Task, which cannot start on the main actor while this job is still running.
      NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
    }
  }

  /// The case name only: the associated values name files.
  private static func caseName(_ outcome: OpenOutcome) -> String {
    switch outcome {
    case .created: "created"
    case .opened: "opened"
    case .restoredFromBackup: "restoredFromBackup"
    case .recreatedEmpty: "recreatedEmpty"
    }
  }

  /// Every node by kind (Favorites included, like the import check's totals); `favorites` counts the top-level
  /// Favorites.
  private static func smokeCounts(_ sidebar: SidebarModel.Sidebar)
    -> (spaces: Int, tabs: Int, folders: Int, splits: Int, favorites: Int) {
    var counts = (spaces: sidebar.spaceOrder.count, tabs: 0, folders: 0, splits: 0, favorites: 0)
    for node in sidebar.nodes.values {
      switch node.kind {
      case .tab: counts.tabs += 1
      case .folder: counts.folders += 1
      case .split: counts.splits += 1
      }
      if case .favorites = node.parent { counts.favorites += 1 }
    }
    return counts
  }
}
#endif

// MARK: - Settings

extension AppSession: AppSettingsObserver {
  /// A Settings change reaches every browser window at once (the Toolbar has its own observer).
  func appSettingsDidChange(_ settings: AppSettings) {
    for window in windows.controllers {
      window.tabNavigationSettings = settings.tabNavigation
      window.sitePreviewSettingsDidChange()                       // #650
    }
    windows.applyKeyHolds(settings)                   // #561: Settings > Shortcuts > Hold a key
    syncLittleArktHotKey()                            // #354: the Links switch turns the system-wide hotkey on
    crashCapture.settingsDidChange()                  // #129: the Privacy switch gates what is kept
    engine.preferences?.setPageColorScheme(settings.websiteColorScheme)   // #628
  }
}
