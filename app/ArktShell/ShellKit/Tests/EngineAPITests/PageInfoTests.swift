import AppKit
import Testing
import EngineAPI
@testable import EngineAPITestSupport

/// Page info and per-site permissions (#582, part of #122): InMemoryEngine's page info for each kind of page, the
/// per-site calls, the reload infobar a change raises, and Settings' per-site list (#133).
@MainActor
struct PageInfoTests {
  private func tab(_ engine: InMemoryEngine, _ address: String) throws -> TabID {
    let url = try #require(URL(string: address))
    let tab = engine.createTab(url: url, in: engine.createWindow(host: StubWindowHost()))
    engine.finishLoad(tab, title: "Page")
    return tab
  }

  private func settings(_ engine: InMemoryEngine) throws -> any EngineSiteSettings {
    try #require(engine.siteSettings)
  }

  private func reloadInfobars(_ recorder: EventRecorder, _ tab: TabID) -> [[Infobar]] {
    recorder.events(for: tab).compactMap {
      if case .infobarsChanged(_, let list) = $0 { list.filter { $0.kind == .reload } } else { nil }
    }
  }

  // MARK: What each page reports

  @Test func secureSiteReportsHostConnectionAndTheCommonPermissionsAtTheirDefaults() throws {
    let engine = InMemoryEngine()
    let id = try tab(engine, "https://fieldguide.example/trails")
    let info = try #require(try settings(engine).pageInfo(of: id))

    #expect(info.tab == id)
    #expect(info.origin == "https://fieldguide.example")
    #expect(info.host == "fieldguide.example")
    #expect(info.connection == .secure)
    #expect(info.hasSiteSettings)
    #expect(info.siteData == SiteData.none)
    #expect(info.permissions.map(\.kind) == [.location, .camera, .microphone, .notifications])
    #expect(info.permissions.map(\.title) == ["Location", "Camera", "Microphone", "Notifications"])
    #expect(info.permissions.allSatisfy { $0.setting == .ask && $0.isDefault && $0.options == [.allow, .ask, .block] })
  }

  @Test func httpPageIsNotSecure() throws {
    let engine = InMemoryEngine()
    let info = try #require(try settings(engine).pageInfo(of: tab(engine, "http://old-mirror.fieldguide.example/")))
    #expect(info.connection == .notSecure)
    #expect(info.certificate == nil)
    #expect(info.hasSiteSettings)
  }

  @Test func localFileHasNoSiteSettings() throws {
    let engine = InMemoryEngine()
    let info = try #require(try settings(engine).pageInfo(of: tab(engine, "file:///tmp/trail-notes.html")))
    #expect(info.connection == .localFile)
    #expect(info.host == "trail-notes.html")
    #expect(info.permissions.isEmpty)
    #expect(info.siteData == nil)
    #expect(!info.hasSiteSettings)
  }

  @Test(arguments: ["chrome://settings/", "about:blank", "arkt://newtab/"])
  func internalPageHasNoSiteSettings(_ address: String) throws {
    let engine = InMemoryEngine()
    let info = try #require(try settings(engine).pageInfo(of: tab(engine, address)))
    #expect(info.connection == .internalPage)
    #expect(info.permissions.isEmpty)
    #expect(!info.hasSiteSettings)
  }

  @Test func idnHostKeepsTheEngineForm() throws {
    let engine = InMemoryEngine()
    let id = try tab(engine, "https://xn--bergfhrer-verband-kartenarchiv-q9b.example/")
    let info = try #require(try settings(engine).pageInfo(of: id))
    #expect(info.host == "xn--bergfhrer-verband-kartenarchiv-q9b.example")
  }

  @Test func unknownClosedOrBlankTabHasNoPageInfo() throws {
    let engine = InMemoryEngine()
    let window = engine.createWindow(host: StubWindowHost())
    let blank = engine.createTab(url: nil, in: window)
    let closed = try tab(engine, "https://fieldguide.example/")
    engine.closeTab(closed)
    #expect(try settings(engine).pageInfo(of: TabID()) == nil)
    #expect(try settings(engine).pageInfo(of: blank) == nil)
    #expect(try settings(engine).pageInfo(of: closed) == nil)
  }

