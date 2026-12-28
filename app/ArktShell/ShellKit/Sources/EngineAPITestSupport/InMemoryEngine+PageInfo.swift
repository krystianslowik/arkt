import EngineAPI
import Foundation

// Page info and per-site permissions (#582). The connection follows the scheme (`https:` secure, `file:` a local
// file, the browser's own schemes internal, any other site not secure) unless a test sets it; permissions are kept per
// origin as exceptions to the defaults below, as Chromium's content settings map keeps them, for each profile (#610).
// The tab a change comes from decides the profile, and where the reload infobar goes when its panel closes. Titles are
// this engine's stand-ins for the engine's strings.
extension InMemoryEngine: EngineSiteSettings {
  public var siteSettings: (any EngineSiteSettings)? { offersSiteSettings ? self : nil }

  /// The permissions every site lists, in this order; others follow once the site has a setting for them.
  static let commonPermissions: [SitePermissionKind] = [.location, .camera, .microphone, .notifications]
  /// Schemes of the browser's own pages.
  static let internalSchemes: Set<String> = ["about", "chrome", "chrome-extension", "chrome-untrusted", "devtools",
                                             "arkt"]
  static let reloadMessage = "To apply your updated settings to this site, reload this page"

  /// The browser's default for each permission, and what it offers (no Ask for content a page shows on its own).
  static func defaultSetting(_ kind: SitePermissionKind) -> PermissionSetting {
    switch kind {
    case .sound, .javascript, .images, .backgroundSync, .motionSensors: .allow
    case .popups, .insecureContent: .block
    default: .ask
    }
  }

  static func options(_ kind: SitePermissionKind) -> [PermissionSetting] {
    switch kind {
    case .sound, .javascript, .images, .backgroundSync, .motionSensors, .popups, .insecureContent: [.allow, .block]
    default: PermissionSetting.allCases
    }
  }

  static func title(_ kind: SitePermissionKind) -> String {
    switch kind {
    case .location: "Location"
    case .camera: "Camera"
    case .microphone: "Microphone"
    case .notifications: "Notifications"
    case .popups: "Pop-ups and redirects"
    case .sound: "Sound"
    case .javascript: "JavaScript"
    case .images: "Images"
    case .automaticDownloads: "Automatic downloads"
    case .clipboard: "Clipboard"
    case .midiDevices: "MIDI devices"
    case .motionSensors: "Motion sensors"
    case .usbDevices: "USB devices"
    case .serialPorts: "Serial ports"
    case .hidDevices: "HID devices"
    case .bluetoothDevices: "Bluetooth devices"
    case .fileEditing: "File editing"
    case .windowManagement: "Window management"
    case .localFonts: "Fonts"
    case .idleDetection: "Your device use"
    case .backgroundSync: "Background sync"
    case .insecureContent: "Insecure content"
    }
  }

  /// The origin a URL belongs to: `scheme://host[:port]`, `file://` for every local file, nil without a host.
  static func origin(of url: URL) -> String? {
    guard let scheme = url.scheme?.lowercased() else { return nil }
    if scheme == "file" { return "file://" }
    guard let host = url.host(percentEncoded: false)?.lowercased(), !host.isEmpty else { return nil }
    return url.port.map { "\(scheme)://\(host):\($0)" } ?? "\(scheme)://\(host)"
  }

