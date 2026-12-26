import EngineAPI
import Foundation

/// The pages the command bar's History group searches (#993): the ones visited most often and most recently. The bar
/// asks for them on every keystroke and cannot wait, so they are kept here and read again when the history changes.
@MainActor
public final class HistorySuggestions {
  /// How far back the ranking looks, in visits, and how many pages the bar searches.
  nonisolated static let readVisits = 2_000
  nonisolated static let keptPages = 500

  private let history: any EngineBrowsingHistory
  private var observation: EngineObservation?
  private var pages: [CommandBarResults.HistoryVisit] = []
  private var isStale = true
  /// The read on its way; tests await it.
  private(set) var pendingRead: Task<Void, Never>?
  var now: @MainActor () -> Date = { Date() }

  public init(history: any EngineBrowsingHistory) {
    self.history = history
    observation = history.observe { [weak self] in
      self?.isStale = true
      self?.read()                                    // now, not at the next key: a deleted page is not suggested again
    }
    read()
  }

  /// The pages as last read, best first. After a read that failed it asks again.
  public func current() -> [CommandBarResults.HistoryVisit] {
    if isStale { read() }
    return pages
  }

  /// One read at a time; what changed meanwhile is read right after it.
  private func read() {
    guard pendingRead == nil else { return }
    pendingRead = Task { [weak self, history] in
      while self?.isStale == true {
        self?.isStale = false
        let page = try? await history.visits(matching: BrowsingHistoryQuery(), after: nil, limit: Self.readVisits)
        guard let now = self?.now() else { return }
        // Unread, none: the old pages may be deleted ones.
        let pages = await Self.rankedInBackground(page?.visits ?? [], now: now)
        guard let self else { return }
        self.pages = pages
        if page == nil {
          self.isStale = true
          break
        }
      }
      self?.pendingRead = nil
    }
  }

  /// Off the main actor: every page load changes the history, twice.
  @concurrent private static func rankedInBackground(_ visits: [BrowsingVisit], now: Date) async
    -> [CommandBarResults.HistoryVisit] { ranked(visits, now: now) }

  /// Frecency: a page scores for each day it was visited, less for a day long ago. A tie: the latest visit.
  nonisolated static func ranked(_ visits: [BrowsingVisit], now: Date) -> [CommandBarResults.HistoryVisit] {
    struct Score {
      var latest: BrowsingVisit
      var points: Double
    }
    var scores: [URL: Score] = [:]
    for visit in visits {
      let points = weight(age: now.timeIntervalSince(visit.visited))
      if var known = scores[visit.url] {
        known.points += points
        if visit.visited > known.latest.visited { known.latest = visit }
        scores[visit.url] = known
      } else {
        scores[visit.url] = Score(latest: visit, points: points)
      }
    }
    return scores.values.sorted {
      if $0.points != $1.points { return $0.points > $1.points }
      if $0.latest.visited != $1.latest.visited { return $0.latest.visited > $1.latest.visited }
      return $0.latest.url.absoluteString < $1.latest.url.absoluteString
    }.prefix(keptPages).map {
      let visit = $0.latest
      let title = visit.title.isEmpty ? HostDisplay.savedTitle(for: visit.url) : visit.title
      return CommandBarResults.HistoryVisit(title: title, url: visit.url, visited: visit.visited)
    }
  }

  nonisolated static func weight(age: TimeInterval) -> Double {
    switch age / 86_400 {
    case ..<4: 100
    case ..<14: 70
    case ..<31: 50
    case ..<90: 30
    default: 10
    }
  }
}
