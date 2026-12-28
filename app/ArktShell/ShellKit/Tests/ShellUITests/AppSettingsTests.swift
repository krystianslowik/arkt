import EngineAPI
import Foundation
import Testing
@testable import ShellUI

/// The app-level settings store behind the Settings window (#307): defaults, persistence through a defaults suite
/// (the app passes the `ARKT_DEFAULTS_SUITE` one), observers, and the keys existing users already have.
@MainActor
struct AppSettingsTests {
  /// A fresh suite per test, removed afterwards; never the real defaults.
  private final class Suite {
    let name = "dev.arkt.tests.settings.\(UUID().uuidString)"
    let defaults: UserDefaults
    init() throws { defaults = try #require(UserDefaults(suiteName: name)) }
    deinit { UserDefaults().removePersistentDomain(forName: name) }
  }

  private final class Recorder: AppSettingsObserver {
    var count = 0
    func appSettingsDidChange(_ settings: AppSettings) { count += 1 }
  }

  @Test func defaultsWhenNothingIsStored() throws {
    let suite = try Suite()
    let settings = AppSettings(defaults: suite.defaults)
    #expect(settings.tabNavigation == TabNavigationSettings())
    #expect(settings.tabNavigation.countsFavorites)
    #expect(!settings.tabNavigation.ninthOpensNinth)
    #expect(settings.peekLinks == PeekLinkSettings())
    #expect(settings.lastPane == .general)
    #expect(!settings.toolbar.isVisible)
    #expect(settings.toolbar.showsFullURL)
    #expect(!settings.warnsBeforeQuitting)
    #expect(settings.playsReorderHaptics)
    #expect(settings.websiteColorScheme == .automatic)
  }

  /// Websites use (#628): kept by name, told once, and a value this version does not know reads as Automatic.
  @Test func websiteColorSchemePersistsAndNotifiesOnce() throws {
    let suite = try Suite()
    let settings = AppSettings(defaults: suite.defaults)
    let recorder = Recorder()
    settings.addObserver(recorder)
    settings.websiteColorScheme = .automatic
    #expect(recorder.count == 0)
    settings.websiteColorScheme = .dark
    #expect(recorder.count == 1)
    #expect(suite.defaults.string(forKey: AppSettings.Key.websiteColorScheme) == "dark")
    #expect(AppSettings(defaults: suite.defaults).websiteColorScheme == .dark)
    suite.defaults.set("sepia", forKey: AppSettings.Key.websiteColorScheme)
    #expect(settings.websiteColorScheme == .automatic)
  }

  /// Arc's key names: Count Favorites is stored inverted (`excludeFavoritesInSwitchToNthTab`).
  @Test func persistsUnderArcsKeysAndReadsBack() throws {
    let suite = try Suite()
    let settings = AppSettings(defaults: suite.defaults)
    settings.tabNavigation.countsFavorites = false
    settings.tabNavigation.ninthOpensNinth = true
    settings.peekLinks.opensCrossSiteLinks = false
    settings.lastPane = .shortcuts

    #expect(suite.defaults.object(forKey: "excludeFavoritesInSwitchToNthTab") as? Bool == true)
    #expect(suite.defaults.object(forKey: "switchToNinthSidebarItemEnabled") as? Bool == true)
    #expect(suite.defaults.object(forKey: PeekLinkSettings.crossSiteKey) as? Bool == false)
    #expect(suite.defaults.string(forKey: "settingsLastPane") == "shortcuts")
    settings.playsReorderHaptics = false
    #expect(suite.defaults.object(forKey: "tabReorderingHapticsDisabled") as? Bool == true)
    #expect(!AppSettings(defaults: suite.defaults).playsReorderHaptics)

    let reread = AppSettings(defaults: suite.defaults)
    #expect(!reread.tabNavigation.countsFavorites)
    #expect(reread.tabNavigation.ninthOpensNinth)
    #expect(!reread.peekLinks.opensCrossSiteLinks)
    #expect(reread.peekLinks.opensShiftClickedLinks)
    #expect(reread.lastPane == .shortcuts)
  }

