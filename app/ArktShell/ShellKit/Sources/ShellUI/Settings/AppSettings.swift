import EngineAPI
import Foundation

/// The app-level settings the Settings window edits (#307, docs/design/settings.md, section 8): one shared store,
/// typed values, user defaults (the app passes the `ARKT_DEFAULTS_SUITE` suite in Debug test runs), weak observers.
/// Every change applies at once; there is no Save.
///
/// Keys are Arc's where Arc has one, so the names stay recognizable: Count Favorites is stored inverted as
/// `excludeFavoritesInSwitchToNthTab`, Command-9 as `switchToNinthSidebarItemEnabled`. The Peek link switches keep the
/// keys `PeekLinkSettings` already writes, and the Toolbar keeps `ToolbarSetting` and its keys unchanged.
@MainActor
public final class AppSettings {
  public enum Key {
    public static let lastPane = "settingsLastPane"
    public static let windowTopLeft = "settingsWindowTopLeft"
    public static let excludeFavoritesInSwitchToNthTab = "excludeFavoritesInSwitchToNthTab"
    public static let switchToNinthSidebarItemEnabled = "switchToNinthSidebarItemEnabled"
    /// Arc's key for the system-wide Little Arkt hotkey (BH-131, KB-045).
    public static let globalLittleBrowserHotkeyEnabled = "globalLittleBrowserHotkeyEnabled"
    /// Arc's key for Opt-Cmd-click into Little Arkt (BH-132, #356).
    public static let optionCommandClickLittleArcEntryPointEnabled = "optionCommandClickLittleArcEntryPointEnabled"
    /// Settings > Privacy > Send crash reports (#129). The app reads both crash keys straight from the defaults when a
    /// crash is captured, so they are public.
    public static let sendsCrashReports = "crashReportsEnabled"
    /// Settings > General > Warn before quitting (#487, BH-177). Off: Arkt asks only about what a quit would lose.
    public static let shouldWarnBeforeQuitting = "shouldWarnBeforeQuitting"
    /// The launch's one-time "Send a report?" was answered (Send, Don't Send or Always Send): never asked again.
    public static let crashReportAskAnswered = "crashReportAskAnswered"
    /// Settings > General > Downloads (#132, BH-182): "Ask Where to Save", and the folder for "Save to Folder" as a path.
    public static let downloadsAskWhereToSave = "downloadsAskWhereToSave"
    public static let downloadsFolder = "downloadsFolder"
    /// The Library section last shown (BH-181).
    public static let libraryLastSection = "libraryLastSection"
    /// Settings > Shortcuts > Hold a key (#561, BH-114).
    public static let commandHoldOpensCommandBar = "commandHoldOpensCommandBar"
    public static let controlHoldSearchesMenus = "controlHoldSearchesMenus"
    /// Settings > General > Previews (#650, BH-030): Arc's keys for one site of each kind.
    public static let mailPreviewEnabled = "gmailPreviewEnabled"
    public static let calendarPreviewEnabled = "calendarPreviewEnabled"
    public static let heldDragCaptures = "heldDragCaptures"
    /// Settings > Appearance > Haptic feedback when reordering tabs (BH-024). Stored inverted: absent means on.
    public static let tabReorderingHapticsDisabled = "tabReorderingHapticsDisabled"
    /// Settings > Appearance > Websites use (#628, BH-204): a `PageColorScheme`; absent means Automatic.
    public static let websiteColorScheme = "websiteColorScheme"

    /// The preferences the panes edit, the Toolbar's and the Peek switches' keys included: what Reset all settings
    /// (#617) removes. Not here: window state (`lastPane`, `windowTopLeft`, `libraryLastSection`) and the one-time
    /// crash ask (`crashReportAskAnswered`), which are state, not preferences (docs/design/settings.md, section 2).
    /// A new pane setting must be added both here and in the test helper `changeEveryPreference`
    /// (`AppSettingsTests`), or the reset and its tests miss it.
    @MainActor public static let preferences = [
      excludeFavoritesInSwitchToNthTab, switchToNinthSidebarItemEnabled, globalLittleBrowserHotkeyEnabled,
      optionCommandClickLittleArcEntryPointEnabled, sendsCrashReports, shouldWarnBeforeQuitting,
      downloadsAskWhereToSave, downloadsFolder, tabReorderingHapticsDisabled,
      commandHoldOpensCommandBar, controlHoldSearchesMenus, heldDragCaptures, websiteColorScheme,
      mailPreviewEnabled, calendarPreviewEnabled,
      PeekLinkSettings.crossSiteKey, PeekLinkSettings.shiftClickKey,
      ToolbarSetting.defaultsKey, ToolbarSetting.showsFullURLDefaultsKey,
    ]
  }

