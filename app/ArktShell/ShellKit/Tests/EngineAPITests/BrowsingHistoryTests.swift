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

  /// #612: after a deletion the shell asks which pages are still in the history.
  @Test func aPageIsVisitedUntilItsLastVisitGoes() async throws {
    let (page, other) = (try url("https://a.example/"), try url("https://b.example/"))
    for hours in [0.0, -48] { history.record(page, at: Self.now.addingTimeInterval(hours * 3_600)) }
    let visits = try await list()
    try await history.delete([visits[0]], source: .all)
    #expect(try await history.visited(among: [page, other]) == [page])
    try await history.delete([visits[1]], source: .all)
    #expect(try await history.visited(among: [page, other]).isEmpty)
  }

  /// #612: a page whose listed visits are deleted is gone, also when a redirect through it is still stored.
  @Test func aRedirectDoesNotKeepADeletedPage() async throws {
    let page = try url("https://a.example/")
    history.record(page, at: Self.now.addingTimeInterval(-48 * 3_600), isListed: false)
    #expect(try await history.visited(among: [page]).isEmpty)
    history.record(page)
    let visits = try await list()
    #expect(visits.map(\.visited) == [Self.now])
    #expect(try await history.count(matching: .init()) == 1)
    #expect(try await history.visited(among: [page]) == [page])
    try await history.delete(visits, source: .all)
    #expect(try await history.visited(among: [page]).isEmpty)
  }

  @Test func everyWordMustMatchTheTitleOrTheAddress() async throws {
    history.record(try url("https://flora.example/lichens"), title: "North coast")
    history.record(try url("https://maps.example/"), title: "North ridge")
    #expect(try await list(.init(text: " LICHEN  north ")).map(\.title) == ["North coast"])
    #expect(try await list(.init(text: "north")).count == 2)
    #expect(try await list(.init(text: "south")).isEmpty)
    #expect(try await list(.init(text: "  ")).count == 2)
  }

  @Test func aWordMatchesTheStartOfAWordAndAccentsCountInAnAddress() async throws {
    history.record(try url("https://a.example/caf%C3%A9"), title: "Field guide to lichens")
    for text in ["lich", "LICHENS", "gui fie", "a.exam", "caf\u{E9}", "cafe\u{301}"] {
      #expect(try await list(.init(text: text)).count == 1, "\(text)")
    }
    for text in ["chen", "cafe", "xample", "lich moss"] {
      #expect(try await list(.init(text: text)).isEmpty, "\(text)")
    }
  }

  @Test func aTitleIsFoundByPlainLettersAndAnAddressIsNot() async throws {
    history.record(try url("https://a.example/"), title: "Trams of \u{141}\u{F3}d\u{17A}")
    history.record(try url("https://lodz.example/"), title: "City")
    history.record(try url("https://b.example/%C5%82%C3%B3d%C5%BA"), title: "Map")
    history.record(try url("https://c.example/"), title: "\u{17C}\u{F3}\u{142}w")
    let trams = "Trams of \u{141}\u{F3}d\u{17A}"
    for (text, titles) in [
      ("lodz", ["City", trams]), ("L\u{D3}DZ", [trams]), ("\u{142}\u{F3}d\u{17A}", ["Map", trams]), ("odz", []),
      ("zolw", ["\u{17C}\u{F3}\u{142}w"]), ("olw", []), ("trams lodz", [trams]),
    ] {
      #expect(try await list(.init(text: text)).map(\.title).sorted() == titles, "\(text)")
    }
  }

  @Test func theListTimeSparesLaterVisits() async throws {
    let page = try url("https://a.example/")
    let listedAt = Self.now.addingTimeInterval(-60)
    for seconds in [-120.0, -60, -30, 600] { history.record(page, at: Self.now.addingTimeInterval(seconds)) }
    history.record(try url("https://b.example/"), at: Self.now.addingTimeInterval(-90))
    try await history.delete(matching: .init(text: "a.example"), listedAt: listedAt)
    #expect(try await list().map(\.visited) == [600, -90].map(Self.now.addingTimeInterval))
    #expect(try await history.count(matching: .init(interval: DateInterval(start: .distantPast, end: listedAt))) == 1)
    try await history.delete(matching: .init(text: "a.example"), listedAt: nil)
    #expect(try await list().map(\.url.absoluteString) == ["https://b.example/"], "one dated in the future goes too")
  }

  @Test func theMarksAreWhereWordsMatch() {
    func marks(_ query: String, _ text: String) -> [String] {
      BrowsingHistoryQuery(text: query).matches(inTitle: text).map { String(text[$0]) }
    }
    func addressMarks(_ query: String, _ text: String) -> [String] {
      BrowsingHistoryQuery(text: query).matches(inAddress: text).map { String(text[$0]) }
    }
    #expect(marks("lodz", "Trams of \u{141}\u{F3}d\u{17A}, \u{141}odzer") == ["\u{141}\u{F3}d\u{17A}", "\u{141}odz"])
    #expect(marks("\u{142}\u{F3}", "Lodz") == ["Lo"])
    #expect(marks("a", "\u{C6}on") == ["\u{C6}"] && marks("aeo", "\u{C6}on") == ["\u{C6}o"], "a whole letter")
    #expect(marks("aeons", "\u{C6}on").isEmpty)
    #expect(addressMarks("lodz", "\u{142}\u{F3}d\u{17A}.example").isEmpty)
    #expect(addressMarks("LODZ", "lodz.example") == ["lodz"])
    #expect(addressMarks("docs.ex", "docs.example") == ["docs", "ex"])
    #expect(marks("lich", "Lichens and a cliché of lichen") == ["Lich", "lich"])
    #expect(marks("l lich", "lichen, light") == ["lich", "l"], "the longest match of a word")
    #expect(marks("docs.ex", "docs.example") == ["docs", "ex"])
    #expect(marks(" - ", "a - b").isEmpty && marks("chen", "lichen").isEmpty)
  }

  @Test func deletingLeavesOtherSources() async throws {
    let page = "https://a.example/"
    history.record(try url(page), at: Self.now)
    history.record([imported(page, at: Self.now.addingTimeInterval(-60)),
                    imported("https://b.example/", at: Self.now.addingTimeInterval(-120))])
    #expect(try await history.count(matching: .init()) == 2)
    #expect(try await history.count(matching: .init(source: .local)) == 1)
    let visits = try await list(.init(source: .imported))
    #expect(visits.count == 2)
    try await history.delete([visits[0]], source: .imported)
    #expect(try await list(.init(source: .imported)).map(\.url.absoluteString) == ["https://b.example/"])
    #expect(try await list(.init(source: .local)).map(\.url.absoluteString) == [page], "the visit made here stays")
    #expect(try await history.count(matching: .init()) == 2)
    try await history.delete(matching: .init(text: "b.example", source: .local), listedAt: nil)
    #expect(try await history.count(matching: .init()) == 2)
    try await history.delete(matching: .init(text: "b.example"), listedAt: nil)
    #expect(try await list().map(\.url.absoluteString) == [page])
  }

  @Test func anIntervalLeavesItsEndOut() async throws {
    let midnight = history.calendar.startOfDay(for: Self.now)
    let page = try url("https://a.example/")
    history.record(page, at: midnight)
    history.record(page, at: midnight.addingTimeInterval(-1))
    let yesterday = DateInterval(start: midnight.addingTimeInterval(-86_400), end: midnight)
    #expect(try await history.count(matching: .init(interval: yesterday)) == 1)
    try await history.delete(matching: .init(interval: yesterday), listedAt: nil)
    #expect(try await list().map(\.visited) == [midnight])
  }

  @Test func pagesOfAListHoldWhileVisitsComeAndGo() async throws {
    for index in 0..<10 {
      history.record(try url("https://a.example/\(index)"), at: Self.now.addingTimeInterval(-Double(index) * 60))
    }
    let first = try await history.visits(matching: .init(), after: nil, limit: 4)
    let last = try #require(first.visits.last)
    history.record(try url("https://new.example/"), at: Self.now.addingTimeInterval(60))
    try await history.delete([last], source: .all)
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
    await #expect(throws: BrowsingHistoryError.unavailable) { try await history.delete([], source: .all) }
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
  @Test func aRedirectIsNeitherListedNorNamed() async throws {
    try await EngineContract.aRedirectIsNeitherListedNorNamed(harness)
  }
  @Test func deletingLeavesWhatCameAfterTheList() async throws {
    try await EngineContract.deletingLeavesWhatCameAfterTheList(harness)
  }
  @Test func titlesAreFoundByPlainLetters() async throws {
    try await EngineContract.titlesAreFoundByPlainLetters(harness)
  }

  @Test func anEngineOffersNoHistoryUnlessATestAsks() {
    let engine = InMemoryEngine()
    #expect(engine.browsingHistory == nil)
    engine.offersBrowsingHistory = true
    #expect(engine.browsingHistory != nil)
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

  /// The title and icon that come after the load go where the visit went, and a private window has no history in any
  /// profile. A profile made again under its old id starts empty.
  @Test func aProfileKeepsItsVisitsToItself() async throws {
    let engine = InMemoryEngine()
    engine.offersBrowsingHistory = true
    let work = EngineProfileID("work"), page = try #require(URL(string: "https://a.example/"))
    #expect(await engine.openProfile(work))
    let window = try #require(engine.createWindow(host: StubWindowHost(), profile: work))
    engine.finishLoad(engine.createTab(url: page, in: window), title: "Mail", favicon: Data([1]))
    let host = StubWindowHost()
    host.isPrivate = true
    let hidden = try #require(engine.createWindow(host: host, profile: work))
    engine.finishLoad(engine.createTab(url: page, in: hidden), title: "Inbox of someone")

    let history = try #require(engine.browsingHistory(of: work))
    #expect(try await history.visits(matching: .init(), after: nil, limit: 9).visits.map(\.title) == ["Mail"])
    #expect(await history.favicons(of: [page]) == [page: Data([1])])
    #expect(try await engine.pageHistory.count(matching: .init()) == 0)
    #expect(await engine.pageHistory.favicons(of: [page]).isEmpty)

    engine.closeWindow(window)
    engine.closeWindow(hidden)
    #expect(await engine.deleteProfile(work))
    #expect(await engine.openProfile(work))
    #expect(try await engine.browsingHistory(of: work)?.count(matching: .init()) == 0)
  }

  /// A load is a visit once its page is there, in the history of the window's profile; one that was given up is none.
  @Test func aHeldLoadIsAVisitOfItsProfileOnceItCommits() async throws {
    let engine = InMemoryEngine()
    engine.offersBrowsingHistory = true
    engine.holdsCommits = true
    let work = EngineProfileID("work")
    #expect(await engine.openProfile(work))
    let window = try #require(engine.createWindow(host: StubWindowHost(), profile: work))
    let tab = engine.createTab(url: try #require(URL(string: "https://a.example/")), in: window)
    engine.finishLoad(tab, title: "First")
    let history = try #require(engine.browsingHistory(of: work))
    #expect(try await history.count(matching: .init()) == 1)

    engine.navigate(tab, to: try #require(URL(string: "https://given-up.example/")))
    engine.cancelLoad(tab)
    let page = try #require(URL(string: "https://b.example/"))
    engine.navigate(tab, to: page)
    #expect(try await history.count(matching: .init()) == 1, "nothing before the commit")
    engine.commitLoad(tab)
    #expect(try await history.visits(matching: .init(), after: nil, limit: 9).visits.map(\.url).contains(page))
    #expect(try await history.count(matching: .init()) == 2)
    #expect(try await engine.pageHistory.count(matching: .init()) == 0, "none of it in Default")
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
