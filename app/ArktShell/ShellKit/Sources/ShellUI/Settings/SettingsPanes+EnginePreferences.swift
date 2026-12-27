import AppKit
import EngineAPI

/// The rows whose value the engine keeps (#616, #629), and Websites use (#628), which the shell stores and the engine
/// applies. Each shows only while the engine offers it; until then the pane's last line says it is coming. A row writes
/// only when the user changes it, and then shows what the engine reads back: a managed value, or a choice the engine
/// refused, never looks accepted.
extension SettingsWindowController {
  /// A row that waits for the engine.
  enum EngineRow: CaseIterable {
    case websiteColors, thirdPartyCookies, safeBrowsing, defaultPermissions
  }

  static let thirdPartyCookiesCaption = "Some sign-ins and embedded content may stop working."
  static let safeBrowsingCaption = "Warns you about dangerous sites and downloads."
  static let managedCaption = "Set by a policy or an extension"
  static let permissionKinds: [SitePermissionKind] = [.location, .camera, .microphone, .notifications, .popups]

  var shownEngineRows: Set<EngineRow> {
    guard let preferences = services.enginePreferences else { return [] }
    var rows: Set<EngineRow> = []
    if preferences.canSetPageColorScheme { rows.insert(.websiteColors) }
    if preferences.thirdPartyCookieBlocking != nil { rows.insert(.thirdPartyCookies) }
    if preferences.safeBrowsing != nil { rows.insert(.safeBrowsing) }
    if Self.offersDefaultPermissions(services) { rows.insert(.defaultPermissions) }
    return rows
  }

  static func offersDefaultPermissions(_ services: SettingsServices) -> Bool {
    guard let preferences = services.enginePreferences else { return false }
    return permissionKinds.contains { preferences.defaultPermission($0) != nil }
  }

  // MARK: Appearance: Websites

  func websitesBlocks() -> [SettingsBlockView] {
    guard shownEngineRows.contains(.websiteColors) else { return [] }
    let schemes = PageColorScheme.allCases
    let control = SettingsSegmentedControl(segments: schemes.map(Self.title),
                                           selected: schemes.firstIndex(of: settings.websiteColorScheme) ?? 0)
    control.onChange = { [weak self] index in self?.settings.websiteColorScheme = schemes[index] }
    identify(control, .appearance, "websitesUse")
    websiteColorsControl = control
    let row = self.row("Websites use", "Sites that offer a dark design switch with it.", [control])
    return [section("Websites", [row])]
  }

  static func title(_ scheme: PageColorScheme) -> String {
    switch scheme {
    case .light: "Light"
    case .dark: "Dark"
    case .automatic: "Automatic"
    }
  }

  // MARK: Privacy: Tracking

  func trackingBlocks() -> [SettingsBlockView] {
    let rows = [thirdPartyCookiesRow(), safeBrowsingRow()].compactMap(\.self)
    return rows.isEmpty ? [] : [section("Tracking", rows)]
  }

  private func thirdPartyCookiesRow() -> SettingsRowView? {
    guard let blocking = services.enginePreferences?.thirdPartyCookieBlocking else { return nil }
    let control = toggle(.privacy, "blockThirdPartyCookies", on: blocking.value) { [weak self] on in
      self?.services.enginePreferences?.setThirdPartyCookieBlocking(on)
      self?.refreshEnginePreferences()
    }
    let row = self.row("Block third-party cookies", Self.thirdPartyCookiesCaption, [control])
    thirdPartyCookiesSwitch = control
    mark(row, isManaged: blocking.isManaged, caption: Self.thirdPartyCookiesCaption)
    return row
  }

  static func title(_ level: SafeBrowsingLevel) -> String {
    switch level {
    case .enhanced: "Enhanced protection"
    case .standard: "Standard protection"
    case .none: "No protection"
    }
  }

  private func safeBrowsingRow() -> SettingsRowView? {
    guard let preferences = services.enginePreferences, let current = preferences.safeBrowsing else { return nil }
    let levels = preferences.safeBrowsingLevels
    let popUp = self.popUp(.privacy, "safeBrowsing", levels.map(Self.title), Self.title(current.value))
    popUp.onChange = { [weak self] title in
      guard let level = levels.first(where: { Self.title($0) == title }) else { return }
      self?.services.enginePreferences?.setSafeBrowsing(level)
      self?.refreshEnginePreferences()
    }
    let row = self.row("Safe Browsing", Self.safeBrowsingCaption, [popUp])
    safeBrowsingPopUp = popUp
    mark(row, isManaged: current.isManaged, caption: Self.safeBrowsingCaption)
    return row
  }

