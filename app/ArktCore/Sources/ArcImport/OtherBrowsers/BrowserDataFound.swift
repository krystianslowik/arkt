import Foundation

/// All that one source has for Arkt (#654), in memory: nothing of it is left on the disk, so the user may take as long
/// as they like to answer.
public struct BrowserDataFound: Sendable, Equatable {
  public struct Part<Value: Sendable & Equatable>: Sendable, Equatable {
    public var value: Value
    /// Why it could not be read. With something in `value`, that is only a part of what is there.
    public var problem: BrowserReadProblem?

    public init(_ value: Value, problem: BrowserReadProblem? = nil) {
      self.value = value
      self.problem = problem
    }
  }

  public var bookmarks: Part<[BookmarkRecord]>
  /// In batches for the engine, within the limits the reading was given.
  public var history: Part<[[HistoryEntry]]>
  /// How many visits `history` holds.
  public var visits: Int
  /// How many histories were there: Safari's file has one for each of its profiles.
  public var histories: Int

  public init(
    bookmarks: Part<[BookmarkRecord]> = .init([]), history: Part<[[HistoryEntry]]> = .init([]), visits: Int = 0,
    histories: Int = 0
  ) {
    self.bookmarks = bookmarks
    self.history = history
    self.visits = visits
    self.histories = histories
  }

  /// Adds what one history holds. What was handed over before it failed stays.
  fileprivate mutating func addHistory(_ read: (([HistoryEntry]) throws -> Void) throws -> Void) throws {
    do {
      try read { batch in
        try Task.checkCancellation()
        history.value.append(batch)
        visits += batch.reduce(0) { $0 + $1.visits.count }
      }
      histories += 1
    } catch BrowserReadProblem.missing {
      return
    } catch let problem as BrowserReadProblem {
      history.problem = history.problem ?? problem
      histories += 1
    }
  }
}

/// Where bookmarks and history come from.
public enum BrowserDataOrigin: Sendable, Equatable {
  case profile(BrowserProfile)
  /// The file Safari exports.
  case safariExport(URL)
  /// A page of bookmarks that any browser exports.
  case bookmarksPage(URL)

  /// Reads the bookmarks and the visits since `oldest`. Without `includesBookmarks` those of a profile or an export are
  /// neither copied nor read. `scratchParent` takes the short-lived copy of a profile.
  /// Throws `BrowserReadProblem` when nothing can be read at all, or `CancellationError`. Blocks on the disk: call it
  /// off the main actor.
  public func read(
    since oldest: Date, scratchParent: URL, includesBookmarks: Bool = true, limits: HistoryReader.Limits = .init()
  ) throws -> BrowserDataFound {
    var found = BrowserDataFound()
    switch self {
    case .profile(let profile):
      let copy: BrowserProfileCopy
      do { copy = try .make(of: profile, scratchParent: scratchParent, includesBookmarks: includesBookmarks) } catch {
        throw BrowserReadProblem(opening: error)
      }
      defer { copy.remove() }
      try Task.checkCancellation()
      if includesBookmarks {
        do {
          let read = try copy.bookmarks()
          found.bookmarks = .init(read.found.bookmarks, problem: read.problems[.local] ?? read.problems[.account])
        } catch let problem as BrowserReadProblem {
          if problem != .missing { found.bookmarks.problem = problem }
        }
      }
      try found.addHistory { try copy.history(since: oldest, limits: limits, handle: $0) }
    case .safariExport(let file):
      let export = try SafariExport(file: file)
      if includesBookmarks {
        do { found.bookmarks.value = try export.bookmarks().bookmarks } catch let problem as BrowserReadProblem {
          if problem != .missing { found.bookmarks.problem = problem }
        }
      }
      for index in export.histories.indices {
        try found.addHistory { try export.history(index, since: oldest, limits: limits, handle: $0) }
      }
      if export.unreadableFiles > 0 { found.history.problem = found.history.problem ?? .damaged }
    case .bookmarksPage(let file):
      found.bookmarks.value = try BookmarksFile.read(file).bookmarks
    }
    return found
  }
}
