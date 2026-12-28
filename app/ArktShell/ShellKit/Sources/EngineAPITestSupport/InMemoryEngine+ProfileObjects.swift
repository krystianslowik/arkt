import AppKit
import EngineAPI

// MARK: - Extensions and site permissions of a profile (#610, contract rule 42)

extension InMemoryEngine {
  /// What one profile keeps for itself. The engine's own properties of these names are those of the profile it acts in:
  /// Default, but inside `inProfile`.
  struct ProfileData {
    var siteExceptions: [String: [SitePermissionKind: PermissionSetting]] = [:]
    var managedPermissions: [String: [SitePermissionKind: PermissionSetting]] = [:]
    var pausedPermissions: [String: Set<SitePermissionKind>] = [:]
    var autoPictureInPictureExceptions: [String: Bool] = [:]
    var otherPermissionOrigins: Set<String> = []
    var pinnedExtensionIDs: [String] = []
    var knownExtensionIDs: Set<String> = []
    var extensionCommands: [ExtensionCommand] = []
    var uninstalledExtensions: [ExtensionUninstall] = []
    var installedExtensions: [InstalledExtensionInfo] = []
    var isExtensionDeveloperModeEnabled: Bool = false
    var developerModeLockedIDs: Set<String> = []
    var developerModeDisabledIDs: Set<String> = []
    var turnedOffActions: [String: [EngineWindowID: [ExtensionAction]]] = [:]
    var turnedOffCommands: [String: [ExtensionCommand]] = [:]
    var loadedUnpackedFolders: [URL] = []
    var openedOptionsPages: [String] = []
  }

  var data: ProfileData {
    get { profileData[actingProfile] ?? ProfileData() }
    set { profileData[actingProfile] = newValue }
  }

  /// Runs `body` with the engine's extensions and site permissions, and their test drivers, being those of `profile`.
  @discardableResult
  public func inProfile<Result>(_ profile: EngineProfileID, _ body: () throws -> Result) rethrows -> Result {
    let before = actingProfile
    actingProfile = profile
    defer { actingProfile = before }
    return try body()
  }

  /// The open windows of the profile the engine acts in.
  var windowsOfActingProfile: [EngineWindowID] { windowIDs.filter { profile(of: $0) == actingProfile } }

  /// Observers run at once and may read any profile, so they find the engine acting in Default, as every caller does.
  func announce(_ event: EngineExtensionEvent) {
    let profile = actingProfile
    inProfile(.default) { hub.emit(event, in: profile) }
  }

  func announceActions(in window: EngineWindowID) {
    inProfile(.default) { hub.emit(.extensionActionsChanged(window)) }
  }

  /// Whether a call of the profile the engine acts in may name `window`: one of its own, open or closed.
  func isOfActingProfile(_ window: EngineWindowID?) -> Bool {
    window.map { (closedWindowProfiles[$0] ?? profile(of: $0)) == actingProfile } ?? true
  }

  public func extensions(of profile: EngineProfileID) -> (any EngineExtensions)? {
    profile == .default ? self : object(of: profile)
  }

  public func siteSettings(of profile: EngineProfileID) -> (any EngineSiteSettings)? {
    guard offersSiteSettings else { return nil }
    return profile == .default ? self : object(of: profile)
  }

  private func object(of profile: EngineProfileID) -> InMemoryProfile? {
    guard openProfiles.contains(profile) else { return nil }
    if let object = profileObjects[profile] { return object }
    let object = InMemoryProfile(profile, engine: self)
    profileObjects[profile] = object
    return object
  }
}

/// The extensions and site permissions of one profile other than Default: the engine's own code, acting in it. After
/// the deletion it finds and changes nothing.
@MainActor
final class InMemoryProfile {
  private let profile: EngineProfileID
  private weak var engine: InMemoryEngine?

  init(_ profile: EngineProfileID, engine: InMemoryEngine) {
    self.profile = profile
    self.engine = engine
  }

  private func act<Result>(or nothing: Result, _ body: (InMemoryEngine) -> Result) -> Result {
    guard let engine, engine.isProfileOpen(profile) else { return nothing }
    return engine.inProfile(profile) { body(engine) }
  }
}

