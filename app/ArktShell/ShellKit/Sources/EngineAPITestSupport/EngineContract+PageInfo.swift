import EngineAPI
import Foundation

// MARK: - Rule 26 (#582): page info and per-site permissions

extension EngineContract {
  static func siteSettings(_ engine: any EngineClient) throws -> any EngineSiteSettings {
    guard let settings = engine.siteSettings else { throw ContractNotApplicable(driver: "siteSettings") }
    return settings
  }

  /// The tab's reload infobars as the last `.infobarsChanged` reported them.
  static func reloadInfobars(_ recorder: EventRecorder, _ id: TabID) -> [Infobar] {
    let lists = recorder.events(for: id).compactMap { if case .infobarsChanged(_, let list) = $0 { list } else { nil } }
    return (lists.last ?? []).filter { $0.kind == .reload }
  }

  /// Opens a settled tab on each of the two hosts.
  private static func twoSites(_ h: EngineHarness, _ engine: any EngineClient) async throws -> (TabID, TabID) {
    let (first, second) = try h.pagesOnTwoHosts()
    let window = engine.createWindow(host: h.makeWindowHost())
    let a = engine.createTab(url: first, in: window)
    let b = engine.createTab(url: second, in: window)
    try await h.settle(engine, a)
    try await h.settle(engine, b)
    return (a, b)
  }

  public static func pageInfoNamesTheSiteItShows(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    let site = try siteSettings(engine)
    let (a, b) = try await twoSites(h, engine)

    let first = try requireValue(site.pageInfo(of: a), "page info of \(a)")
    let second = try requireValue(site.pageInfo(of: b), "page info of \(b)")
    try require(first.tab == a && second.tab == b, "page info names its tab")
    try require(first.hasSiteSettings && second.hasSiteSettings, "a site's page has site settings")
    try require(!first.host.isEmpty && !first.origin.isEmpty, "page info names the site")
    try require(first.origin != second.origin, "two hosts are two sites")
    try require(!first.permissions.isEmpty, "a site lists its permissions")
    try require(first.permissions.allSatisfy { $0.options.contains($0.setting) }, "a setting is one of its options")
    try require(Set(first.permissions.map(\.kind)).count == first.permissions.count, "each permission is listed once")
    try require(site.pageInfo(of: TabID()) == nil, "an unknown tab has no page info")
    engine.closeTab(a)
    try await wait("the close of \(a)") { !engine.tabIDs.contains(a) }
    try require(site.pageInfo(of: a) == nil, "a closed tab has no page info")
  }

  public static func permissionChangeIsReadBackAndResetRestoresTheDefault(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    let site = try siteSettings(engine)
    let (a, b) = try await twoSites(h, engine)
    let info = try requireValue(site.pageInfo(of: a), "page info of \(a)")
    let permission = try requireValue(info.permissions.first { $0.isDefault }, "a permission at its default")
    let other = try requireValue(permission.options.first { $0 != permission.setting }, "another setting")

    let recorder = EventRecorder(engine)
    site.setPermission(permission.kind, to: other, forOrigin: info.origin, from: a)
    try await wait("the announcement of the change on \(a)") { recorder.events(for: a).contains(.pageInfoChanged(a)) }
    try require(!recorder.events(for: b).contains(.pageInfoChanged(b)), "another site's tab hears nothing")

    let changed = site.pageInfo(of: a)?.permissions.first { $0.kind == permission.kind }
    try require(changed?.setting == other && changed?.isDefault == false, "the change is read back at once")
    let untouched = site.pageInfo(of: b)?.permissions.first { $0.kind == permission.kind }
    try require(untouched == nil || untouched?.isDefault == true, "another site keeps its setting")
    let listed = site.sitesWithPermissions().first { $0.origin == info.origin }
    try require(listed?.permissions.contains { $0.kind == permission.kind && $0.setting == other } == true,
                "the per-site list carries the change")

    site.resetPermissions(forOrigin: info.origin, from: a)

    let reset = site.pageInfo(of: a)?.permissions.first { $0.kind == permission.kind }
    try require(reset == nil || (reset?.isDefault == true && reset?.setting == permission.setting),
                "reset restores the default")
    try require(!site.sitesWithPermissions().contains { $0.origin == info.origin }, "reset leaves the per-site list")
  }

