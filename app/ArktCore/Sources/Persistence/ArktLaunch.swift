import Foundation
import GRDB
import SidebarModel
import Synchronization
import os

/// After `.created` or `.recreatedEmpty`, do not seed a default Space (or anything else) into the sidebar before the
/// user acts: backups are skipped only while the sidebar and the archive are empty, so a seeded sidebar would start
/// rolling backups that can prune older backups still holding the user's real data.
public enum OpenOutcome: Hashable, Sendable {
  /// No database and no backup existed; a new one was created. See the seeding note above.
  case created
  /// The live database opened, checked and decoded.
  case opened
  /// Backup `fileName` was restored. `quarantinedAs` names the corrupt live file renamed aside, or is nil when the
  /// live file was missing.
  case restoredFromBackup(fileName: String, quarantinedAs: String?)
  /// No backup was usable; a new empty database was created. `quarantinedAs` as for `restoredFromBackup`. See the
  /// seeding note above.
  case recreatedEmpty(quarantinedAs: String?)
}

public struct LaunchState: Sendable {
  public fileprivate(set) var database: ArktDatabase
  /// Nil when nothing was saved yet (or after `recreatedEmpty`).
  public let sidebar: Sidebar?
  public let outcome: OpenOutcome
  /// The data was converted to a newer format without a copy of it from before (#126), in this start or in one that
  /// stopped before it was through. The user must be told once: call `ArktDatabase.finishUpdate` when they will be.
  public fileprivate(set) var copyBeforeUpdateFailed = false
  /// The file had a note about an update that this version does not understand. There is nothing to tell, but nothing
  /// is deleted.
  fileprivate var isUnsure = false
}

/// What one try of a launch found out about an update of the file it opened.
private struct UpdateNote {
  /// The file waits for a newer format and is the old version, so it needs a copy.
  var pending: ArktDatabase.PendingUpdate?
  var copyFailed = false
  /// See `UpdateMarker.isUnsure`.
  var isUnsure = false
}

public enum ArktLaunch {
  static let log = Logger(subsystem: "dev.arkt.core", category: "launch")
  static let stagingName = ".Arkt.sqlite.restoring"

  /// Opens and loads the database, falling back to the newest usable backup. Never deletes user data: a corrupt live
  /// file is renamed aside, usable backups are only ever copied, and a backup found unusable is moved unchanged into
  /// `Backups/Unusable/`, out of the rotation, so later backups do not prune it. `@concurrent`: all disk work runs off
  /// the main thread, so the main actor only awaits.
  ///
  /// Only corruption (SQLITE_CORRUPT, SQLITE_NOTADB, failed quick_check, checksum mismatch, undecodable sidebar)
  /// quarantines the live file, once a second look confirms it (#1156, `attempt`). Anything else (busy, locked, I/O,
  /// disk full, permissions) and `ArktDatabaseError.newerSchema` (a downgrade) are thrown with the live file untouched.
  /// When no backup can be read after the quarantine, the live file goes back to its place before that error is thrown
  /// (#1169): nothing was changed then, and the next launch names the file it sets aside.
  @concurrent
  public static func openAndLoad(_ location: DatabaseLocation, now: Date) async throws -> LaunchState {
    try await openAndLoad(location, now: now, migrator: ArktDatabase.migrator)
  }

  /// `migrator`: tests pass one with a bad migration.
  @concurrent
  static func openAndLoad(
    _ location: DatabaseLocation, now: Date, migrator: DatabaseMigrator
  ) async throws -> LaunchState {
    dispatchPrecondition(condition: .notOnQueue(.main))
    var state = try await load(location, now: now, migrator: migrator)
    if state.copyBeforeUpdateFailed || state.isUnsure {
      // Without the copy, the backups that are there now are the only older state.
      let older = Backups.Older()
      if let backups = try? Backups.list(in: location.backupsDirectory) { older.note(backups) }
      state.database.olderBackups = older
    }
    return state
  }

