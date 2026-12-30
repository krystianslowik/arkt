import AppKit
import ArcImport
import CoreBridge
import EngineAPI
import OSLog
import Persistence
import ShellUI

/// Composition root for both engines (week-3 plan, W3-7 part C): opens the data folder, builds the session and its
/// windows, answers the engine's window requests, and runs the two quit seams. FakeEngine: `AppDelegate` drives it.
/// Chromium: the composition's `ChromiumEmbedderDelegate` conformance (`App/Engine/`, Engine configuration only)
/// drives it from the embedder's seams.
@MainActor
final class AppComposition {
  /// The user chose Quit after a failed launch.
  struct LaunchCancelled: Error {}

  /// The open data and windows; nil until `start` finished.
  private(set) var session: AppSession?
  /// The main menu's app-level target.
  let commands = AppCommands()
  /// Shared by Settings and each installed menu; the catalog comes from an untouched menu with every command, as the
  /// engine that decides about some (`hasDeveloperCommands`) may start later.
  private lazy var shortcutEditor = ShortcutEditorModel(
    catalog: ShortcutCatalog.definitions(from: MainMenu.make(commands: commands, hasDeveloperCommands: true,
                                                                 hasUpdates: true).menu),
    defaults: AppEnvironment.userDefaults)

  private let launchLinks = LaunchLinks()

  /// The Dock menu of both builds (#356, #658), with the Little Arkt windows of now.
  func dockMenu() -> NSMenu {
    MainMenu.dockMenu(commands: commands, littleArkts: session?.windows.littleArktMenus)
  }

  /// The engine has View > Developer's site commands (#630). Known once it started, before or after the first install.
  private var hasDeveloperCommands = false
  private var isMenuInstalled = false

  func installMenu() {
    isMenuInstalled = true
    MainMenu.install(commands: commands, shortcutEditor: shortcutEditor, hasDeveloperCommands: hasDeveloperCommands,
                     hasUpdates: AppUpdates.isOffered)
  }
  /// How the app quits once everything is asked: `NSApp.terminate` in both builds, in the Engine build through
  /// `QuitRunner` (`ChromiumShell`). There `terminate:` is Chromium's `BrowserCrApplication`, which takes Chromium's
  /// quit path (the quit seams run as for the Quit item, week-3 results W3-8 run B).
  private let carryOutQuit: Quit
  /// The second argument hears once whether the quit began or will not come any more.
  typealias Quit = @MainActor (QuitReason, @escaping @MainActor (QuitRunner.Outcome) -> Void) -> Void

  func quit(_ reason: QuitReason, done: @escaping @MainActor (QuitRunner.Outcome) -> Void = { _ in }) {
    carryOutQuit(reason, done)
  }

  /// The downloads Arkt asks about before a quit (#928); 0 where the engine asks about them itself.
  private let runningDownloads: @MainActor (AppSession) -> Int

  /// The one question before a quit (#928), of both builds: here for the Engine build's Quit item (#560), in
  /// `AppDelegate` for the development build.
  let quitWarning = QuitWarningGate()
  private static let quitLog = Logger(subsystem: "dev.arkt.shell", category: "quit")

  /// What a quit is decided by now. Before the session exists (the launch load) nothing is asked.
  func quitFacts(isSystem: Bool = false) -> QuitWarningGate.Facts {
    guard let session else { return .init(isSystem: isSystem) }
    return .init(warns: session.settings.warnsBeforeQuitting, hasUnsaved: session.hasUnsavedChanges,
                 isSystem: isSystem, downloads: { [runningDownloads] in runningDownloads(session) },
                 windowIsOpen: { session.windows.hasOpenWindow(others: NSApp.windows) })
  }

  /// The Engine build's Quit item: with something to ask, the alert runs on the next turn (not inside the menu's key
  /// equivalent) and only Quit calls `quit`; else `quit` runs at once.
  func requestQuit() {
    let facts = quitFacts()
    // The session tells a quit during the launch load apart, which asks nothing.
    let hasSession = session != nil
    Self.quitLog.info("quit requested warns=\(facts.warns, privacy: .public) session=\(hasSession, privacy: .public)")
    quitWarning.requestQuit(facts, save: { done in
      saveBeforeQuit(then: done)
    }, ask: { [weak self, quitWarning] question, reply in
      RunLoop.main.perform(inModes: [.common]) {
        MainActor.assumeIsolated {
          // A quit from elsewhere (Dock, logout) may have started during the save: nothing left to ask.
          let quits = self?.session?.isTerminating != true && quitWarning.show(question)
          if !quits { self?.session?.quitDeclined() }
          reply(quits)
        }
      }
    }, terminate: { [weak self] reason in
      // Then Chromium asked something itself and did not start the quit (#1128), or the quit was given up. Not before:
      // a logout's quit may have to wait for a panel, and still needs what the save prepared.
      self?.quit(reason) { _ in self?.session?.quitDeclined() }
    })
  }

