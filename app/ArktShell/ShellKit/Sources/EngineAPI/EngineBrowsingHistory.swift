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
  /// Matches titles and addresses, without regard to case; every word must match. Blank: every visit.
  public var text: String
  public var source: BrowsingHistorySource
  /// Only visits from the interval's start up to, and not including, its end; nil: any time.
  public var interval: DateInterval?

  public init(text: String = "", source: BrowsingHistorySource = .all, interval: DateInterval? = nil) {
    self.text = text; self.source = source; self.interval = interval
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

/// The history of the normal profile (contract rule 28). A page of a window whose host is private
/// (`EngineWindowHosting.isPrivate`) is never written to it.
@MainActor
public protocol EngineBrowsingHistory: AnyObject {
  /// At most `limit` visits that match, newest first; `after` continues behind the last visit of an earlier page. A
  /// position is a visit's time and address, not a count, so visits added or deleted meanwhile neither repeat nor skip
  /// others.
  func visits(matching query: BrowsingHistoryQuery, after: BrowsingVisit?, limit: Int) async throws
    -> BrowsingHistoryPage
  /// How many visits `visits(matching:after:limit:)` lists in all its pages.
  func count(matching query: BrowsingHistoryQuery) async throws -> Int
  /// Deletes every visit to the page of each of `visits` on that day, whatever its source. One that is gone already is
  /// no error.
  func delete(_ visits: [BrowsingVisit]) async throws
  /// Deletes every visit from the interval's start up to, and not including, its end.
  func delete(in interval: DateInterval) async throws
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
  }

  private struct Key: Hashable {
    var url: URL
    var day: Date
  }

  private var records: [Record] = []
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

  /// A page was visited; `time` nil: now. An address the history does not keep is left out.
  public func record(_ url: URL, title: String = "", at time: Date? = nil) {
    guard Self.keeps(url) else { return }
    records.append(Record(url: url, title: title, time: time ?? now(), isImported: false))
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

  public func delete(_ visits: [BrowsingVisit]) async throws {
    let keys = Set(visits.map { Key(url: $0.url, day: calendar.startOfDay(for: $0.visited)) })
    try remove { keys.contains(Key(url: $0.url, day: calendar.startOfDay(for: $0.time))) }
  }

  public func delete(in interval: DateInterval) async throws { try remove { Self.holds(interval, $0.time) } }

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

  /// Newest first; visits of the same moment by address.
  private static func isListed(_ first: BrowsingVisit, before second: BrowsingVisit) -> Bool {
    first.visited != second.visited ? first.visited > second.visited
      : first.url.absoluteString < second.url.absoluteString
  }

  private func list(_ query: BrowsingHistoryQuery) throws -> [BrowsingVisit] {
    guard !isUnavailable else { throw BrowsingHistoryError.unavailable }
    if let listed, listed.query == query { return listed.visits }
    let words = query.text.split(whereSeparator: \.isWhitespace)
    var latest: [Key: BrowsingVisit] = [:]
    // Neighbouring visits are mostly of one day, so the calendar is asked once a day and not once a visit.
    var day: DateInterval?
    for record in records {
      switch query.source {
      case .all: break
      case .local: if record.isImported { continue }
      case .imported: if !record.isImported { continue }
      }
      if let interval = query.interval, !Self.holds(interval, record.time) { continue }
      guard words.allSatisfy({ word in
        record.title.localizedStandardContains(word) || record.url.absoluteString.localizedStandardContains(word)
      }) else { continue }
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