  /// Site previews are on for a new user and for one who never touched the switches; a saved "off" stays off (#650).
  @Test func sitePreviewsAreOnUntilSomeoneTurnsThemOff() throws {
    let suite = try Suite()
    let settings = AppSettings(defaults: suite.defaults)
    #expect(settings.showsSitePreviews(.mail) && settings.showsSitePreviews(.calendar))
    #expect(suite.defaults.object(forKey: "gmailPreviewEnabled") == nil, "reading writes nothing")
    settings.setShowsSitePreviews(false, .mail)
    let reread = AppSettings(defaults: suite.defaults)
    #expect(!reread.showsSitePreviews(.mail))
    #expect(reread.showsSitePreviews(.calendar), "each kind has its own switch")
    suite.defaults.set(false, forKey: "calendarPreviewEnabled")       // saved by a version that had it off
    #expect(!AppSettings(defaults: suite.defaults).showsSitePreviews(.calendar))
  }

  /// The Toolbar keys are unchanged, so existing users keep their values.
  @Test func toolbarKeysAreUnchanged() throws {
    let suite = try Suite()
    suite.defaults.set(true, forKey: "topBarURLEnabled")
    suite.defaults.set(false, forKey: "toolbarShowFullURLsEnabledPreference")
    let settings = AppSettings(defaults: suite.defaults)
    #expect(settings.toolbar.isVisible)
    #expect(!settings.toolbar.showsFullURL)
    settings.toolbar.isVisible = false
    #expect(suite.defaults.object(forKey: "topBarURLEnabled") as? Bool == false)
  }

  /// A shared `ToolbarSetting` passed in is the one every window observes.
  @Test func adoptsTheSharedToolbarSetting() throws {
    let suite = try Suite()
    let toolbar = ToolbarSetting(defaults: suite.defaults)
    let settings = AppSettings(defaults: suite.defaults, toolbar: toolbar)
    #expect(settings.toolbar === toolbar)
  }

  /// The window position lives in the suite too, not in AppKit's frame autosave (the standard defaults).
  @Test func windowPositionRoundTrips() throws {
    let suite = try Suite()
    let settings = AppSettings(defaults: suite.defaults)
    #expect(settings.windowTopLeft == nil)
    settings.windowTopLeft = CGPoint(x: 120, y: 840)
    #expect(AppSettings(defaults: suite.defaults).windowTopLeft == CGPoint(x: 120, y: 840))
    settings.windowTopLeft = nil
    #expect(AppSettings(defaults: suite.defaults).windowTopLeft == nil)
  }

  @Test func unknownStoredPaneFallsBackToGeneral() throws {
    let suite = try Suite()
    suite.defaults.set("account", forKey: "settingsLastPane")
    #expect(AppSettings(defaults: suite.defaults).lastPane == .general)
  }

  @Test func observersHearEachChangeOnce() throws {
    let suite = try Suite()
    let settings = AppSettings(defaults: suite.defaults)
    let recorder = Recorder()
    settings.addObserver(recorder)
    settings.addObserver(recorder)                       // added twice, told once

    settings.tabNavigation.countsFavorites = false
    #expect(recorder.count == 1)
    settings.tabNavigation.countsFavorites = false      // unchanged: no notification
    #expect(recorder.count == 1)
    settings.peekLinks.opensShiftClickedLinks = false
    #expect(recorder.count == 2)
    settings.lastPane = .advanced                        // window state, not a setting other windows apply
    #expect(recorder.count == 2)
  }

