import ArcImport
import CoreBridge
import EngineAPI
import Foundation
import Persistence
import ShellUI

/// Where Arkt keeps its data, where Arc's data would be and which defaults hold app settings. Debug, Profile
/// (`ARKT_SMOKE_BUILD`) and Engine (`ARKT_TEST_SWITCHES`, development only) builds accept overrides
/// (`EnvironmentOverrides`) so development, smoke and UI test runs never touch the real folders or defaults. Release and
/// Distribution define none of these conditions, so they compile every override out (DistributionConfigurationTests).
enum AppEnvironment {
  /// Arkt's data folder. `@concurrent`: `applicationSupport()` may create the folder, and the main thread never
  /// waits on disk.
  @concurrent
  static func databaseLocation() async throws -> DatabaseLocation {
    #if DEBUG || ARKT_SMOKE_BUILD || ARKT_TEST_SWITCHES
    if let path = ProcessInfo.processInfo.environment["ARKT_DATA_DIR"] {
      return DatabaseLocation(directory: URL(fileURLWithPath: path, isDirectory: true))
    }
    #endif
    return try .applicationSupport()
  }

  /// `<data folder>/Favicons` (decision 8). `@concurrent`: the store resolves symlinks on the disk. nil only if the
  /// folder were inside Arc's (never for Arkt's own data folder); favicons are then not persisted.
  @concurrent
  static func faviconStore(in location: DatabaseLocation) async -> FaviconStore? {
    try? FaviconStore(directory: location.directory.appendingPathComponent("Favicons", isDirectory: true))
  }

  /// Where captures are saved (#646): `Pictures/Captures`; inside the data folder for a run that has its own.
  static func captureDirectory(in location: DatabaseLocation) -> URL {
    #if DEBUG || ARKT_SMOKE_BUILD || ARKT_TEST_SWITCHES
    if ProcessInfo.processInfo.environment["ARKT_DATA_DIR"] != nil {
      return location.directory.appendingPathComponent("Captures", isDirectory: true)
    }
    #endif
    let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
      ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures", isDirectory: true)
    return pictures.appendingPathComponent("Captures", isDirectory: true)
  }

  /// Arc's data folder; read only after the user asks for an import. Debug and Profile builds may point it at a
  /// fixture copy.
  static var arcDirectory: URL {
    #if DEBUG || ARKT_SMOKE_BUILD || ARKT_TEST_SWITCHES
    if let path = ProcessInfo.processInfo.environment["ARKT_ARC_DIR"] {
      return URL(fileURLWithPath: path, isDirectory: true)
    }
    #endif
    return FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Application Support/Arc", isDirectory: true)
  }

  /// The folder with the other browsers' data (#654). A build that takes overrides looks only where
  /// `ARKT_BROWSERS_DIR` says, and finds no browser without it: a test or development run never reads a real one.
  static var otherBrowsersDirectory: URL? {
    #if DEBUG || ARKT_SMOKE_BUILD || ARKT_TEST_SWITCHES
    return overrides.browsersDirectory
    #else
    return BrowserFinder.defaultRoot()
    #endif
  }

  /// Where an import keeps its copies, and where a launch looks for those of an import that was cut short. A UI test
  /// names its own folder, because its sandboxed runner has another temporary folder than the app.
  static var scratchDirectory: URL {
    #if DEBUG
    if let path = ProcessInfo.processInfo.environment["ARKT_SCRATCH_DIR"], !path.isEmpty {
      return URL(fileURLWithPath: path, isDirectory: true)
    }
    #endif
    return FileManager.default.temporaryDirectory
  }

  /// The defaults that hold app-level settings (the Toolbar). Debug and Profile builds use the
  /// `ARKT_DEFAULTS_SUITE` suite when it is set, so a test run never writes the real defaults; a suite name that
  /// would resolve to the real defaults stops the app instead of falling back to them.
  static var userDefaults: UserDefaults {
    #if DEBUG || ARKT_SMOKE_BUILD || ARKT_TEST_SWITCHES
    if let suite = overrides.defaultsSuiteName {
      guard EnvironmentOverrides.isUsableSuiteName(suite, bundleIdentifier: Bundle.main.bundleIdentifier),
            let defaults = UserDefaults(suiteName: suite) else {
        preconditionFailure("unusable \(EnvironmentOverrides.defaultsSuiteKey)")
      }
      return defaults
    }
    #endif
    return .standard
  }

