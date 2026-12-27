import EngineAPI
import EngineAPITestSupport
import Foundation
import Testing
@testable import ShellUI

/// The History list without its views (#631): lines by day, what a removal leaves, the words and the motion.
@MainActor
struct HistoryListTests {
  /// Monday 9 July 2029, 16:00 GMT.
  static let now = Date(timeIntervalSinceReferenceDate: 900_000_000)
  static var calendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "GMT") ?? .gmt
    calendar.locale = Locale(identifier: "en_US")
    return calendar
  }

  private func visit(_ name: String, hoursAgo: Double = 0, title: String? = nil) throws -> BrowsingVisit {
    BrowsingVisit(url: try #require(URL(string: "https://\(name).example/")), title: title ?? name,
                  visited: Self.now.addingTimeInterval(-hoursAgo * 3_600))
  }

  private func lines(_ visits: [BrowsingVisit]) -> [HistoryListEntry] {
    HistoryListEntry.lines(for: visits, now: Self.now, calendar: Self.calendar)
  }

  private func text(_ lines: [HistoryListEntry]) -> [String] {
    lines.map {
      switch $0 {
      case .day(let day): day.heading.title
      case .visit(let index): "\(index)"
      case .loading: "loading"
      }
    }
  }

  @Test func aHeadingStandsBeforeEachDay() throws {
    let visits = try [visit("a"), visit("b", hoursAgo: 16), visit("c", hoursAgo: 17), visit("d", hoursAgo: 60)]
    // 16 hours ago is midnight, which is still today.
    #expect(text(lines(visits)) == ["Today", "0", "1", "Yesterday", "2", "Saturday", "3"])
  }

  @Test func aRemovalTakesTheHeadingOfADayWithNothingLeft() throws {
    let visits = try [visit("a"), visit("b", hoursAgo: 20), visit("c", hoursAgo: 21), visit("d", hoursAgo: 60)]
    let before = lines(visits) + [.loading]
    let middle = HistoryListEntry.removing([1, 2], from: before)
    #expect(text(middle.lines) == ["Today", "0", "Saturday", "1", "loading"])
    #expect(middle.removed == [2, 3, 4])
    let end = HistoryListEntry.removing([3], from: before)
    #expect(text(end.lines) == ["Today", "0", "Yesterday", "1", "2", "loading"])
    #expect(end.removed == [5, 6])
    let all = HistoryListEntry.removing([0, 1, 2, 3], from: lines(visits))
    #expect(all.lines.isEmpty && all.removed == IndexSet(0..<7))
    #expect(HistoryListEntry.removing([0], from: before).lines
      == HistoryListEntry.lines(for: Array(visits.dropFirst()), now: Self.now, calendar: Self.calendar) + [.loading])
  }

  @Test func hostsAreShownByTheRuleWithTheirPort() throws {
    func host(_ text: String) throws -> String { HistoryText.host(of: try #require(URL(string: text))) }
    #expect(try host("https://docs.example/a?b") == "docs.example")
    #expect(try host("http://localhost:5173/") == "localhost:5173")
    #expect(try host("https://b\u{FC}cher.example/") == "b\u{FC}cher.example")
    #expect(try host("https://xn--80ak6aa92e.com/") == "xn--80ak6aa92e.com", "a host that looks like another one")
    #expect(try host("file:///tmp/a.html") == "file:///tmp/a.html")
  }

  @Test func pagesWithoutATitleSaySo() throws {
    #expect(HistoryText.title(of: try visit("a", title: "")) == "Untitled")
  }

  @Test func theSheetSaysWhatGoesAndHasNoReturnKey() {
    let content = HistoryDeleteDaySheet.content(day: "Today", date: "Monday, July 9", count: 1_204, isFiltered: false)
    #expect(content.title == "Delete Today\u{2019}s history?")
    #expect(content.paragraphs.map(\.text) == [
      "\(1_204.formatted()) pages visited on Monday, July 9 are removed from History. "
        + "Your Spaces, sidebar tabs and Archive stay as they are.",
    ])
    #expect(content.defaultButton == .none && content.isDestructive && content.primaryTitle == "Delete Day")
    let one = HistoryDeleteDaySheet.content(day: "Today", date: "Monday", count: 1, isFiltered: true)
    #expect(one.paragraphs[0].text.hasPrefix("1 page visited on Monday is removed"))
    #expect(one.paragraphs[1].text == HistoryDeleteDaySheet.note)
    let unknown = HistoryDeleteDaySheet.content(day: "Today", date: "Monday", count: nil, isFiltered: false)
    #expect(unknown.paragraphs[0].text.hasPrefix("Every page visited on Monday is removed"))
    let some = HistoryDeleteDaySheet.content(day: "Today", date: "Monday", count: nil, isFiltered: true)
    #expect(some.paragraphs[0].text
      .hasPrefix("The pages visited on Monday that match the search or filter are removed"))
  }

  @Test func reduceMotionFadesAndMovesNothing() {
    #expect(HistoryMotion.removal(reduceMotion: false).duration == 0.24)
    #expect(HistoryMotion.removal(reduceMotion: false).slides)
    #expect(HistoryMotion.removal(reduceMotion: true).duration == 0.15)
    #expect(!HistoryMotion.removal(reduceMotion: true).slides)
    #expect(HistoryMotion.swap(reduceMotion: false) == 0.15)
    #expect(HistoryMotion.swap(reduceMotion: true) == nil)
  }
}

