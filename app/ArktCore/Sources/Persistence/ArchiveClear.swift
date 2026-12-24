import Foundation
import GRDB
import os

/// Clear Archive in the backups (#1084): every restore point stays, without its archive entries.
///
/// Each backup is cleaned on its own: a hidden temp copy loses the entries, is checked, and takes the place of the
/// backup in one atomic rename, under the same name. So a stop at any moment, also a kill, leaves every backup whole,
/// with or without its entries, and the next launch sweeps the temp file. The live Archive is emptied last: until then
/// the user still sees the entries and can clear again, which goes on where the last clear stopped.
///
/// Not touched: `Backups/Unusable` and `Arkt.sqlite.corrupt-*`, which may be the only copy of some data, and a backup
/// whose schema a newer build migrated.
extension Backups {
  /// Where a clear is; tests stop it there.
  enum ClearStep: Hashable, CaseIterable { case copied, cleaned, replaced, beforeLive, beforeVacuum }

  enum ClearError: Error {
    /// The cleaned copy lacks something other than the entries; the backup itself is fine.
    case copyDiffers
  }

  private static let log = Logger(subsystem: "dev.arkt.core", category: "backups")

  /// Domain and code only: a message can hold a path.
  private static func logFailure(_ place: String, _ error: any Error) {
    let reason = error as NSError
    log.error("""
      clear failed at \(place, privacy: .public): \
      \(reason.domain, privacy: .public) \(reason.code, privacy: .public)
      """)
  }

  /// Cleans every backup in `location`, then runs `clearLive` and `vacuumLive`, all under the backup lock: a backup
  /// made in between would bring the entries back. `clearLive` waits for the database queue while the lock is held, so
  /// nothing may wait for the lock from inside a database access.
  ///
  /// Throws without running `clearLive` when a backup could not be cleaned for a reason outside it, such as a full
  /// disk. A damaged backup does not stop the clear: in the rotation it stays and goes when its turn comes, a damaged
  /// pre-update copy is removed. A failed `vacuumLive` is only logged: the entries are gone by then. Blocking: call
  /// only from a `@concurrent` context.
  static func clearArchive(
    in location: DatabaseLocation, step: (ClearStep) throws -> Void = { _ in },
    clearLive: () throws -> Void, vacuumLive: () throws -> Void
  ) throws {
    try lock.withLock { _ in
      var place = ""
      do {
        for directory in [location.backupsDirectory, location.preUpdateBackupsDirectory] where isDirectory(directory) {
          place = directory.lastPathComponent
          removeLeftoversLocked(in: directory)
          for backup in try list(in: directory) {
            place = "\(directory.lastPathComponent)/\(backup.lastPathComponent)"
            switch try state(of: backup) {
            case .clean: break
            case .holdsEntries: try removeEntriesLocked(from: backup, step: step)
            case .newer: log.notice("clear: \(place, privacy: .public) is from a newer build, left as it is")
            case .damaged:
              log.notice("clear: \(place, privacy: .public) is damaged, not cleaned")
              if directory == location.preUpdateBackupsDirectory { try FileManager.default.removeItem(at: backup) }
            }
          }
        }
        place = "the live Archive"
        try step(.beforeLive)
        try clearLive()
      } catch {
        logFailure(place, error)
        throw error
      }
      do {
        try step(.beforeVacuum)
        try vacuumLive()
      } catch {
        logFailure("the vacuum after the clear", error)
      }
    }
  }