  /// Copies the settings of the old bundle id `dev.arkt.ArktShell` into the standard defaults once (#128). Called first
  /// thing in `main.swift`, before the delegate, the engine or any settings object reads a default. A run with an
  /// `ARKT_DEFAULTS_SUITE` override never touches the real defaults, so it skips this.
  static func migrateLegacyDefaults() {
    #if DEBUG || ARKT_SMOKE_BUILD || ARKT_TEST_SWITCHES
    if overrides.defaultsSuiteName != nil { return }
    #endif
    guard let bundle = Bundle.main.bundleIdentifier, bundle != LegacyDefaultsMigration.legacyBundleID else { return }
    LegacyDefaultsMigration.forThisApp(bundleIdentifier: bundle).runIfNeeded()
  }

  /// The sidebar autosave debounce. Debug and Profile builds take `ARKT_AUTOSAVE_DELAY_MS` (0 to 600000), so a test
  /// can quit inside the debounce deterministically.
  static var autosaveDelay: Duration {
    #if DEBUG || ARKT_SMOKE_BUILD || ARKT_TEST_SWITCHES
    if let delay = overrides.autosaveDelay { return delay }
    #endif
    return SidebarAutosaver.defaultDelay
  }

  /// The page a launch with nothing to show opens (#809); nil: none. Debug, Profile and Engine builds leave it out of
  /// test runs (`EnvironmentOverrides.homepage`).
  static var homepage: URL? {
    #if DEBUG || ARKT_SMOKE_BUILD || ARKT_TEST_SWITCHES
    return overrides.homepage(standard: DefaultHomepage.url)
    #else
    return DefaultHomepage.url
    #endif
  }

  /// The sidebar banner's notice source (#648). The updater (#126) replaces it; until then it is empty, except in a
  /// Debug build asked for a sample notice. Choosing a notice's action withdraws it.
  @MainActor
  static func sidebarNoticeSource() -> any SidebarNoticeSource {
    let source = ManualSidebarNoticeSource()
    #if DEBUG
    source.notices = sampleSidebarNotices
    #endif
    source.onPerform = { [weak source] notice in source?.notices.removeAll { $0 == notice } }
    return source
  }

  #if DEBUG || ARKT_SMOKE_BUILD || ARKT_TEST_SWITCHES
  private static var overrides: EnvironmentOverrides {
    EnvironmentOverrides(environment: ProcessInfo.processInfo.environment)
  }
  #endif

  #if DEBUG
  /// Strict UI-test mode (`ARKT_UITEST=1`, Debug builds only).
  static var isUITest: Bool { overrides.isUITest }

  /// The overrides strict UI-test mode needs that are missing; the app exits before any disk access when this is not
  /// empty. Key names only.
  static func missingUITestOverrides() -> [String] {
    overrides.missingUITestOverrides(bundleIdentifier: Bundle.main.bundleIdentifier)
  }

  /// The sample sidebar notices `ARKT_SIDEBAR_NOTICE` asks for (#648); empty when unset.
  static var sampleSidebarNotices: [ShellUI.SidebarNotice] {
    switch overrides.sidebarNotice {
    case .update?: [.update(version: "0.0.0-sample")]
    case .announcement?:
      [.announcement(id: "sample",
                     title: "Archived tabs can now be searched by what was on the page, not only the title",
                     body: "Open the Archive and type a few words you remember. Tabs archived from today on are "
                       + "searchable right away.",
                     actionTitle: "Got It")]
    case nil: []
    }
  }

  /// The end-to-end data smoke phase (E6, Debug builds only), from `ARKT_SMOKE`. Separate from the scripted UI smoke
  /// (`-ArktSmoke YES`), which never opens the database.
  static var smokePhase: SmokePhase? {
    ProcessInfo.processInfo.environment["ARKT_SMOKE"].flatMap(SmokePhase.init(rawValue:))
  }

  enum SmokePhase: String {
    /// Imports from `arcDirectory` without the summary sheet, prints the counts and quits.
    case `import`
    /// Prints the counts and quits.
    case verify
  }
  #endif
}
