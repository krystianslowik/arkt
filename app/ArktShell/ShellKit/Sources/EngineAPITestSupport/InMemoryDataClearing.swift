import EngineAPI
import Foundation

/// Browsing data that exists only in this object (#637): made-up entries with a date, so clearing it deletes nothing
/// real. Tests give it to an engine's `dataClearing`; no engine has one by itself.
@MainActor
public final class InMemoryDataClearing: EngineDataClearing {
  /// One page, one site's data, one cached file or one download.
  public struct Entry: Sendable {
    public var kind: ClearableData
    public var date: Date
    public var bytes: Int64
    public var isImported: Bool
    /// A download that still runs: not counted, and it stays.
    public var isActive: Bool

    public init(_ kind: ClearableData, at date: Date, bytes: Int64 = 0, isImported: Bool = false,
                isActive: Bool = false) {
      self.kind = kind
      self.date = date
      self.bytes = bytes
      self.isImported = isImported
      self.isActive = isActive
    }
  }

  public enum Call: Equatable, Sendable {
    case estimate(since: Date?)
    case clear(Set<ClearableData>, since: Date?)
  }

  public var entries: [Entry]
  /// Kinds `clear` cannot remove.
  public var failing: Set<ClearableData> = []
  public private(set) var calls: [Call] = []
  /// Runs before a call answers: a test holds the answer back here.
  public var beforeAnswer: (@MainActor (Call) async -> Void)?

  public init(_ entries: [Entry] = []) { self.entries = entries }

  public func estimateClearableData(since: Date?) async -> ClearableDataEstimate {
    await answer(.estimate(since: since))
    func found(_ kind: ClearableData) -> [Entry] { entries.filter { $0.kind == kind && Self.isIn($0, since) } }
    return ClearableDataEstimate(
      pages: found(.history).count, includesImportedPages: found(.history).contains(where: \.isImported),
      sites: found(.cookies).count, cacheBytes: found(.cache).reduce(0) { $0 + $1.bytes },
      downloads: found(.downloads).count)
  }

  public func clear(_ kinds: Set<ClearableData>, since: Date?) async -> Set<ClearableData> {
    await answer(.clear(kinds, since: since))
    let failed = kinds.intersection(failing)
    entries.removeAll { kinds.contains($0.kind) && !failed.contains($0.kind) && Self.isIn($0, since) }
    return failed
  }

  private func answer(_ call: Call) async {
    calls.append(call)
    await beforeAnswer?(call)
  }

  private static func isIn(_ entry: Entry, _ since: Date?) -> Bool {
    !entry.isActive && (since.map { entry.date >= $0 } ?? true)
  }
}
