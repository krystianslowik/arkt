import CryptoKit
import Foundation
import GRDB
import SidebarModel
import Synchronization

/// Where Arkt keeps its database. App code uses `applicationSupport()`; tests pass a temp directory.
public struct DatabaseLocation: Hashable, Sendable {
  public static let backupsKept = 5
  static let preUpdateBackupsKept = 2
  /// Pre-update copies hold tabs and Archive entries the user may have deleted since, so they go after 30 days.
  static let preUpdateBackupLifetime: TimeInterval = 30 * 24 * 60 * 60
  /// The product's folder under `~/Library/Application Support`. The engine's default user-data-dir (`CrProductDirName`
  /// `Arkt/Engine` in a product build) lives inside it, next to the database.
  public static let productFolderName = "Arkt"

  public let directory: URL
  public init(directory: URL) { self.directory = directory }

  public var databaseURL: URL { directory.appendingPathComponent("Arkt.sqlite", isDirectory: false) }
  public var backupsDirectory: URL { directory.appendingPathComponent("Backups", isDirectory: true) }
  /// Copies made before an update writes a newer format (#1073); the rotation never touches them.
  var preUpdateBackupsDirectory: URL { Backups.preUpdateDirectory(in: backupsDirectory) }

  /// `~/Library/Application Support/Arkt`. Never Arc's directory.
  public static func applicationSupport() throws -> DatabaseLocation {
    let base = try FileManager.default.url(
      for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    return DatabaseLocation(directory: base.appendingPathComponent(productFolderName, isDirectory: true))
  }
}

/// Rolling file backups: `Backups/Arkt-<UTC stamp>.sqlite`, newest `DatabaseLocation.backupsKept` (5) kept. Cadence
/// (Track D open question 2, #100): one backup at launch after a successful open, and one every 30 minutes
/// (`AppSession.backupInterval`) while the sidebar changed since the last backup (never time-spread buckets: backups
/// are written only when there is user data and the content differs from the newest one). Backups launch found unusable
/// live in `Backups/Unusable/`, outside the rotation.
///
/// Before an update (#1073): when this build would write a newer format than the file holds, opening it first puts one
/// copy into `Backups/BeforeUpdate/`, outside the rotation. The newest two are kept, for 30 days at most, and Clear
/// Archive removes them.
enum Backups {
  static func stamp(_ date: Date) -> String { makeStampFormatter().string(from: date) }

  private static func makeStampFormatter() -> DateFormatter {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "UTC")
    formatter.dateFormat = "yyyyMMdd'T'HHmmssSSS'Z'"
    return formatter
  }

  static func fileName(for date: Date) -> String { "Arkt-\(stamp(date)).sqlite" }

  private static func date(ofFileName name: String) -> Date? {
    makeStampFormatter().date(from: String(name.dropFirst("Arkt-".count).dropLast(".sqlite".count)))
  }

  /// Backup files, newest first. Only exact `Arkt-<stamp>.sqlite` names count; anything else is ignored (never
  /// restored, never pruned).
  static func list(in directory: URL) throws -> [URL] {
    guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
    return try FileManager.default.contentsOfDirectory(atPath: directory.path)
      .filter { $0.wholeMatch(of: /Arkt-[0-9]{8}T[0-9]{9}Z\.sqlite/) != nil }
      .sorted(by: >)
      .map { directory.appendingPathComponent($0, isDirectory: false) }
  }

  /// `Backups/Unusable/`: backups launch could not use (damaged, or written by a newer build and so possibly holding
  /// the user's newest real data). `list` never returns them, so they are never restored and never pruned.
  static func unusableDirectory(in directory: URL) -> URL {
    directory.appendingPathComponent("Unusable", isDirectory: true)
  }

  /// `Backups/BeforeUpdate/`: see the type comment.
  static func preUpdateDirectory(in directory: URL) -> URL {
    directory.appendingPathComponent("BeforeUpdate", isDirectory: true)
  }

  /// Moves `backup` into `unusableDirectory`, keeping its name or adding `-2`, `-3`, ... before the extension; never
  /// overwrites a file already set aside. Returns the new location. Runs under the backup lock, so its free-name
  /// check never races another set-aside or a backup's pruning.
  @discardableResult
  static func setAside(_ backup: URL) throws -> URL {
    try lock.withLock { _ in try setAsideLocked(backup) }
  }

