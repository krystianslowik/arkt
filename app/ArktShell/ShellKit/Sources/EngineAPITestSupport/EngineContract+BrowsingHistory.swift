import EngineAPI
import Foundation

// MARK: - Rule 28 (#631): browsing history

extension EngineContract {
  static func browsingHistory(_ engine: any EngineClient) throws -> any EngineBrowsingHistory {
    guard let history = engine.browsingHistory else { throw ContractNotApplicable(driver: "browsingHistory") }
    return history
  }

  /// The engine's history without the pages of earlier checks: the app's runner has one profile for all of them.
  private static func emptyHistory(_ engine: any EngineClient) async throws -> any EngineBrowsingHistory {
    let history = try browsingHistory(engine)
    guard try await history.count(matching: BrowsingHistoryQuery()) > 0 else { return history }
    var changes = 0
    let observation = history.observe { changes += 1 }
    defer { observation.cancel() }
    try await history.delete(matching: BrowsingHistoryQuery(), listedAt: nil)
    try await waitForVisits(0, in: history)
    try await waitUntil(timeout: .seconds(10)) { changes > 0 }       // or a check takes this notice for its own
    return history
  }

  /// Waits until the history lists `count` pages: a real engine writes them on a thread of its own.
  private static func waitForVisits(_ count: Int, in history: any EngineBrowsingHistory) async throws {
    let deadline = ContinuousClock.now + .seconds(10)
    while try await history.count(matching: BrowsingHistoryQuery()) != count {
      if ContinuousClock.now > deadline {
        let found = try await history.count(matching: BrowsingHistoryQuery())
        throw ContractViolation(description: "the history lists \(found) pages, not \(count)")
      }
      try await Task.sleep(for: .milliseconds(10))
    }
  }

  public static func loadedPagesAreListedNewestFirst(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    let history = try await emptyHistory(engine)
    let (first, second) = try h.pagesOnTwoHosts()
    let window = engine.createWindow(host: h.makeWindowHost())
    var changes = 0
    let observation = history.observe { changes += 1 }
    defer { observation.cancel() }
    for url in [first, second] {
      try await h.settle(engine, engine.createTab(url: url, in: window))
    }
    try await waitForVisits(2, in: history)
    try await waitUntil(timeout: .seconds(10)) { changes > 0 }       // a visit is announced, maybe a moment later
    let all = try await history.visits(matching: BrowsingHistoryQuery(), after: nil, limit: 10)
    try require(all.visits.map(\.url) == [second, first] && !all.hasMore, "newest first: \(all.visits.map(\.url))")

    // One page at a time, the list is the same.
    let top = try await history.visits(matching: BrowsingHistoryQuery(), after: nil, limit: 1)
    let rest = try await history.visits(matching: BrowsingHistoryQuery(), after: top.visits.last, limit: 1)
    try require(top.hasMore && !rest.hasMore && top.visits + rest.visits == all.visits, "two pages make the list")

    let host = try requireValue(first.host(), "host of \(first)")
    let found = try await history.visits(matching: BrowsingHistoryQuery(text: host), after: nil, limit: 10)
    try require(found.visits.map(\.url) == [first], "text matches addresses: \(found.visits.map(\.url))")
    let inside = try await history.count(matching: BrowsingHistoryQuery(text: String(host.dropFirst())))
    try require(inside == 0, "text matches only the start of a word")
  }

  public static func privatePagesNeverReachTheHistory(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    let history = try await emptyHistory(engine)
    let host = StubWindowHost()
    host.isPrivate = true
    let (hidden, listed) = try h.pagesOnTwoHosts()
    try await h.settle(engine, engine.createTab(url: hidden, in: engine.createWindow(host: host)))
    // The next page is written after it, so once that is listed the private one would be too.
    try await h.settle(engine, engine.createTab(url: listed, in: engine.createWindow(host: h.makeWindowHost())))
    try await waitForVisits(1, in: history)
    let all = try await history.visits(matching: BrowsingHistoryQuery(), after: nil, limit: 10)
    try require(all.visits.map(\.url) == [listed], "a private page was written: \(all.visits.map(\.url))")
  }

  public static func deletingTakesOnlyWhatWasNamed(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    let history = try await emptyHistory(engine)
    let (first, second) = try h.pagesOnTwoHosts()
    let window = engine.createWindow(host: h.makeWindowHost())
    for url in [first, second] {
      try await h.settle(engine, engine.createTab(url: url, in: window))
    }
    try await waitForVisits(2, in: history)
    let all = try await history.visits(matching: BrowsingHistoryQuery(), after: nil, limit: 10).visits
    let gone = try requireValue(all.first { $0.url == first }, "visit to \(first)")
    var changes = 0
    let observation = history.observe { changes += 1 }
    defer { observation.cancel() }
    try await history.delete([gone], source: .all)
    try await waitForVisits(1, in: history)
    try await waitUntil(timeout: .seconds(10)) { changes > 0 }       // a deletion is announced, maybe a moment later
    try await history.delete([gone], source: .all)
    let left = try requireValue(
      try await history.visits(matching: BrowsingHistoryQuery(), after: nil, limit: 10).visits.first, "the other visit")
    try require(left.url == second, "the other page stays")
    let visited = try await history.visited(among: [first, second])
    try require(visited == [second], "only the other page still has a visit: \(visited)")

    try await history.delete([left], source: .imported)
    try await history.delete(matching: BrowsingHistoryQuery(source: .imported), listedAt: nil)
    let before = DateInterval(start: left.visited.addingTimeInterval(-60), end: left.visited)
    try await history.delete(matching: BrowsingHistoryQuery(interval: before), listedAt: nil)
    try await waitForVisits(1, in: history)
    let since = DateInterval(start: left.visited, duration: 60)
    let host = try requireValue(second.host(), "host of \(second)")
    let inside = BrowsingHistoryQuery(text: String(host.dropFirst()), interval: since)
    try await history.delete(matching: inside, listedAt: nil)
    try await waitForVisits(1, in: history)
    try await history.delete(matching: BrowsingHistoryQuery(text: host, interval: since), listedAt: nil)
    try await waitForVisits(0, in: history)
  }

