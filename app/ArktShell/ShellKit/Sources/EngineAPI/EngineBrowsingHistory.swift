import Foundation

// The profile's browsing history (#631): what the Library's History section lists, searches and deletes. Not to be
// confused with a tab's back-forward list (`TabHistory`).

/// A page visited on one day: the unit the history lists, counts and deletes, as Chromium's own history page does. A
/// page visited more than once on a day is listed once, at its latest visit that day; on another day it is listed
/// again. Days are the calendar days of the system's time zone.
public struct BrowsingVisit: Hashable, Sendable {
  public var url: URL
  /// The page's title; empty when it had none.
  public var title: String
  /// The latest visit of that day, in the source the query asked for.
  public var visited: Date

  public init(url: URL, title: String, visited: Date) {
    self.url = url; self.title = title; self.visited = visited
  }
}

/// Where visits come from.
public enum BrowsingHistorySource: CaseIterable, Sendable {
  /// Every visit.
  case all
  /// Pages visited in Arkt.
  case local
  /// Visits written by `EngineImporting.importHistory`.
  case imported
}

/// Which visits a list or a count is about.
public struct BrowsingHistoryQuery: Hashable, Sendable {
  /// Every word must start a word of the title or the address, as in Chromium's history: "lich" finds "lichen", "chen"
  /// does not. Case is ignored. In a title letters are compared as `SearchText.fold` writes them, so "lodz" and
  /// "\u{141}\u{F3}d\u{17A}" find the same page; in an address accents count, so a look-alike host is not found by its
  /// plain name. Without a word: every visit.
  /// What a word is, is the engine's: here a run of letters and digits. Chromium keeps "don't" whole and splits Chinese
  /// and Japanese text, so its list can differ from the marks of `matches(inTitle:)`.
  public var text: String
  public var source: BrowsingHistorySource
  /// Only visits from the interval's start up to, and not including, its end; nil: any time.
  public var interval: DateInterval?

  public init(text: String = "", source: BrowsingHistorySource = .all, interval: DateInterval? = nil) {
    self.text = text; self.source = source; self.interval = interval
  }

  /// Where words of the query start a word of a title, in its order: what a list marks. A match in a part of a letter
  /// ("\u{E6}" is "ae") marks the whole letter.
  public func matches(inTitle title: String) -> [Range<String.Index>] {
    let words = Self.words(of: text).map { SearchText.fold(String($0)) }
    return Self.marks(in: title, of: words, by: Self.start(ofTitleWord:matching:))
  }

  /// The same in an address or a part of one.
  public func matches(inAddress address: String) -> [Range<String.Index>] {
    Self.marks(in: address, of: Self.words(of: text), by: Self.start(ofAddressWord:matching:))
  }

  private static func marks<Word>(in string: String, of words: [Word],
                                  by start: (Substring, Word) -> Range<String.Index>?) -> [Range<String.Index>] {
    guard !words.isEmpty else { return [] }
    return wordRanges(of: string).compactMap { range in
      words.compactMap { start(string[range], $0) }.max { $0.upperBound < $1.upperBound }
    }
  }

  static func words(of string: String) -> [Substring] { wordRanges(of: string).map { string[$0] } }

  /// The start of `string` that `word` stands for, or nil. `word` is folded, `string` is not.
  static func start(ofTitleWord string: Substring, matching word: String) -> Range<String.Index>? {
    var left = word.utf8[...]
    for index in string.indices {
      for byte in SearchText.fold(String(string[index])).utf8 {
        guard let next = left.first else { break }
        guard byte == next else { return nil }
        left.removeFirst()
      }
      if left.isEmpty { return string.startIndex..<string.index(after: index) }
    }
    return nil
  }

  static func start(ofAddressWord string: Substring, matching word: Substring) -> Range<String.Index>? {
    string.range(of: word, options: [.caseInsensitive, .anchored])
  }

  /// Runs of letters and digits.
  private static func wordRanges(of string: String) -> [Range<String.Index>] {
    var ranges: [Range<String.Index>] = []
    var start: String.Index?
    for index in string.indices {
      if string[index].isLetter || string[index].isNumber {
        if start == nil { start = index }
      } else if let first = start {
        ranges.append(first..<index)
        start = nil
      }
    }
    if let start { ranges.append(start..<string.endIndex) }
    return ranges
  }
}

/// Part of a list, newest first.
public struct BrowsingHistoryPage: Equatable, Sendable {
  public var visits: [BrowsingVisit]
  /// More visits follow the last one of `visits`.
  public var hasMore: Bool

  public init(visits: [BrowsingVisit] = [], hasMore: Bool = false) {
    self.visits = visits; self.hasMore = hasMore
  }
}

public enum BrowsingHistoryError: Error, Equatable {
  /// The history could not be read or written: its store is missing, damaged or shutting down.
  case unavailable
}