/// What the command bar's History group searches (#993).
@MainActor
struct HistorySuggestionsTests {
  private let now = HistoryListTests.now
  private func url(_ name: String) throws -> URL { try #require(URL(string: "https://\(name).example/")) }

  @Test func pagesVisitedOftenAndLatelyComeFirst() throws {
    let day = 86_400.0
    func visit(_ name: String, days: Double) throws -> BrowsingVisit {
      BrowsingVisit(url: try url(name), title: name, visited: now.addingTimeInterval(-days * day))
    }
    let visits = try [visit("once", days: 0), visit("often", days: 1), visit("often", days: 2),
                      visit("long-ago", days: 100), visit("long-ago", days: 101), visit("earlier", days: 3)]
    let ranked = HistorySuggestions.ranked(visits, now: now)
    #expect(ranked.map(\.title) == ["often", "once", "earlier", "long-ago"])
    #expect(ranked[0].visited == now.addingTimeInterval(-day), "the latest visit")
  }

  @Test func onlySoManyPagesAreKept() throws {
    let visits = try (0..<700).map {
      BrowsingVisit(url: try url("p\($0)"), title: "", visited: now.addingTimeInterval(-Double($0)))
    }
    let ranked = HistorySuggestions.ranked(visits, now: now)
    #expect(ranked.count == HistorySuggestions.keptPages)
    #expect(ranked[0].title == "p0.example", "a page without a title is named by its host")
  }

  /// Without a keystroke in between: what the bar searches next is the history after the change.
  @Test func aChangeIsReadAtOnce() async throws {
    let history = MemoryBrowsingHistory()
    let suggestions = HistorySuggestions(history: history)
    await suggestions.pendingRead?.value
    #expect(suggestions.current().isEmpty)
    #expect(suggestions.pendingRead == nil, "nothing changed, nothing is read")
    history.record(try url("a"), title: "A")
    history.record(try url("b"), title: "B")
    await suggestions.pendingRead?.value
    #expect(Set(suggestions.current().map(\.title)) == ["A", "B"])
    try await history.delete(matching: .init(text: "a.example"), listedAt: nil)
    await suggestions.pendingRead?.value
    #expect(suggestions.current().map(\.title) == ["B"], "a deleted page is not suggested again")
  }

  /// Each profile is searched on its own, a closed one not at all, and a deleted one leaves nothing here (#101).
  @Test func eachProfileHasItsOwnPages() async throws {
    let engine = InMemoryEngine()
    #expect(ProfileHistorySuggestions(engine: engine) == nil, "no history to read")
    engine.offersBrowsingHistory = true
    engine.pageHistory.record(try url("a"), title: "A")
    let suggestions = try #require(ProfileHistorySuggestions(engine: engine)), work = EngineProfileID("work")
    #expect(suggestions.current(in: work).isEmpty)
    #expect(suggestions.byProfile.keys.sorted { $0.rawValue < $1.rawValue } == [.default], "not opened by asking")

    #expect(await engine.openProfile(work))
    engine.pageHistory(of: work)?.record(try url("b"), title: "B")
    _ = suggestions.current(in: work)
    for each in suggestions.byProfile.values { await each.pendingRead?.value }
    #expect(suggestions.current(in: work).map(\.title) == ["B"])
    #expect(suggestions.current(in: .default).map(\.title) == ["A"])

    #expect(await engine.deleteProfile(work))
    #expect(suggestions.current(in: .default).map(\.title) == ["A"])
    #expect(suggestions.byProfile[work] == nil)
    #expect(suggestions.current(in: work).isEmpty)
  }

  @Test func whatCannotBeReadIsNotSuggested() async throws {
    let history = MemoryBrowsingHistory()
    history.record(try url("a"), title: "A")
    let suggestions = HistorySuggestions(history: history)
    await suggestions.pendingRead?.value
    #expect(suggestions.current().count == 1)
    history.isUnavailable = true
    history.record(try url("b"), title: "B")
    await suggestions.pendingRead?.value
    history.isUnavailable = false
    #expect(suggestions.current().isEmpty, "the old pages may be deleted ones")
    await suggestions.pendingRead?.value
    #expect(suggestions.current().count == 2, "asking again reads again")
  }
}
