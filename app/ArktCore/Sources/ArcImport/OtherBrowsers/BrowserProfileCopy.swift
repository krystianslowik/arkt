import Foundation

/// A private copy of another browser's bookmarks and history (#654), and the way to read them.
///
/// It copies by the rules of `ArcProfileSnapshot`: a database with its companions as one unit, tried twice, into a
/// `0700` folder that is removed afterwards and at launch. Nothing is written next to the source, and no cookies,
/// passwords or settings are copied. Reading blocks on disk: call it off the main actor.
public struct BrowserProfileCopy: Sendable {
  public let profile: BrowserProfile
  private let snapshot: ArcProfileSnapshot
  /// The bookmarks the browser keeps only encrypted.
  private let encryptedBookmarks: Set<BookmarkPart>

  /// Chromium keeps the bookmarks of the account the user signed in with apart from those on this Mac.
  public enum BookmarkPart: Sendable { case local, account }

  public struct Bookmarks: Sendable, Equatable {
    public var found = BookmarksReader.Result()
    /// The parts that are there but could not be read. They do not keep the other one from being read.
    public var problems: [BookmarkPart: BrowserReadProblem] = [:]
  }

  /// The file of each part, and its encrypted form.
  private static let bookmarkFiles = [
    (BookmarkPart.local, "Bookmarks", "EncryptedBookmarks2"),
    (.account, "AccountBookmarks", "EncryptedAccountBookmarks2"),
  ]
  static let maxBookmarksFileSize = BookmarksFile.maxSize

  /// Throws only when the private folder cannot be made; a file that cannot be copied is reported when it is read.
  /// Without `includesBookmarks` the bookmark files are not touched (Firefox keeps them in the history's database).
  public static func make(
    of profile: BrowserProfile, scratchParent: URL = FileManager.default.temporaryDirectory,
    includesBookmarks: Bool = true, operations: ArcProfileSnapshot.Operations = .live
  ) throws -> BrowserProfileCopy {
    let bookmarkFiles = includesBookmarks ? bookmarkFiles : []
    let databases = [profile.browser == .firefox ? FirefoxProfiles.database : "History"]
    let documents = profile.browser == .firefox ? [] : bookmarkFiles.map(\.1)
    let entries = databases.map { ArcProfileSnapshot.Entry(label: $0, candidates: [$0], hasCompanions: true) }
      + documents.map { ArcProfileSnapshot.Entry(label: $0, candidates: [$0], hasCompanions: false) }
    func exists(_ name: String) -> Bool {
      FileManager.default.fileExists(atPath: profile.directory.appendingPathComponent(name).path)
    }
    return BrowserProfileCopy(
      profile: profile,
      snapshot: try .make(
        copying: entries, from: profile.directory, scratchParent: scratchParent, operations: operations),
      encryptedBookmarks: Set(bookmarkFiles.filter { !exists($0.1) && exists($0.2) }.map(\.0)))
  }

  /// Runs `body` on a fresh copy and removes it afterwards, whether `body` returns or throws.
  public static func withCopy<Result>(
    of profile: BrowserProfile, scratchParent: URL = FileManager.default.temporaryDirectory,
    operations: ArcProfileSnapshot.Operations = .live, _ body: (BrowserProfileCopy) async throws -> Result
  ) async throws -> Result {
    let copy = try make(of: profile, scratchParent: scratchParent, operations: operations)
    defer { copy.remove() }
    return try await body(copy)
  }

  /// Deletes the copy. Safe to call more than once.
  public func remove() { snapshot.remove() }

  /// The copy of `file`; throws `missing`, or why there is no copy.
  private func copied(_ file: String) throws -> URL {
    guard let files = snapshot.profiles.first else { throw BrowserReadProblem.missing }
    if let url = files.copiedFile(file) { return url }
    switch files.skipped.first(where: { $0.file == file })?.reason {
    case .missing: throw BrowserReadProblem.missing
    case .changedWhileCopying: throw BrowserReadProblem.keptChanging
    case .noPermission: throw BrowserReadProblem.noPermission
    case .copyFailed, nil: throw BrowserReadProblem.couldNotCopy
    }
  }

  // MARK: Reading

  /// The bookmarks that are pages, without user names and passwords in their addresses. The roots are Chromium's, also
  /// for Firefox. Throws `BrowserReadProblem` only when no part could be read.
  public func bookmarks() throws -> Bookmarks {
    if profile.browser == .firefox {
      do {
        return Bookmarks(found: try FirefoxBookmarks.read(from: copied(FirefoxProfiles.database)).cleaned())
      } catch { throw BrowserReadProblem(error) }
    }
    var result = Bookmarks()
    var isRead = false
    for (part, file, _) in Self.bookmarkFiles {
      do {
        if encryptedBookmarks.contains(part) { throw BrowserReadProblem.encrypted }
        let url = try copied(file)
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= Self.maxBookmarksFileSize else { throw BrowserReadProblem.tooLarge }
        let read = try BookmarksReader.read(from: url).cleaned()
        result.found.bookmarks += read.bookmarks
        result.found.skippedNodes += read.skippedNodes
        isRead = true
      } catch BrowserReadProblem.missing {
        continue
      } catch {
        result.problems[part] = BrowserReadProblem(error)
      }
    }
    guard isRead else { throw result.problems[.local] ?? result.problems[.account] ?? .missing }
    return result
  }

  /// Hands over the visits since `oldest`, the most recently visited address first, in batches within `limits`. The
  /// window is the one limit of the import (`ImportRecording.historyRetention`); what lies before it is counted. Throws
  /// `BrowserReadProblem`, or what `handle` throws. A damaged file can fail after some batches have been handed over.
  @discardableResult
  public func history(
    since oldest: Date, limits: HistoryReader.Limits = .init(), handle: ([HistoryEntry]) throws -> Void
  ) throws -> RecentHistory.Summary {
    let schema: RecentHistory.Schema = profile.browser == .firefox ? .firefox : .chromium
    let file = try copied(profile.browser == .firefox ? FirefoxProfiles.database : "History")
    return try RecentHistory.read(from: file, schema: schema, since: oldest, limits: limits, handle: handle)
  }
}

extension BookmarksReader.Result {
  /// Only pages, no date in the future, and no user name or password in an address; what is left out is counted.
  func cleaned() -> Self {
    var result = self
    result.bookmarks = bookmarks.compactMap { bookmark in
      guard let url = ImportedAddress.cleaned(bookmark.url) else { return nil }
      return BookmarkRecord(
        root: bookmark.root, folderPath: bookmark.folderPath, title: bookmark.title, url: url, guid: bookmark.guid,
        dateAdded: ImportedDate.checked(bookmark.dateAdded))
    }
    result.skippedNodes += bookmarks.count - result.bookmarks.count
    return result
  }
}