  @Test func observersAreHeldWeakly() throws {
    let suite = try Suite()
    let settings = AppSettings(defaults: suite.defaults)
    var recorder: Recorder? = Recorder()
    weak var weakRecorder = recorder
    settings.addObserver(try #require(recorder))
    recorder = nil
    #expect(weakRecorder == nil)
    settings.tabNavigation.ninthOpensNinth = true        // no crash, nothing to tell
  }

  @Test func ephemeralNeverWritesDefaults() throws {
    let settings = AppSettings.ephemeral()
    settings.tabNavigation.countsFavorites = false
    #expect(!settings.tabNavigation.countsFavorites, "kept in memory")
    #expect(UserDefaults.standard.object(forKey: "settingsEphemeralProbe") == nil)
  }

  // MARK: Reset all settings (#617)

  private final class ToolbarRecorder: ToolbarSettingObserver {
    var count = 0
    func toolbarSettingDidChange(_ setting: ToolbarSetting) { count += 1 }
  }

  /// Every preference a pane edits, set away from its default.
  private func changeEveryPreference(_ settings: AppSettings) {
    settings.tabNavigation.countsFavorites = false
    settings.tabNavigation.ninthOpensNinth = true
    settings.peekLinks.opensCrossSiteLinks = false
    settings.peekLinks.opensShiftClickedLinks = false
    settings.opensLittleArktWithHotKey = true
    settings.opensLittleArktOnOptionCommandClick = false
    settings.warnsBeforeQuitting = true
    settings.opensCommandBarOnCommandHold = true
    settings.searchesMenusOnControlHold = true
    settings.capturesOnHeldDrag = true
    settings.sendsCrashReports = true
    settings.playsReorderHaptics = false
    for kind in SitePreviewKind.allCases { settings.setShowsSitePreviews(false, kind) }
    settings.websiteColorScheme = .dark
    settings.downloadLocation = DownloadLocationSetting(
      asksWhereToSave: true, folder: URL(filePath: "/Volumes/Media/", directoryHint: .isDirectory))
    settings.toolbar.isVisible = true
    settings.toolbar.showsFullURL = false
  }

  @Test func resetReturnsEveryPreferenceToItsDefault() throws {
    let suite = try Suite()
    let settings = AppSettings(defaults: suite.defaults)
    changeEveryPreference(settings)

    settings.resetToDefaults()

    #expect(settings.tabNavigation == TabNavigationSettings())
    #expect(settings.peekLinks == PeekLinkSettings())
    #expect(!settings.opensLittleArktWithHotKey)
    #expect(settings.opensLittleArktOnOptionCommandClick)
    #expect(!settings.warnsBeforeQuitting)
    #expect(!settings.opensCommandBarOnCommandHold && !settings.searchesMenusOnControlHold)
    #expect(!settings.capturesOnHeldDrag)
    #expect(!settings.sendsCrashReports)
    #expect(settings.playsReorderHaptics)
    #expect(SitePreviewKind.allCases.allSatisfy(settings.showsSitePreviews))
    #expect(settings.websiteColorScheme == .automatic)
    #expect(settings.downloadLocation == DownloadLocationSetting())
    #expect(!settings.toolbar.isVisible)
    #expect(settings.toolbar.showsFullURL)
    for key in AppSettings.Key.preferences {
      #expect(suite.defaults.object(forKey: key) == nil, "\(key) is removed, so a later default applies")
    }
    let reread = AppSettings(defaults: suite.defaults)
    #expect(reread.tabNavigation == TabNavigationSettings())
    #expect(!reread.toolbar.isVisible)
    #expect(reread.toolbar.showsFullURL)
  }

  /// The list names exactly the preference keys the store writes, the Toolbar's and the Peek switches' included.
  @Test func thePreferenceListIsEveryPreferenceKey() throws {
    let suite = try Suite()
    let settings = AppSettings(defaults: suite.defaults)
    changeEveryPreference(settings)
    let written = Set(suite.defaults.persistentDomain(forName: suite.name)?.keys.map { $0 } ?? [])
    #expect(written == Set(AppSettings.Key.preferences))
  }

  /// Reset touches only the preferences: window state, the one-time crash ask and every other key in the suite (the
  /// window sessions that hold the tabs, the command bar's notice) stay.
  @Test func resetKeepsEverythingThatIsNotAPreference() throws {
    let suite = try Suite()
    let settings = AppSettings(defaults: suite.defaults)
    changeEveryPreference(settings)
    settings.lastPane = .advanced
    settings.windowTopLeft = CGPoint(x: 40, y: 900)
    settings.libraryLastSection = .history
    settings.crashReportAskAnswered = true
    suite.defaults.set(Data([1, 2, 3]), forKey: "windowSessions")
    suite.defaults.set(false, forKey: CommandBarSettings.searchSuggestionsDefaultsKey)

    settings.resetToDefaults()

    #expect(settings.lastPane == .advanced)
    #expect(settings.windowTopLeft == CGPoint(x: 40, y: 900))
    #expect(settings.libraryLastSection == .history)
    #expect(settings.crashReportAskAnswered)
    #expect(suite.defaults.data(forKey: "windowSessions") == Data([1, 2, 3]))
    #expect(suite.defaults.object(forKey: CommandBarSettings.searchSuggestionsDefaultsKey) as? Bool == false)
  }

  /// One notification for the whole reset, and the Toolbar's own observers hear its change.
  @Test func resetNotifiesOnceAndTellsTheToolbarObservers() throws {
    let suite = try Suite()
    let settings = AppSettings(defaults: suite.defaults)
    changeEveryPreference(settings)
    let recorder = Recorder()
    let toolbarRecorder = ToolbarRecorder()
    settings.addObserver(recorder)
    settings.toolbar.addObserver(toolbarRecorder)

    settings.resetToDefaults()

    #expect(recorder.count == 1)
    #expect(toolbarRecorder.count >= 1)
  }

  @Test func resetOfAnEphemeralStoreStaysInMemory() {
    let settings = AppSettings.ephemeral()
    changeEveryPreference(settings)
    settings.lastPane = .privacy

    settings.resetToDefaults()

    #expect(settings.tabNavigation == TabNavigationSettings())
    #expect(settings.peekLinks == PeekLinkSettings())
    #expect(!settings.warnsBeforeQuitting)
    #expect(settings.downloadLocation == DownloadLocationSetting())
    #expect(!settings.toolbar.isVisible)
    #expect(settings.lastPane == .privacy)
  }

  // MARK: Crash reports (#129)

  @Test func crashReportsAreOffAndUnansweredByDefault() throws {
    let suite = try Suite()
    let settings = AppSettings(defaults: suite.defaults)
    #expect(!settings.sendsCrashReports)
    #expect(!settings.crashReportAskAnswered)
  }

  @Test func crashReportValuesPersistUnderTheirKeysAndNotifyOnce() throws {
    let suite = try Suite()
    let settings = AppSettings(defaults: suite.defaults)
    let recorder = Recorder()
    settings.addObserver(recorder)
    settings.sendsCrashReports = true
    settings.sendsCrashReports = true                    // unchanged: no notification
    settings.crashReportAskAnswered = true
    #expect(recorder.count == 2)
    #expect(suite.defaults.bool(forKey: AppSettings.Key.sendsCrashReports))
    #expect(suite.defaults.bool(forKey: AppSettings.Key.crashReportAskAnswered))
    #expect(AppSettings(defaults: suite.defaults).sendsCrashReports)
  }

  @Test func warnBeforeQuittingIsOffUntilSet() throws {
    let suite = try Suite()
    let settings = AppSettings(defaults: suite.defaults)
    let recorder = Recorder()
    settings.addObserver(recorder)
    #expect(!settings.warnsBeforeQuitting)
    settings.warnsBeforeQuitting = false
    #expect(recorder.count == 0)
    settings.warnsBeforeQuitting = true
    #expect(recorder.count == 1)
    #expect(suite.defaults.bool(forKey: AppSettings.Key.shouldWarnBeforeQuitting))
    #expect(AppSettings(defaults: suite.defaults).warnsBeforeQuitting)
    settings.warnsBeforeQuitting = false
    #expect(!AppSettings(defaults: suite.defaults).warnsBeforeQuitting)
  }
}

/// The panes, their order (Cmd-1 to Cmd-8), names and symbols (docs/design/settings.md, sections 3 and 4).
struct SettingsPaneTests {
  @Test func panesInOrder() {
    #expect(SettingsPane.allCases.map(\.rawValue) ==
      ["general", "spaces", "appearance", "shortcuts", "extensions", "privacy", "sites", "advanced"])
    #expect(SettingsPane.allCases.map(\.label) ==
      ["General", "Spaces", "Appearance", "Shortcuts", "Extensions", "Privacy", "Sites", "Advanced"])
    #expect(SettingsPane.spaces.title == "Spaces and Profiles")
    #expect(SettingsPane.privacy.title == "Privacy and Security")
    #expect(SettingsPane.general.title == "General")
    #expect(SettingsPane.allCases.map(\.symbolName) == ["gearshape", "square.on.square", "circle.lefthalf.filled",
      "command", "puzzlepiece.extension", "checkmark.shield", "globe", "slider.horizontal.3"])
  }

  /// Sites comes with an engine that can change a site without a tab (#629); the others keep their places.
  @Test func sitesIsOfferedOnlyWithTheEngine() {
    #expect(SettingsPane.offered(sites: true) == SettingsPane.allCases)
    #expect(SettingsPane.offered(sites: false).map(\.rawValue) ==
      ["general", "spaces", "appearance", "shortcuts", "extensions", "privacy", "advanced"])
  }
}

