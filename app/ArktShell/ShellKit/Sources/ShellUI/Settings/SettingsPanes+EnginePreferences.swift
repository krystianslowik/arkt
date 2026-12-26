import AppKit
import EngineAPI

/// The rows whose value the engine keeps (#616, #629), and Websites use (#628), which the shell stores and the engine
/// applies. Each shows only while the engine offers it; until then the pane's last line says it is coming. A row writes
/// only when the user changes it, and then shows what the engine reads back: a managed value, or a choice the engine
/// refused, never looks accepted.
extension SettingsWindowController {
  /// A row that waits for the engine.
  enum EngineRow: CaseIterable {
    case websiteColors, thirdPartyCookies, sitePermissions
  }

  /// A default permission's row and its picker.
  struct PermissionRow {
    let row: SettingsRowView
    let popUp: SettingsPopUpButton
  }

  static let thirdPartyCookiesCaption = "Some sign-ins and embedded content may stop working."
  static let managedCaption = "Set by a policy or an extension"
  static let permissionKinds: [SitePermissionKind] = [.location, .camera, .microphone, .notifications, .popups]

  var shownEngineRows: Set<EngineRow> {
    guard let preferences = services.enginePreferences else { return [] }
    var rows: Set<EngineRow> = []
    if preferences.canSetPageColorScheme { rows.insert(.websiteColors) }
    if preferences.thirdPartyCookieBlocking != nil { rows.insert(.thirdPartyCookies) }
    if Self.permissionKinds.contains(where: { preferences.defaultPermission($0) != nil }) {
      rows.insert(.sitePermissions)
    }
    return rows
  }

  // MARK: Appearance: Websites

  func websitesBlocks() -> [SettingsBlockView] {
    guard shownEngineRows.contains(.websiteColors) else { return [] }
    let schemes = PageColorScheme.allCases
    let control = SettingsSegmentedControl(segments: schemes.map(Self.title),
                                           selected: schemes.firstIndex(of: settings.websiteColorScheme) ?? 0)
    control.onChange = { [weak self] index in self?.settings.websiteColorScheme = schemes[index] }
    identify(control, .appearance, "websiteColorScheme")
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
    guard let blocking = services.enginePreferences?.thirdPartyCookieBlocking else { return [] }
    let control = toggle(.privacy, "blockThirdPartyCookies", on: blocking.value) { [weak self] on in
      self?.services.enginePreferences?.setThirdPartyCookieBlocking(on)
      self?.refreshEnginePreferences()
    }
    let row = self.row("Block third-party cookies", Self.thirdPartyCookiesCaption, [control])
    thirdPartyCookiesSwitch = control
    mark(row, isManaged: blocking.isManaged, caption: Self.thirdPartyCookiesCaption)
    return [section("Tracking", [row])]
  }

  // MARK: Privacy: Site permissions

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

  static func title(_ setting: PermissionSetting) -> String {
    switch setting {
    case .allow: "Allow"
    case .ask: "Ask"
    case .block: "Block"
    }
  }

  func sitePermissionBlocks() -> [SettingsBlockView] {
    permissionRows = [:]
    let rows = Self.permissionKinds.compactMap(permissionRow)
    return rows.isEmpty ? [] : [section("Site permissions", rows)]
  }

  private func permissionRow(_ kind: SitePermissionKind) -> SettingsRowView? {
    guard let current = services.enginePreferences?.defaultPermission(kind) else { return nil }
    let choices = Self.permissionChoices(kind)
    let popUp = self.popUp(.privacy, "permission.\(kind.rawValue)", choices.map(Self.title),
                      Self.title(current.value))
    popUp.onChange = { [weak self] title in
      guard let choice = choices.first(where: { Self.title($0) == title }) else { return }
      self?.services.enginePreferences?.setDefaultPermission(kind, to: choice)
      self?.refreshEnginePreferences()
    }
    let row = self.row(Self.permissionTitle(kind), nil, [popUp])
    mark(row, isManaged: current.isManaged, caption: nil)
    permissionRows[kind] = PermissionRow(row: row, popUp: popUp)
    return row
  }

  // MARK: Keeping up

  /// Shows what the engine has now: after a change here, after Reset all settings, and when the window comes forward.
  func refreshEnginePreferences() {
    guard let preferences = services.enginePreferences else { return }
    var changesHeight = false
    if let control = thirdPartyCookiesSwitch, let row = control.enclosingSettingsRow,
       let blocking = preferences.thirdPartyCookieBlocking {
      control.setOn(blocking.value, animated: true)
      changesHeight = mark(row, isManaged: blocking.isManaged, caption: Self.thirdPartyCookiesCaption)
    }
    for (kind, shown) in permissionRows {
      guard let current = preferences.defaultPermission(kind) else { continue }
      shown.popUp.showCurrent(Self.title(current.value))
      shown.row.needsLayout = true                              // the picker is as wide as its title
      if mark(shown.row, isManaged: current.isManaged, caption: nil) { changesHeight = true }
    }
    if changesHeight, selectedPane == .privacy { fitWindowToPane() }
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
  func resetEnginePreferences() {
    guard let preferences = services.enginePreferences else { return }
    preferences.resetThirdPartyCookieBlocking()
    for kind in Self.permissionKinds { preferences.resetDefaultPermission(kind) }
    refreshEnginePreferences()
  }
}