  // MARK: Sites: a site without a setting of its own

  /// Allow is offered only for pop-ups: as a default it would give every site the camera or the location unasked.
  static func permissionChoices(_ kind: SitePermissionKind) -> [PermissionSetting] {
    kind == .popups ? [.allow, .block] : [.ask, .block]
  }

  static func permissionTitle(_ kind: SitePermissionKind) -> String {
    switch kind {
    case .location: "Location"
    case .camera: "Camera"
    case .microphone: "Microphone"
    case .notifications: "Notifications"
    case .popups: "Pop-ups and redirects"
    default: preconditionFailure("no default row for \(kind)")
    }
  }

  func defaultPermissionBlocks() -> [SettingsBlockView] {
    defaultPermissionPopUps = [:]
    let rows = Self.permissionKinds.compactMap(defaultPermissionRow)
    return rows.isEmpty ? [] : [section("When a site has no setting of its own", rows)]
  }

  private func defaultPermissionRow(_ kind: SitePermissionKind) -> SettingsRowView? {
    guard let current = services.enginePreferences?.defaultPermission(kind) else { return nil }
    let choices = Self.permissionChoices(kind)
    let popUp = self.popUp(.sites, "default.\(kind.rawValue)", choices.map(PageInfoModel.title(of:)),
                           PageInfoModel.title(of: current.value))
    popUp.onChange = { [weak self] title in
      guard let choice = choices.first(where: { PageInfoModel.title(of: $0) == title }) else { return }
      self?.services.enginePreferences?.setDefaultPermission(kind, to: choice)
      self?.refreshEnginePreferences()
      self?.siteSettingsView?.refresh()                 // a site's choice may equal the default now
    }
    let row = self.row(Self.permissionTitle(kind), nil, [popUp])
    mark(row, isManaged: current.isManaged, caption: nil)
    defaultPermissionPopUps[kind] = popUp
    return row
  }

  // MARK: Keeping up

  /// Shows what the engine has now: after a change here, after Reset all settings, and when the window comes forward.
  func refreshEnginePreferences() {
    guard let preferences = services.enginePreferences else { return }
    var changesHeight = false
    func keep(_ row: SettingsRowView?, isManaged: Bool, caption: String?) {
      guard let row else { return }
      row.needsLayout = true                              // a picker is as wide as its title
      if mark(row, isManaged: isManaged, caption: caption) { changesHeight = true }
    }
    if let control = thirdPartyCookiesSwitch, let blocking = preferences.thirdPartyCookieBlocking {
      control.setOn(blocking.value, animated: true)
      keep(control.enclosingSettingsRow, isManaged: blocking.isManaged, caption: Self.thirdPartyCookiesCaption)
    }
    if let popUp = safeBrowsingPopUp, let current = preferences.safeBrowsing {
      popUp.showCurrent(Self.title(current.value))
      keep(popUp.enclosingSettingsRow, isManaged: current.isManaged, caption: Self.safeBrowsingCaption)
    }
    for (kind, popUp) in defaultPermissionPopUps {
      guard let current = preferences.defaultPermission(kind) else { continue }
      popUp.showCurrent(PageInfoModel.title(of: current.value))
      keep(popUp.enclosingSettingsRow, isManaged: current.isManaged, caption: nil)
    }
    if changesHeight, [.privacy, .sites].contains(selectedPane) { fitWindowToPane() }
  }

  /// A managed row is dimmed and says why in place of `caption`. True when what it says changed.
  @discardableResult
  private func mark(_ row: SettingsRowView, isManaged: Bool, caption: String?) -> Bool {
    let caption = isManaged ? Self.managedCaption : caption
    row.setDimmed(isManaged)
    guard row.captionText != caption ?? "" else { return false }
    row.setCaption(caption)
    return true
  }

  /// Reset all settings (#617): the engine forgets the user's choices, so its own defaults apply. Nothing is written.
  /// What one site may do stays.
  func resetEnginePreferences() {
    guard let preferences = services.enginePreferences else { return }
    preferences.resetThirdPartyCookieBlocking()
    preferences.resetSafeBrowsing()
    for kind in Self.permissionKinds { preferences.resetDefaultPermission(kind) }
    refreshEnginePreferences()
    siteSettingsView?.refresh()
  }
}