  public static func permissionChangeRaisesTheReloadInfobarOnce(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    let site = try siteSettings(engine)
    let (a, b) = try await twoSites(h, engine)
    let recorder = EventRecorder(engine)
    let info = try requireValue(site.pageInfo(of: a), "page info of \(a)")
    let changes = info.permissions.compactMap { p in p.options.first { $0 != p.setting }.map { (p.kind, $0) } }
    try require(changes.count >= 2, "two permissions to change")

    site.pageInfoDidOpen(tab: a)                      // as the panel does (#782)
    site.pageInfoDidClose(tab: b)                     // nothing changed there
    site.setPermission(changes[0].0, to: changes[0].1, forOrigin: info.origin, from: a)
    site.setPermission(changes[1].0, to: changes[1].1, forOrigin: info.origin, from: a)
    try await wait("both announcements on \(a)") {
      recorder.events(for: a).filter { $0 == .pageInfoChanged(a) }.count >= 2
    }
    try require(reloadInfobars(recorder, a).isEmpty, "no reload infobar while the panel is open")

    site.pageInfoDidClose(tab: a)
    try await wait("the reload infobar on \(a)") { !reloadInfobars(recorder, a).isEmpty }
    site.pageInfoDidClose(tab: a)                     // a second close with no change raises nothing more
    try await settleEvents(engine)

    try require(reloadInfobars(recorder, a).count == 1, "one reload infobar however many changes")
    try require(reloadInfobars(recorder, a).first?.ok != nil, "the reload infobar has a Reload button")
    try require(reloadInfobars(recorder, b).isEmpty, "another tab gets no reload infobar")
  }

  // MARK: Rule 43 (#629): a site's permissions without a tab

  private static func siteSettingsWithoutTab(_ engine: any EngineClient) throws -> any EngineSiteSettings {
    let site = try siteSettings(engine)
    guard site.changesSitesWithoutTab else { throw ContractNotApplicable(driver: "changesSitesWithoutTab") }
    return site
  }

  public static func siteChangesWithoutATab(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    let site = try siteSettingsWithoutTab(engine)
    let (a, b) = try await twoSites(h, engine)
    let info = try requireValue(site.pageInfo(of: a), "page info of \(a)")
    let closed = "https://closed.example"               // open in no tab
    defer { for origin in [info.origin, closed] { site.resetPermissions(forOrigin: origin) } }
    let recorder = EventRecorder(engine)

    site.pageInfoDidOpen(tab: a)
    site.setPermission(.camera, to: .block, forOrigin: info.origin)
    let listed = site.sitesWithPermissions().first { $0.origin == info.origin }
    try require(listed?.permissions.contains { $0.kind == .camera && $0.setting == .block } == true,
                "the list carries the change at once")
    try await wait("the announcement of the change on \(a)") { recorder.events(for: a).contains(.pageInfoChanged(a)) }
    let changed = site.pageInfo(of: a)?.permissions.first { $0.kind == .camera }
    try require(changed?.setting == .block, "the open tab reads the change")

    site.pageInfoDidClose(tab: a)
    try await settleEvents(engine)
    try require(!recorder.events(for: b).contains(.pageInfoChanged(b)), "another site's tab hears nothing")
    try require(reloadInfobars(recorder, a).isEmpty, "no reload is offered")

    site.setPermission(.camera, to: .block, forOrigin: closed)
    let origins = site.sitesWithPermissions().map(\.origin)
    try require(origins.contains(closed), "a site that is not open changes too")
    try require(!origins.contains("http://closed.example") && !origins.contains("\(closed):8443"),
                "another scheme or port of the host is another site")
  }