  private static func load(
    _ location: DatabaseLocation, now: Date, migrator: DatabaseMigrator
  ) async throws -> LaunchState {
    let fileManager = FileManager.default
    try ArktDatabase.createOwnedDirectory(at: location.directory)
    let live = location.databaseURL
    let journal = URL(fileURLWithPath: live.path + "-journal")
    for leftover in [stagingName, stagingName + "-journal"] {
      try? fileManager.removeItem(at: location.directory.appendingPathComponent(leftover, isDirectory: false))
    }
    let preUpdate = location.preUpdateBackupsDirectory
    Backups.removeLeftovers(in: location.backupsDirectory)
    Backups.removeLeftovers(in: preUpdate)

    var quarantined: String?
    var journalAside: String?
    var liveCopyFailed = false
    var isLiveUnsure = false
    if fileManager.fileExists(atPath: live.path) {
      var note = UpdateNote()
      if let opened = try await attempt(live, migrator, copyBeforeUpdate: (directory: preUpdate, now: now), &note) {
        return LaunchState(
          database: opened.database, sidebar: opened.sidebar, outcome: .opened,
          copyBeforeUpdateFailed: note.copyFailed, isUnsure: note.isUnsure)
      }
      isLiveUnsure = note.isUnsure
      // With only the sidebar format pending nothing was converted: the file set aside is still the old version.
      liveCopyFailed = note.copyFailed && note.pending != .sidebarFormat
      quarantined = try quarantine(live, journal: journal, in: location.directory, now: now)
    } else if fileManager.fileExists(atPath: journal.path) {
      // A journal without its database would be rolled back into whatever file takes the name next.
      journalAside = try quarantine(nil, journal: journal, in: location.directory, now: now)
    }

    do {
      var state = try await restore(
        location, now: now, migrator: migrator, quarantined: quarantined,
        keepsCopies: liveCopyFailed || isLiveUnsure)
      if liveCopyFailed { state.copyBeforeUpdateFailed = true }
      if isLiveUnsure { state.isUnsure = true }
      // In the new file, as the one that knew is set aside: the user may have to try again, or quit.
      writeMarker(for: state, migrator)
      return state
    } catch {
      if let name = quarantined ?? journalAside { putBack(name, live, journal: journal, in: location.directory) }
      throw error
    }
  }

  /// Opens the newest usable backup under the live name, or a new empty database when there is none. `keepsCopies`: no
  /// copy from before an update is pruned.
  private static func restore(
    _ location: DatabaseLocation, now: Date, migrator: DatabaseMigrator, quarantined: String?,
    keepsCopies: Bool
  ) async throws -> LaunchState {
    let fileManager = FileManager.default
    let live = location.databaseURL
    let journal = URL(fileURLWithPath: live.path + "-journal")
    let preUpdate = location.preUpdateBackupsDirectory
    // Newest first across the folders: a pre-update copy is used only when no newer good backup exists. A kept one is
    // tried too: this build may have the migration put right.
    let rolling = try Backups.list(in: location.backupsDirectory)
    var copies: [URL] = []
    for directory in [preUpdate, location.keptBackupsDirectory] {
      do { copies += try Backups.list(in: directory) } catch {
        log.error("copies before update not listed \(String(describing: type(of: error)), privacy: .public)")
      }
    }
    let backups = (rolling + copies).sorted { $0.lastPathComponent > $1.lastPathComponent }
    for backup in backups {
      let staging = location.directory.appendingPathComponent(stagingName, isDirectory: false)
      try? fileManager.removeItem(at: staging)
      do {
        try fileManager.copyItem(at: backup, to: staging)
      } catch where !rolling.contains(backup) && (error as? CocoaError)?.code != .fileWriteOutOfSpace {
        // An unreadable pre-update copy must not block a good backup. A full disk still stops the launch: going on
        // could end in an empty sidebar while the copy is fine.
        log.error("copy before update not readable \(String(describing: type(of: error)), privacy: .public)")
        continue
      }
      try fileManager.moveItem(at: staging, to: live)
      Backups.syncDirectory(location.directory)
      var isNewer = false
      do {
        // A backup from a newer build is as unusable here as a damaged one.
        var note = UpdateNote()
        if let opened = try await attempt(live, migrator, copyBeforeUpdate: nil, &note) {
          if let update = note.pending {
            note.copyFailed = !copyBeforeUpdate(ofRestored: backup, update, to: preUpdate, now: now)
            if !note.copyFailed, !note.isUnsure, !keepsCopies { Backups.prunePreUpdate(in: preUpdate, now: now) }
          }
          return LaunchState(
            database: opened.database, sidebar: opened.sidebar,
            outcome: .restoredFromBackup(fileName: backup.lastPathComponent, quarantinedAs: quarantined),
            copyBeforeUpdateFailed: note.copyFailed, isUnsure: note.isUnsure)
        }
      } catch ArktDatabaseError.newerSchema {
        isNewer = true
      } catch {
        removeCopy(live, journal: journal)
        throw error
      }
      removeCopy(live, journal: journal)  // only our copy; the backup file itself is unchanged
      guard rolling.contains(backup) else {
        // A pre-update copy is outside the rotation already. One that is sound but did not load may be the only good
        // data left, so it must not expire (#1087). A damaged one, or one a newer build can open, stays where it does.
        if !isNewer, backup.deletingLastPathComponent().lastPathComponent == preUpdate.lastPathComponent {
          // Best effort: on failure it stays where it expires, as the next launch opens the new database.
          do { try Backups.keepIfSound(backup) } catch {
            log.error("copy before update not kept \(String(describing: type(of: error)), privacy: .public)")
          }
        }
        continue
      }
      // Out of the rotation: later routine backups would otherwise prune it, and a newer build's backup may hold the
      // user's newest real data. Best effort: on failure the backup stays in rotation, as before; throwing would block
      // every launch. Logged with the error type only (no paths).
      do {
        try Backups.setAside(backup)
      } catch {
        log.notice("unusable backup not set aside \(String(describing: type(of: error)), privacy: .public)")
      }
    }

    let database = try create(live, migrator, in: location.directory)
    let outcome: OpenOutcome =
      quarantined == nil && backups.isEmpty ? .created : .recreatedEmpty(quarantinedAs: quarantined)
    return LaunchState(database: database, sidebar: nil, outcome: outcome)
  }

