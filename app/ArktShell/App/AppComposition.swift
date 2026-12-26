import AppKit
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
    catalog: ShortcutCatalog.definitions(from: MainMenu.make(commands: commands, hasDeveloperCommands: true).menu),
    defaults: AppEnvironment.userDefaults)

  private let launchLinks = LaunchLinks()

  /// The engine has View > Developer's site commands (#630). Known once it started, before or after the first install.
  private var hasDeveloperCommands = false
  private var isMenuInstalled = false

  func installMenu() {
    isMenuInstalled = true
    MainMenu.install(commands: commands, shortcutEditor: shortcutEditor, hasDeveloperCommands: hasDeveloperCommands)
  }
  /// How the app quits: `NSApp.terminate` in both builds. In the Engine build `NSApp` is Chromium's
  /// `BrowserCrApplication`, whose `terminate:` takes Chromium's quit path (the quit seams run as for the Quit item,
  /// week-3 results W3-8 run B); the facade has no `chrome::AttemptExit()` call of its own.
  let quit: @MainActor () -> Void

  /// "Warn before quitting" for the Engine build's Quit item (#560); the development build's lives in `AppDelegate`.
  private let quitWarning = QuitWarningGate()
  private static let quitLog = Logger(subsystem: "dev.arkt.shell", category: "quit")

  /// The Engine build's Quit item: with the setting on, or with changes that cannot be saved (#1069), the alert runs
  /// on the next turn (not inside the menu's key equivalent) and only Quit calls `quit`; else `quit` runs at once.
  func requestQuit() {
    let warns = session?.settings.warnsBeforeQuitting ?? false
    // A Cmd-Q before the session exists (the launch load) quits without asking; logged to tell such a quit apart.
    Self.quitLog.info("quit requested warns=\(warns, privacy: .public) session=\(self.session != nil, privacy: .public)")
    quitWarning.requestQuit(warns: warns, hasUnsaved: session?.hasUnsavedChanges ?? false, save: { done in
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
    }, terminate: { [weak self, quit] in
      quit()
      self?.session?.quitDeclined()   // Chromium asked something itself and did not start the quit (#1128)
    })
  }

  /// Tries to save before a quit is decided; `done` hears from a run-loop callout, where an alert may run, whether
  /// changes are still unsaved.
  func saveBeforeQuit(then done: @escaping @MainActor (Bool) -> Void) {
    Task { @MainActor [session] in
      let isUnsaved = await session?.savingFailsBeforeQuit() ?? false
      RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { done(isUnsaved) } }
    }
  }

  init(quit: @escaping @MainActor () -> Void = { NSApp.terminate(nil) }) {
    self.quit = quit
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
    while true {
      do {
        let location = try await AppEnvironment.databaseLocation()
        let state = try await ArktLaunch.openAndLoad(location, now: .now)
        let recoveryPages = try await SettingsStore(database: state.database).loadRecoveryPages(at: .now)
        let favicons = await AppEnvironment.faviconStore(in: location)
        let session = AppSession(state: state, recoveryState: recoveryPages, location: location, engine: engine,
                                 faviconStore: favicons, shortcutEditor: shortcutEditor, hostLookup: hostLookup)
        self.session = session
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
  func prepareForTermination() { session?.prepareForTermination() }

  /// Finalize recovery only once quit can no longer be cancelled.
  func finishSessionRecovery(cleanQuit: Bool) { session?.finishSessionRecovery(cleanQuit: cleanQuit) }

  /// The user declined before the quit started.
  func quitDeclined() { session?.quitDeclined() }

  /// The quit was cancelled: auto-archive runs again.
  func terminationCancelled() { session?.terminationCancelled() }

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