  /// Without the port, as Chromium's `url.host()`: two ports of one host have the same.
  private static func host(ofOrigin origin: String) -> String {
    let address = origin.range(of: "://").map { String(origin[$0.upperBound...]) } ?? origin
    return address.replacingOccurrences(of: #":\d+$"#, with: "", options: .regularExpression)
  }

  private func permission(_ kind: SitePermissionKind, origin: String) -> SitePermission {
    let managed = managedPermissions[origin]?[kind]
    let set = managed ?? siteExceptions[origin]?[kind]
    let isPaused = isPaused(kind, origin: origin)
    return SitePermission(kind: kind, title: Self.title(kind),
                          setting: isPaused ? .block : set ?? Self.defaultSetting(kind),
                          isDefault: set == nil, options: Self.options(kind), isManaged: managed != nil,
                          isBlockedAfterUnansweredQuestions: isPaused)
  }

  /// As in Chromium, a pause counts only while the setting is Ask: an Allow or a Block of the user's wins, and so does
  /// a managed setting (#781).
  private func isPaused(_ kind: SitePermissionKind, origin: String) -> Bool {
    pausedPermissions[origin]?.contains(kind) == true && managedPermissions[origin]?[kind] == nil
      && (siteExceptions[origin]?[kind] ?? Self.defaultSetting(kind)) == .ask
  }

  /// The permissions the site has something of its own for.
  private func ownKinds(_ origin: String) -> [SitePermissionKind] {
    SitePermissionKind.allCases.filter {
      siteExceptions[origin]?[$0] != nil || managedPermissions[origin]?[$0] != nil || isPaused($0, origin: origin)
    }
  }

  private func inProfile<Result>(of tab: TabID, _ body: () -> Result) -> Result {
    inProfile(snapshots[tab]?.window.map(profile(of:)) ?? .default, body)
  }

  public func pageInfo(of tab: TabID) -> PageInfo? { inProfile(of: tab) { readPageInfo(of: tab) } }

  private func readPageInfo(of tab: TabID) -> PageInfo? {
    guard let url = snapshots[tab]?.url, let scheme = url.scheme?.lowercased() else { return nil }
    if scheme == "file" {
      return PageInfo(tab: tab, origin: "file://", host: url.lastPathComponent, connection: .localFile)
    }
    guard !Self.internalSchemes.contains(scheme), let origin = Self.origin(of: url) else {
      return PageInfo(tab: tab, origin: url.absoluteString, host: url.absoluteString, connection: .internalPage)
    }
    let override = connectionOverrides[tab]
    let connection = override?.connection ?? (scheme == "https" ? .secure : .notSecure)
    let changed = ownKinds(origin).filter { !Self.commonPermissions.contains($0) }
    let siteData: SiteData? = if let entry = siteDataByOrigin[origin] { entry } else { SiteData.none }
    return PageInfo(tab: tab, origin: origin, host: Self.host(ofOrigin: origin), connection: connection,
                    certificate: override?.certificate, siteData: siteData,
                    permissions: (Self.commonPermissions + changed).map { permission($0, origin: origin) },
                    autoPictureInPicture: autoPictureInPicture(origin: origin))
  }

  private func autoPictureInPicture(origin: String) -> SiteSwitch? {
    defaultAutoPictureInPicture.map {
      let exception = autoPictureInPictureExceptions[origin]
      return SiteSwitch(isOn: exception ?? $0, isDefault: exception == nil)
    }
  }

  public func setAutoPictureInPicture(_ isOn: Bool, forOrigin origin: String, from tab: TabID) {
    inProfile(of: tab) { setAutoPictureInPicture(isOn, forOrigin: origin) }
  }

  public func setAutoPictureInPicture(_ isOn: Bool, forOrigin origin: String) {
    guard let current = autoPictureInPicture(origin: origin), current.isOn != isOn else { return }
    autoPictureInPictureExceptions[origin] = isOn == defaultAutoPictureInPicture ? nil : isOn
    announce(origin)
  }

  public func sitesWithPermissions() -> [SitePermissions] {
    let origins = otherPermissionOrigins.union(siteExceptions.keys).union(managedPermissions.keys)
      .union(pausedPermissions.keys.filter { !ownKinds($0).isEmpty })
      .union(defaultAutoPictureInPicture == nil ? [] : Array(autoPictureInPictureExceptions.keys))
    return origins.map { origin in
      SitePermissions(origin: origin, host: Self.host(ofOrigin: origin),
                      permissions: ownKinds(origin).map { permission($0, origin: origin) },
                      autoPictureInPicture: autoPictureInPicture(origin: origin).flatMap { $0.isDefault ? nil : $0 },
                      hasOtherPermissions: otherPermissionOrigins.contains(origin))
    }.sorted { ($0.host, $0.origin) < ($1.host, $1.origin) }
  }

  public func setPermission(_ kind: SitePermissionKind, to setting: PermissionSetting, forOrigin origin: String,
                            from tab: TabID) {
    inProfile(of: tab) {
      if change(kind, to: setting, of: origin) { changed(origin, from: tab) }
    }
  }

  public var changesSitesWithoutTab: Bool { true }

  public func setPermission(_ kind: SitePermissionKind, to setting: PermissionSetting, forOrigin origin: String) {
    if change(kind, to: setting, of: origin) { announce(origin) }
  }

  private func change(_ kind: SitePermissionKind, to setting: PermissionSetting, of origin: String) -> Bool {
    let current = permission(kind, origin: origin)
    // During a pause every choice counts, Block too.
    guard !current.isManaged, Self.options(kind).contains(setting),
          current.setting != setting || current.isBlockedAfterUnansweredQuestions else { return false }
    endPause(of: kind, origin: origin)
    siteExceptions[origin, default: [:]][kind] = setting == Self.defaultSetting(kind) ? nil : setting
    if siteExceptions[origin]?.isEmpty == true { siteExceptions[origin] = nil }
    return true
  }

  public func resetPermissions(forOrigin origin: String, from tab: TabID) {
    inProfile(of: tab) { reset(origin, from: tab) }
  }

  private func reset(_ origin: String, from tab: TabID) {
    let hadSwitch = autoPictureInPictureExceptions.removeValue(forKey: origin) != nil
    if removePermissions(of: origin) {
      changed(origin, from: tab)
    } else if hadSwitch {
      announce(origin)                                  // no permission changed: nothing to reload
    }
  }

  public func resetPermissions(forOrigin origin: String) {
    let hadSwitch = autoPictureInPictureExceptions.removeValue(forKey: origin) != nil
    if removePermissions(of: origin) || hadSwitch { announce(origin) }
  }

  private func removePermissions(of origin: String) -> Bool {
    // What a policy or an extension decides stays, and so does what lies under it (#781).
    let managed = managedPermissions[origin] ?? [:]
    let set = siteExceptions[origin] ?? [:], paused = pausedPermissions[origin] ?? []
    let keptSet = set.filter { managed[$0.key] != nil }, keptPaused = paused.filter { managed[$0] != nil }
    siteExceptions[origin] = keptSet.isEmpty ? nil : keptSet
    pausedPermissions[origin] = keptPaused.isEmpty ? nil : keptPaused
    let others = otherPermissionOrigins.remove(origin) != nil
    return keptSet.count < set.count || keptPaused.count < paused.count || others
  }

  private func endPause(of kind: SitePermissionKind, origin: String) {
    pausedPermissions[origin]?.remove(kind)
    if pausedPermissions[origin]?.isEmpty == true { pausedPermissions[origin] = nil }
  }

  /// Test hook: the site's question was left unanswered too often, so the engine blocks it for a week. It
  /// shows only while the setting is Ask.
  public func pausePermission(_ kind: SitePermissionKind, forOrigin origin: String) {
    pausedPermissions[origin, default: []].insert(kind)
    announce(origin)
  }

  /// Test hook: the week is over. As in Chromium, nothing is announced.
  public func endPause(ofPermission kind: SitePermissionKind, forOrigin origin: String) {
    endPause(of: kind, origin: origin)
  }

  /// Test hook: the site keeps a permission without a `SitePermissionKind`, such as a chosen USB device.
  public func setOtherPermissions(forOrigin origin: String) { otherPermissionOrigins.insert(origin) }

  /// Records the open panel (`openPageInfoPanels`). Site data comes from `setSiteData(_:forOrigin:)` and costs
  /// nothing to read, so it is reported whether a panel is open or not.
  public func pageInfoDidOpen(tab: TabID) {
    guard snapshots[tab] != nil else { return }
    openPageInfoPanels.insert(tab)
  }

  public func pageInfoDidClose(tab: TabID) {
    openPageInfoPanels.remove(tab)
    guard pendingReloads.remove(tab) != nil, snapshots[tab] != nil,
          infobars[tab]?.contains(where: { $0.kind == .reload }) != true else { return }
    _ = raiseInfobar(in: tab, message: Self.reloadMessage, kind: .reload, okTitle: "Reload", cancelTitle: nil)
  }

  public func openSiteSettings(forOrigin origin: String, from tab: TabID) {
    openedSiteSettings.append((origin, tab))
  }

  /// A setting of the site changed from `tab`: its panel offers a reload when it closes, and every tab of the site
  /// hears of it.
  private func changed(_ origin: String, from tab: TabID) {
    if snapshots[tab] != nil { pendingReloads.insert(tab) }
    announce(origin)
  }

  private func announce(_ origin: String) {
    let acting = actingProfile
    for tab in tabIDs where snapshots[tab]?.url.flatMap(Self.origin(of:)) == origin
      && (snapshots[tab]?.window.map(profile(of:)) ?? .default) == acting {
      inProfile(.default) { hub.emit(.pageInfoChanged(tab)) }
    }
  }

  // MARK: Test drivers

  /// Test hook: the tab's connection as the engine would report it (a certificate error, a flagged page).
  public func setConnection(_ tab: TabID, _ connection: PageConnection, certificate: CertificateSummary? = nil) {
    connectionOverrides[tab] = (connection, certificate)
    if snapshots[tab] != nil { hub.emit(.pageInfoChanged(tab)) }
  }

  /// Test hook: a policy or an extension decides the site's setting for `kind`; nil gives it back to the user.
  public func setManagedPermission(_ kind: SitePermissionKind, to setting: PermissionSetting?,
                                   forOrigin origin: String) {
    managedPermissions[origin, default: [:]][kind] = setting
    if managedPermissions[origin]?.isEmpty == true { managedPermissions[origin] = nil }
    announce(origin)
  }

  /// Test hook: what the site keeps on this Mac; nil while the engine is still counting.
  public func setSiteData(_ data: SiteData?, forOrigin origin: String) {
    siteDataByOrigin[origin] = .some(data)
    announce(origin)
  }

  /// The tab's reported infobars, in order.
  public func infobars(of tab: TabID) -> [Infobar] { infobars[tab] ?? [] }
}