  /// A new empty database at `live`, made under another name first: opening `live` itself would also take a file that
  /// is there after all, and a failure could not tell whose file it leaves. The move replaces nothing, a link to a
  /// missing disk neither.
  private static func create(_ live: URL, _ migrator: DatabaseMigrator, in directory: URL) throws -> ArktDatabase {
    let new = directory.appendingPathComponent(stagingName, isDirectory: false)
    do {
      try ArktDatabase.open(at: new, migrator: migrator).close()
      try FileManager.default.moveItem(at: new, to: live)
    } catch {
      removeCopy(new, journal: URL(fileURLWithPath: new.path + "-journal"))
      throw error
    }
    Backups.syncDirectory(directory)
    do { return try ArktDatabase.open(at: live, migrator: migrator) } catch {
      removeCopy(live, journal: URL(fileURLWithPath: live.path + "-journal"))  // ours, still empty
      throw error
    }
  }

  /// Open, migrate, quick_check, checksum and decode. Nil when the file is damaged, with the connection closed; any
  /// other error is rethrown. `copyBeforeUpdate`: where a file with a pending update is copied first (#1073); nil
  /// while trying backups. Older copies are pruned only after a successful load. When the data turns out to be
  /// unreadable, `restore` tries the copy next and keeps it for good when it does not load either (#1087).
  ///
  /// SQLite reports a page that the disk could not read as corruption too (#1156). So the file is damaged when its
  /// bytes, read in full, are (`Backups.isDamaged`), or when a second try from the start ends in corruption again. The
  /// second try is also the way out when the disk failed only for a moment. Bytes that cannot be read throw.
  private static func attempt(
    _ url: URL, _ migrator: DatabaseMigrator, copyBeforeUpdate destination: (directory: URL, now: Date)?,
    _ note: inout UpdateNote
  ) async throws -> (database: ArktDatabase, sidebar: Sidebar?)? {
    var isSecondTry = false
    while true {
      do {
        return try await open(url, migrator, copyBeforeUpdate: destination, &note)
      } catch where isCorruption(error) {
        if try isSecondTry || isDamage(error, in: url) {
          if isSecondTry {
            _ = try Data(contentsOf: url, options: .uncached)  // throws when the disk is the reason
            log.notice("corruption reported twice, taken for damage")
          }
          return nil
        }
        log.notice("corruption not confirmed, opening once more")
        isSecondTry = true
      }
    }
  }