  /// A redirect is a visit to Chromium, but no list shows it, so it must not keep a page the user deleted (#612).
  public static func aRedirectIsNeitherListedNorNamed(_ h: EngineHarness) async throws {
    guard let redirectingPage = h.redirectingPage else { throw ContractNotApplicable(driver: "redirectingPage") }
    let engine = h.makeEngine()
    let history = try await emptyHistory(engine)
    let (target, _) = try h.pagesOnTwoHosts()
    let redirect = try redirectingPage(engine, target)
    try await h.settle(engine, engine.createTab(url: redirect, in: engine.createWindow(host: h.makeWindowHost())))
    try await waitForVisits(1, in: history)
    let all = try await history.visits(matching: BrowsingHistoryQuery(), after: nil, limit: 10)
    try require(all.visits.map(\.url) == [target], "only the page it led to is listed: \(all.visits.map(\.url))")
    let visited = try await history.visited(among: [redirect, target])
    try require(visited == [target], "the redirect is not named: \(visited)")
  }

  public static func deletingLeavesWhatCameAfterTheList(_ h: EngineHarness) async throws {
    let (first, second) = try h.pagesOnTwoHosts()
    let host = try requireValue(first.host(), "host of \(first)")
    for text in ["", host] {
      let engine = h.makeEngine()
      let history = try await emptyHistory(engine)
      let window = engine.createWindow(host: h.makeWindowHost())
      for url in [second, first] {
        try await h.settle(engine, engine.createTab(url: url, in: window))
      }
      try await waitForVisits(2, in: history)
      let shown = try await history.visits(matching: BrowsingHistoryQuery(), after: nil, limit: 10).visits
      let earlier = try requireValue(shown.last, "the first visit").visited.addingTimeInterval(-60)
      let listedAt = Date()
      try await h.settle(engine, engine.createTab(url: first, in: window))
      let deadline = ContinuousClock.now + .seconds(10)
      func latest() async throws -> BrowsingVisit? {
        try await history.visits(matching: BrowsingHistoryQuery(), after: nil, limit: 1).visits.first
      }
      while try await latest().map({ $0.visited < listedAt }) ?? true {
        if ContinuousClock.now > deadline { throw ContractViolation(description: "the second visit is not listed") }
        try await Task.sleep(for: .milliseconds(10))
      }

      try await history.delete(matching: BrowsingHistoryQuery(text: text), listedAt: listedAt)
      try await waitForVisits(text.isEmpty ? 1 : 2, in: history)
      let left = try requireValue(try await latest(), "the visit after the list, text \"\(text)\"")
      try require(left.url == first && left.visited >= listedAt, "the later visit stays, text \"\(text)\"")
      let before = BrowsingHistoryQuery(text: host, interval: DateInterval(start: earlier, end: listedAt))
      let old = try await history.count(matching: before)
      try require(old == 0, "the visit on the list goes, text \"\(text)\"")
    }
  }

  public static func titlesAreFoundByPlainLetters(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    let history = try await emptyHistory(engine)
    guard let importer = engine as? any EngineImporting else { throw ContractNotApplicable(driver: "EngineImporting") }
    let city = "\u{141}\u{F3}d\u{17A}"
    _ = await importer.importHistory([
      EngineImportContract.historyEntry("https://city.example/", title: "Trams of \(city)", days: 2),
      EngineImportContract.historyEntry("https://other.example/", title: "Trams", days: 3),
    ], after: nil)
    try await waitForVisits(2, in: history)
    for text in ["lodz", city, city.lowercased(), "LOD"] {
      let query = BrowsingHistoryQuery(text: text)
      let found = try await history.visits(matching: query, after: nil, limit: 10).visits
      try require(found.map(\.url.absoluteString) == ["https://city.example/"], "\"\(text)\" lists \(found.map(\.url))")
      let count = try await history.count(matching: query)
      try require(count == 1, "\"\(text)\" counts \(count)")
    }
    try await history.delete(matching: BrowsingHistoryQuery(text: "lodz"), listedAt: nil)
    try await waitForVisits(1, in: history)
    let left = try await history.count(matching: BrowsingHistoryQuery(text: "trams"))
    try require(left == 1, "the other page stays")
  }
}