  /// Restart in the update banner (#722) counts as the one open question, and asks about unsaved changes too (#928).
  private func connectRestart(to session: AppSession) {
    let isQuitAsking = { @MainActor [quitWarning] in quitWarning.isAsking || quitWarning.isQuitWaiting() }
    let incognitoClose = session.windows.incognitoClose                                               // #557
    incognitoClose.isQuitAsking = isQuitAsking
    quitWarning.withdrawCloseQuestion = { [weak incognitoClose] in incognitoClose?.withdraw() }
    guard let banner = session.windows.sidebarBanner else { return }
    quitWarning.restart = banner
    banner.isQuitAsking = isQuitAsking
    banner.hasUnsavedChanges = { [weak session] in session?.hasUnsavedChanges ?? false }
    banner.saveBeforeRestart = { [weak self] done in self?.saveBeforeQuit(then: done) }
    banner.onRestartDeclined = { [weak session] in session?.quitDeclined() }
    session.updates?.quit = { [weak self] done in self?.quitToRestart(done: done) }                   // #126
  }

  /// The quit of a restart the user confirmed, for the updater (#126): the restart question was the one question. When
  /// `done` hears `.dropped`, or Arkt still runs after `.terminated`, the restart is off.
  func quitToRestart(done: @escaping @MainActor (QuitRunner.Outcome) -> Void) {
    quitWarning.quitToRestart(carryOutQuit, takeBack: { [weak self] in self?.session?.quitDeclined() }, done: done)
  }