  /// One try of `attempt`.
  private static func open(
    _ url: URL, _ migrator: DatabaseMigrator, copyBeforeUpdate destination: (directory: URL, now: Date)?,
    _ note: inout UpdateNote
  ) async throws -> (database: ArktDatabase, sidebar: Sidebar?) {
    var found = note
    defer { note = found }
    var isProtected = false
    let database = try ArktDatabase.open(at: url, migrator: migrator) { queue, update in
      let (old, applied) = try queue.read { (try UpdateMarker.read($0), try migrator.appliedIdentifiers($0).count) }
      if old?.isUnsure == true { found.isUnsure = true }
      let isConverted = old?.isConverted(applied) == true
      if isConverted, update == .sidebarFormat { return }  // the old version is gone, or has its copy
      let isHalfConverted = old?.isHalfConverted(applied) == true
      if !isHalfConverted { found.pending = update }
      var isCopied = false
      if let destination {
        do {
          // Half-converted data too: when the rest of the update spoils it, this is the best there is.
          _ = try Backups.writePreUpdate(from: queue, before: update, to: destination.directory, now: destination.now)
          isCopied = true
        } catch {
          logFailedCopy(error)
        }
      }
      isProtected = isCopied
      // The first copy, or that there is none, stays the truth until the data has loaded.
      let hasCopy = isHalfConverted ? old?.hasCopy == true : isCopied && (!isConverted || old?.hasCopy == true)
      found.copyFailed = !hasCopy
      guard update == .schema else { return }
      let marker = UpdateMarker(
        from: isHalfConverted ? old?.from ?? applied : applied, to: migrator.migrations.count, hasCopy: hasCopy,
        isUnsure: found.isUnsure)
      try queue.write { try marker.begin($0, migrator, applied: applied) }
    }
    do {
      let (note, applied) = try await database.writer.read {
        (try UpdateMarker.read($0), try migrator.appliedIdentifiers($0).count)
      }
      if note?.isUnsure == true { found.isUnsure = true }
      // Not one of an update that never got to convert anything.
      let marker = note.flatMap { $0.isConverted(applied) ? $0 : nil }
      if let marker { found.copyFailed = !marker.hasCopy }
      let sidebar = try await SidebarStore(database: database).load()
      if let destination, !found.isUnsure {
        if marker != nil { Backups.removeHalfConverted(in: destination.directory, migrator) }
        if isProtected, !found.copyFailed { Backups.prunePreUpdate(in: destination.directory, now: destination.now) }
      }
      if marker?.hasCopy == true, !found.isUnsure { await database.finishUpdate() }  // nothing to report
      return (database: database, sidebar: sidebar)
    } catch {
      try? database.close()
      throw error
    }
  }

  /// The pre-update copy of restored data, once it has loaded: from the backup file, as the live file is migrated by
  /// now. False when it failed. A kept copy (#1087) stays anyway, so it needs no other.
  private static func copyBeforeUpdate(
    ofRestored backup: URL, _ update: ArktDatabase.PendingUpdate, to directory: URL, now: Date
  ) -> Bool {
    do {
      var configuration = Configuration()
      configuration.readonly = true
      let queue = try DatabaseQueue(path: backup.path, configuration: configuration)
      defer { try? queue.close() }
      _ = try Backups.writePreUpdate(from: queue, before: update, to: directory, now: now)
      return true
    } catch {
      logFailedCopy(error)
      return backup.deletingLastPathComponent().lastPathComponent
        == Backups.keptDirectory(in: directory).lastPathComponent
    }
  }

  /// Notes in a restored or new file whether the start has a failed copy to report, or may delete nothing. Best
  /// effort.
  private static func writeMarker(for state: LaunchState, _ migrator: DatabaseMigrator) {
    var marker: UpdateMarker?
    if state.copyBeforeUpdateFailed || state.isUnsure {
      marker = UpdateMarker(
        from: 0, to: migrator.migrations.count, hasCopy: !state.copyBeforeUpdateFailed, isUnsure: state.isUnsure)
    }
    do {
      try state.database.writer.write { [marker] db in
        if try UpdateMarker.read(db) != marker { try UpdateMarker.write(marker, db) }
      }
    } catch {
      log.error("update marker not written \(String(describing: type(of: error)), privacy: .public)")
    }
  }