  /// Show Toolbar and Show the full URL: the instance every window observes.
  public let toolbar: ToolbarSetting
  private let defaults: UserDefaults?
  /// The values of an ephemeral store (no defaults).
  private var memory: [String: Any] = [:]
  private var observers: [WeakObserver] = []

  /// Reads and writes `defaults`. `toolbar` is the app's shared Toolbar setting; a new one over `defaults` when nil.
  public init(defaults: UserDefaults, toolbar: ToolbarSetting? = nil) {
    self.defaults = defaults
    self.toolbar = toolbar ?? ToolbarSetting(defaults: defaults)
  }

  private init(ephemeralToolbar: ToolbarSetting) {
    defaults = nil
    toolbar = ephemeralToolbar
  }

  /// Keeps every value in memory; never touches user defaults (tests, the scripted smoke).
  public static func ephemeral() -> AppSettings { AppSettings(ephemeralToolbar: .ephemeral()) }

  // MARK: Values

  /// "Count Favorites in Command-1 to Command-8" and "Command-9 opens the ninth tab" (BH-014, BH-015).
  public var tabNavigation: TabNavigationSettings {
    get {
      var value = TabNavigationSettings()
      value.countsFavorites = !bool(Key.excludeFavoritesInSwitchToNthTab, default: false)
      value.ninthOpensNinth = bool(Key.switchToNinthSidebarItemEnabled, default: false)
      return value
    }
    set {
      guard newValue != tabNavigation else { return }
      set(!newValue.countsFavorites, Key.excludeFavoritesInSwitchToNthTab)
      set(newValue.ninthOpensNinth, Key.switchToNinthSidebarItemEnabled)
      notifyObservers()
    }
  }

  /// Settings > Appearance > "Haptic feedback when reordering tabs" (BH-024). On by default. Stored inverted as
  /// `tabReorderingHapticsDisabled`.
  public var playsReorderHaptics: Bool {
    get { !bool(Key.tabReorderingHapticsDisabled, default: false) }
    set {
      let disabled = !newValue
      guard disabled != bool(Key.tabReorderingHapticsDisabled, default: false) else { return }
      set(disabled, Key.tabReorderingHapticsDisabled)
      notifyObservers()
    }
  }

  /// Settings > Appearance > "Websites use" (#628, BH-204). The app gives it to the engine at each start and change.
  public var websiteColorScheme: PageColorScheme {
    get { string(Key.websiteColorScheme).flatMap(PageColorScheme.init(rawValue:)) ?? .automatic }
    set {
      guard newValue != websiteColorScheme else { return }
      set(newValue.rawValue, Key.websiteColorScheme)
      notifyObservers()
    }
  }

  /// Settings > General > Links: the two Peek switches (BH-144, BH-145).
  public var peekLinks: PeekLinkSettings {
    get {
      PeekLinkSettings(opensCrossSiteLinks: bool(PeekLinkSettings.crossSiteKey, default: true),
                       opensShiftClickedLinks: bool(PeekLinkSettings.shiftClickKey, default: true))
    }
    set {
      guard newValue != peekLinks else { return }
      set(newValue.opensCrossSiteLinks, PeekLinkSettings.crossSiteKey)
      set(newValue.opensShiftClickedLinks, PeekLinkSettings.shiftClickKey)
      notifyObservers()
    }
  }

  /// Settings > Links: "Open Little Arkt when I press ⌥⌘N" (BH-130, BH-131, KB-045), off by default (decision
  /// 2026-10-25). The app registers the system-wide hotkey from this value.
  public var opensLittleArktWithHotKey: Bool {
    get { bool(Key.globalLittleBrowserHotkeyEnabled, default: false) }
    set {
      guard newValue != opensLittleArktWithHotKey else { return }
      set(newValue, Key.globalLittleBrowserHotkeyEnabled)
      notifyObservers()
    }
  }

  /// Settings > Links: "Open Little Arkt when clicking on links with ⌥⌘ held" (BH-132, GS-028, #356). On by default:
  /// Arc's default is unknown (RT-23); Arkt's is a design call (docs/design/little-arkt.md, Parity notes). Also gates
  /// Opt-Cmd-click on a sidebar tab.
  public var opensLittleArktOnOptionCommandClick: Bool {
    get { bool(Key.optionCommandClickLittleArcEntryPointEnabled, default: true) }
    set {
      guard newValue != opensLittleArktOnOptionCommandClick else { return }
      set(newValue, Key.optionCommandClickLittleArcEntryPointEnabled)
      notifyObservers()
    }
  }

