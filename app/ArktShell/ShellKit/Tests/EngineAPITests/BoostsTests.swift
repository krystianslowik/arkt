import CoreGraphics
import EngineAPI
import EngineAPITestSupport
import Foundation
import Testing

@MainActor
struct BoostsTests {
  static let banner = BoostElement(selector: "div.signup", name: "Newsletter banner",
                                   frame: CGRect(x: 10, y: 20, width: 300, height: 80))

  @Test func anEngineOffersNoBoostsUnlessItSaysSo() async throws {
    #expect(InMemoryEngine().boosts == nil)
    await #expect(throws: ContractNotApplicable.self) { try await EngineContract.boostsNameTheSiteOfAPage(.inMemory()) }
  }

  /// Rule 36 on an engine that offers Boosts.
  @Test func theInMemoryEngineKeepsTheContract() async throws {
    let plain = EngineHarness.inMemory()
    let harness = EngineHarness(makeEngine: {
      let engine = InMemoryEngine()
      engine.offersBoosts = true
      return engine
    }, pageURL: plain.pageURL, settle: plain.settle, retitle: plain.retitle, pagesOnTwoHosts: plain.pagesOnTwoHosts,
       engineOpenWindow: plain.engineOpenWindow)
    try await EngineContract.boostsNameTheSiteOfAPage(harness)
    try await EngineContract.noBoostInAWindowAnExcludedOneOpens(harness)
    try await EngineContract.pickingEndsOnceWithItsPage(harness)
  }

  @Test func onlyASitesPageHasASite() throws {
    let engine = InMemoryEngine()
    engine.offersBoosts = true
    let boosts = try #require(engine.boosts)
    func site(_ text: String) -> String? {
      boosts.site(of: engine.createTab(url: URL(string: text)))
    }
    #expect(site("https://FieldGuide.example/a?b") == "fieldguide.example")
    #expect(site("https://news.fieldguide.example/") == "news.fieldguide.example")
    #expect(site("http://localhost:3000/") == "localhost:3000")
    for text in ["chrome://settings", "chrome-extension://abc/page.html", "about:blank", "file:///tmp/a.html"] {
      #expect(site(text) == nil, "\(text)")
    }
  }

  @Test func aScriptReachesOnlyTheSchemesItWasLetRunOn() throws {
    let engine = InMemoryEngine(), boosts = engine.inMemoryBoosts
    boosts.setBoosts([BoostContent(site: "a.example", css: "p {}", script: "run()", scriptSchemes: ["https"])])
    let secure = engine.createTab(url: URL(string: "https://a.example/"))
    let plain = engine.createTab(url: URL(string: "http://a.example/"))
    #expect(boosts.scheme(of: secure) == "https" && boosts.scheme(of: plain) == "http")
    #expect(boosts.content(for: secure)?.script == "run()")
    #expect(boosts.content(for: plain)?.script == "")
    #expect(boosts.content(for: plain)?.css == "p {}")
  }

  @Test func pickingReportsUntilItStops() {
    let engine = InMemoryEngine(), boosts = engine.inMemoryBoosts
    let tab = engine.createTab(url: URL(string: "https://fieldguide.example/"))
    var events: [BoostPickingEvent] = []
    #expect(boosts.startPicking(in: tab) { events.append($0) })
    boosts.hover(Self.banner, in: tab)
    boosts.click(Self.banner, in: tab)
    boosts.stopPicking(in: tab)
    boosts.hover(nil, in: tab)
    #expect(events == [.hovered(Self.banner), .picked(Self.banner)])
  }
}
