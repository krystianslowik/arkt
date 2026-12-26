import EngineAPI
import EngineAPITestSupport
import Foundation
import Testing

/// The engine settings and developer commands (#616, #628, #629, #630): an engine offers none unless it is given them,
/// each preference can be missing on its own, and the test double refuses what a real engine must refuse.
@MainActor
struct EnginePreferencesTests {
  /// Implements nothing: what the protocol's defaults answer.
  private final class Bare: EnginePreferences {}

  @Test func anEngineHasNoneByItself() {
    #expect(InMemoryEngine().preferences == nil)
    #expect(InMemoryEngine().developerCommands == nil)
  }

  @Test func everyPreferenceIsNotAvailableByDefault() {
    let bare = Bare()
    #expect(bare.thirdPartyCookieBlocking == nil)
    #expect(SitePermissionKind.allCases.allSatisfy { bare.defaultPermission($0) == nil })
    #expect(!bare.setDefaultPermission(.camera, to: .block))
    #expect(!bare.canSetPageColorScheme)
  }

  // MARK: Third-party cookies

  @Test func cookiesAreBlockedUntilTheUserAllowsThemAndResetForgetsTheChoice() {
    let preferences = InMemoryPreferences()
    #expect(preferences.thirdPartyCookieBlocking == EnginePreference(true))
    preferences.setThirdPartyCookieBlocking(false)
    #expect(preferences.thirdPartyCookieBlocking == EnginePreference(false))
    preferences.resetThirdPartyCookieBlocking()
    #expect(preferences.thirdPartyCookieBlocking == EnginePreference(true))
    #expect(preferences.chosenCookieBlocking == nil, "forgotten, not set to the default")
  }

  @Test func aManagedCookieSettingIgnoresSetAndResetAndKeepsTheUsersChoice() {
    let preferences = InMemoryPreferences()
    preferences.setThirdPartyCookieBlocking(false)
    preferences.managedCookieBlocking = true
    preferences.setThirdPartyCookieBlocking(true)
    preferences.resetThirdPartyCookieBlocking()
    #expect(preferences.thirdPartyCookieBlocking == EnginePreference(true, isManaged: true))
    preferences.managedCookieBlocking = nil
    #expect(preferences.thirdPartyCookieBlocking == EnginePreference(false))
  }

  // MARK: Default permissions

  @Test(arguments: [SitePermissionKind.location, .camera, .microphone, .notifications])
  func allowIsRefusedAsADefault(_ kind: SitePermissionKind) {
    let preferences = InMemoryPreferences()
    #expect(preferences.defaultPermission(kind) == EnginePreference(.ask))
    #expect(!preferences.setDefaultPermission(kind, to: .allow))
    #expect(preferences.defaultPermission(kind) == EnginePreference(.ask))
    #expect(preferences.setDefaultPermission(kind, to: .block))
    #expect(preferences.defaultPermission(kind) == EnginePreference(.block))
  }

  @Test func popUpsAreBlockedByDefaultAndOfferAllow() {
    let preferences = InMemoryPreferences()
    #expect(preferences.defaultPermission(.popups) == EnginePreference(.block))
    #expect(preferences.setDefaultPermission(.popups, to: .allow))
    #expect(!preferences.setDefaultPermission(.popups, to: .ask))
    #expect(preferences.defaultPermission(.popups) == EnginePreference(.allow))
  }

  @Test func aStoredAllowIsReportedAndResetForgetsIt() {
    let preferences = InMemoryPreferences()
    preferences.chosenPermissions[.notifications] = .allow
    #expect(preferences.defaultPermission(.notifications) == EnginePreference(.allow))
    preferences.resetDefaultPermission(.notifications)
    #expect(preferences.defaultPermission(.notifications) == EnginePreference(.ask))
  }

  @Test func aManagedPermissionIgnoresSetAndReset() {
    let preferences = InMemoryPreferences()
    preferences.managedPermissions[.camera] = .block
    #expect(!preferences.setDefaultPermission(.camera, to: .ask))
    preferences.resetDefaultPermission(.camera)
    #expect(preferences.defaultPermission(.camera) == EnginePreference(.block, isManaged: true))
  }

  // MARK: Developer commands

  /// The whole site goes and no other, and the tab reloads.
  @Test func clearingCookiesTakesTheWholeSiteAndReloads() async throws {
    let engine = InMemoryEngine()
    let commands = InMemoryDeveloperCommands(engine: engine)
    commands.hostsWithCookies = ["fieldguide.example", "shop.fieldguide.example", "atlas.example"]
    commands.hostsWithCache = ["fieldguide.example"]
    let tab = try loaded("https://www.fieldguide.example/trail", in: engine)
    #expect(await commands.clearSiteCookiesAndReload(tab))
    #expect(commands.hostsWithCookies == ["atlas.example"])
    #expect(commands.hostsWithCache == ["fieldguide.example"], "the cache stays")
    #expect(engine.snapshot(of: tab)?.isLoading == true)
  }

  @Test func aTabThatWentToAnotherSiteIsNotReloaded() async throws {
    let engine = InMemoryEngine()
    let commands = InMemoryDeveloperCommands(engine: engine)
    commands.hostsWithCache = ["fieldguide.example"]
    let tab = try loaded("https://fieldguide.example/", in: engine)
    commands.beforeClear = {
      engine.navigate(tab, to: URL(string: "https://atlas.example/")!)
      engine.finishLoad(tab, title: "Atlas")
    }
    #expect(await commands.clearSiteCacheAndReload(tab))
    #expect(commands.hostsWithCache.isEmpty)
    #expect(engine.snapshot(of: tab)?.isLoading == false)
  }

  @Test func aPageThatIsNotAWebsiteIsRefused() async throws {
    let engine = InMemoryEngine()
    let commands = InMemoryDeveloperCommands(engine: engine)
    let tab = try loaded("chrome://version", in: engine)
    #expect(await !commands.clearSiteCookiesAndReload(tab))
    #expect(engine.snapshot(of: tab)?.isLoading == false)
  }

  private func loaded(_ address: String, in engine: InMemoryEngine) throws -> TabID {
    let tab = engine.createTab(url: try #require(URL(string: address)))
    engine.finishLoad(tab, title: "Page")
    return tab
  }
}
