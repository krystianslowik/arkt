import Foundation

/// A private copy of another browser's bookmarks and history (#654), and the way to read them.
///
/// It copies by the rules of `ArcProfileSnapshot`: a database with its companions as one unit, tried twice, into a
/// `0700` folder that is removed afterwards and at launch. Nothing is written next to the source, and no cookies,
/// passwords or settings are copied. Reading blocks on disk: call it off the main actor.
public struct BrowserProfileCopy: Sendable {
  public let profile: BrowserProfile
  private let snapshot: ArcProfileSnapshot
  /// Bookmark files the browser keeps only encrypted.
  private let hasEncryptedBookmarks: Bool

  /// Chromium's two bookmark files, on this Mac and in the account the user signed in with, and their encrypted forms.
  private static let bookmarkFiles = [
    ("Bookmarks", "EncryptedBookmarks2"), ("AccountBookmarks", "EncryptedAccountBookmarks2"),
  ]
  static let maxBookmarksFileSize = 256 << 20

  /// Throws only when the private folder cannot be made; a file that cannot be copied is reported when it is read.
  public static func make(
    of profile: BrowserProfile, scratchParent: URL = FileManager.default.temporaryDirectory,
    operations: ArcProfileSnapshot.Operations = .live
  ) throws -> BrowserProfileCopy {
    let databases = [profile.browser == .firefox ? FirefoxProfiles.database : "History"]
    let documents = profile.browser == .firefox ? [] : bookmarkFiles.map(\.0)
    let entries = databases.map { ArcProfileSnapshot.Entry(label: $0, candidates: [$0], hasCompanions: true) }
      + documents.map { ArcProfileSnapshot.Entry(label: $0, candidates: [$0], hasCompanions: false) }
    func exists(_ name: String) -> Bool {
      FileManager.default.fileExists(atPath: profile.directory.appendingPathComponent(name).path)
    }
    return BrowserProfileCopy(
      profile: profile,
      snapshot: try .make(
        copying: entries, from: profile.directory, scratchParent: scratchParent, operations: operations),
      hasEncryptedBookmarks: profile.browser != .firefox && bookmarkFiles.contains { !exists($0.0) && exists($0.1) })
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

  /// The copy of `file`; throws `missing` or `couldNotCopy`.
  private func copied(_ file: String) throws -> URL {
    guard let files = snapshot.profiles.first else { throw BrowserReadProblem.missing }
    if let url = files.copiedFile(file) { return url }
    throw files.skipped.first { $0.file == file }?.reason == .missing
      ? BrowserReadProblem.missing : BrowserReadProblem.couldNotCopy
  }

  // MARK: Reading

  /// The bookmarks that are pages, without user names and passwords in their addresses. The roots are Chromium's, also
  /// for Firefox. Throws `BrowserReadProblem`.
  public func bookmarks() throws -> BookmarksReader.Result {
    do {
      if profile.browser == .firefox {
        return try FirefoxBookmarks.read(from: copied(FirefoxProfiles.database)).cleaned()
      }
      if hasEncryptedBookmarks { throw BrowserReadProblem.encrypted }
      var result: BookmarksReader.Result?
      for (file, _) in Self.bookmarkFiles {
        let url: URL
        do { url = try copied(file) } catch BrowserReadProblem.missing { continue }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= Self.maxBookmarksFileSize else { throw BrowserReadProblem.tooLarge }
        let read = try BookmarksReader.read(from: url)
        result = result ?? .init()
        result?.bookmarks += read.bookmarks
        result?.skippedNodes += read.skippedNodes
      }
      guard let result else { throw BrowserReadProblem.missing }
      return result.cleaned()
    } catch {
      throw BrowserReadProblem(error)
    }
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
  /// Only pages, and no user name or password in an address; what is left out is counted.
  func cleaned() -> Self {
    var result = self
    result.bookmarks = bookmarks.compactMap { bookmark in
      guard let url = ImportedAddress.cleaned(bookmark.url) else { return nil }
      return BookmarkRecord(
        root: bookmark.root, folderPath: bookmark.folderPath, title: bookmark.title, url: url, guid: bookmark.guid,
        dateAdded: bookmark.dateAdded)
    }
    result.skippedNodes += bookmarks.count - result.bookmarks.count
    return result
  }
}