  /// Tries to save before a quit is decided; `done` hears from a run-loop callout, where an alert may run, whether
  /// changes are still unsaved.
  func saveBeforeQuit(then done: @escaping @MainActor (Bool) -> Void) {
    Task { @MainActor [session] in
      let isUnsaved = await session?.savingFailsBeforeQuit() ?? false
      RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { done(isUnsaved) } }
    }
  }

  init(runningDownloads: @escaping @MainActor (AppSession) -> Int = { $0.windows.runningDownloadCount },
       quit: @escaping Quit = { _, done in
         NSApp.terminate(nil)
         done(.terminated)
       }) {
    self.runningDownloads = runningDownloads
    carryOutQuit = quit
    commands.composition = self
  }

  // MARK: - Start

  /// Opens the data folder and builds the session; all disk work runs in `@concurrent` functions and the main actor
  /// only awaits. The window is built after the load (milliseconds), so the sidebar never flashes empty. A failure
  /// asks the user (no database is created or autosaved meanwhile, decision 4): Try Again starts over, Quit throws
  /// `LaunchCancelled`.
  ///
  /// `hostLookup` pairs the engine's own windows with the windows built for them; `defersWindows` leaves the launch
  /// window to `finishLaunch(opensWindow:)` (Chromium, after `embedderReady`).
  func start(engine: any EngineClient, hostLookup: ShellWindowSet.HostLookup? = nil,
             defersWindows: Bool = false) async throws {
    // The copies of an import that a crash cut short hold history, cookies and logins.
    Task.detached(priority: .utility) {
      ArcProfileSnapshot.sweepStale(scratchParent: AppEnvironment.scratchDirectory)
    }
    let updates = AppUpdates.make()                   // #126
    while true {
      do {
        let location = try await AppEnvironment.databaseLocation()
        let state = try await ArktLaunch.openAndLoad(location, now: .now)
        let recoveryPages = try await SettingsStore(database: state.database).loadRecoveryPages(at: .now)
        let boosts = await BoostSaver.load(from: BoostStore(database: state.database))    // #645: before a page loads
        let favicons = await AppEnvironment.faviconStore(in: location)
        // #612. An engine that restores no lists must not leave older ones on disk, where no deletion reaches them.
        let tabHistory = engine.restoresTabHistory ? await TabHistoryStore.open(in: location) : nil
        if !engine.restoresTabHistory { await TabHistoryStore.remove(in: location) }
        await state.database.finishUpdate()           // nothing below stops the start, so its notice will show
        let session = AppSession(state: state, recoveryState: recoveryPages, location: location, engine: engine,
                                 tabHistory: tabHistory,
                                 faviconStore: favicons, shortcutEditor: shortcutEditor, boosts: boosts,
                                 updates: updates, hostLookup: hostLookup)
        self.session = session
        connectRestart(to: session)
        if engine.developerCommands != nil, !hasDeveloperCommands {
          hasDeveloperCommands = true
          if isMenuInstalled { installMenu() }
        }
        // The first run's record decides whether the launch window opens on it; loaded before the window exists.
        session.onboardingRecord = (try? await session.settingsStore.load(OnboardingRecord.self)) ?? .defaultValue
        session.start(outcome: state.outcome, links: launchLinks.takeForLaunch(), defersWindows: defersWindows)
        return
      } catch {
        guard await Self.askAfterLaunchFailure(error) else { throw LaunchCancelled() }
      }
    }
  }

  /// The launch window and auto-archive when `start` deferred them.
  func finishLaunch(opensWindow: Bool) { session?.finishLaunch(opensWindow: opensWindow) }

  /// The launch-failure alert; true for Try Again. Shown from a run-loop callout, never from inside this main-actor
  /// job: a modal session there would starve the main actor (week-3 W3-0a), and the engine forbids nested loops in
  /// its callbacks.
  private static func askAfterLaunchFailure(_ error: any Error) async -> Bool {
    AppSession.log.error("launch failed \(String(describing: type(of: error)), privacy: .public)")
    // Resolved off the main actor, before the alert: Show Data Folder never waits on disk.
    let folder = try? await AppEnvironment.databaseLocation().directory
    let text = LaunchFailureText(error, dataFolder: folder)
    return await withCheckedContinuation { (answer: CheckedContinuation<Bool, Never>) in
      RunLoop.main.perform(inModes: [.common]) {
        MainActor.assumeIsolated { answer.resume(returning: text.runAlert()) }
      }
    }
  }

  // MARK: - Windows

  /// The engine's host provider: a window for the engine's own request (`ShellWindowSet.host(for:)`). The engine
  /// queues its requests until the session exists (Decision 2), so `start` has finished by now.
  func host(for request: EngineWindowRequest) -> any EngineWindowHosting {
    guard let session else {
      preconditionFailure("AppComposition: a window request before the session exists (the engine queues them)")
    }
    return session.windows.host(for: request)
  }

  /// A link or file from another app (FakeEngine). One that arrives before the launch window waits for it (#1040): not
  /// only until `session` is set, or it would open a window of its own next to the launch window.
  func openFromOtherApp(_ urls: [URL]) {
    launchLinks.receive(urls) { session?.openFromOtherApp($0) }
  }

  /// FakeEngine's Dock reopen (#241).
  func reopenWindow() { session?.reopenWindow() }

  // MARK: - Quit

  /// True while something is unsaved (sidebar, archive outbox, favicons).
  var needsFlush: Bool { session?.needsFlush ?? false }

  /// Quit started: stop auto-archive and stamp the visible tabs (decision 10), while the windows still exist.
  func prepareForTermination() {
    session?.updates?.quitBegan()                     // #126
    session?.prepareForTermination()
  }

  /// Finalize recovery only once quit can no longer be cancelled.
  func finishSessionRecovery(cleanQuit: Bool) { session?.finishSessionRecovery(cleanQuit: cleanQuit) }

  /// The Mac logs out or shuts down: a restart that waits is none any more, whatever quit comes next.
  func systemQuits() {
    session?.updates?.quitCancelled()                 // #126
  }

  /// The user declined before the quit started.
  func quitDeclined() { session?.quitDeclined() }

  /// The quit was cancelled: auto-archive runs again.
  func terminationCancelled() {
    session?.updates?.quitCancelled()                 // #126
    session?.terminationCancelled()
  }

  /// Writes what is pending, bounded by the flush timeouts; true when everything was written.
  func flush() async -> Bool { await session?.flush() ?? true }

  /// Writes the pending sidebar and archive outbox while the calling (main) thread waits, bounded by the flush
  /// timeouts (#298: the engine's SIGTERM path never runs a main-actor job after quit start).
  func flushBlocking() -> Bool { session?.flushBlocking() ?? true }
}

extension LaunchFailureText {
  fileprivate init(_ error: any Error, dataFolder: URL?) {
    let isNewerSchema = if case ArktDatabaseError.newerSchema = error { true } else { false }
    self.init(isNewerSchema: isNewerSchema, errorCode: "\(type(of: error)) \((error as NSError).code)",
              dataFolder: dataFolder)
  }
}
