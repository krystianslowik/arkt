import EngineAPI
import Foundation

/// The sites with permissions of their own (#133, #629), as Settings lists them: the engine's list, narrowed by a
/// search and a permission, with one site open at a time. It knows nothing of the tab it is shown in.
///
/// The engine lists only what is not at its default. A permission put back to the default in the open site stays in
/// that site until it closes, so a wrong choice can be taken back where it was made; so does the site itself.
@MainActor
final class SiteSettingsModel {
  struct Site: Equatable, Identifiable {
    var origin: String
    /// The host as the address bar writes it, or the whole origin when another site in the list has the same host.
    var name: String
    var host: String
    /// "Camera and microphone allowed, location blocked".
    var summary: String
    var permissions: [SitePermission]

    var id: String { origin }
    /// Anything Reset Permissions would change.
    var canReset: Bool { permissions.contains { !$0.isDefault } }
    /// The tile's letter; none for an address that starts with a sign.
    var letter: String {
      let name = host.hasPrefix("www.") ? host.dropFirst(4) : host[...]
      return name.first.flatMap { $0.isLetter || $0.isNumber ? String($0).uppercased() : nil } ?? ""
    }
  }

  struct Filter: Equatable {
    var kind: SitePermissionKind
    var title: String
  }

  private let engine: any EngineSiteSettings
  /// Every site, in the engine's order (by host).
  private(set) var sites: [Site] = []
  var query = ""
  private(set) var filter: SitePermissionKind?
  private(set) var openOrigin: String?
  /// The open site's permissions that were put back to their default since it opened.
  private var putBack: [SitePermissionKind: SitePermission] = [:]

  init(engine: any EngineSiteSettings) {
    self.engine = engine
    refresh()
  }

  // MARK: What shows

  var isEmpty: Bool { sites.isEmpty }

  /// The sites the search and the permission leave.
  var shownSites: [Site] {
    let words = query.split(whereSeparator: \.isWhitespace)
    return sites.filter { site in
      (filter == nil || site.permissions.contains { $0.kind == filter })
        && words.allSatisfy { word in
          site.name.localizedStandardContains(word) || site.origin.localizedStandardContains(word)
        }
    }
  }

  /// The permissions some site has a setting for, in the engine's words.
  var filters: [Filter] {
    var titles: [SitePermissionKind: String] = [:]
    for permission in sites.flatMap(\.permissions) { titles[permission.kind] = permission.title }
    return SitePermissionKind.allCases.compactMap { kind in titles[kind].map { Filter(kind: kind, title: $0) } }
  }

  // MARK: Reading

  /// Reads the engine's list again: after a change here, and when Settings comes forward (the engine announces
  /// changes only for open tabs).
  func refresh() {
    var list = engine.sitesWithPermissions()
    if let openOrigin {
      let index = list.firstIndex { $0.origin == openOrigin }
      let before = sites.first { $0.origin == openOrigin }
      let now = index.map { list[$0].permissions } ?? []
      for permission in now { putBack[permission.kind] = nil }
      if let before, !(now.isEmpty && putBack.isEmpty) {
        // The open site keeps its rows in place; what it gained comes last.
        let known = before.permissions.compactMap { old in now.first { $0.kind == old.kind } ?? putBack[old.kind] }
        let merged = known + now.filter { new in !known.contains { $0.kind == new.kind } }
        if let index {
          list[index].permissions = merged
        } else {
          let site = SitePermissions(origin: openOrigin, host: before.host, permissions: merged)
          let place = sites.prefix { $0.origin != openOrigin }.last.flatMap { last in
            list.firstIndex { $0.origin == last.origin }
          }
          list.insert(site, at: place.map { $0 + 1 } ?? 0)
        }
      } else if index == nil {
        close()
      }
    }
    let hosts = Dictionary(grouping: list, by: \.host)
    sites = list.map { site in
      let shared = (hosts[site.host]?.count ?? 0) > 1
      let host = HostDisplay.text(forHost: site.host)
      let scheme = site.origin.range(of: "://").map { String(site.origin[..<$0.upperBound]) } ?? ""
      return Site(origin: site.origin, name: shared ? scheme + host : host, host: site.host,
                  summary: Self.summary(site.permissions), permissions: site.permissions)
    }
    if let filter, !filters.contains(where: { $0.kind == filter }) { self.filter = nil }
  }

  // MARK: Actions

  func setFilter(_ kind: SitePermissionKind?) { filter = kind }

  /// Opens the site, or closes it when it is the open one.
  func toggle(_ origin: String) {
    let opens = openOrigin != origin
    close()
    openOrigin = opens ? origin : nil
    refresh()
  }

  private func close() {
    openOrigin = nil
    putBack = [:]
  }

  /// One permission of the open site.
  func set(_ kind: SitePermissionKind, to setting: PermissionSetting) {
    guard let openOrigin, let site = sites.first(where: { $0.origin == openOrigin }),
          var permission = site.permissions.first(where: { $0.kind == kind }) else { return }
    engine.setPermission(kind, to: setting, forOrigin: openOrigin)
    permission.setting = setting
    permission.isDefault = true
    putBack[kind] = permission                 // `refresh` drops it again when the engine still lists the permission
    refresh()
  }

  /// Every permission of one site back to the general settings; the site leaves the list.
  func reset(_ origin: String) {
    engine.resetPermissions(forOrigin: origin)
    if openOrigin == origin { close() }
    refresh()
  }

  /// How many sites Reset All changes: all of them, whatever the search and the permission show.
  var resettableCount: Int { engine.sitesWithPermissions().count }

  func resetAll() {
    for site in engine.sitesWithPermissions() { engine.resetPermissions(forOrigin: site.origin) }
    close()
    refresh()
  }

  // MARK: Words

  /// The permissions by what the site may do, each group in the engine's order: "Camera and microphone allowed,
  /// location blocked". A permission at its default is left out.
  static func summary(_ permissions: [SitePermission]) -> String {
    let groups: [String] = [PermissionSetting.allow, .ask, .block].compactMap { setting in
      let group = permissions.filter { $0.setting == setting && !$0.isDefault }
      guard !group.isEmpty else { return nil }
      let names = group.map(name(inSentence:))
      let list = names.count == 1 ? names[0] : names.dropLast().joined(separator: ", ") + " and " + (names.last ?? "")
      return switch setting {
      case .allow: "\(list) allowed"
      case .ask: "\(list) set to ask"
      case .block: "\(list) blocked"
      }
    }
    let text = groups.joined(separator: ", ")
    guard let first = text.first else { return "Uses your general settings" }
    return first.uppercased() + text.dropFirst()
  }

  /// "camera" inside a sentence; a name or an abbreviation keeps its capitals ("USB devices", "JavaScript").
  private static func name(inSentence permission: SitePermission) -> String {
    switch permission.kind {
    case .javascript, .midiDevices, .usbDevices, .hidDevices, .bluetoothDevices: permission.title
    default: permission.title.prefix(1).lowercased() + permission.title.dropFirst()
    }
  }

  /// "5 sites go back to your general settings. Cookies and site data stay."
  static func resetAllText(count: Int, locale: Locale = .current) -> String {
    let sites = count == 1 ? "1 site goes" : "\(count.formatted(.number.locale(locale))) sites go"
    return "\(sites) back to your general settings. Cookies and site data stay."
  }
}
