import AppKit
import EngineAPI

/// What the Settings window asks the app for: plain values and actions, so ShellUI needs no core module (the app
/// target answers with LaunchServices, the import coordinator and the data folder).
@MainActor
public struct SettingsServices {
  /// Arkt opens http and https links.
  public var isDefaultBrowser: @MainActor () -> Bool = { false }
  /// Asks macOS to make Arkt the default browser; returns when its prompt closed.
  public var makeDefaultBrowser: @MainActor () async -> Void = {}
  /// File > Import Browser Data... is available now.
  public var canImportBrowserData: @MainActor () -> Bool = { false }
  /// The same action as File > Import Browser Data....
  public var importBrowserData: @MainActor () -> Void = {}
  /// Settings > General > Updates (#126); no such group while nil: this build has no updater.
  public var updates: UpdateCenter?
  /// Restart of the update that is ready, with the banner's question on the given window.
  public var restartToUpdate: @MainActor (NSWindow) -> Void = { _ in }
  /// Reveals Arkt's data folder in the Finder (the recovery toast's Show Files); the row is disabled while nil.
  public var showDataFolder: (@MainActor () -> Void)?
  /// Crash reports kept on this Mac (#129). Cached by the app; the pane never waits on disk.
  public var crashReportCount: @MainActor () -> Int = { 0 }
  /// Send Crash Report: opens the newest kept report as a prefilled GitHub issue in the browser.
  public var sendCrashReport: @MainActor () -> Void = {}
  /// The engine's pages can be captured (#646); without it the setting for a held drag is not listed.
  public var offersCapture = false
  /// The menu Settings > Shortcuts lists.
  public var shortcutsMenu: @MainActor () -> NSMenu? = { NSApp.mainMenu }
  /// Optional editor supplied by the app for shortcut changes.
  public var shortcutEditor: ShortcutEditorModel?
  /// The engine's extensions (#597): Settings > Shortcuts lists their commands under Extension Shortcuts when set, and
  /// Settings > Extensions lists the installed ones (#600).
  public var extensions: (any EngineExtensions)?
  /// Open Chrome Web Store (Settings > Extensions, #600): the Web Store in a new tab of the frontmost browser window.
  /// The pill is disabled while nil.
  public var openWebStore: (@MainActor () -> Void)?
  /// Opens a URL in a new tab of the frontmost browser window, or of a new window when none is open: chrome://extensions
  /// on an extension that needs new permissions (#600).
  public var openInBrowser: (@MainActor (URL) -> Void)?
  /// The engine's page with the saved passwords (#632); the row is hidden while nil.
  public var passwordPage: @MainActor () -> URL? = { nil }
  /// The engine's permissions per site (#629): Settings > Sites, shown while it can change a site without a tab.
  public var siteSettings: (any EngineSiteSettings)?
  /// The profiles of which Extensions, its shortcuts and Sites show one (#610); nil: `extensions` and `siteSettings`.
  public var dataProfiles: SettingsDataProfiles?
  /// Whether a binding conflicts with a system shortcut (BH-199): the static list of macOS defaults.
  public var isSystemShortcut: @MainActor (ShortcutBinding) -> Bool = { SystemShortcuts.contains($0) }
  /// The Spaces, in sidebar order.
  public var spaces: @MainActor () -> [SettingsSpaceSummary] = { [] }
  /// The system Downloads folder, what the Downloads pop-up calls "Downloads" (#132).
  public var downloadsFolder: URL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
    ?? FileManager.default.temporaryDirectory
  /// The same action as Window > Show Library; the row is disabled while nil (#132).
  public var openLibrary: (@MainActor () -> Void)?
  /// Settings > Spaces and Profiles > Archive (#448); no Archive group while nil.
  public var archiveRows: SettingsArchiveRows?
  /// Settings > Privacy and Security > Clear browsing data (#637); no row while nil: the engine cannot clear.
  public var browsingDataTarget: (@MainActor () -> BrowsingDataTarget)?
  /// Settings > Spaces and Profiles > Profiles (#611); nothing about profiles while nil or not offered.
  public var profiles: (any SettingsProfiles)?
  /// The engine's own settings (#616, #628, #629); no row of theirs while nil, nor for what it says it does not have.
  public var enginePreferences: (any EnginePreferences)?

  public init() {}
}

/// The two Archive rows' values as the pop-ups' titles ("12 hours", "Never"; `SettingsWindowController
/// .archiveAfterTitles`). The app maps them to the stored thresholds; ShellUI needs no core module.
@MainActor
public struct SettingsArchiveRows {
  /// "Archive Today tabs after": the Default profile's value until a profile detail pane exists (#448 decision).
  public var tabsAfter: @MainActor () -> String
  public var setTabsAfter: @MainActor (String) -> Void
  /// "Archive Little Arkt windows after": one value for the app (BH-137).
  public var littleArktAfter: @MainActor () -> String
  public var setLittleArktAfter: @MainActor (String) -> Void
  /// Reset all settings (#617): both rows back to their defaults; the window reads the new titles afterwards.
  public var reset: @MainActor () -> Void

  public init(tabsAfter: @escaping @MainActor () -> String, setTabsAfter: @escaping @MainActor (String) -> Void,
              littleArktAfter: @escaping @MainActor () -> String,
              setLittleArktAfter: @escaping @MainActor (String) -> Void,
              reset: @escaping @MainActor () -> Void = {}) {
    self.tabsAfter = tabsAfter
    self.setTabsAfter = setTabsAfter
    self.littleArktAfter = littleArktAfter
    self.setLittleArktAfter = setLittleArktAfter
    self.reset = reset
  }
}

/// One Space as Settings > Spaces and Profiles lists it: its theme swatch, name and counts.
public struct SettingsSpaceSummary: Equatable, Sendable {
  public var id: SpaceID
  public var title: String
  /// The theme's gradient stops; the swatch draws them.
  public var gradient: [RGBA]
  public var icon: SpaceIconInfo?
  public var pinned: Int
  public var today: Int
  /// The id of its profile (#611).
  public var profile = "default"

  /// "6 pinned, 4 in Today".
  public var detail: String { "\(pinned) pinned, \(today) in Today" }

  @MainActor
  public static func list(from source: any SidebarSource) -> [SettingsSpaceSummary] {
    source.spaceOrder.compactMap { id in
      guard let space = source.space(id) else { return nil }
      return SettingsSpaceSummary(id: id, title: space.title,
                                  gradient: space.theme.baseColors, icon: space.icon,
                                  pinned: source.children(of: .pinned(id)).count,
                                  today: source.children(of: .today(id)).count, profile: space.profile)
    }
  }
}