  private static func setAsideLocked(_ backup: URL) throws -> URL {
    let fileManager = FileManager.default
    let destination = unusableDirectory(in: backup.deletingLastPathComponent())
    try ArktDatabase.createOwnedDirectory(at: destination)
    let stem = backup.deletingPathExtension().lastPathComponent
    let pathExtension = backup.pathExtension
    var target = destination.appendingPathComponent(backup.lastPathComponent, isDirectory: false)
    var counter = 1
    while fileManager.fileExists(atPath: target.path) {
      counter += 1
      target = destination.appendingPathComponent("\(stem)-\(counter).\(pathExtension)", isDirectory: false)
    }
    try fileManager.moveItem(at: backup, to: target)
    syncDirectory(destination)
    syncDirectory(backup.deletingLastPathComponent())
    return target
  }

  /// Serializes everything in the process that writes, moves or removes backup files: `write`, `writePreUpdate`,
  /// `prunePreUpdate`, `removeExpired`, `removePreUpdateCopies`, `setAside` and `removeLeftovers`. So the free-name
  /// check and the temp files of one backup can never race another. NOT re-entrant (`Mutex` deadlocks or traps on a
  /// nested lock): none of these may be called while the lock is held, that is from `copyLocked`, `setAsideLocked`,
  /// `removeLeftoversLocked` or a closure passed to `lock.withLock`.
  private static let lock = Mutex(())

  /// Makes one rolling backup and prunes to the newest `DatabaseLocation.backupsKept`. Returns nil without writing
  /// when `source` holds no user data (see `Content.isEmpty`): an empty backup restores nothing, and writing it would
  /// prune a real one. Because every backup written has user data (or content that could not be judged), pruning never
  /// evicts the newest backup holding user data. Also nil when the newest backup already holds the same content
  /// (#1073). When only tabs' last-active times differ (every quit stamps the visible tabs), the new backup replaces
  /// the newest one, so launches in a row do not push the older ones out.
  /// Blocking (and serialized process-wide): call only from a `@concurrent` context.
  /// `beforeCopy` is for tests: it runs between the comparison and the copy.
  static func write(
    from source: some DatabaseReader, to directory: URL, now: Date, beforeCopy: () throws -> Void = {}
  ) throws -> URL? {
    let content = try? Content(of: source)
    if content?.isEmpty == true { return nil }
    return try lock.withLock { _ in
      let newest = try list(in: directory).first
      let stored = newest.flatMap(checkedContent)
      if let content, content == stored { return nil }
      try beforeCopy()
      let made = try copyLocked(from: source, to: directory, now: now)
      // The finished file decides: a save may have landed since `content` was read. The new one is in place by now, so
      // a stop here leaves both.
      if let newest, let stored, checkedContent(of: made)?.differsOnlyInActivity(from: stored) == true {
        try? FileManager.default.removeItem(at: newest)
      }
      // Best effort: the backup is already in place, so a failed listing must not report it as failed.
      for old in ((try? list(in: directory)) ?? []).dropFirst(DatabaseLocation.backupsKept) {
        try? FileManager.default.removeItem(at: old)
      }
      return made
    }
  }

  /// The copy made before a newer format can be written (#1073), outside the rotation. Never of a sidebar that fails
  /// its checksum: a damaged file must not take the place of a good copy. Returns nil without writing when there is
  /// nothing to protect, or the newest copy still protects it. Removes nothing: the caller calls `prunePreUpdate` once
  /// it knows that the copied data loads.
  static func writePreUpdate(
    from source: some DatabaseReader, before update: ArktDatabase.PendingUpdate, to directory: URL, now: Date
  ) throws -> URL? {
    guard let content = try? Content(of: source), !content.isEmpty else { return nil }
    return try lock.withLock { _ in
      let newest = try list(in: directory).first { !isExpired($0, now: now) }
      if let stored = newest.flatMap(checkedContent) {
        if content == stored { return nil }
        // The same stored sidebar means no save since that copy: this is a later launch of the same update. Its other
        // changes must not push out the copy from before the migration.
        if update == .sidebarFormat, content.hasSameSidebar(as: stored) { return nil }
      }
      return try copyLocked(from: source, to: directory, now: now)
    }
  }

  /// Keeps the newest `DatabaseLocation.preUpdateBackupsKept` pre-update copies that are not expired. Best effort.
  static func prunePreUpdate(in directory: URL, now: Date) {
    lock.withLock { _ in
      for (index, copy) in ((try? list(in: directory)) ?? []).enumerated()
      where index >= DatabaseLocation.preUpdateBackupsKept || isExpired(copy, now: now) {
        try? FileManager.default.removeItem(at: copy)
      }
    }
  }

  /// Removes the expired pre-update copies. Best effort.
  static func removeExpired(in directory: URL, now: Date) {
    lock.withLock { _ in
      for copy in (try? list(in: directory)) ?? [] where isExpired(copy, now: now) {
        try? FileManager.default.removeItem(at: copy)
      }
    }
  }

