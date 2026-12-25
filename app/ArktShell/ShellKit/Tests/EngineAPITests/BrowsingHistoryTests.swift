import ArcImport
import EngineAPI
import EngineAPITestSupport
import Foundation
import Testing

/// The history in memory (#631): one line a page and day, words, sources, pages and deletions.
@MainActor
struct MemoryBrowsingHistoryTests {
  /// Monday 9 July 2029, 16:00 GMT.
  static let now = Date(timeIntervalSinceReferenceDate: 900_000_000)
  let history = MemoryBrowsingHistory()

  init() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "GMT"))
    history.calendar = calendar
    history.now = { Self.now }
  }

  private func url(_ text: String) throws -> URL { try #require(URL(string: text)) }
  private func list(_ query: BrowsingHistoryQuery = .init()) async throws -> [BrowsingVisit] {
    try await history.visits(matching: query, after: nil, limit: 1_000).visits
  }
  private func imported(_ text: String, title: String = "", at time: Date) -> ImportedVisitRecord {
    ImportedVisitRecord(url: text, title: title, time: time, transition: 0)
  }

  @Test func aPageIsListedOnceADayAtItsLatestVisit() async throws {
    let page = try url("https://a.example/")
    for hours in [0.0, -2, -1, -20] { history.record(page, at: Self.now.addingTimeInterval(hours * 3_600)) }
    let visits = try await list()
    #expect(visits.map(\.visited) == [Self.now, Self.now.addingTimeInterval(-20 * 3_600)])
    #expect(try await history.count(matching: .init()) == 2)
  }

  @Test func everyWordMustMatchTheTitleOrTheAddress() async throws {
    history.record(try url("https://flora.example/lichens"), title: "North coast")
    history.record(try url("https://maps.example/"), title: "North ridge")
    #expect(try await list(.init(text: " LICHEN  north ")).map(\.title) == ["North coast"])
    #expect(try await list(.init(text: "north")).count == 2)
    #expect(try await list(.init(text: "south")).isEmpty)
    #expect(try await list(.init(text: "  ")).count == 2)
  }

  @Test func sourcesAreToldApartAndDeletedTogether() async throws {
    let page = "https://a.example/"
    history.record(try url(page), at: Self.now)
    history.record([imported(page, at: Self.now.addingTimeInterval(-60)),
                    imported("https://b.example/", at: Self.now.addingTimeInterval(-120))])
    #expect(try await history.count(matching: .init()) == 2)
    #expect(try await history.count(matching: .init(source: .local)) == 1)
    let visits = try await list(.init(source: .imported))
    #expect(visits.count == 2)
    try await history.delete([visits[0]])
    #expect(try await list().map(\.url.absoluteString) == ["https://b.example/"], "the visit made here went too")
  }

  @Test func anIntervalLeavesItsEndOut() async throws {
    let midnight = history.calendar.startOfDay(for: Self.now)
    let page = try url("https://a.example/")
    history.record(page, at: midnight)
    history.record(page, at: midnight.addingTimeInterval(-1))
    let yesterday = DateInterval(start: midnight.addingTimeInterval(-86_400), end: midnight)
    #expect(try await history.count(matching: .init(interval: yesterday)) == 1)
    try await history.delete(in: yesterday)
    #expect(try await list().map(\.visited) == [midnight])
  }

  @Test func pagesOfAListHoldWhileVisitsComeAndGo() async throws {
    for index in 0..<10 {
      history.record(try url("https://a.example/\(index)"), at: Self.now.addingTimeInterval(-Double(index) * 60))
    }
    let first = try await history.visits(matching: .init(), after: nil, limit: 4)
    let last = try #require(first.visits.last)
    history.record(try url("https://new.example/"), at: Self.now.addingTimeInterval(60))
    try await history.delete([last])
    let second = try await history.visits(matching: .init(), after: last, limit: 4)
    #expect(second.visits.map(\.url.lastPathComponent) == ["4", "5", "6", "7"])
    #expect(second.hasMore)
    let end = try await history.visits(matching: .init(), after: second.visits.last, limit: 4)
    #expect(end.visits.count == 2 && !end.hasMore)
  }

  @Test func visitsOfOneMomentArePagedByAddress() async throws {
    for name in ["c", "a", "b"] { history.record(try url("https://\(name).example/"), at: Self.now) }
    let first = try await history.visits(matching: .init(), after: nil, limit: 2)
    let second = try await history.visits(matching: .init(), after: first.visits.last, limit: 2)
    #expect((first.visits + second.visits).compactMap { $0.url.host() } == ["a.example", "b.example", "c.example"])
  }

  @Test func internalAddressesAreNotKept() async throws {
    for text in ["about:blank", "chrome://settings", "data:text/html,a", "arkt://import"] {
      history.record(try url(text))
    }
    #expect(try await list().isEmpty)
  }

  @Test func aHistoryThatCannotBeReadThrows() async throws {
    history.isUnavailable = true
    await #expect(throws: BrowsingHistoryError.unavailable) { try await list() }
    await #expect(throws: BrowsingHistoryError.unavailable) { try await history.delete([]) }
  }

  @Test func anObserverHearsChangesUntilItIsCancelled() async throws {
    var heard = 0
    let observation = history.observe { heard += 1 }
    let page = try url("https://a.example/")
    history.record(page)
    history.setTitle("A", of: page)
    history.setTitle("A", of: page)
    #expect(heard == 2)
    observation.cancel()
    history.record(page)
    #expect(heard == 2)
  }
}

