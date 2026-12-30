import Foundation
import GRDB
import SQLite3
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
  /// Those of them whose migrated data did not load (#1087).
  var keptBackupsDirectory: URL { Backups.keptDirectory(in: backupsDirectory) }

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
/// copy into `Backups/BeforeUpdate/`, outside the rotation. The newest two are kept, for 30 days at most. A copy whose
/// migrated data did not load may be the only good data left: it moves to `Backups/BeforeUpdate/Kept/`, where nothing
/// expires (#1087). How to get it back: `docs/restore-after-update.md`. When the copy fails, the launch goes on and
/// says so, and no backup that was there is removed until Arkt quits (`ArktDatabase.olderBackups`, #126).
///
/// Clear Archive takes the entries out of the backups in `Backups` and `BeforeUpdate` (`clearArchive`, #1084), and
/// offers to delete the copies in `Kept` (`deleteKeptCopies`, #1087).
enum Backups {
  /// The backups that were there before the first one of this launch. Shared by all copies of the database value.
  final class Older: Sendable {
    private let names = Mutex<Set<String>?>(nil)

    /// Takes the first list there is. The launch gives one; when the folder could not be listed then, the first backup
    /// does, before it writes.
    func note(_ backups: [URL]) {
      names.withLock { if $0 == nil { $0 = Set(backups.map(\.lastPathComponent)) } }
    }

    func contains(_ backup: URL) -> Bool { names.withLock { $0?.contains(backup.lastPathComponent) } ?? true }
  }

  static func stamp(_ date: Date) -> String { makeStampFormatter().string(from: date) }