/// The download location and the Library's last section (#132, BH-181, BH-182).
@MainActor
struct DownloadSettingsTests {
  private final class Suite {
    let name = "dev.arkt.tests.settings.\(UUID().uuidString)"
    let defaults: UserDefaults
    init() throws { defaults = try #require(UserDefaults(suiteName: name)) }
    deinit { UserDefaults().removePersistentDomain(forName: name) }
  }

  private final class Recorder: AppSettingsObserver {
    var count = 0
    func appSettingsDidChange(_ settings: AppSettings) { count += 1 }
  }

  @Test func `the location defaults to saving in the default folder`() throws {
    let settings = AppSettings(defaults: try Suite().defaults)
    #expect(settings.downloadLocation == DownloadLocationSetting())
    let downloads = URL(filePath: "/Users/test/Downloads", directoryHint: .isDirectory)
    #expect(settings.downloadLocation.preference(defaultFolder: downloads) == .folder(downloads))
    #expect(settings.libraryLastSection == .downloads)
  }

  @Test func `the location persists, tells observers and maps to a preference`() throws {
    let suite = try Suite()
    let settings = AppSettings(defaults: suite.defaults)
    let recorder = Recorder()
    settings.addObserver(recorder)
    let folder = URL(filePath: "/Users/test/Desktop", directoryHint: .isDirectory)
    settings.downloadLocation = DownloadLocationSetting(asksWhereToSave: false, folder: folder)
    settings.downloadLocation = DownloadLocationSetting(asksWhereToSave: false, folder: folder)   // unchanged
    #expect(recorder.count == 1)
    let reread = AppSettings(defaults: suite.defaults)
    #expect(reread.downloadLocation.folder?.standardizedFileURL == folder.standardizedFileURL)
    #expect(reread.downloadLocation.placeName(defaultFolder: folder) == "Desktop")
    settings.downloadLocation.asksWhereToSave = true
    let downloads = URL(filePath: "/Users/test/Downloads", directoryHint: .isDirectory)
    #expect(settings.downloadLocation.preference(defaultFolder: downloads) == .ask)
    #expect(settings.downloadLocation.placeName(defaultFolder: downloads) == "Ask Where to Save")
  }

  @Test func `the last Library section persists without telling observers`() throws {
    let suite = try Suite()
    let settings = AppSettings(defaults: suite.defaults)
    let recorder = Recorder()
    settings.addObserver(recorder)
    settings.libraryLastSection = .history
    #expect(recorder.count == 0)
    #expect(AppSettings(defaults: suite.defaults).libraryLastSection == .history)
  }
}