extension InMemoryProfile: EngineExtensions {
  func extensionActions(in window: EngineWindowID) -> [ExtensionAction] {
    act(or: []) { $0.extensionActions(in: window) }
  }
  func runExtensionAction(_ id: String, in window: EngineWindowID, anchor: NSView) {
    act(or: ()) { $0.runExtensionAction(id, in: window, anchor: anchor) }
  }
  var pinnedExtensionIDs: [String] { act(or: []) { $0.pinnedExtensionIDs } }
  func setExtensionPinned(_ extensionID: String, pinned: Bool) {
    act(or: ()) { $0.setExtensionPinned(extensionID, pinned: pinned) }
  }
  func movePinnedExtension(_ extensionID: String, to index: Int) {
    act(or: ()) { $0.movePinnedExtension(extensionID, to: index) }
  }
  func extensionContextMenu(forAction id: String, in window: EngineWindowID) -> [EngineMenuItem] {
    act(or: []) { $0.extensionContextMenu(forAction: id, in: window) }
  }
  func performExtensionContextCommand(_ command: EngineMenuCommand, forAction id: String, in window: EngineWindowID) {
    act(or: ()) { $0.performExtensionContextCommand(command, forAction: id, in: window) }
  }
  var extensionCommands: [ExtensionCommand] { act(or: []) { $0.extensionCommands } }
  func setExtensionCommandShortcut(_ id: ExtensionCommandID, to shortcut: ExtensionShortcut?,
                                   scope: ExtensionCommandScope, replacingConflict: Bool) -> ExtensionShortcutResult {
    act(or: .unknownCommand) {
      $0.setExtensionCommandShortcut(id, to: shortcut, scope: scope, replacingConflict: replacingConflict)
    }
  }
  /// For every profile, as in Chromium.
  func setExtensionShortcutHandlingSuspended(_ suspended: Bool) {
    engine?.setExtensionShortcutHandlingSuspended(suspended)
  }
  func uninstallExtension(_ extensionID: String, reportAbuse: Bool) {
    uninstallExtension(extensionID, reportAbuse: reportAbuse, in: nil)
  }
  func uninstallExtension(_ extensionID: String, reportAbuse: Bool, in window: EngineWindowID?) {
    act(or: ()) { $0.uninstallExtension(extensionID, reportAbuse: reportAbuse, in: window) }
  }
  func observeExtensions(_ handler: @escaping @MainActor (EngineExtensionEvent) -> Void) -> EngineObservation {
    (engine?.hub ?? EngineEventHub()).addExtensionObserver(of: profile, handler)
  }
  var installedExtensions: [InstalledExtensionInfo] { act(or: []) { $0.installedExtensions } }
  func setExtensionEnabled(_ extensionID: String, enabled: Bool) -> ExtensionEnableResult {
    act(or: .unknownExtension) { $0.setExtensionEnabled(extensionID, enabled: enabled) }
  }
  var isExtensionDeveloperModeEnabled: Bool { act(or: false) { $0.isExtensionDeveloperModeEnabled } }
  func setExtensionDeveloperModeEnabled(_ enabled: Bool) {
    act(or: ()) { $0.setExtensionDeveloperModeEnabled(enabled) }
  }
  func loadUnpackedExtension(at folder: URL) async -> UnpackedExtensionResult {
    act(or: .failed(reason: UnpackedExtensionResult.unsupportedReason)) { $0.loadUnpacked(at: folder) }
  }
  func openExtensionOptionsPage(_ extensionID: String) { act(or: ()) { $0.openExtensionOptionsPage(extensionID) } }
}

/// The calls that name a tab act in the tab's profile, whichever object they are made on.
extension InMemoryProfile: EngineSiteSettings {
  func pageInfo(of tab: TabID) -> PageInfo? { engine?.pageInfo(of: tab) }
  func sitesWithPermissions() -> [SitePermissions] { act(or: []) { $0.sitesWithPermissions() } }
  func setPermission(_ kind: SitePermissionKind, to setting: PermissionSetting, forOrigin origin: String,
                     from tab: TabID) {
    engine?.setPermission(kind, to: setting, forOrigin: origin, from: tab)
  }
  func setAutoPictureInPicture(_ isOn: Bool, forOrigin origin: String, from tab: TabID) {
    engine?.setAutoPictureInPicture(isOn, forOrigin: origin, from: tab)
  }
  func resetPermissions(forOrigin origin: String, from tab: TabID) {
    engine?.resetPermissions(forOrigin: origin, from: tab)
  }
  var changesSitesWithoutTab: Bool { engine?.changesSitesWithoutTab ?? false }
  func setPermission(_ kind: SitePermissionKind, to setting: PermissionSetting, forOrigin origin: String) {
    act(or: ()) { $0.setPermission(kind, to: setting, forOrigin: origin) }
  }
  func setAutoPictureInPicture(_ isOn: Bool, forOrigin origin: String) {
    act(or: ()) { $0.setAutoPictureInPicture(isOn, forOrigin: origin) }
  }
  func resetPermissions(forOrigin origin: String) { act(or: ()) { $0.resetPermissions(forOrigin: origin) } }
  func pageInfoDidOpen(tab: TabID) { engine?.pageInfoDidOpen(tab: tab) }
  func pageInfoDidClose(tab: TabID) { engine?.pageInfoDidClose(tab: tab) }
  func openSiteSettings(forOrigin origin: String, from tab: TabID) {
    engine?.openSiteSettings(forOrigin: origin, from: tab)
  }
}