/// The history of one normal profile (contract rules 28 and 42). A page of a window whose host is private
/// (`EngineWindowHosting.isPrivate`) is never written to it. An engine may drop old visits: Chromium keeps 90 days.
@MainActor
public protocol EngineBrowsingHistory: AnyObject {
  /// At most `limit` visits that match, newest first; `after` continues behind the last visit of an earlier page. A
  /// position is a visit's time and address, not a count, so visits added or deleted meanwhile neither repeat nor skip
  /// others.
  func visits(matching query: BrowsingHistoryQuery, after: BrowsingVisit?, limit: Int) async throws
    -> BrowsingHistoryPage
  /// How many visits `visits(matching:after:limit:)` lists in all its pages.
  func count(matching query: BrowsingHistoryQuery) async throws -> Int
  /// Deletes every visit from `source` to the page of each of `visits` on that day; a visit from another source stays,
  /// so nothing goes that the list's filter hides. One that is gone already is no error. Chromium also takes the page
  /// out of the back-forward lists of open tabs, except where it is the page shown; for one source only when no visit
  /// to the page is left.
  func delete(_ visits: [BrowsingVisit], source: BrowsingHistorySource) async throws
  /// Deletes every visit `visits(matching:after:limit:)` stands for, in all its pages, and nothing else.
  /// `listedAt`: when the list the user saw was asked for. Visits from then on stay, also those to a page that is
  /// listed at an earlier time. Nil: no end besides the query's interval, so visits dated in the future go too; one
  /// made after the call may stay.
  func delete(matching query: BrowsingHistoryQuery, listedAt: Date?) async throws
  /// The pages among `pages` that a list without a filter still shows. A visit no list shows, such as a redirect on the
  /// way to another page, does not count: for the user a page is gone once its last line is. After a deletion the shell
  /// asks about the pages it deleted, and takes those not named here out of the saved back and forward lists (#612).
  func visited(among pages: [URL]) async throws -> Set<URL>
  /// The icons (PNG or ICO, as `TabSnapshot.faviconData`) the engine holds for pages; a page without one is left out.
  func favicons(of pages: [URL]) async -> [URL: Data]
  /// Calls `handler` after visits were added or deleted, or a visited page got its title. It says nothing about what
  /// changed; several changes may come as one call.
  func observe(_ handler: @escaping @MainActor () -> Void) -> EngineObservation
}

extension EngineClient {
  /// Default: nil, for an engine whose history the shell cannot read, so the Library keeps its placeholder.
  public var browsingHistory: (any EngineBrowsingHistory)? { nil }
}

/// A history in memory, for the engines without a profile (`FakeEngine`, `InMemoryEngine`). It is gone with the engine.
@MainActor
public final class MemoryBrowsingHistory: EngineBrowsingHistory {
  private struct Record {
    var url: URL
    var title: String
    var time: Date
    var isImported: Bool
    var isListed = true
  }

  private struct Key: Hashable {
    var url: URL
    var day: Date
  }

  private var records: [Record] = []
  /// False: no visit is kept, for a test that measures what the shell costs. Every title looks through all visits.
  public var keepsVisits = true
  private var icons: [URL: Data] = [:]
  private var observers: [UUID: @MainActor () -> Void] = [:]
  /// What the last query listed, so the pages and the count of one list are worked out once.
  private var listed: (query: BrowsingHistoryQuery, visits: [BrowsingVisit])?
  /// The clock for the visits the engine records, and the calendar whose days separate them.
  public var now: @MainActor () -> Date = { Date() }
  public var calendar = Calendar.autoupdatingCurrent { didSet { listed = nil } }
  /// Test hook: every read and write fails while true.
  public var isUnavailable = false

  public init() {}

  /// The addresses a history keeps, as Chromium's does: no internal pages, no `data:`.
  public static func keeps(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased() else { return false }
    return !refusedSchemes.contains(scheme)
  }
  private static let refusedSchemes: Set<String> = [
    "about", "arkt", "blob", "chrome", "chrome-extension", "chrome-untrusted", "data", "devtools", "javascript",
    "view-source",
  ]

  // MARK: Writing

  /// A page was visited; `time` nil: now. An address the history does not keep is left out. `isListed` false: a visit
  /// no list shows, as Chromium keeps of a redirect.
  public func record(_ url: URL, title: String = "", at time: Date? = nil, isListed: Bool = true) {
    guard keepsVisits else { return }
    guard Self.keeps(url) else { return }
    records.append(Record(url: url, title: title, time: time ?? now(), isImported: false, isListed: isListed))
    changed()
  }

  /// The title of a page, once it is known: every visit to it shows the newest one.
  public func setTitle(_ title: String, of url: URL) {
    var isChanged = false
    for index in records.indices where records[index].url == url && records[index].title != title {
      records[index].title = title
      isChanged = true
    }
    if isChanged { changed() }
  }

  public func setFavicon(_ data: Data, of url: URL) { icons[url] = data }

  /// Visits an import wrote.
  public func record(_ imported: some Sequence<ImportedVisitRecord>) {
    let count = records.count
    for visit in imported {
      guard let url = URL(string: visit.url) else { continue }
      records.append(Record(url: url, title: visit.title, time: visit.time, isImported: true))
    }
    if records.count > count { changed() }
  }

