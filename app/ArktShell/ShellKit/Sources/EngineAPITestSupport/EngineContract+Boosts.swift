import EngineAPI
import Foundation

// MARK: - Rule 36 (#645): Boosts

extension EngineContract {
  private static func boosts(_ engine: any EngineClient) throws -> any EngineBoosts {
    guard let boosts = engine.boosts else { throw ContractNotApplicable(driver: "boosts") }
    return boosts
  }

  public static func boostsNameTheSiteOfAPage(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    let boosts = try boosts(engine)
    let (first, second) = try h.pagesOnTwoHosts()
    let window = engine.createWindow(host: h.makeWindowHost())
    let tabs = [first, first, second].map { engine.createTab(url: $0, in: window) }
    for tab in tabs { try await h.settle(engine, tab) }

    let sites = try tabs.map { try requireValue(boosts.site(of: $0), "the site of \($0)") }
    try require(sites[0] == sites[1], "two tabs on one host have one site")
    try require(sites[0] != sites[2], "two hosts are two sites")
    try require(tabs.allSatisfy { boosts.scheme(of: $0) != nil }, "a page with a site has a scheme")
    try require(boosts.site(of: TabID()) == nil, "an unknown tab has no site")
    let other = engine.createWindow(host: h.makeWindowHost())
    boosts.exclude(other)
    let hidden = engine.createTab(url: first, in: other)
    try await h.settle(engine, hidden)
    try require(boosts.site(of: hidden) == nil && boosts.scheme(of: hidden) == nil, "no site in an excluded window")
    try require(!boosts.startPicking(in: hidden) { _ in }, "nothing to pick in an excluded window")
    try require(boosts.site(of: tabs[1]) == sites[1], "another window keeps its sites")
    // When a page is told of, its site is known already; a reloaded page is a new one too.
    var told: [String?] = []
    let observation = engine.observe { event in
      if event == .pageReplaced(tabs[1]) { told.append(boosts.site(of: tabs[1])) }
    }
    defer { observation.cancel() }
    engine.navigate(tabs[1], to: second)
    try await wait("the page's new site") { told.last == sites[2] }
    try await h.settle(engine, tabs[1])
    try require(boosts.site(of: tabs[1]) == sites[2], "the site follows the page")
    told = []
    engine.reload(tabs[1])
    try await wait("the reloaded page") { told.last == sites[2] }
    try await h.settle(engine, tabs[1])
    engine.closeTab(tabs[0])
    try await wait("the close of \(tabs[0])") { !engine.tabIDs.contains(tabs[0]) }
    try require(boosts.site(of: tabs[0]) == nil, "a closed tab has no site")
  }

  /// The engine makes such a window by itself: the shell hears of it too late to keep its first page free of Boosts.
  /// This checks only what holds once the window has settled. That its first page gets none either is for the engine's
  /// smoke case.
  public static func noBoostInAWindowAnExcludedOneOpens(_ h: EngineHarness) async throws {
    guard let open = h.engineOpenWindow else { throw ContractNotApplicable(driver: "engineOpenWindow") }
    let engine = h.makeEngine()
    let boosts = try boosts(engine)
    let (first, _) = try h.pagesOnTwoHosts()
    let regular = engine.createWindow(host: h.makeWindowHost())
    let excluded = engine.createWindow(host: h.makeWindowHost())
    boosts.exclude(excluded)
    for (window, hasSite) in [(regular, true), (excluded, false)] {
      try await h.settle(engine, engine.createTab(url: first, in: window))
      let tab = try await open(engine, window, first)
      try await h.settle(engine, tab)
      try require((boosts.site(of: tab) != nil) == hasSite, "a site only where the opener's window has one")
      try require(boosts.startPicking(in: tab) { _ in } == hasSite,
                  "nothing to pick in a window an excluded one opened")
    }
  }

  public static func pickingEndsOnceWithItsPage(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    let boosts = try boosts(engine)
    let (first, second) = try h.pagesOnTwoHosts()
    let tab = engine.createTab(url: first, in: engine.createWindow(host: h.makeWindowHost()))
    try await h.settle(engine, tab)
    var ends = 0
    let count: @MainActor (BoostPickingEvent) -> Void = { if $0 == .ended { ends += 1 } }

    try require(!boosts.startPicking(in: TabID(), onEvent: count), "nothing to pick in an unknown tab")
    try require(boosts.startPicking(in: tab, onEvent: count), "picking starts on a site's page")
    engine.navigate(tab, to: second)
    try await wait("the end of picking") { ends > 0 }
    try await h.settle(engine, tab)
    try require(ends == 1, "picking ends once with its page, ended \(ends) times")

    try require(boosts.startPicking(in: tab, onEvent: count), "picking starts again on the next page")
    boosts.stopPicking(in: tab)
    engine.navigate(tab, to: first)
    try await h.settle(engine, tab)
    try require(ends == 1, "stopped picking reports no end")
  }
}
