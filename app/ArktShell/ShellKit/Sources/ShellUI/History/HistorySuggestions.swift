import EngineAPI
import Foundation

/// The pages the command bar's History group searches (#993): the ones visited most often and most recently. The bar
/// asks for them on every keystroke and cannot wait, so they are kept here and read again, off its path, once the
/// history changed.
@MainActor
public final class HistorySuggestions {
  /// How far back the ranking looks, in visits, and how many pages the bar searches.
  static let readVisits = 2_000
  static let keptPages = 500

  private let history: any EngineBrowsingHistory
  private var observation: EngineObservation?
  private var pages: [CommandBarResults.HistoryVisit] = []
  private var isStale = true
  /// The read on its way; tests await it.
  private(set) var pendingRead: Task<Void, Never>?
  var now: @MainActor () -> Date = { Date() }

  public init(history: any EngineBrowsingHistory) {
    self.history = history
    observation = history.observe { [weak self] in self?.isStale = true }
    read()
  }

  /// The pages as last read, best first. After a change it starts the next read, which the next keystroke sees.
  public func current() -> [CommandBarResults.HistoryVisit] {
    if isStale { read() }
    return pages
  }

  private func read() {
    guard pendingRead == nil else { return }
    isStale = false
    pendingRead = Task { [weak self, history] in
      let page = try? await history.visits(matching: BrowsingHistoryQuery(), after: nil, limit: Self.readVisits)
      guard let self else { return }
      self.pendingRead = nil
      // Unread, the pages kept so far still help; the next change asks again.
      if let page { self.pages = Self.ranked(page.visits, now: self.now()) }
    }
  }

  /// Frecency: a page scores for each day it was visited, less for a day long ago. A tie: the latest visit.
  static func ranked(_ visits: [BrowsingVisit], now: Date) -> [CommandBarResults.HistoryVisit] {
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

  static func weight(age: TimeInterval) -> Double {
    switch age / 86_400 {
    case ..<4: 100
    case ..<14: 70
    case ..<31: 50
    case ..<90: 30
    default: 10
    }
  }
}