  /// Settings > Shortcuts > "Open the command bar when I hold Command" (KB-038, #561). Off by default.
  public var opensCommandBarOnCommandHold: Bool {
    get { bool(Key.commandHoldOpensCommandBar, default: false) }
    set {
      guard newValue != opensCommandBarOnCommandHold else { return }
      set(newValue, Key.commandHoldOpensCommandBar)
      notifyObservers()
    }
  }

  /// Settings > Shortcuts > "Search menus when I hold Control" (BH-114, #561). Off by default.
  public var searchesMenusOnControlHold: Bool {
    get { bool(Key.controlHoldSearchesMenus, default: false) }
    set {
      guard newValue != searchesMenusOnControlHold else { return }
      set(newValue, Key.controlHoldSearchesMenus)
      notifyObservers()
    }
  }

  /// Settings > General > Previews (#650, BH-030): whether resting on a pinned site or Favorite of `kind` shows its
  /// card. On by default, also for someone who never touched the switch; a saved "off" stays off. A card shows the
  /// mail to anyone who sees the screen.
  public func showsSitePreviews(_ kind: SitePreviewKind) -> Bool { bool(Self.key(of: kind), default: true) }

  public func setShowsSitePreviews(_ shows: Bool, _ kind: SitePreviewKind) {
    guard shows != showsSitePreviews(kind) else { return }
    set(shows, Self.key(of: kind))
    notifyObservers()
  }

  private static func key(of kind: SitePreviewKind) -> String {
    switch kind {
    case .mail: Key.mailPreviewEnabled
    case .calendar: Key.calendarPreviewEnabled
    }
  }

  /// Settings > Shortcuts > "Capture when I hold Command and Shift and drag" (BH-210, GS-037, #646). Off by default.
  public var capturesOnHeldDrag: Bool {
    get { bool(Key.heldDragCaptures, default: false) }
    set {
      guard newValue != capturesOnHeldDrag else { return }
      set(newValue, Key.heldDragCaptures)
      notifyObservers()
    }
  }

  /// Settings > General > Warn before quitting (BH-177). Off by default.
  public var warnsBeforeQuitting: Bool {
    get { bool(Key.shouldWarnBeforeQuitting, default: false) }
    set {
      guard newValue != warnsBeforeQuitting else { return }
      set(newValue, Key.shouldWarnBeforeQuitting)
      notifyObservers()
    }
  }

  /// Settings > Privacy > Send crash reports (#129): keep a stripped report of each crash on this Mac, so Send Crash
  /// Report can open it as a GitHub issue. Off by default; one switch for the app and, later, the engine.
  public var sendsCrashReports: Bool {
    get { bool(Key.sendsCrashReports, default: false) }
    set {
      guard newValue != sendsCrashReports else { return }
      set(newValue, Key.sendsCrashReports)
      notifyObservers()
    }
  }

  /// The one-time ask after the first crash was answered. Never reset by the app.
  public var crashReportAskAnswered: Bool {
    get { bool(Key.crashReportAskAnswered, default: false) }
    set {
      guard newValue != crashReportAskAnswered else { return }
      set(newValue, Key.crashReportAskAnswered)
      notifyObservers()
    }
  }

  /// What Settings says under the switch, nil when there is nothing to say. Runtime state of the registration, never
  /// persisted.
  public private(set) var littleArktHotKeyNotice: String?

  /// The app reports each registration answer; a change reaches the Settings window through the observers. The switch
  /// stays on for a combination another app holds, and goes off again when macOS refused it for another reason.
  public func applyLittleArktHotKeyState(_ state: LittleArktHotKeyMonitor.State) {
    var notice: String?
    switch state {
    case .off, .active: break
    case .taken: notice = LittleArktLookup.conflictMessage
    case .failed:
      opensLittleArktWithHotKey = false             // the observers turn the hotkey off, which clears the notice
      notice = LittleArktLookup.failureMessage
    }
    guard notice != littleArktHotKeyNotice else { return }
    littleArktHotKeyNotice = notice
    notifyObservers()
  }

  /// Settings > General > Downloads (#132, BH-182): ask for each file, or save to a folder. Applied to the engine by
  /// `DownloadsModel`.
  public var downloadLocation: DownloadLocationSetting {
    get {
      DownloadLocationSetting(asksWhereToSave: bool(Key.downloadsAskWhereToSave, default: false),
                              folder: string(Key.downloadsFolder).flatMap { $0.isEmpty ? nil : URL(filePath: $0, directoryHint: .isDirectory) })
    }
    set {
      guard newValue != downloadLocation else { return }
      set(newValue.asksWhereToSave, Key.downloadsAskWhereToSave)
      set(newValue.folder?.path(percentEncoded: false) ?? "", Key.downloadsFolder)
      notifyObservers()
    }
  }

