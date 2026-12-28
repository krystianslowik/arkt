import AppKit
import EngineAPI
import EngineAPITestSupport
import Testing
@testable import FakeEngineKit

/// FakeEngine's page info (#582): the connection from the scheme and WebKit's secure-content flag, camera and
/// microphone kept per site and applied to WebKit's media capture requests. No page loads, so the required lane stays
/// deterministic.
@MainActor
struct FakeEnginePageInfoTests {
  init() { _ = NSApplication.shared }

  private let tab = TabID()

  private func info(_ address: String, secure: Bool = true, _ table: FakeSitePermissions = FakeSitePermissions())
    -> PageInfo? {
    table.pageInfo(tab: tab, url: URL(string: address), hasOnlySecureContent: secure)
  }

  /// A host in brackets keeps its colons and loses only the port.
  @Test func anIPv6HostStaysWhole() {
    var table = FakeSitePermissions()
    _ = table.set(.camera, to: .block, forOrigin: "http://[::1]:3000")
    _ = table.set(.camera, to: .block, forOrigin: "https://[::1]")
    #expect(table.sites().map(\.host) == ["[::1]", "[::1]"])
  }

  @Test func connectionFollowsTheSchemeAndSecureContent() {
    #expect(info("https://fieldguide.example/")?.connection == .secure)
    #expect(info("https://fieldguide.example/", secure: false)?.connection == .notFullySecure, "mixed content")
    #expect(info("http://fieldguide.example/")?.connection == .notSecure)
    #expect(info("file:///tmp/trail-notes.html")?.connection == .localFile)
    #expect(info("file:///tmp/trail-notes.html")?.host == "trail-notes.html")
    #expect(info("about:blank")?.connection == .internalPage)
    #expect(info("data:text/html,x")?.connection == .internalPage)
    #expect(info("https://fieldguide.example/")?.siteData == nil, "WebKit counts site data asynchronously")
    #expect(FakeSitePermissions().pageInfo(tab: tab, url: nil, hasOnlySecureContent: false) == nil)
  }

  @Test func aSiteListsCameraAndMicrophoneAtAsk() throws {
    let page = try #require(info("https://fieldguide.example:8443/trails"))
    #expect(page.origin == "https://fieldguide.example:8443")
    #expect(page.host == "fieldguide.example")
    #expect(page.permissions.map(\.kind) == [.camera, .microphone])
    #expect(page.permissions.allSatisfy { $0.setting == .ask && $0.isDefault })
    #expect(info("file:///tmp/a.html")?.permissions.isEmpty == true)
  }

  @Test func settingsArePerSiteAndResetClearsThem() throws {
    var table = FakeSitePermissions()
    let blocked = table.set(.camera, to: .block, forOrigin: "https://alpha.example")
    let again = table.set(.camera, to: .block, forOrigin: "https://alpha.example")
    let location = table.set(.location, to: .block, forOrigin: "https://alpha.example")
    let microphone = table.set(.microphone, to: .allow, forOrigin: "https://alpha.example")
    #expect(blocked && microphone)
    #expect(!again, "unchanged")
    #expect(!location, "WebKit has no location seam")

    let alpha = try #require(info("https://alpha.example/", table))
    #expect(alpha.permissions.map(\.setting) == [.block, .allow])
    #expect(alpha.permissions.allSatisfy { !$0.isDefault })
    #expect(info("https://beta.example/", table)?.permissions.allSatisfy { $0.isDefault } == true)
    #expect(table.sites().map(\.host) == ["alpha.example"])

    let reset = table.reset(forOrigin: "https://alpha.example")
    let resetAgain = table.reset(forOrigin: "https://alpha.example")
    #expect(reset && !resetAgain)
    #expect(table.sites().isEmpty)
  }

  /// Kept per site for the panel (#651); WebKit moves no video.
  @Test func autoPictureInPictureIsKeptPerSiteUntilReset() throws {
    var table = FakeSitePermissions()
    let origin = "https://alpha.example"
    func value(_ address: String, _ table: FakeSitePermissions) -> SiteSwitch? {
      table.pageInfo(tab: TabID(), url: URL(string: address), hasOnlySecureContent: true)?.autoPictureInPicture
    }
    #expect(value("https://alpha.example/", table) == SiteSwitch(isOn: true, isDefault: true))
    #expect(value("file:///tmp/a.html", table) == nil, "a local file has no site settings")

    let changed = table.setAutoPictureInPicture(false, forOrigin: origin)
    let again = table.setAutoPictureInPicture(false, forOrigin: origin)
    #expect(table.sites() == [SitePermissions(origin: origin, host: "alpha.example", permissions: [],
                                              autoPictureInPicture: SiteSwitch(isOn: false, isDefault: false))])
    #expect(changed && !again)
    #expect(value("https://alpha.example/b", table) == SiteSwitch(isOn: false, isDefault: false))
    #expect(value("https://beta.example/", table)?.isOn == true)

    let reset = table.reset(forOrigin: origin)
    let resetAgain = table.reset(forOrigin: origin)
    #expect(reset && !resetAgain)
    #expect(value("https://alpha.example/", table) == SiteSwitch(isOn: true, isDefault: true))
  }

  @Test func defaultPortsAreLeftOutOfTheOrigin() {
    #expect(FakeSitePermissions.origin(of: URL(string: "https://alpha.example:443/a")!) == "https://alpha.example")
    #expect(FakeSitePermissions.origin(of: URL(string: "http://alpha.example:80/")!) == "http://alpha.example")
    #expect(FakeSitePermissions.origin(of: URL(string: "https://alpha.example:8443/")!) == "https://alpha.example:8443")
    #expect(FakeSitePermissions.origin(scheme: "HTTPS", host: "Alpha.Example", port: 443) == "https://alpha.example")
  }

  @Test func mediaCaptureDecisionFollowsTheSetting() {
    var table = FakeSitePermissions()
    let origin = "https://alpha.example"
    #expect(table.mediaDecision(origin: origin, camera: true, microphone: false) == .ask)
    _ = table.set(.camera, to: .allow, forOrigin: origin)
    #expect(table.mediaDecision(origin: origin, camera: true, microphone: false) == .allow)
    #expect(table.mediaDecision(origin: origin, camera: true, microphone: true) == .ask, "the microphone still asks")
    _ = table.set(.microphone, to: .block, forOrigin: origin)
    #expect(table.mediaDecision(origin: origin, camera: true, microphone: true) == .block, "a block wins")
  }

  @Test func engineOffersSiteSettings() throws {
    let engine = FakeEngine()
    let site = try #require(engine.siteSettings)
    let blank = engine.createTab(url: nil, in: engine.createWindow(host: StubWindowHost()))
    #expect(site.pageInfo(of: blank) == nil, "a tab without a page")
    site.setPermission(.camera, to: .block, forOrigin: "https://alpha.example", from: blank)
    #expect(site.sitesWithPermissions().map(\.origin) == ["https://alpha.example"])
    site.resetPermissions(forOrigin: "https://alpha.example", from: blank)
    site.pageInfoDidOpen(tab: blank)                  // WebKit counts nothing, so an open panel changes nothing
    site.pageInfoDidClose(tab: blank)
    #expect(site.sitesWithPermissions().isEmpty)
    engine.closeTab(blank)
  }
}