  private static func isExpired(_ copy: URL, now: Date) -> Bool {
    copy.lastPathComponent < fileName(for: now - DatabaseLocation.preUpdateBackupLifetime)
  }

  /// Removes every pre-update copy (Clear Archive), or only `copy`.
  static func removePreUpdateCopies(in directory: URL, only copy: URL? = nil) throws {
    let target = copy ?? directory
    try lock.withLock { _ in
      guard FileManager.default.fileExists(atPath: target.path) else { return }
      try FileManager.default.removeItem(at: target)
    }
  }

  /// Copies `source` with SQLite's online backup API into a hidden temp file, checks it and renames it into place.
  /// Removes no other file.
  private static func copyLocked(from source: some DatabaseReader, to directory: URL, now: Date) throws -> URL {
    let fileManager = FileManager.default
    try ArktDatabase.createOwnedDirectory(at: directory)
    // Always the newest name of the rotation and the pre-update copies, also after the clock was set back: the order
    // of the names decides what is pruned and restored.
    let newest = [directory, directory.deletingLastPathComponent(), preUpdateDirectory(in: directory)]
      .compactMap { (try? list(in: $0))?.first?.lastPathComponent }.max() ?? ""
    var date = now
    if fileName(for: now) <= newest, let last = Self.date(ofFileName: newest) { date = last }
    while fileName(for: date) <= newest { date += 0.001 }
    let final = directory.appendingPathComponent(fileName(for: date), isDirectory: false)
    let temp = directory.appendingPathComponent(".\(final.lastPathComponent).tmp", isDirectory: false)
    do {
      let destination = try DatabaseQueue(path: temp.path, configuration: ArktDatabase.configuration)
      do {
        try source.backup(to: destination)
        // Damage that happened while Arkt runs is copied with the pages: such a copy must not push a good one out.
        guard try passesQuickCheck(destination) else { throw ArktDatabaseError.integrityCheckFailed }
      } catch {
        try? destination.close()
        throw error
      }
      try destination.close()
      try fileManager.moveItem(at: temp, to: final)
      syncDirectory(directory)
    } catch {
      // Only this backup's own files; leftovers of crashed runs are swept at launch.
      try? fileManager.removeItem(at: temp)
      try? fileManager.removeItem(at: URL(fileURLWithPath: temp.path + "-journal"))
      throw error
    }
    return final
  }

  private static func passesQuickCheck(_ database: some DatabaseReader) throws -> Bool {
    try database.read { try String.fetchOne($0, sql: "PRAGMA quick_check") } == "ok"
  }

  /// What a backup restores, for comparing two of them: file bytes also differ for reasons that are not content. The
  /// sidebar compares as stored and is never decoded into the model, which takes seconds for thousands of
  /// tabs.
  struct Content: Equatable {
    /// The stored sidebar; nil when none was saved.
    private let sidebar: Data?
    private let hasSidebarContent: Bool
    private let hasArchivedItems: Bool
    /// SHA-256 over every archive row and every setting.
    private let rows: String

    /// The parts of a sidebar document that say whether it is empty; the same in every format.
    private struct Outline: Decodable {
      struct Entry: Decodable { init(from decoder: any Decoder) {} }
      struct Favorites: Decodable { var items: [Entry] }
      var spaces: [Entry]
      var favorites: [Favorites]
    }

    /// A table added later must be read here too, or its changes alone will not lead to a backup.
    /// Throws for content this build cannot read: a damaged row, or a newer format.
    init(of source: some DatabaseReader) throws {
      let (stored, hasArchivedItems, rows) = try source.read { db in
        var hash = SHA256()
        var hasArchivedItems = false
        if try db.tableExists("archived_item") {
          hasArchivedItems = try Self.add("SELECT * FROM archived_item ORDER BY id", of: db, to: &hash)
        }
        if try db.tableExists("setting") {
          _ = try Self.add("SELECT key, value FROM setting ORDER BY key", of: db, to: &hash)
        }
        let rows = hash.finalize().map { String(format: "%02x", $0) }.joined()
        return (try SidebarStore.fetchStored(db), hasArchivedItems, rows)
      }
      if let stored {
        let outline = try JSONDecoder().decode(Outline.self, from: try SidebarStore.checkedBody(stored))
        hasSidebarContent = !(outline.spaces.isEmpty && outline.favorites.allSatisfy(\.items.isEmpty))
      } else {
        hasSidebarContent = false
      }
      self.sidebar = stored?.body
      self.hasArchivedItems = hasArchivedItems
      self.rows = rows
    }