  private func changed() {
    listed = nil
    for handler in Array(observers.values) { handler() }
  }

  // MARK: EngineBrowsingHistory

  public func visits(matching query: BrowsingHistoryQuery, after: BrowsingVisit?, limit: Int) async throws
    -> BrowsingHistoryPage {
    let all = try list(query)
    let start = after.map { last in all.firstIndex { Self.isListed(last, before: $0) } ?? all.count } ?? 0
    let end = min(all.count, start + max(0, limit))
    return BrowsingHistoryPage(visits: Array(all[start..<end]), hasMore: end < all.count)
  }

  public func count(matching query: BrowsingHistoryQuery) async throws -> Int { try list(query).count }

  public func delete(_ visits: [BrowsingVisit], source: BrowsingHistorySource) async throws {
    let keys = Set(visits.map { Key(url: $0.url, day: calendar.startOfDay(for: $0.visited)) })
    try remove {
      Self.isFrom(source, $0) && keys.contains(Key(url: $0.url, day: calendar.startOfDay(for: $0.time)))
    }
  }

  public func delete(matching query: BrowsingHistoryQuery, listedAt: Date?) async throws {
    let words = Self.words(of: query)
    try remove { record in
      listedAt.map { record.time < $0 } ?? true && Self.isMatch(record, query, words)
    }
  }

  public func visited(among pages: [URL]) async throws -> Set<URL> {
    guard !isUnavailable else { throw BrowsingHistoryError.unavailable }
    return Set(records.filter(\.isListed).map(\.url)).intersection(pages)
  }

  public func favicons(of pages: [URL]) async -> [URL: Data] {
    pages.reduce(into: [:]) { found, page in found[page] = icons[page] }
  }

  public func observe(_ handler: @escaping @MainActor () -> Void) -> EngineObservation {
    let key = UUID()
    observers[key] = handler
    return EngineObservation { [weak self] in self?.observers[key] = nil }
  }

  // MARK: Reading

  private func remove(where isGone: (Record) -> Bool) throws {
    guard !isUnavailable else { throw BrowsingHistoryError.unavailable }
    let count = records.count
    records.removeAll(where: isGone)
    if records.count < count { changed() }
  }

  /// Half open: `DateInterval.contains` takes the next midnight in.
  private static func holds(_ interval: DateInterval, _ time: Date) -> Bool {
    time >= interval.start && time < interval.end
  }

  private static func isFrom(_ source: BrowsingHistorySource, _ record: Record) -> Bool {
    switch source {
    case .all: true
    case .local: !record.isImported
    case .imported: record.isImported
    }
  }

  /// A word of a query as typed, for addresses, and folded, for titles.
  private typealias Word = (typed: Substring, folded: String)

  private static func words(of query: BrowsingHistoryQuery) -> [Word] {
    BrowsingHistoryQuery.words(of: query.text).map { ($0, SearchText.fold(String($0))) }
  }

  /// `words`: the query's, split once for all records.
  private static func isMatch(_ record: Record, _ query: BrowsingHistoryQuery, _ words: [Word]) -> Bool {
    guard isFrom(query.source, record), query.interval.map({ holds($0, record.time) }) ?? true else { return false }
    guard !words.isEmpty else { return true }
    let address = record.url.absoluteString
    let inTitle = BrowsingHistoryQuery.words(of: record.title)
    let inAddress = BrowsingHistoryQuery.words(of: address.removingPercentEncoding ?? address)
    return words.allSatisfy { word in
      inTitle.contains { BrowsingHistoryQuery.start(ofTitleWord: $0, matching: word.folded) != nil }
        || inAddress.contains { BrowsingHistoryQuery.start(ofAddressWord: $0, matching: word.typed) != nil }
    }
  }

  /// Newest first; visits of the same moment by address.
  private static func isListed(_ first: BrowsingVisit, before second: BrowsingVisit) -> Bool {
    first.visited != second.visited ? first.visited > second.visited
      : first.url.absoluteString < second.url.absoluteString
  }

  private func list(_ query: BrowsingHistoryQuery) throws -> [BrowsingVisit] {
    guard !isUnavailable else { throw BrowsingHistoryError.unavailable }
    if let listed, listed.query == query { return listed.visits }
    let words = Self.words(of: query)
    var latest: [Key: BrowsingVisit] = [:]
    // Neighbouring visits are mostly of one day, so the calendar is asked once a day and not once a visit.
    var day: DateInterval?
    for record in records {
      guard record.isListed, Self.isMatch(record, query, words) else { continue }
      if day.map({ !Self.holds($0, record.time) }) ?? true { day = calendar.dateInterval(of: .day, for: record.time) }
      let key = Key(url: record.url, day: day?.start ?? record.time)
      if let known = latest[key], known.visited >= record.time { continue }
      latest[key] = BrowsingVisit(url: record.url, title: record.title, visited: record.time)
    }
    let visits = latest.values.sorted(by: Self.isListed(_:before:))
    listed = (query, visits)
    return visits
  }
}
