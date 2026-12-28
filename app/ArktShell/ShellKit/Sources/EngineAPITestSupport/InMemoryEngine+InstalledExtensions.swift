import EngineAPI
import Foundation

// The installed list, enable / disable, developer mode, Load unpacked and options pages for the in-memory engine
// (#600; the Chromium side is #964). The list is profile-wide and independent of the windows' action lists; the
// install and uninstall drivers keep both in step.

extension InMemoryEngine {
  /// Turning off removes the extension's actions from every window and turning on restores them, each window with
  /// `.extensionActionsChanged`; its commands go and come back with their saved shortcuts, unchecked, with
  /// `.commandsChanged` (#1033); then `.installedExtensionsChanged`. `canDisable` false answers `.refused`; an id in
  /// `permissionApprovalIDs` answers `.needsPermissionApproval` to turning on.
  public func setExtensionEnabled(_ extensionID: String, enabled: Bool) -> ExtensionEnableResult {
    guard let index = installedExtensions.firstIndex(where: { $0.id == extensionID }) else { return .unknownExtension }
    guard installedExtensions[index].isEnabled != enabled else { return .applied }
    guard installedExtensions[index].canDisable else { return .refused }
    if enabled, permissionApprovalIDs.contains(extensionID) { return .needsPermissionApproval }
    installedExtensions[index].isEnabled = enabled
    moveActions(of: [extensionID], enabled: enabled)
    moveCommands(of: [extensionID], enabled: enabled)
    announce(.installedExtensionsChanged)
    return .applied
  }

  /// Off locks every unpacked extension (`canDisable` false), as Chromium does: the ones that were on are turned off,
  /// the ones already off stay off. On unlocks them all and turns back on only the ones it turned off (Chromium keeps
  /// the user's own disable). One `.installedExtensionsChanged` for each change.
  public func setExtensionDeveloperModeEnabled(_ enabled: Bool) {
    guard enabled != isExtensionDeveloperModeEnabled || !enabled else { return }
    isExtensionDeveloperModeEnabled = enabled
    var changed = false
    var turned: [String] = []
    for index in installedExtensions.indices where installedExtensions[index].origin == .unpacked {
      let info = installedExtensions[index]
      if enabled, developerModeLockedIDs.contains(info.id) {
        installedExtensions[index].canDisable = true
        if developerModeDisabledIDs.contains(info.id) {
          installedExtensions[index].isEnabled = true
          turned.append(info.id)
        }
        changed = true
      } else if !enabled, info.canDisable {
        installedExtensions[index].canDisable = false
        developerModeLockedIDs.insert(info.id)
        if info.isEnabled {
          installedExtensions[index].isEnabled = false
          developerModeDisabledIDs.insert(info.id)
          turned.append(info.id)
        }
        changed = true
      }
    }
    if enabled {
      developerModeLockedIDs = []
      developerModeDisabledIDs = []
    }
    guard changed else { return }
    moveActions(of: turned, enabled: enabled)
    moveCommands(of: turned, enabled: enabled)
    announce(.installedExtensionsChanged)
  }

  /// Takes the extensions' actions out of every window (off) or puts the kept ones back (on), reporting
  /// `.extensionActionsChanged` for each window that changed.
  private func moveActions(of extensionIDs: [String], enabled: Bool) {
    var touched: [EngineWindowID] = []
    for id in extensionIDs {
      if enabled {
        for (window, kept) in turnedOffActions.removeValue(forKey: id) ?? [:] where windowIDs.contains(window) {
          actions[window, default: []].append(contentsOf: kept)
          if !touched.contains(window) { touched.append(window) }
        }
      } else {
        for window in windowsOfActingProfile {
          let kept = actions[window]?.filter { $0.extensionID == id } ?? []
          guard !kept.isEmpty else { continue }
          actions[window]?.removeAll { $0.extensionID == id }
          turnedOffActions[id, default: [:]][window] = kept
          if !touched.contains(window) { touched.append(window) }
        }
      }
    }
    for window in windowsOfActingProfile where touched.contains(window) { announceActions(in: window) }
  }

  /// Takes the extensions' commands out of the list (off) or puts them back as they were (on), as the engine lists only
  /// enabled extensions' commands and loads one with its saved shortcuts. One `.commandsChanged` when the list changed.
  private func moveCommands(of extensionIDs: [String], enabled: Bool) {
    let before = extensionCommands
    for id in extensionIDs {
      if enabled {
        extensionCommands += turnedOffCommands.removeValue(forKey: id) ?? []
      } else {
        let kept = extensionCommands.filter { $0.id.extensionID == id }
        guard !kept.isEmpty else { continue }
        turnedOffCommands[id] = kept
        extensionCommands.removeAll { $0.id.extensionID == id }
      }
    }
    if extensionCommands != before { announce(.commandsChanged) }
  }

  /// Answers at once, without a sleep: `.developerModeOff` while developer mode is off; `.failed` with
  /// `unpackedLoadFailure` when it is set; otherwise the folder is listed as an unpacked extension named after the
  /// folder (one entry per folder: loading it again reloads it), `.installedExtensionsChanged` is reported, then
  /// `.loaded`.
  public func loadUnpackedExtension(at folder: URL) async -> UnpackedExtensionResult { loadUnpacked(at: folder) }

  func loadUnpacked(at folder: URL) -> UnpackedExtensionResult {
    guard folder.isFileURL, folder.path.hasPrefix("/") else { return .failed(reason: Self.notAFolderReason) }
    guard isExtensionDeveloperModeEnabled else { return .developerModeOff }
    loadedUnpackedFolders.append(folder)
    if let unpackedLoadFailure { return .failed(reason: unpackedLoadFailure) }
    let id = "unpacked-\(folder.standardizedFileURL.path)"
    let entry = InstalledExtensionInfo(id: id, name: folder.lastPathComponent, version: "1.0", origin: .unpacked)
    if let index = installedExtensions.firstIndex(where: { $0.id == id }) {
      installedExtensions[index] = entry
    } else {
      installedExtensions.append(entry)
      knownExtensionIDs.insert(id)
    }
    announce(.installedExtensionsChanged)
    return .loaded(extensionID: id)
  }

  public func openExtensionOptionsPage(_ extensionID: String) {
    guard installedExtensions.contains(where: { $0.id == extensionID && $0.hasOptionsPage }) else { return }
    openedOptionsPages.append(extensionID)
  }

  /// The reason a URL that is not an absolute file URL fails with.
  public static let notAFolderReason = "Choose a folder on this Mac."

  // MARK: - Test drivers

  /// Test driver: the profile's installed extensions, as a profile on disk would have them. Reports one
  /// `.installedExtensionsChanged`. Each becomes pinnable.
  public func setInstalledExtensions(_ list: [InstalledExtensionInfo]) {
    installedExtensions = list
    knownExtensionIDs.formUnion(list.map(\.id))
    announce(.installedExtensionsChanged)
  }

  /// Lists an extension `installExtension` installed, unless it is listed already. Returns whether the list changed.
  func listInstalled(_ info: InstalledExtension) -> Bool {
    guard !installedExtensions.contains(where: { $0.id == info.id }) else { return false }
    installedExtensions.append(InstalledExtensionInfo(id: info.id, name: info.name, version: "1.0",
                                                      iconPNG: info.iconPNG))
    return true
  }

  /// Whether the engine refuses to uninstall the extension: listed as one the user may not remove, or set to fail.
  func refusesUninstall(_ extensionID: String) -> Bool {
    failingUninstallIDs.contains(extensionID)
      || installedExtensions.contains { $0.id == extensionID && !$0.canUninstall }
  }
}