  public static func siteResetWithoutATabLeavesTheList(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    let site = try siteSettingsWithoutTab(engine)
    let (a, b) = try await twoSites(h, engine)
    let first = try requireValue(site.pageInfo(of: a), "page info of \(a)")
    let second = try requireValue(site.pageInfo(of: b), "page info of \(b)")
    let neighbor = try requireValue(anotherPort(first.origin), "another port of \(first.origin)")
    defer { for origin in [first.origin, second.origin, neighbor] { site.resetPermissions(forOrigin: origin) } }
    site.setPermission(.camera, to: .block, forOrigin: neighbor)
    let before = first.permissions.first { $0.kind == .camera }?.setting
    site.setPermission(.camera, to: .block, forOrigin: first.origin)
    site.setPermission(.camera, to: .block, forOrigin: second.origin)
    try await settleEvents(engine)
    let recorder = EventRecorder(engine)

    site.resetPermissions(forOrigin: first.origin)
    let list = site.sitesWithPermissions().map(\.origin)
    try require(!list.contains(first.origin), "reset takes the site off the list at once")
    try require(list.contains(second.origin), "another site stays on it")
    try require(list.contains(neighbor), "another port of the host stays on it")
    try await wait("the announcement of the reset on \(a)") { recorder.events(for: a).contains(.pageInfoChanged(a)) }
    let reset = site.pageInfo(of: a)?.permissions.first { $0.kind == .camera }
    try require(reset == nil || reset?.setting == before, "the open tab reads the default")
    try await settleEvents(engine)
    try require(!recorder.events(for: b).contains(.pageInfoChanged(b)), "another site's tab hears nothing")
    try require(reloadInfobars(recorder, a).isEmpty, "no reload is offered")
  }

  /// The same scheme and host with a port of its own, whether `origin` names one or not.
  static func anotherPort(_ origin: String) -> String? {
    guard var parts = URLComponents(string: origin), parts.host != nil else { return nil }
    parts.port = parts.port == 8443 ? 8444 : 8443
    return parts.string
  }

  /// Every choice ends a pause, Block too: it then lasts. A pause counts only while the site has no Allow or Block of
  /// its own, so each round starts from a reset.
  public static func anyChoiceEndsAPause(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    let site = try siteSettingsWithoutTab(engine)
    guard let pausePermission = h.pausePermission else { throw ContractNotApplicable(driver: "pausePermission") }
    let origin = "https://paused.example"
    defer { site.resetPermissions(forOrigin: origin) }
    func camera() -> SitePermission? {
      site.sitesWithPermissions().first { $0.origin == origin }?.permissions.first { $0.kind == .camera }
    }
    for choice in [PermissionSetting.allow, .ask, .block, nil] {
      site.resetPermissions(forOrigin: origin)
      try await pausePermission(engine, .camera, origin)
      let paused = try requireValue(camera(), "the paused permission on the list")
      try require(paused.setting == .block && paused.isBlockedAfterUnansweredQuestions, "the list says it is paused")
      if let choice {
        site.setPermission(.camera, to: choice, forOrigin: origin)
      } else {
        site.resetPermissions(forOrigin: origin)
      }
      try require(camera()?.isBlockedAfterUnansweredQuestions != true, "\(String(describing: choice)) ends the pause")
      let expected = choice == .ask ? nil : choice
      try require(camera()?.setting == expected, "the list reads \(String(describing: expected))")
    }
  }

  public static func autoPictureInPictureWithoutATab(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    let site = try siteSettingsWithoutTab(engine)
    let (a, _) = try await twoSites(h, engine)
    let info = try requireValue(site.pageInfo(of: a), "page info of \(a)")
    guard let start = info.autoPictureInPicture else { throw ContractNotApplicable(driver: "autoPictureInPicture") }
    defer { site.resetPermissions(forOrigin: info.origin) }
    func listed() -> SitePermissions? { site.sitesWithPermissions().first { $0.origin == info.origin } }
    try require(listed()?.autoPictureInPicture == nil, "the default is not on the list")
    let recorder = EventRecorder(engine)
    for resets in [false, true] {
      site.setAutoPictureInPicture(!start.isOn, forOrigin: info.origin)
      try require(listed()?.autoPictureInPicture == SiteSwitch(isOn: !start.isOn, isDefault: false),
                  "a site is on the list for it alone")
      if resets {
        site.resetPermissions(forOrigin: info.origin)
      } else {
        site.setAutoPictureInPicture(start.isOn, forOrigin: info.origin)
      }
      try require(listed() == nil, "back at the default, the site leaves the list")
    }
    try await wait("the announcement on \(a)") { recorder.events(for: a).contains(.pageInfoChanged(a)) }
    try require(site.pageInfo(of: a)?.autoPictureInPicture == start, "the open tab reads the default")
    try require(reloadInfobars(recorder, a).isEmpty, "no reload is offered")
  }

  /// Lets an engine that delivers one main-actor turn later report what it still holds.
  private static func settleEvents(_ engine: any EngineClient) async throws {
    for _ in 0..<3 { await Task.yield() }
  }
}