  /// The Library section that was open last, so it reopens there (BH-181). Window state: observers are not told.
  public var libraryLastSection: LibrarySection {
    get { string(Key.libraryLastSection).flatMap(LibrarySection.init(rawValue:)) ?? .downloads }
    set { set(newValue.rawValue, Key.libraryLastSection) }
  }

  /// The pane Settings shows when it opens. Window state, so observers are not told.
  public var lastPane: SettingsPane {
    get { string(Key.lastPane).flatMap(SettingsPane.init(rawValue:)) ?? .general }
    set { set(newValue.rawValue, Key.lastPane) }
  }

  /// The Settings window's top-left corner in screen coordinates, kept here (in the app's defaults suite) rather than
  /// in AppKit's frame autosave, which always writes the standard defaults. Window state: observers are not told.
  public var windowTopLeft: CGPoint? {
    get { string(Key.windowTopLeft).flatMap { $0.isEmpty ? nil : NSPointFromString($0) } }
    set { set(newValue.map { NSStringFromPoint($0) } as Any? ?? "", Key.windowTopLeft) }
  }

  // MARK: Reset

  /// Reset all settings (#617): every key in `Key.preferences` is removed, so each value reads its default again, and
  /// observers hear one change. Only those keys: the rest of the suite (window sessions, sidebar state, notices) and
  /// window state stay. The Toolbar is reset through its own properties, so its observers hear it too.
  public func resetToDefaults() {
    for key in Key.preferences {
      if let defaults { defaults.removeObject(forKey: key) } else { memory[key] = nil }
    }
    toolbar.isVisible = false
    toolbar.showsFullURL = true
    // The Toolbar's setters wrote its defaults back; remove them so a later default applies, as for the others.
    defaults?.removeObject(forKey: ToolbarSetting.defaultsKey)
    defaults?.removeObject(forKey: ToolbarSetting.showsFullURLDefaultsKey)
    notifyObservers()
  }

  // MARK: Observers

  /// `observer` hears every change of a setting the browser windows apply until it is deallocated.
  public func addObserver(_ observer: any AppSettingsObserver) {
    observers.removeAll { $0.value == nil || $0.value === observer }
    observers.append(WeakObserver(value: observer))
  }

  private func notifyObservers() {
    observers.removeAll { $0.value == nil }
    for observer in observers { observer.value?.appSettingsDidChange(self) }
  }

  // MARK: Storage

  private func bool(_ key: String, default value: Bool) -> Bool {
    if let defaults { return defaults.object(forKey: key) as? Bool ?? value }
    return memory[key] as? Bool ?? value
  }

  private func string(_ key: String) -> String? {
    if let defaults { return defaults.string(forKey: key) }
    return memory[key] as? String
  }

  private func set(_ value: Any, _ key: String) {
    if let defaults { defaults.set(value, forKey: key) } else { memory[key] = value }
  }

  private struct WeakObserver {
    weak var value: (any AppSettingsObserver)?
  }
}

/// Told when a shared `AppSettings` changes (see `AppSettings.addObserver`).
@MainActor
public protocol AppSettingsObserver: AnyObject {
  func appSettingsDidChange(_ settings: AppSettings)
}

/// The panes, in toolbar order: Cmd-1 to Cmd-8 (decision 1). `sites` shows only while the engine offers it (#629), so a
/// window asks `offered(sites:)` for its own.
public enum SettingsPane: String, CaseIterable, Sendable {
  case general, spaces, appearance, shortcuts, extensions, privacy, sites, advanced

  static func offered(sites: Bool) -> [SettingsPane] { allCases.filter { $0 != .sites || sites } }

  /// The pane item's short name.
  public var label: String {
    switch self {
    case .general: "General"
    case .spaces: "Spaces"
    case .appearance: "Appearance"
    case .shortcuts: "Shortcuts"
    case .extensions: "Extensions"
    case .privacy: "Privacy"
    case .sites: "Sites"
    case .advanced: "Advanced"
    }
  }

  /// The window title while the pane shows.
  public var title: String {
    switch self {
    case .spaces: "Spaces and Profiles"
    case .privacy: "Privacy and Security"
    default: label
    }
  }

  public var symbolName: String {
    switch self {
    case .general: "gearshape"
    case .spaces: "square.on.square"
    case .appearance: "circle.lefthalf.filled"
    case .shortcuts: "command"
    case .extensions: "puzzlepiece.extension"
    case .privacy: "checkmark.shield"
    case .sites: "globe"
    case .advanced: "slider.horizontal.3"
    }
  }
}
