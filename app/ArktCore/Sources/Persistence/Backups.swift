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
  var preUpdateBackupsDirectory: URL { backupsDirectory.appendingPathComponent("BeforeUpdate", isDirectory: true) }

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
/// are written only when `hasContent` holds and the content differs from the newest one). Backups launch found unusable
/// live in `Backups/Unusable/`, outside the rotation.
///
/// Before an update (#1073): when this build would write a newer format than the file holds, opening it first puts one
/// copy into `Backups/BeforeUpdate/`, outside the rotation. The newest two are kept, for 30 days at most, and Clear
/// Archive removes them.
enum Backups {
  static func stamp(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "UTC")
    formatter.dateFormat = "yyyyMMdd'T'HHmmssSSS'Z'"
    return formatter.string(from: date)
  }

  static func fileName(for date: Date) -> String { "Arkt-\(stamp(date)).sqlite" }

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

  /// Serializes every backup, set-aside and leftover sweep in the process (routine `makeBackup`, pre-migration
  /// backups, `setAside` and the launch sweep), so the free-name check and the temp files of one backup can never race
  /// another. NOT re-entrant (`Mutex` deadlocks or traps on a nested lock): nothing called inside `writeLocked`,
  /// `setAsideLocked` or `removeLeftoversLocked` may call `write`, `setAside` or `removeLeftovers`.
  private static let lock = Mutex(())

  /// Copies `source` with SQLite's online backup API into a hidden temp file, checks it, renames it into place, then
  /// prunes to the newest `DatabaseLocation.backupsKept`. Returns nil without writing when `source` holds no user data
  /// (see `hasContent`): an empty backup restores nothing, and writing it would prune a real one. Because every backup
  /// written has user data (or content that could not be judged), pruning never evicts the newest backup holding
  /// user data. Also nil when the newest backup already holds the same content (#1073). When only tabs' last-active
  /// times differ (every quit stamps the visible tabs), the new backup replaces the newest one, so launches in a row
  /// do not push the older ones out.
  /// Blocking (and serialized process-wide): call only from a `@concurrent` context.
  static func write(from source: some DatabaseReader, to directory: URL, now: Date) throws -> URL? {
    let content = try? Content(of: source)
    if content?.isEmpty == true { return nil }
    return try lock.withLock { _ in
      try writeLocked(from: source, content, to: directory, keeping: DatabaseLocation.backupsKept, now: now)
    }
  }

  /// The copy made before a newer format can be written (#1073). As `write`, but into `directory` outside the
  /// rotation, and never of a sidebar that fails its checksum: a damaged file must not take the place of a good copy.
  static func writePreUpdate(from source: some DatabaseReader, to directory: URL, now: Date) throws {
    guard let content = try? Content(of: source), !content.isEmpty else { return }
    try lock.withLock { _ in
      removeExpiredLocked(in: directory, now: now)  // first: an expiring copy must not stand in for this one
      _ = try writeLocked(
        from: source, content, to: directory, keeping: DatabaseLocation.preUpdateBackupsKept, now: now)
    }
  }

  /// Removes the pre-update copies older than `DatabaseLocation.preUpdateBackupLifetime`. Best effort.
  static func removeExpired(in directory: URL, now: Date) {
    lock.withLock { _ in removeExpiredLocked(in: directory, now: now) }
  }

  private static func removeExpiredLocked(in directory: URL, now: Date) {
    let oldest = fileName(for: now - DatabaseLocation.preUpdateBackupLifetime)
    for copy in (try? list(in: directory)) ?? [] where copy.lastPathComponent < oldest {
      try? FileManager.default.removeItem(at: copy)
    }
  }

  /// Removes every pre-update copy (Clear Archive).
  static func removePreUpdateCopies(in directory: URL) throws {
    try lock.withLock { _ in
      guard FileManager.default.fileExists(atPath: directory.path) else { return }
      try FileManager.default.removeItem(at: directory)
    }
  }

  /// Nil when the newest backup in `directory` holds `content` already. Nil `content` (unreadable) equals nothing.
  private static func writeLocked(
    from source: some DatabaseReader, _ content: Content?, to directory: URL, keeping kept: Int, now: Date
  ) throws -> URL? {
    let fileManager = FileManager.default
    var replaced: URL?
    if let content, let newest = try list(in: directory).first, let stored = storedContent(of: newest) {
      if content == stored { return nil }
      if content.differsOnlyInActivity(from: stored) { replaced = newest }
    }
    try ArktDatabase.createOwnedDirectory(at: directory)
    var date = now
    var final = directory.appendingPathComponent(fileName(for: date), isDirectory: false)
    while fileManager.fileExists(atPath: final.path) {  // never replace an existing backup
      date += 0.001
      final = directory.appendingPathComponent(fileName(for: date), isDirectory: false)
    }
    let temp = directory.appendingPathComponent(".\(final.lastPathComponent).tmp", isDirectory: false)
    do {
      let destination = try DatabaseQueue(path: temp.path, configuration: ArktDatabase.configuration)
      do {
        try source.backup(to: destination)
        // Damage that happened while Arkt runs is copied with the pages: such a copy must not push a good one out.
        let check = try destination.read { try String.fetchOne($0, sql: "PRAGMA quick_check") }
        guard check == "ok" else { throw ArktDatabaseError.integrityCheckFailed }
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
    if let replaced { try? fileManager.removeItem(at: replaced) }
    // Pruning is best effort: the backup is already in place, so a failed listing must not report it as failed.
    for old in ((try? list(in: directory)) ?? []).dropFirst(kept) {
      try? fileManager.removeItem(at: old)
    }
    return final
  }

  /// User data is a sidebar with any Space or node, or at least one `archived_item` row. Archive rows only come from
  /// real use or a real import, so counting them cannot let a seeded empty sidebar start evicting real backups. Rows
  /// in `setting` (archive thresholds, `autoArchiveStartedAt`, import record) deliberately do not count as backup
  /// content (#100): an empty install that only resolved `autoArchiveStartedAt` or changed a preference holds no
  /// browsing data and must not evict older backups that do. A schema without `archived_item` (v1) falls back to the
  /// sidebar check. Unknown content (a damaged row, an unreadable file) counts as content: skipping a backup must
  /// never risk skipping user data.
  static func hasContent(_ source: some DatabaseReader) -> Bool {
    (try? Content(of: source))?.isEmpty != true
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

    var isEmpty: Bool { !hasArchivedItems && !hasSidebarContent }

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

  /// The content of the backup at `url`, opened read-only; nil when it cannot be read.
  private static func storedContent(of url: URL) -> Content? {
    var configuration = Configuration()
    configuration.readonly = true
    guard let queue = try? DatabaseQueue(path: url.path, configuration: configuration) else { return nil }
    defer { try? queue.close() }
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
    Backups.removeExpired(in: location.preUpdateBackupsDirectory, now: now)
    return try Backups.write(from: writer, to: location.backupsDirectory, now: now)
  }
}