  @Test func connectionCertificateAndSiteDataComeFromTheDrivers() throws {
    let engine = InMemoryEngine()
    let id = try tab(engine, "https://fieldguide.example/")
    let certificate = CertificateSummary(issuedTo: "fieldguide.example", issuedBy: "Example Trust CA")
    engine.setConnection(id, .certificateError, certificate: certificate)
    engine.setSiteData(SiteData(cookies: 1_284, bytes: 312_000_000), forOrigin: "https://fieldguide.example")
    let info = try #require(try settings(engine).pageInfo(of: id))
    #expect(info.connection == .certificateError)
    #expect(info.certificate == certificate)
    #expect(info.siteData == SiteData(cookies: 1_284, bytes: 312_000_000))
  }

  @Test func tenPermissionsAreListedChangedOnesAfterTheCommonOnes() throws {
    let engine = InMemoryEngine()
    let id = try tab(engine, "https://fieldguide.example/")
    let site = try settings(engine)
    let changes: [(SitePermissionKind, PermissionSetting)] = [
      (.popups, .allow), (.sound, .block), (.clipboard, .allow), (.midiDevices, .allow), (.automaticDownloads, .block),
      (.javascript, .block),
    ]
    for (kind, setting) in changes { site.setPermission(kind, to: setting, forOrigin: "https://fieldguide.example", from: id) }
    let info = try #require(site.pageInfo(of: id))
    #expect(info.permissions.count == 10)
    #expect(info.permissions.map(\.kind) == [.location, .camera, .microphone, .notifications, .popups, .sound,
                                              .javascript, .automaticDownloads, .clipboard, .midiDevices])
    #expect(info.permissions.dropFirst(4).allSatisfy { !$0.isDefault })
    #expect(info.permissions.first { $0.kind == .popups }?.options == [.allow, .block], "pop-ups have no Ask")
  }

  // MARK: Open panels (#782)

  @Test func openAndCloseAreRecordedPerTab() throws {
    let engine = InMemoryEngine()
    let a = try tab(engine, "https://alpha.example/")
    let b = try tab(engine, "https://beta.example/")
    let site = try settings(engine)

    site.pageInfoDidOpen(tab: a)
    site.pageInfoDidOpen(tab: b)
    site.pageInfoDidOpen(tab: TabID())                // an unknown tab is not recorded
    #expect(engine.openPageInfoPanels == [a, b])

    site.pageInfoDidClose(tab: a)                     // closes with no change to offer a reload for
    #expect(engine.openPageInfoPanels == [b])
    engine.closeTab(b)
    #expect(engine.openPageInfoPanels.isEmpty, "a closed tab's panel is gone")
  }

  // MARK: Per-site calls

  @Test func setPermissionChangesTheSiteOnlyAndIsReadBackAtOnce() throws {
    let engine = InMemoryEngine()
    let alpha = try tab(engine, "https://alpha.example/a")
    let beta = try tab(engine, "https://beta.example/b")
    let site = try settings(engine)

    site.setPermission(.camera, to: .block, forOrigin: "https://alpha.example", from: alpha)

    let camera = try #require(site.pageInfo(of: alpha)?.permissions.first { $0.kind == .camera })
    #expect(camera.setting == .block && !camera.isDefault)
    #expect(site.pageInfo(of: beta)?.permissions.first { $0.kind == .camera }?.isDefault == true)
  }

  @Test func settingTheDefaultValueAgainClearsTheException() throws {
    let engine = InMemoryEngine()
    let id = try tab(engine, "https://alpha.example/")
    let site = try settings(engine)
    site.setPermission(.location, to: .allow, forOrigin: "https://alpha.example", from: id)
    site.setPermission(.location, to: .ask, forOrigin: "https://alpha.example", from: id)
    let location = try #require(site.pageInfo(of: id)?.permissions.first { $0.kind == .location })
    #expect(location.setting == .ask && location.isDefault)
    #expect(site.sitesWithPermissions().isEmpty)
  }

  @Test func aChangeIsAnnouncedOnEveryTabOfTheSiteAndRaisesNoInfobarYet() throws {
    let engine = InMemoryEngine()
    let first = try tab(engine, "https://alpha.example/a")
    let second = try tab(engine, "https://alpha.example/b")
    let other = try tab(engine, "https://beta.example/")
    let recorder = EventRecorder(engine)
    let site = try settings(engine)

    site.setPermission(.camera, to: .block, forOrigin: "https://alpha.example", from: first)
    site.setPermission(.microphone, to: .allow, forOrigin: "https://alpha.example", from: first)

    #expect(recorder.events(for: first) == [.pageInfoChanged(first), .pageInfoChanged(first)])
    #expect(recorder.events(for: second) == [.pageInfoChanged(second), .pageInfoChanged(second)])
    #expect(recorder.events(for: other).isEmpty)
  }

  @Test func closingThePanelAfterAChangeRaisesTheReloadInfobarOnceOnThatTab() throws {
    let engine = InMemoryEngine()
    let first = try tab(engine, "https://alpha.example/a")
    let second = try tab(engine, "https://alpha.example/b")
    let site = try settings(engine)
    site.setPermission(.camera, to: .block, forOrigin: "https://alpha.example", from: first)
    site.setPermission(.microphone, to: .allow, forOrigin: "https://alpha.example", from: first)
    let recorder = EventRecorder(engine)

    site.pageInfoDidClose(tab: second)
    site.pageInfoDidClose(tab: first)
    site.pageInfoDidClose(tab: first)

    let lists = reloadInfobars(recorder, first)
    #expect(lists.count == 1, "one infobarsChanged on the panel's tab")
    let bar = try #require(lists.first?.first)
    #expect(bar.kind == .reload)
    #expect(bar.message == "To apply your updated settings to this site, reload this page")
    #expect(bar.ok?.title == "Reload")
    #expect(reloadInfobars(recorder, second).isEmpty, "only the tab the change came from")
  }

  @Test func closingThePanelWithoutAChangeRaisesNothing() throws {
    let engine = InMemoryEngine()
    let id = try tab(engine, "https://alpha.example/")
    let recorder = EventRecorder(engine)
    try settings(engine).pageInfoDidClose(tab: id)
    #expect(recorder.events(for: id).isEmpty)
  }

  @Test func reloadOnTheReloadInfobarReloadsThePage() throws {
    let engine = InMemoryEngine()
    let id = try tab(engine, "https://alpha.example/")
    try settings(engine).setPermission(.camera, to: .block, forOrigin: "https://alpha.example", from: id)
    try settings(engine).pageInfoDidClose(tab: id)
    let bar = try #require(engine.infobars(of: id).first { $0.kind == .reload })
    let recorder = EventRecorder(engine)

    engine.act(on: bar.id, action: .ok)

    #expect(recorder.events(for: id) == [.infobarsChanged(id, []), .loadingChanged(id, isLoading: true)])
  }

  @Test func unchangedOrUnofferedSettingAnnouncesNothing() throws {
    let engine = InMemoryEngine()
    let id = try tab(engine, "https://alpha.example/")
    let recorder = EventRecorder(engine)
    let site = try settings(engine)

    site.setPermission(.location, to: .ask, forOrigin: "https://alpha.example", from: id)   // already the default
    site.setPermission(.popups, to: .ask, forOrigin: "https://alpha.example", from: id)     // not offered
    site.pageInfoDidClose(tab: id)

    #expect(recorder.events(for: id).isEmpty)
    #expect(site.sitesWithPermissions().isEmpty)
  }

  @Test func resetPutsEveryPermissionBackAndKeepsSiteData() throws {
    let engine = InMemoryEngine()
    let id = try tab(engine, "https://alpha.example/")
    let site = try settings(engine)
    engine.setSiteData(SiteData(cookies: 14, bytes: 2_400_000), forOrigin: "https://alpha.example")
    site.setPermission(.camera, to: .block, forOrigin: "https://alpha.example", from: id)
    site.setPermission(.popups, to: .allow, forOrigin: "https://alpha.example", from: id)
    let recorder = EventRecorder(engine)

    site.resetPermissions(forOrigin: "https://alpha.example", from: id)
    site.resetPermissions(forOrigin: "https://alpha.example", from: id)

    let info = try #require(site.pageInfo(of: id))
    #expect(info.permissions.map(\.kind) == [.location, .camera, .microphone, .notifications])
    #expect(info.permissions.allSatisfy { $0.isDefault })
    #expect(info.siteData == SiteData(cookies: 14, bytes: 2_400_000))
    #expect(recorder.events(for: id) == [.pageInfoChanged(id)], "the first reset is announced, the second is not")
  }

  // MARK: Auto Picture in Picture (#651)

  @Test func autoPictureInPictureIsNotAvailableUnlessTheEngineHasIt() throws {
    let engine = InMemoryEngine()
    let id = try tab(engine, "https://alpha.example/")
    let recorder = EventRecorder(engine)
    let site = try settings(engine)
    #expect(site.pageInfo(of: id)?.autoPictureInPicture == nil)

    site.setAutoPictureInPicture(true, forOrigin: "https://alpha.example", from: id)

    #expect(site.pageInfo(of: id)?.autoPictureInPicture == nil)
    #expect(recorder.events(for: id).isEmpty)
  }

  @Test func autoPictureInPictureIsKeptPerSiteAndNeedsNoReload() throws {
    let engine = InMemoryEngine()
    engine.defaultAutoPictureInPicture = true
    let alpha = try tab(engine, "https://alpha.example/")
    let beta = try tab(engine, "https://beta.example/")
    let recorder = EventRecorder(engine)
    let site = try settings(engine)
    #expect(site.pageInfo(of: alpha)?.autoPictureInPicture == SiteSwitch(isOn: true, isDefault: true))

    site.setAutoPictureInPicture(true, forOrigin: "https://alpha.example", from: alpha)       // what it is already
    #expect(recorder.events(for: alpha).isEmpty)
    site.setAutoPictureInPicture(false, forOrigin: "https://alpha.example", from: alpha)
    site.pageInfoDidClose(tab: alpha)

    #expect(site.pageInfo(of: alpha)?.autoPictureInPicture == SiteSwitch(isOn: false, isDefault: false))
    #expect(site.pageInfo(of: beta)?.autoPictureInPicture == SiteSwitch(isOn: true, isDefault: true))
    #expect(recorder.events(for: alpha) == [.pageInfoChanged(alpha)], "announced, and no reload infobar")
    #expect(recorder.events(for: beta).isEmpty)

    engine.navigate(alpha, to: try #require(URL(string: "https://alpha.example/later")))
    #expect(site.pageInfo(of: alpha)?.autoPictureInPicture?.isOn == false, "the site keeps it")
  }

  @Test func resetPutsAutoPictureInPictureBackToo() throws {
    let engine = InMemoryEngine()
    engine.defaultAutoPictureInPicture = true
    let id = try tab(engine, "https://alpha.example/")
    let site = try settings(engine)
    site.setAutoPictureInPicture(false, forOrigin: "https://alpha.example", from: id)
    let recorder = EventRecorder(engine)

    site.resetPermissions(forOrigin: "https://alpha.example", from: id)
    site.resetPermissions(forOrigin: "https://alpha.example", from: id)

    #expect(site.pageInfo(of: id)?.autoPictureInPicture == SiteSwitch(isOn: true, isDefault: true))
    #expect(recorder.events(for: id) == [.pageInfoChanged(id)], "the first reset is announced, the second is not")
  }

  // MARK: A permission the engine blocks for a week

  /// Block during the week is a choice like any other: it is announced, offers the reload and stays after the week.
  @Test func blockDuringAPauseIsAChoice() throws {
    let engine = InMemoryEngine()
    let id = try tab(engine, "https://alpha.example/")
    let site = try settings(engine)
    engine.pausePermission(.clipboard, forOrigin: "https://alpha.example")
    let paused = try #require(site.pageInfo(of: id)?.permissions.last)
    #expect(paused.kind == .clipboard && paused.setting == .block && paused.isDefault && paused.hasSomethingToReset)
    let recorder = EventRecorder(engine)

    site.setPermission(.clipboard, to: .block, forOrigin: "https://alpha.example", from: id)

    #expect(recorder.events(for: id) == [.pageInfoChanged(id)])
    let blocked = try #require(site.pageInfo(of: id)?.permissions.last)
    #expect(blocked.setting == .block && !blocked.isDefault && !blocked.isBlockedAfterUnansweredQuestions)
    site.setPermission(.clipboard, to: .block, forOrigin: "https://alpha.example", from: id)
    #expect(recorder.events(for: id).count == 1, "the second time it is what it has")
  }

  /// An Allow or a Block of the user's wins over a pause, as in Chromium.
  @Test(arguments: [PermissionSetting.allow, .block])
  func aPauseCountsOnlyWhileTheSettingIsAsk(_ choice: PermissionSetting) throws {
    let engine = InMemoryEngine()
    let origin = "https://alpha.example"
    engine.setPermission(.camera, to: choice, forOrigin: origin)
    engine.pausePermission(.camera, forOrigin: origin)
    let camera = try #require(engine.sitesWithPermissions().first?.permissions.first)
    #expect(camera.setting == choice && !camera.isBlockedAfterUnansweredQuestions)
    engine.resetPermissions(forOrigin: origin)
    #expect(engine.sitesWithPermissions().isEmpty)
  }

  /// The contract runner's pages have a port already; two ports would be no address at all.
  @Test func theContractsNeighborHasOnePort() {
    #expect(EngineContract.anotherPort("http://127.0.0.1:1234") == "http://127.0.0.1:8443")
    #expect(EngineContract.anotherPort("https://alpha.example") == "https://alpha.example:8443")
    #expect(EngineContract.anotherPort("http://[::1]:8443") == "http://[::1]:8444")
    #expect(EngineContract.anotherPort("no address") == nil)
  }

  @Test func aPauseEndsByItselfWithoutATrace() throws {
    let engine = InMemoryEngine()
    engine.pausePermission(.camera, forOrigin: "https://alpha.example")
    #expect(engine.sitesWithPermissions().map(\.origin) == ["https://alpha.example"])
    engine.endPause(ofPermission: .camera, forOrigin: "https://alpha.example")
    #expect(engine.sitesWithPermissions().isEmpty)
  }

  @Test func connectionAndSiteDataChangesAreAnnounced() throws {
    let engine = InMemoryEngine()
    let id = try tab(engine, "https://alpha.example/")
    let recorder = EventRecorder(engine)

    engine.setSiteData(nil, forOrigin: "https://alpha.example")
    #expect(try settings(engine).pageInfo(of: id)?.siteData == nil, "still counting")
    engine.setSiteData(SiteData(cookies: 3, bytes: 4_096), forOrigin: "https://alpha.example")
    engine.setConnection(id, .notFullySecure)

    #expect(recorder.events(for: id) == [.pageInfoChanged(id), .pageInfoChanged(id), .pageInfoChanged(id)])
    #expect(try settings(engine).pageInfo(of: id)?.siteData == SiteData(cookies: 3, bytes: 4_096))
    #expect(try settings(engine).pageInfo(of: id)?.connection == .notFullySecure)
  }

  @Test func sitesWithPermissionsListsChangedSitesByHost() throws {
    let engine = InMemoryEngine()
    let site = try settings(engine)
    let id = try tab(engine, "https://alpha.example/")
    site.setPermission(.notifications, to: .allow, forOrigin: "https://zeta.example", from: id)
    site.setPermission(.camera, to: .block, forOrigin: "https://alpha.example", from: id)
    site.setPermission(.sound, to: .block, forOrigin: "https://alpha.example", from: id)

    let list = site.sitesWithPermissions()
    #expect(list.map(\.host) == ["alpha.example", "zeta.example"])
    #expect(list.first?.permissions.map(\.kind) == [.camera, .sound])
    #expect(list.first?.permissions.allSatisfy { !$0.isDefault } == true)
  }

  /// Settings' list of sites (#629): a site changes without a tab, once, and its open panel offers no reload for it.
  @Test func aSiteChangesWithoutATab() throws {
    let engine = InMemoryEngine()
    let id = try tab(engine, "https://alpha.example/")
    let site = try settings(engine)
    let recorder = EventRecorder(engine)
    #expect(site.changesSitesWithoutTab)
    site.setPermission(.camera, to: .block, forOrigin: "https://zeta.example")
    #expect(site.sitesWithPermissions().map(\.host) == ["zeta.example"])
    #expect(recorder.log.isEmpty)
    site.setPermission(.camera, to: .block, forOrigin: "https://alpha.example")
    site.setPermission(.camera, to: .block, forOrigin: "https://alpha.example")
    #expect(recorder.events(for: id) == [.pageInfoChanged(id)], "the same setting again changes nothing")
    site.pageInfoDidClose(tab: id)
    site.resetPermissions(forOrigin: "https://alpha.example")
    site.resetPermissions(forOrigin: "https://alpha.example")
    site.resetPermissions(forOrigin: "https://zeta.example")
    #expect(recorder.events(for: id) == [.pageInfoChanged(id), .pageInfoChanged(id)])
    #expect(site.sitesWithPermissions().isEmpty)
  }

  @Test func openSiteSettingsIsRecorded() throws {
    let engine = InMemoryEngine()
    let id = try tab(engine, "https://alpha.example/")
    try settings(engine).openSiteSettings(forOrigin: "https://alpha.example", from: id)
    #expect(engine.openedSiteSettings.count == 1)
    #expect(engine.openedSiteSettings.first?.origin == "https://alpha.example")
    #expect(engine.openedSiteSettings.first?.tab == id)
  }

  // MARK: Managed settings (#781)

  /// A policy or an extension decides a setting: neither a change nor a reset moves it, and nothing is announced.
  @Test func aManagedSettingRefusesChangesAndOutlivesAReset() throws {
    let engine = InMemoryEngine()
    let id = try tab(engine, "https://fieldguide.example/")
    let origin = "https://fieldguide.example"
    let settings = try self.settings(engine)
    settings.setPermission(.camera, to: .allow, forOrigin: origin, from: id)
    settings.setPermission(.location, to: .allow, forOrigin: origin, from: id)
    engine.setManagedPermission(.camera, to: .block, forOrigin: origin)
    func permission(_ kind: SitePermissionKind) throws -> SitePermission {
      try #require(settings.pageInfo(of: id)?.permissions.first { $0.kind == kind })
    }
    #expect(try permission(.camera).isManaged)
    #expect(try permission(.camera).setting == .block, "it wins over the site's own setting")
    #expect(try !permission(.location).isManaged)

    let recorder = EventRecorder(engine)
    settings.setPermission(.camera, to: .allow, forOrigin: origin, from: id)
    #expect(recorder.events(for: id).isEmpty)
    settings.resetPermissions(forOrigin: origin, from: id)
    #expect(recorder.events(for: id) == [.pageInfoChanged(id)])
    #expect(try permission(.camera).setting == .block)
    #expect(try permission(.location).isDefault)
    settings.resetPermissions(forOrigin: origin, from: id)
    #expect(recorder.events(for: id).count == 1, "only the managed one is left, so nothing changes")
    #expect(settings.sitesWithPermissions().first?.permissions.map(\.isManaged) == [true])

    engine.setManagedPermission(.camera, to: nil, forOrigin: origin)
    #expect(try permission(.camera).setting == .allow, "the site's own setting is back")
  }

  /// A pause counts only while the setting would be Ask: alone on another permission it does not list the site.
  @Test func aPauseThatDoesNotCountListsNoSite() {
    let engine = InMemoryEngine()
    engine.pausePermission(.sound, forOrigin: "https://alpha.example")
    #expect(engine.sitesWithPermissions().isEmpty)
    engine.pausePermission(.camera, forOrigin: "https://beta.example")
    #expect(engine.sitesWithPermissions().map(\.origin) == ["https://beta.example"])
  }

  /// A managed setting wins over a pause (#629), and neither a choice nor a reset without a tab changes it. The pause is
  /// back once the setting is the user's again.
  @Test func aManagedSettingWinsOverAPause() throws {
    let engine = InMemoryEngine()
    let origin = "https://fieldguide.example"
    func camera() -> SitePermission? {
      engine.sitesWithPermissions().first { $0.origin == origin }?.permissions.first { $0.kind == .camera }
    }
    engine.pausePermission(.camera, forOrigin: origin)
    #expect(camera()?.isBlockedAfterUnansweredQuestions == true && camera()?.hasSomethingToReset == true)
    engine.setManagedPermission(.camera, to: .allow, forOrigin: origin)
    engine.setPermission(.camera, to: .block, forOrigin: origin)
    engine.resetPermissions(forOrigin: origin)
    let managed = try #require(camera())
    #expect(managed.isManaged && managed.setting == .allow)
    #expect(!managed.isBlockedAfterUnansweredQuestions && !managed.hasSomethingToReset)
    engine.setManagedPermission(.camera, to: nil, forOrigin: origin)
    #expect(camera()?.isBlockedAfterUnansweredQuestions == true)
  }

  /// Reset Site beside a managed setting: Auto Picture in Picture (#651) goes back without a reload, the managed
  /// setting stays, and the user's own one below it is kept.
  @Test func aResetBesideAManagedSettingTakesOnlyTheSwitch() throws {
    let engine = InMemoryEngine()
    engine.defaultAutoPictureInPicture = true
    let origin = "https://fieldguide.example"
    let (id, other) = (try tab(engine, origin + "/"), try tab(engine, origin + "/"))
    let settings = try self.settings(engine)
    settings.setPermission(.camera, to: .block, forOrigin: origin, from: other)     // so `id` has no reload to offer
    engine.setManagedPermission(.camera, to: .allow, forOrigin: origin)
    settings.setAutoPictureInPicture(false, forOrigin: origin, from: id)
    let recorder = EventRecorder(engine)

    settings.resetPermissions(forOrigin: origin, from: id)

    let info = try #require(settings.pageInfo(of: id))
    #expect(info.autoPictureInPicture == SiteSwitch(isOn: true, isDefault: true))
    #expect(info.permissions.first { $0.kind == .camera }?.setting == .allow)
    #expect(recorder.events(for: id) == [.pageInfoChanged(id)])
    settings.pageInfoDidClose(tab: id)
    #expect(engine.infobars(of: id).isEmpty, "nothing to reload")
    engine.setManagedPermission(.camera, to: nil, forOrigin: origin)
    let camera = try #require(settings.pageInfo(of: id)?.permissions.first { $0.kind == .camera })
    #expect(camera.setting == .block && !camera.isManaged && !camera.isDefault, "the user's own choice is back")
  }
}

/// Rules 26 and 43 of the shared contract on InMemoryEngine.
@MainActor
struct InMemoryPageInfoContractTests {
  let harness = EngineHarness.inMemory()

  @Test func pageInfoNamesTheSiteItShows() async throws {
    try await EngineContract.pageInfoNamesTheSiteItShows(harness)
  }
  @Test func permissionChangeIsReadBackAndResetRestoresTheDefault() async throws {
    try await EngineContract.permissionChangeIsReadBackAndResetRestoresTheDefault(harness)
  }
  @Test func permissionChangeRaisesTheReloadInfobarOnce() async throws {
    try await EngineContract.permissionChangeRaisesTheReloadInfobarOnce(harness)
  }
  @Test func siteChangesWithoutATab() async throws {
    try await EngineContract.siteChangesWithoutATab(harness)
  }
  @Test func siteResetWithoutATabLeavesTheList() async throws {
    try await EngineContract.siteResetWithoutATabLeavesTheList(harness)
  }
  @Test func anyChoiceEndsAPause() async throws { try await EngineContract.anyChoiceEndsAPause(harness) }
  @Test func autoPictureInPictureWithoutATab() async throws {
    try await EngineContract.autoPictureInPictureWithoutATab(harness)
  }
}