  /// A failed copy must not keep Arkt from starting.
  private static func logFailedCopy(_ error: any Error) {
    log.error("copy before update failed \(String(describing: type(of: error)), privacy: .public)")
  }

  static func isCorruption(_ error: any Error) -> Bool {
    switch error {
    case let error as ArktDatabaseError: error == .integrityCheckFailed
    case is SidebarStoreError, is SidebarDocumentError, is DecodingError: true
    case let error as DatabaseError: error.resultCode == .SQLITE_CORRUPT || error.resultCode == .SQLITE_NOTADB
    default: false
    }
  }

  /// Whether a look at the bytes of `file` proves the corruption in `error`; false leaves it to a second try. Throws
  /// when they cannot be read. A sidebar that fails to decode had its checksum match, so its bytes were read as
  /// written. `file` is judged without a journal: SQLite rolls one back when it first opens the file, and a read that
  /// fails there is an I/O error.
  private static func isDamage(_ error: any Error, in file: URL) throws -> Bool {
    if error is DecodingError || error is SidebarDocumentError { return true }
    // A wrong write version alone is put right, not a reason to set the file aside (#1170).
    do { return try Backups.isDamaged(file, ignoresWriteVersion: true) } catch is DatabaseError {
      return false  // the bytes were read by then
    }
  }

  /// Renames the live file (journal first) to `Arkt.sqlite.corrupt-<stamp>[-n]`, never overwriting an earlier
  /// quarantine, and returns the new name.
  static func quarantine(_ live: URL?, journal: URL, in directory: URL, now: Date) throws -> String {
    let fileManager = FileManager.default
    let base = "Arkt.sqlite.corrupt-\(Backups.stamp(now))"
    var name = base
    var counter = 1
    func taken(_ name: String) -> Bool {
      fileManager.fileExists(atPath: directory.appendingPathComponent(name).path)
        || fileManager.fileExists(atPath: directory.appendingPathComponent(name + "-journal").path)
    }
    while taken(name) {
      counter += 1
      name = "\(base)-\(counter)"
    }
    // Journal first: a crash between the two renames leaves the database without its hot journal under the live
    // name, and the journal already aside under the quarantine name. SQLite then sees no journal to roll back, the
    // next launch finds the same damage and quarantines the database under a fresh name (the counter above), and
    // both halves survive side by side for diagnosis. Moving the database first would instead leave a hot journal
    // under the live name that SQLite would roll back into whichever file takes that name next (a restored backup).
    if fileManager.fileExists(atPath: journal.path) {
      try fileManager.moveItem(at: journal, to: directory.appendingPathComponent(name + "-journal"))
    }
    do {
      if let live { try fileManager.moveItem(at: live, to: directory.appendingPathComponent(name)) }
    } catch {
      // Without its journal the next launch would open a database that stopped halfway through a write.
      try? fileManager.moveItem(at: directory.appendingPathComponent(name + "-journal"), to: journal)
      throw error
    }
    Backups.syncDirectory(directory)
    return name
  }

  /// Undoes `quarantine`. Best effort, and it never replaces a file: on failure the files stay under `name`.
  static func putBack(_ name: String, _ live: URL, journal: URL, in directory: URL) {
    let fileManager = FileManager.default
    let aside = directory.appendingPathComponent(name, isDirectory: false)
    do {
      // The database first: a journal alone under the live name would be set aside without it.
      for (from, to) in [(aside, live), (URL(fileURLWithPath: aside.path + "-journal"), journal)]
      where fileManager.fileExists(atPath: from.path) { try fileManager.moveItem(at: from, to: to) }
    } catch {
      log.error("damaged file not put back \(String(describing: type(of: error)), privacy: .public)")
    }
    Backups.syncDirectory(directory)
  }

  private static func removeCopy(_ live: URL, journal: URL) {
    try? FileManager.default.removeItem(at: live)
    try? FileManager.default.removeItem(at: journal)
  }
}
