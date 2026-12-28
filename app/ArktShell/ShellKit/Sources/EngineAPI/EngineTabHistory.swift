import Foundation

/// A tab's whole back and forward list, the page it shows included (#612): what is saved for a restart.
public struct TabHistoryList: Equatable, Sendable {
  /// Oldest first.
  public var entries: [HistoryEntry]
  /// The index of the entry the tab shows.
  public var current: Int

  public init(entries: [HistoryEntry], current: Int) {
    self.entries = entries
    self.current = current
  }

  /// `history` around the page the tab shows.
  public init(_ history: TabHistory, showing page: HistoryEntry) {
    entries = history.back.reversed() + [page] + history.forward
    current = history.back.count
  }
}

extension EngineClient {
  /// Default: `history(of:)` around the page of the snapshot; nil for an unknown tab and one without a page.
  public func historyList(of id: TabID) -> TabHistoryList? {
    guard let history = history(of: id), let snapshot = snapshot(of: id), let url = snapshot.url else { return nil }
    return TabHistoryList(history, showing: HistoryEntry(url: url, title: snapshot.title))
  }

  /// Default: false, for an engine that cannot open a tab with a list. Nothing is saved then.
  public var restoresTabHistory: Bool { false }

  /// Default: nil, not available.
  @discardableResult
  public func createTab(history: TabHistoryList, in window: EngineWindowID) -> TabID? { nil }
}
