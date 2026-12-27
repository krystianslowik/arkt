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
    /// The host as the address bar writes it, with the port when there is one and the scheme when it is not https, or
    /// when another site in the list has the same host: each is a site of its own (`name(of:hostIsShared:)`).
    var name: String
    var host: String
    /// "Camera and microphone allowed, location blocked".
    var summary: String
    var permissions: [SitePermission]
    /// Only where it is, or was when the site opened, not at the default.
    var autoPictureInPicture: SiteSwitch?
    /// The last reset left it on the list: a wider setting (a whole domain, a policy) still applies.
    var isKept = false
    /// The site keeps something this list has no row for.
    var hasOtherPermissions = false

    var id: String { origin }
    /// Anything Reset Site would change.
    var canReset: Bool {
      hasOtherPermissions || autoPictureInPicture?.isDefault == false
        || permissions.contains(where: \.hasSomethingToReset)
    }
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
  private var putBackSwitch: SiteSwitch?
  /// The open site was reset and is still listed.
  private var isOpenSiteKept = false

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
      let video = index.flatMap { list[$0].autoPictureInPicture }
      if video != nil { putBackSwitch = nil }
      if let before, !(now.isEmpty && putBack.isEmpty && video == nil && putBackSwitch == nil) {
        // The open site keeps its rows in place; what it gained comes last.
        let known = before.permissions.compactMap { old in now.first { $0.kind == old.kind } ?? putBack[old.kind] }
        let merged = known + now.filter { new in !known.contains { $0.kind == new.kind } }
        if let index {
          list[index].permissions = merged
          list[index].autoPictureInPicture = video ?? putBackSwitch
        } else {
          let site = SitePermissions(origin: openOrigin, host: before.host, permissions: merged,
                                     autoPictureInPicture: putBackSwitch)
          // After the nearest site before it that is still there.
          let place = sites.prefix { $0.origin != openOrigin }.reversed().lazy.compactMap { earlier in
            list.firstIndex { $0.origin == earlier.origin }
          }.first
          list.insert(site, at: place.map { $0 + 1 } ?? 0)
        }
      } else if index == nil {
        close()
      }
    }
    let hosts = Dictionary(grouping: list, by: \.host)
    sites = list.map { site in
      let shared = (hosts[site.host]?.count ?? 0) > 1
      return Site(origin: site.origin, name: Self.name(of: site, hostIsShared: shared), host: site.host,
                  summary: Self.summary(site.permissions, autoPictureInPicture: site.autoPictureInPicture,
                                        others: site.hasOtherPermissions),
                  permissions: site.permissions, autoPictureInPicture: site.autoPictureInPicture,
                  isKept: isOpenSiteKept && site.origin == openOrigin,
                  hasOtherPermissions: site.hasOtherPermissions)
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
    putBackSwitch = nil
    isOpenSiteKept = false
  }

  /// One permission of a site, the open one unless it closed meanwhile.
  func set(_ kind: SitePermissionKind, to setting: PermissionSetting, of origin: String) {
    engine.setPermission(kind, to: setting, forOrigin: origin)
    if origin == openOrigin, let site = sites.first(where: { $0.origin == origin }),
       var permission = site.permissions.first(where: { $0.kind == kind }) {
      permission.setting = setting
      permission.isDefault = true
      permission.isBlockedAfterUnansweredQuestions = false
      // `refresh` drops it again when the engine lists the permission. One that was put back before and still is not
      // listed did not take this choice: it stays at the default it had.
      putBack[kind] = putBack[kind] ?? permission
    }
    refresh()
  }

  func setAutoPictureInPicture(_ isOn: Bool, of origin: String) {
    engine.setAutoPictureInPicture(isOn, forOrigin: origin)
    if origin == openOrigin { putBackSwitch = putBackSwitch ?? SiteSwitch(isOn: isOn, isDefault: true) }
    refresh()
  }

  /// Every setting of one site back to its default. The list decides whether the site leaves: a wider setting, for
  /// a whole domain or from a policy, stays. False when the site is still listed; an open one then stays open.
  @discardableResult
  func reset(_ origin: String) -> Bool {
    engine.resetPermissions(forOrigin: origin)
    let isGone = !engine.sitesWithPermissions().contains { $0.origin == origin }
    if openOrigin == origin {
      if isGone { close() } else { (putBack, putBackSwitch) = ([:], nil) }
      isOpenSiteKept = !isGone
    }
    refresh()
    return isGone
  }

  // MARK: Words

  /// Built from the origin, because the engine's host has no port: "localhost:3000", "http://fieldguide.example".
  static func name(of site: SitePermissions, hostIsShared: Bool) -> String {
    guard !site.host.isEmpty, let separator = site.origin.range(of: "://") else { return site.origin }
    let scheme = String(site.origin[..<separator.upperBound])
    let port = site.origin[separator.upperBound...].range(of: #":\d+$"#, options: .regularExpression)
      .map { String(site.origin[$0]) } ?? ""
    let host = site.host.hasSuffix(port) ? String(site.host.dropLast(port.count)) : site.host
    return (scheme == "https://" && !hostIsShared ? "" : scheme) + HostDisplay.text(forHost: host) + port
  }

  /// The permissions by what the site may do, each group in the engine's order: "Camera and microphone allowed,
  /// location blocked". A permission at its default is left out. A pause comes after what the user chose.
  static func summary(_ permissions: [SitePermission], autoPictureInPicture: SiteSwitch? = nil,
                      others: Bool = false) -> String {
    func group(_ words: String, _ belongs: (SitePermission) -> Bool) -> String? {
      let names = permissions.filter(belongs).map(name(inSentence:))
      guard let last = names.last else { return nil }
      return (names.count == 1 ? last : names.dropLast().joined(separator: ", ") + " and " + last) + " " + words
    }
    func chosen(_ setting: PermissionSetting) -> (SitePermission) -> Bool {
      { $0.setting == setting && !$0.isDefault && !$0.isBlockedAfterUnansweredQuestions }
    }
    var groups = [group("allowed", chosen(.allow)), group("set to ask", chosen(.ask)), group("blocked", chosen(.block)),
                  group("blocked for a week", \.isBlockedAfterUnansweredQuestions)].compactMap(\.self)
    if let video = autoPictureInPicture, !video.isDefault {
      groups.append("Auto Picture in Picture \(video.isOn ? "on" : "off")")
    }
    if others { groups.append("other permissions") }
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
}
