import EngineAPI
import EngineAPITestSupport
import Foundation
import Testing

/// The test double of the developer commands (#630) refuses what a real engine must refuse.
@MainActor
struct DeveloperCommandsDoubleTests {
  @Test func anEngineHasNoneByItself() {
    #expect(InMemoryEngine().developerCommands == nil)
  }

  /// The whole site goes and no other, and the tab reloads.
  @Test func clearingCookiesTakesTheWholeSiteAndReloads() async {
    let engine = InMemoryEngine()
    let commands = InMemoryDeveloperCommands(engine: engine)
    commands.hostsWithCookies = ["fieldguide.example", "shop.fieldguide.example", "atlas.example"]
    commands.hostsWithCache = ["fieldguide.example"]
    let tab = loaded("https://www.fieldguide.example/trail", in: engine)
    #expect(await commands.clearSiteCookiesAndReload(tab))
    #expect(commands.hostsWithCookies == ["atlas.example"])
    #expect(commands.hostsWithCache == ["fieldguide.example"], "the cache stays")
    #expect(engine.snapshot(of: tab)?.isLoading == true)
  }

  @Test func aTabThatWentToAnotherSiteIsNotReloaded() async {
    let engine = InMemoryEngine()
    let commands = InMemoryDeveloperCommands(engine: engine)
    commands.hostsWithCache = ["fieldguide.example"]
    let tab = loaded("https://fieldguide.example/", in: engine)
    commands.beforeClear = {
      engine.navigate(tab, to: URL(string: "https://atlas.example/")!)
      engine.finishLoad(tab, title: "Atlas")
    }
    #expect(await commands.clearSiteCacheAndReload(tab))
    #expect(commands.hostsWithCache.isEmpty)
    #expect(engine.snapshot(of: tab)?.isLoading == false)
  }

  @Test func aPageThatIsNotAWebsiteIsRefused() async {
    let engine = InMemoryEngine()
    let commands = InMemoryDeveloperCommands(engine: engine)
    let tab = loaded("chrome://version", in: engine)
    #expect(await !commands.clearSiteCookiesAndReload(tab))
    #expect(engine.snapshot(of: tab)?.isLoading == false)
  }

  private func loaded(_ address: String, in engine: InMemoryEngine) -> TabID {
    let tab = engine.createTab(url: URL(string: address))
    engine.finishLoad(tab, title: "Page")
    return tab
  }
}