  private static func makeStampFormatter() -> DateFormatter {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "UTC")
    formatter.dateFormat = "yyyyMMdd'T'HHmmssSSS'Z'"
    return formatter
  }

  static func fileName(for date: Date) -> String { "Arkt-\(stamp(date)).sqlite" }

  static func date(ofFileName name: String) -> Date? {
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

  /// `Backups/BeforeUpdate/Kept/`: see the type comment. Only the user removes these.
  static func keptDirectory(in directory: URL) -> URL {
    preUpdateDirectory(in: directory).appendingPathComponent("Kept", isDirectory: true)
  }

  /// Takes a pre-update copy that did not load out of the reach of expiry and Clear Archive, unchanged (#1087). Not a
  /// damaged one: that is no good data. A wrong write version alone is put right on opening (#1170). Throws when its
  /// bytes cannot be read.
  static func keepIfSound(_ copy: URL) throws {
    guard try !isDamaged(copy, ignoresWriteVersion: true) else { return }
    let backups = copy.deletingLastPathComponent().deletingLastPathComponent()
    try lock.withLock { _ in _ = try moveLocked(copy, to: keptDirectory(in: backups)) }
  }

  /// Moves `backup` into `unusableDirectory`, keeping its name or adding `-2`, `-3`, ... before the extension; never
  /// overwrites a file already set aside. Returns the new location. Runs under the backup lock, so its free-name
  /// check never races another set-aside or a backup's pruning.
  @discardableResult
  static func setAside(_ backup: URL) throws -> URL {
    try lock.withLock { _ in try moveLocked(backup, to: unusableDirectory(in: backup.deletingLastPathComponent())) }
  }

  private static func moveLocked(_ backup: URL, to destination: URL) throws -> URL {
    let fileManager = FileManager.default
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
  /// `prunePreUpdate`, `removeHalfConverted`, `removeExpired`, `clearArchive`, `setAside`, `keepIfSound`,
  /// `deleteKeptCopies` and `removeLeftovers`. So the free-name check and the temp files of one backup can never race
  /// another. NOT re-entrant (`Mutex` deadlocks or traps on a nested lock): none of these may be called while the lock
  /// is held, that is from `copyLocked`, `moveLocked`, `removeLeftoversLocked`, `removeEntriesLocked` or a closure
  /// passed to `lock.withLock`.
  static let lock = Mutex(())

  /// Makes one rolling backup and prunes to the newest `DatabaseLocation.backupsKept`. Returns nil without writing
  /// when `source` holds no user data (see `Content.isEmpty`): an empty backup restores nothing, and writing it would
  /// prune a real one. Because every backup written has user data (or content that could not be judged), pruning never
  /// evicts the newest backup holding user data. Also nil when the newest backup already holds the same content
  /// (#1073). When only tabs' last-active times differ (every quit stamps the visible tabs), the new backup replaces
  /// the newest one, so launches in a row do not push the older ones out.
  /// Blocking (and serialized process-wide): call only from a `@concurrent` context.
  /// `older`: backups that are never removed and do not count for the rotation.
  /// `beforeCopy` is for tests: it runs between the comparison and the copy.
  static func write(
    from source: some DatabaseReader, to directory: URL, now: Date, keeping older: Older? = nil,
    beforeCopy: () throws -> Void = {}
  ) throws -> URL? {
    let content = try? Content(of: source)
    if content?.isEmpty == true { return nil }
    return try lock.withLock { _ in
      let there = try list(in: directory)
      older?.note(there)
      let newest = there.first
      let stored = newest.flatMap(checkedContent)
      if let content, content == stored { return nil }
      try beforeCopy()
      let made = try copyLocked(from: source, to: directory, now: now)
      // The finished file decides: a save may have landed since `content` was read. The new one is in place by now, so
      // a stop here leaves both.
      if let newest, let stored, older?.contains(newest) != true,
        checkedContent(of: made)?.differsOnlyInActivity(from: stored) == true {
        try? FileManager.default.removeItem(at: newest)
      }
      // Best effort: the backup is already in place, so a failed listing must not report it as failed.
      let rotating = ((try? list(in: directory)) ?? []).filter { older?.contains($0) != true }
      for old in rotating.dropFirst(DatabaseLocation.backupsKept) {
        try? FileManager.default.removeItem(at: old)
      }
      return made
    }
  }

  /// The copy made before a newer format can be written (#1073), outside the rotation. Never of a sidebar that fails
  /// its checksum: a damaged file must not take the place of a good copy. Returns nil without writing when there is
  /// nothing to protect, or the newest copy still protects it; any other content that cannot be read throws. Removes
  /// nothing: the caller calls `prunePreUpdate` once it knows that the copied data loads.
  static func writePreUpdate(
    from source: some DatabaseReader, before update: ArktDatabase.PendingUpdate, to directory: URL, now: Date
  ) throws -> URL? {
    let content: Content
    do { content = try Content(of: source) } catch SidebarStoreError.checksumMismatch { return nil }
    if content.isEmpty { return nil }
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

  /// Keeps the newest `DatabaseLocation.preUpdateBackupsKept` pre-update copies that are not expired, or with
  /// `keepsExpired` also those that are. Best effort.
  static func prunePreUpdate(in directory: URL, now: Date, keepsExpired: Bool = false) {
    lock.withLock { _ in
      for (index, copy) in ((try? list(in: directory)) ?? []).enumerated()
      where index >= DatabaseLocation.preUpdateBackupsKept || (!keepsExpired && isExpired(copy, now: now)) {
        try? FileManager.default.removeItem(at: copy)
      }
    }
  }

  /// Removes the copies of half-converted data, once the update is through. Best effort.
  static func removeHalfConverted(in directory: URL, _ migrator: DatabaseMigrator) {
    lock.withLock { _ in
      for copy in (try? list(in: directory)) ?? [] where UpdateMarker.isHalfConverted(copy, migrator) {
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

  /// Copies `source` with SQLite's online backup API into a hidden temp file, checks it and renames it into place.
  /// Removes no other file.
  private static func copyLocked(from source: some DatabaseReader, to directory: URL, now: Date) throws -> URL {
    let fileManager = FileManager.default
    try ArktDatabase.createOwnedDirectory(at: directory)
    // Always the newest name of the rotation and the pre-update copies, also after the clock was set back: the order
    // of the names decides what is pruned and restored. A name that is no date (month 99) has no time to count from.
    let parent = directory.deletingLastPathComponent()
    let newest = [
      directory, parent, preUpdateDirectory(in: directory), keptDirectory(in: directory), keptDirectory(in: parent),
    ]
      .compactMap { (try? list(in: $0))?.map(\.lastPathComponent).first { Self.date(ofFileName: $0) != nil } }
      .max() ?? ""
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
        try checkSidebarChecksum(destination)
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

  /// Launch refuses a file whose sidebar fails its checksum, and `quick_check` does not see that. Only this damage
  /// throws: a newer format, or a sidebar that cannot be judged, is backed up.
  static func checkSidebarChecksum(_ database: some DatabaseReader) throws {
    do {
      if let stored = try database.read(SidebarStore.fetchStored) { _ = try SidebarStore.checkedBody(stored) }
    } catch SidebarStoreError.checksumMismatch {
      throw SidebarStoreError.checksumMismatch
    } catch {}
  }

  static func passesQuickCheck(_ database: some DatabaseReader) throws -> Bool {
    try database.read { try String.fetchOne($0, sql: "PRAGMA quick_check") } == "ok"
  }

  /// SQLite opens a file with an unknown write version (byte 18 of the header) without an error, but only for reading.
  static func hasKnownWriteVersion(_ header: Data) -> Bool { header.count <= 18 || header[18] <= 2 }

  /// Puts a damaged write version right (#1170), or no change would be saved. Arkt's files have only ever held 1 there.
  /// Everything else must be sound: with 1 in that place, the bytes pass `isDamaged`. Otherwise throws
  /// `integrityCheckFailed`, and the file is treated as any damaged one.
  ///
  /// `file` itself is never written to. A copy gets the byte, is read back and compared, and then takes the name in one
  /// step, so a stop at any point leaves one whole file under it; launch removes a copy left behind. A file that may
  /// not be written is not replaced either: a sound one is left alone, and a damaged one throws, as its copy has the
  /// same permissions. True when the file was replaced. No connection to `file` may be open.
  /// `beforeCheck` is for tests: it gets the copy before it is read back.
  @discardableResult
  static func repairWriteVersion(
    of file: URL, beforeCheck: (_ copy: URL) throws -> Void = { _ in }
  ) throws -> Bool {
    let file = file.resolvingSymlinksInPath()  // the copy of a link would be the link
    var bytes = try Data(contentsOf: file, options: .uncached)
    if hasKnownWriteVersion(bytes) { return false }
    bytes[18] = 1
    guard bytes.count > 19, bytes[19] == 1, try !isDamaged(bytes) else { throw ArktDatabaseError.integrityCheckFailed }
    let fileManager = FileManager.default
    let directory = file.deletingLastPathComponent()
    let copy = directory.appendingPathComponent(ArktLaunch.stagingName, isDirectory: false)
    try? fileManager.removeItem(at: copy)
    do {
      try fileManager.copyItem(at: file, to: copy)
      let handle = try FileHandle(forWritingTo: copy)
      defer { try? handle.close() }
      try handle.seek(toOffset: 18)
      try handle.write(contentsOf: [1])
      if fcntl(handle.fileDescriptor, F_FULLFSYNC) != 0 { try handle.synchronize() }
      try beforeCheck(copy)
      guard try Data(contentsOf: copy, options: .uncached) == bytes else { throw CocoaError(.fileWriteUnknown) }
      guard rename(copy.path, file.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    } catch {
      try? fileManager.removeItem(at: copy)
      throw error
    }
    syncDirectory(directory)
    ArktLaunch.log.notice("damaged write version put right")
    return true
  }

  /// Whether the bytes of `file` are damaged. SQLite reports a page that the disk could not read as corruption too
  /// (`SQLITE_CORRUPT`, or a finding of `quick_check`), so only its verdict on bytes that were read in full counts.
  /// Throws when they cannot be read. Judges `file` alone, without a journal beside it. Holds the whole file in memory:
  /// call it only for a file that looks damaged.
  /// `ignoresWriteVersion`: a wrong write version alone is no damage.
  static func isDamaged(_ file: URL, ignoresWriteVersion: Bool = false) throws -> Bool {
    var bytes = try Data(contentsOf: file, options: .uncached)
    if ignoresWriteVersion, !hasKnownWriteVersion(bytes) { bytes[18] = 1 }
    return try isDamaged(bytes)
  }

  private static func isDamaged(_ content: Data) throws -> Bool {
    var bytes = content
    if !hasKnownWriteVersion(bytes) { return true }
    // Arkt never writes a file in WAL mode. SQLite cannot open one in memory unless its header says otherwise.
    if bytes.count > 19 { for index in 18...19 where bytes[index] == 2 { bytes[index] = 1 } }
    let queue = try DatabaseQueue()
    defer { try? queue.close() }
    do {
      try queue.writeWithoutTransaction { db in
        guard let buffer = sqlite3_malloc64(UInt64(bytes.count)) else { throw DatabaseError(resultCode: .SQLITE_NOMEM) }
        bytes.copyBytes(to: UnsafeMutableRawBufferPointer(start: buffer, count: bytes.count))
        // SQLite frees the buffer, also when this fails.
        let code = sqlite3_deserialize(
          db.sqliteConnection, "main", buffer.assumingMemoryBound(to: UInt8.self), Int64(bytes.count),
          Int64(bytes.count), UInt32(SQLITE_DESERIALIZE_FREEONCLOSE | SQLITE_DESERIALIZE_READONLY))
        guard code == SQLITE_OK else { throw DatabaseError(resultCode: ResultCode(rawValue: code)) }
      }
      // Not `quick_check`: that one does not compare an index with its table.
      let check = try queue.read { try String.fetchOne($0, sql: "PRAGMA integrity_check") }
      guard check == "ok" else { return true }
      try checkSidebarChecksum(queue)
      return false
    } catch where ArktLaunch.isCorruption(error) {
      return true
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

  static func removeLeftoversLocked(in directory: URL) {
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
  /// pre-update copies that are older than 30 days. A stored sidebar that fails its checksum throws `checksumMismatch`,
  /// and the next save writes it again (#1080).
  @concurrent
  public func makeBackup(in location: DatabaseLocation, now: Date) async throws -> URL? {
    dispatchPrecondition(condition: .notOnQueue(.main))
    let made: URL?
    do {
      made = try Backups.write(from: writer, to: location.backupsDirectory, now: now, keeping: olderBackups)
    } catch SidebarStoreError.checksumMismatch {
      sidebarNeedsRewrite.set(true)
      throw SidebarStoreError.checksumMismatch
    }
    // Not when the backup failed, when the copy from before an update did, or while that copy may still be needed.
    if olderBackups == nil, !keepsExpiredCopies {
      Backups.removeExpired(in: location.preUpdateBackupsDirectory, now: now)
    }
    return made
  }
}