/// Rule 28 of the shared contract on InMemoryEngine, and what only this engine can show.
@MainActor
struct InMemoryBrowsingHistoryTests {
  let harness = EngineHarness.inMemory()

  @Test func loadedPagesAreListedNewestFirst() async throws {
    try await EngineContract.loadedPagesAreListedNewestFirst(harness)
  }
  @Test func privatePagesNeverReachTheHistory() async throws {
    try await EngineContract.privatePagesNeverReachTheHistory(harness)
  }
  @Test func deletingTakesOnlyWhatWasNamed() async throws {
    try await EngineContract.deletingTakesOnlyWhatWasNamed(harness)
  }

  @Test func anEngineMayHaveNoHistory() {
    let engine = InMemoryEngine()
    engine.offersBrowsingHistory = false
    #expect(engine.browsingHistory == nil)
  }

  /// A page seen in both kinds of window keeps the title and the icon of the normal one.
  @Test func aPrivateVisitDoesNotRetitleAPage() async throws {
    let engine = InMemoryEngine()
    let page = try #require(URL(string: "https://a.example/"))
    let tab = engine.createTab(url: page, in: engine.createWindow(host: StubWindowHost()))
    engine.finishLoad(tab, title: "Sign in")
    let host = StubWindowHost()
    host.isPrivate = true
    let hidden = engine.createTab(url: page, in: engine.createWindow(host: host))
    engine.finishLoad(hidden, title: "Inbox of someone", favicon: Data([1]))
    engine.setDocumentTitle(hidden, "Inbox")
    let visits = try await engine.pageHistory.visits(matching: .init(), after: nil, limit: 9).visits
    #expect(visits.map(\.title) == ["Sign in"])
    #expect(await engine.pageHistory.favicons(of: [page]).isEmpty)
  }

  @Test func importedVisitsAreListedOnce() async throws {
    let engine = InMemoryEngine()
    let batch = [EngineImportContract.historyEntry("https://a.example/", title: "A")]
    _ = await engine.importHistory(batch, after: nil)
    _ = await engine.importHistory(batch, after: nil)
    #expect(try await engine.pageHistory.count(matching: .init(source: .imported)) == 1)
    #expect(try await engine.pageHistory.count(matching: .init(source: .local)) == 0)
  }
}