    /// No user data: no Space, no node and no `archived_item` row. Archive rows only come from real use or a real
    /// import, so counting them cannot let a seeded empty sidebar start evicting real backups. Rows in `setting`
    /// (archive thresholds, `autoArchiveStartedAt`, import record) deliberately do not count here (#100): an empty
    /// install that only resolved `autoArchiveStartedAt` or changed a preference holds no browsing data and must not
    /// evict older backups that do. A schema without `archived_item` (v1) has only the sidebar. Content that cannot be
    /// read has no `Content` and is backed up: skipping it must never risk skipping user data.
    var isEmpty: Bool { !hasArchivedItems && !hasSidebarContent }

    func hasSameSidebar(as other: Content) -> Bool { sidebar == other.sidebar }

    /// The same but for tabs' `lastActiveAt`. A document in another format is different.
    func differsOnlyInActivity(from other: Content) -> Bool {
      guard rows == other.rows, let sidebar = withoutActivity(), let otherSidebar = other.withoutActivity() else {
        return false
      }
      return sidebar.isEqual(otherSidebar)
    }

    private func withoutActivity() -> NSDictionary? {
      func strip(_ value: Any) -> Any {
        if let object = value as? [String: Any] {
          return object.filter { $0.key != "lastActiveAt" }.mapValues(strip)
        }
        if let array = value as? [Any] { return array.map(strip) }
        return value
      }
      guard let sidebar, let document = try? JSONSerialization.jsonObject(with: sidebar) else { return nil }
      return strip(document) as? NSDictionary
    }

    /// Hashes each column's name, type, length and value. Returns whether there was a row.
    private static func add(_ sql: String, of db: Database, to hash: inout SHA256) throws -> Bool {
      var found = false
      let cursor = try Row.fetchCursor(db, sql: sql)
      while let row = try cursor.next() {
        found = true
        for (column, value) in row {
          let (type, bytes): (String, Data) = switch value.storage {
          case .null: ("null", Data())
          case .int64(let number): ("int", Data(String(number).utf8))
          case .double(let number): ("real", Data(String(number).utf8))
          case .string(let text): ("text", Data(text.utf8))
          case .blob(let data): ("blob", data)
          }
          hash.update(data: Data("\(column) \(type) \(bytes.count) ".utf8))
          hash.update(data: bytes)
        }
      }
      return found
    }
  }

  /// The content of the backup at `url`, opened read-only; nil when it cannot be read or fails `quick_check`: launch
  /// would refuse it, so it counts as different from everything.
  private static func checkedContent(of url: URL) -> Content? {
    var configuration = Configuration()
    configuration.readonly = true
    guard let queue = try? DatabaseQueue(path: url.path, configuration: configuration) else { return nil }
    defer { try? queue.close() }
    guard (try? passesQuickCheck(queue)) == true else { return nil }
    return try? Content(of: queue)
  }

  /// Removes temp files an interrupted backup left behind (`.Arkt-<stamp>.sqlite.tmp` and its `-journal`). Called at
  /// launch only, under the backup lock, so it never deletes the temp file of a backup in progress.
  static func removeLeftovers(in directory: URL) {
    lock.withLock { _ in removeLeftoversLocked(in: directory) }
  }

  private static func removeLeftoversLocked(in directory: URL) {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    for name in names where name.hasPrefix(".Arkt-") && (name.hasSuffix(".tmp") || name.hasSuffix(".tmp-journal")) {
      try? FileManager.default.removeItem(at: directory.appendingPathComponent(name, isDirectory: false))
    }
  }

  /// Makes renames in `directory` durable: F_FULLFSYNC on the directory, falling back to fsync. Best effort.
  static func syncDirectory(_ directory: URL) {
    let descriptor = Darwin.open(directory.path, O_RDONLY)
    guard descriptor >= 0 else { return }
    defer { _ = Darwin.close(descriptor) }
    if fcntl(descriptor, F_FULLFSYNC) != 0 { _ = fsync(descriptor) }
  }
}

extension ArktDatabase {
  /// Makes one rolling backup. Call on launch after a successful load and periodically; not per save. Returns nil,
  /// writing nothing, while the database holds no user data: an empty sidebar and an empty archive (for example right
  /// after `.created` or `.recreatedEmpty`), and when the newest backup holds the same content. Also removes the
  /// pre-update copies that are older than 30 days.
  @concurrent
  public func makeBackup(in location: DatabaseLocation, now: Date) async throws -> URL? {
    dispatchPrecondition(condition: .notOnQueue(.main))
    let made = try Backups.write(from: writer, to: location.backupsDirectory, now: now)
    Backups.removeExpired(in: location.preUpdateBackupsDirectory, now: now)  // not when the backup failed
    return made
  }
}