  private static func isDirectory(_ url: URL) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
  }

  private enum BackupState { case clean, holdsEntries, newer, damaged }

  /// Reads only. Throws when the file cannot be judged for a reason outside it (permissions, a disk error).
  private static func state(of backup: URL) throws -> BackupState {
    let state = try judge(backup)
    // Damage can cost a pre-update copy its life, so the disk must be able to give back every byte of it.
    if state == .damaged { _ = try Data(contentsOf: backup, options: .uncached) }
    return state
  }

  /// `quick_check` reports a page the disk could not read as a finding, like damage, and does not throw.
  static func isReadFailure(quickCheck findings: [String]) -> Bool {
    findings.contains { $0.contains("unable to get the page") || $0.contains("failed to get page") }
  }

  private static func judge(_ backup: URL) throws -> BackupState {
    do {
      let queue = try openReadOnly(backup)
      defer { try? queue.close() }
      let findings = try queue.read { try String.fetchAll($0, sql: "PRAGMA quick_check") }
      if isReadFailure(quickCheck: findings) { throw DatabaseError(resultCode: .SQLITE_IOERR) }
      guard findings == ["ok"] else { return .damaged }
      if try queue.read(ArktDatabase.migrator.hasBeenSuperseded) { return .newer }
      try checkSidebarChecksum(queue)
      return try queue.read { db in
        // A free page can still hold an entry that was removed before the backup was made.
        if try Int.fetchOne(db, sql: "PRAGMA freelist_count") != 0 { return .holdsEntries }
        return try hasNoEntries(db) ? .clean : .holdsEntries
      }
    } catch where ArktLaunch.isCorruption(error) {
      return .damaged
    }
  }

  /// Also true for the first schema, which has no archive.
  private static func hasNoEntries(_ db: Database) throws -> Bool {
    try !db.tableExists("archived_item") || Row.fetchOne(db, sql: "SELECT 1 FROM archived_item LIMIT 1") == nil
  }

  private static func removeEntriesLocked(from backup: URL, step: (ClearStep) throws -> Void) throws {
    let directory = backup.deletingLastPathComponent()
    let temp = directory.appendingPathComponent(".\(backup.lastPathComponent).tmp", isDirectory: false)
    defer {
      try? FileManager.default.removeItem(at: temp)
      try? FileManager.default.removeItem(at: URL(fileURLWithPath: temp.path + "-journal"))
    }
    if try writeCleaned(backup, to: temp, step: step) {
      guard rename(temp.path, backup.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    } else {
      // Nothing left: `write` never makes such a backup, and at launch it would come before an older one with tabs.
      try FileManager.default.removeItem(at: backup)
    }
    syncDirectory(directory)
    try step(.replaced)
  }

  /// Writes `backup` without its entries to `temp`, checked and closed. No migration: a pre-update copy must stay what
  /// the older version can open. False when no user data is left. Pending archive removals stay in the settings: their
  /// tabs are still in this sidebar, and a launch must keep taking them out (#213).
  private static func writeCleaned(_ backup: URL, to temp: URL, step: (ClearStep) throws -> Void) throws -> Bool {
    let source = try openReadOnly(backup)
    defer { try? source.close() }
    let copy = try DatabaseQueue(path: temp.path, configuration: ArktDatabase.configuration)
    let hasUserData: Bool
    do {
      try source.backup(to: copy)
      try step(.copied)
      try copy.write { db in
        if try db.tableExists("archived_item") { try db.execute(sql: "DELETE FROM archived_item") }
      }
      try copy.vacuum()  // a delete alone leaves the entries readable in free pages
      guard try passesQuickCheck(copy), try copy.read(rowsBesidesArchive) == source.read(rowsBesidesArchive),
        try copy.read(hasNoEntries)
      else { throw ClearError.copyDiffers }
      hasUserData = (try? Content(of: copy))?.isEmpty != true
    } catch {
      try? copy.close()
      throw error
    }
    try copy.close()
    try step(.cleaned)
    return hasUserData
  }

  /// The schema, and every row of every table but the archive's.
  private static func rowsBesidesArchive(_ db: Database) throws -> [String: [Row]] {
    let schema = "SELECT type, name, tbl_name, sql FROM sqlite_master ORDER BY type, name"
    var rows = ["": try Row.fetchAll(db, sql: schema)]
    let tables = try String.fetchAll(
      db, sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND name <> 'archived_item'")
    for table in tables { rows[table] = try Row.fetchAll(db, sql: "SELECT * FROM \(table.quotedDatabaseIdentifier)") }
    return rows
  }

  private static func openReadOnly(_ url: URL) throws -> DatabaseQueue {
    var configuration = Configuration()
    configuration.readonly = true
    return try DatabaseQueue(path: url.path, configuration: configuration)
  }
}
