import Archive
import Foundation
import GRDB
import SQLite3
import SidebarModel
import Synchronization

/// Arkt's single SQLite database: sidebar snapshot, archive and settings.
///
/// `DatabaseQueue` with GRDB's default rollback journal (`journal_mode=delete`): one connection, one self-contained
/// file. Every access goes through GRDB's async `read`/`write`, which run on GRDB's serial queue, never on the caller's
/// thread. Migrations are forward-only: never edit a released migration, add a new one.
public struct ArktDatabase: Sendable {
  let writer: DatabaseQueue
  /// Set when a backup finds that the stored sidebar fails its checksum; the next save then writes it again, also when
  /// it did not change (#1080). Shared by all copies of this value.
  let sidebarNeedsRewrite = Flag()
  /// Set when `finishUpdate` could not remove the marker; the next save does it. Shared by all copies of this value.
  let updateNeedsFinish = Flag()
  /// Set by a launch that converted the data without a copy from before (#126): the backups that were there. No
  /// backup made through this value removes one of them, or an expired pre-update copy.
  var olderBackups: Backups.Older?
  /// Set by a launch that finished the update of an earlier one: no backup made through this value removes an expired
  /// pre-update copy.
  var keepsExpiredCopies = false

  final class Flag: Sendable {
    private let value = Atomic(false)
    var isSet: Bool { value.load(ordering: .sequentiallyConsistent) }
    func set(_ newValue: Bool) { value.store(newValue, ordering: .sequentiallyConsistent) }
  }

  init(writer: DatabaseQueue) { self.writer = writer }

  /// The folder this database is in; nil in memory.
  var location: DatabaseLocation? {
    guard writer.path.hasPrefix("/") else { return nil }
    return DatabaseLocation(directory: URL(fileURLWithPath: writer.path).deletingLastPathComponent())
  }

  /// A migrated in-memory database, for tests and previews.
  public static func inMemory() throws -> ArktDatabase {
    let queue = try DatabaseQueue(configuration: configuration)
    try migrator.migrate(queue)
    return ArktDatabase(writer: queue)
  }

  /// Opens (creating it and its directory, mode 0700, if needed) and migrates the database at `url`, then runs
  /// `PRAGMA quick_check`. Throws `newerSchema` without touching the file when a newer build migrated it, and any
  /// other error for an unusable file; `ArktLaunch` decides what to do about it. Blocking: call off the main thread.
  public static func open(at url: URL) throws -> ArktDatabase {
    try open(at: url, migrator: migrator)
  }

  /// What this build would write in a newer format than the file holds.
  enum PendingUpdate { case schema, sidebarFormat }

  /// Nil for a new file, and for one that is current. A new archive snapshot format alone is not an update here (see
  /// `ArchiveStore.snapshotFormatVersion`).
  static func pendingUpdate(_ database: some DatabaseReader, migrator: DatabaseMigrator) throws -> PendingUpdate? {
    try database.read { db in
      guard try !migrator.appliedIdentifiers(db).isEmpty else { return nil }
      if try !migrator.hasCompletedMigrations(db) { return .schema }
      let stored = try Int.fetchOne(db, sql: "SELECT format_version FROM sidebar_snapshot WHERE id = 1")
      return stored.map { $0 < SidebarStorageFormat.currentVersion } == true ? .sidebarFormat : nil
    }
  }

  /// Whether SQLite takes the file for one it may only read; known once something was read from it. `BEGIN IMMEDIATE`
  /// does not tell: on such a file it succeeds as a read.
  private static func isReadOnly(_ queue: DatabaseQueue) throws -> Bool {
    try queue.read { sqlite3_db_readonly($0.sqliteConnection, "main") == 1 }
  }

  /// `beforeUpdate` runs before any migration when the file has a pending update (#1073), so its caller can copy the
  /// data that neither a bad migration nor the first save in the new format can then lose. Nothing is migrated when it
  /// throws.
  static func open(
    at url: URL, migrator: DatabaseMigrator, beforeUpdate: ((DatabaseQueue, PendingUpdate) throws -> Void)? = nil,
    repair: (URL) throws -> Bool = { try Backups.repairWriteVersion(of: $0) }
  ) throws -> ArktDatabase {
    try createPrivateDirectory(at: url.deletingLastPathComponent())
    var queue = try DatabaseQueue(path: url.path, configuration: configuration)
    do {
      if try queue.read({ try migrator.hasBeenSuperseded($0) }) { throw ArktDatabaseError.newerSchema }
      let check = try queue.read { try String.fetchOne($0, sql: "PRAGMA quick_check") }
      guard check == "ok" else { throw ArktDatabaseError.integrityCheckFailed }
      if try isReadOnly(queue) {
        // Closed first: closing another handle on the file drops the locks of an open connection.
        try queue.close()
        let isRepaired = try repair(url)
        queue = try DatabaseQueue(path: url.path, configuration: configuration)
        if isRepaired {
          guard try Backups.passesQuickCheck(queue) else { throw ArktDatabaseError.integrityCheckFailed }
          // No damage: the file stays, and the launch stops.
          if try isReadOnly(queue) { throw DatabaseError(resultCode: .SQLITE_READONLY) }
        }
      }
      if let beforeUpdate, let update = try pendingUpdate(queue, migrator: migrator) {
        try beforeUpdate(queue, update)
      }
      try migrator.migrate(queue)
    } catch {
      try? queue.close()
      throw error
    }
    return ArktDatabase(writer: queue)
  }

  /// Closes the connection. Further use of this database throws.
  public func close() throws { try writer.close() }

  /// Creates `directory` and any missing parents with mode 0700 (the sidebar holds the user's browsing data). An
  /// existing directory keeps its mode: `open(at:)` may be pointed anywhere and must not chmod someone else's folder.
  static func createPrivateDirectory(at directory: URL) throws {
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
  }

  /// Like `createPrivateDirectory`, and also tightens an existing directory to 0700. Only for directories Arkt owns:
  /// the app directory and its `Backups`.
  static func createOwnedDirectory(at directory: URL) throws {
    try createPrivateDirectory(at: directory)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
  }

  /// `fullfsync`: on Apple platforms plain fsync does not flush the drive's write cache, so a power loss could tear
  /// a committed transaction. F_FULLFSYNC costs a cache flush per commit (low milliseconds on internal SSDs, more on
  /// external volumes); acceptable because writes are debounced and run off the main thread.
  static var configuration: Configuration {
    var configuration = Configuration()
    configuration.prepareDatabase { db in
      try db.execute(sql: "PRAGMA fullfsync = ON")
    }
    return configuration
  }

  static var migrator: DatabaseMigrator {
    var migrator = DatabaseMigrator()
    // Never set eraseDatabaseOnSchemaChange: it deletes user data.
    // Before a migration changes stored sidebar data, read #1087: when its result does not load, the only good data is
    // the copy in `Backups/BeforeUpdate/Kept`. Test that with the migration, and name `docs/restore-after-update.md`
    // in the release notes. Before the first such migration ships, Clear Archive must name the kept copy, which still
    // holds the entries, and offer to remove it.
    // Never set `user_version` in a migration: `UpdateMarker` keeps its note there.
    // A migration that adds a table also adds it to `Backups.Content`, or its changes alone lead to no backup.
    migrator.registerMigration("v1-sidebar") { db in
      try db.execute(sql: """
        CREATE TABLE sidebar_snapshot (
          id INTEGER PRIMARY KEY CHECK (id = 1),
          format_version INTEGER NOT NULL,
          saved_at REAL NOT NULL,
          sha256 TEXT NOT NULL,
          body BLOB NOT NULL
        ) STRICT
        """)
      // STRICT enforces each column's storage class, which keeps SidebarStore's optional reads trap-free.
    }
    // Opening an existing v1 file runs this after `open`'s pre-update copy.
    migrator.registerMigration("v2-archive") { db in
      // One row per archived root node (`id` = the snapshot's root id). `snapshot` is the canonical D1 NodeSnapshot
      // JSON written with `format_version`; title, url, reason and source are denormalized for search and filters
      // (BH-087, BH-088). The section columns are nullable: nil means unknown (for example an Arc import). The
      // CHECKs keep the source and section column pairs consistent with `ArchiveSource` and `ArchivedSection`.
      try db.execute(sql: """
        CREATE TABLE archived_item (
          id TEXT PRIMARY KEY NOT NULL,
          format_version INTEGER NOT NULL,
          reason TEXT NOT NULL CHECK (reason IN ('manual', 'auto')),
          archived_at REAL NOT NULL,
          source_kind TEXT NOT NULL CHECK (source_kind IN ('space', 'littleArc', 'unknown')),
          source_space_id TEXT,
          section_kind TEXT CHECK (section_kind IN ('pinned', 'today', 'favorites')),
          section_profile TEXT,
          title TEXT NOT NULL,
          url TEXT,
          snapshot BLOB NOT NULL,
          CHECK ((source_kind IS 'space') = (source_space_id IS NOT NULL)),
          CHECK ((section_kind IS 'favorites') = (section_profile IS NOT NULL))
        ) STRICT;
        CREATE INDEX archived_item_archived_at_id ON archived_item (archived_at DESC, id);
        CREATE INDEX archived_item_source ON archived_item (source_kind, source_space_id);
        """)
    }
    // Opening an existing v1 or v2 file runs this after `open`'s pre-update copy.
    migrator.registerMigration("v3-settings") { db in
      // One JSON value per typed settings group (`SettingsGroup.storageKey`), for example per-profile archive
      // thresholds (BH-083, BH-179): profile data that travels with the database and its backups.
      try db.execute(sql: """
        CREATE TABLE setting (
          key TEXT PRIMARY KEY NOT NULL,
          value BLOB NOT NULL,
          updated_at REAL NOT NULL
        ) STRICT
        """)
    }
    // Opening an existing v1, v2 or v3 file runs this after `open`'s pre-update copy.
    migrator.registerMigration("v4-archive-search") { db in
      // #111: `search_text` holds `ArchiveSearch.searchText(of:)` (folded titles and URLs of the item and every node
      // inside it), so the Archive search is Unicode case- and diacritic-insensitive and finds folder children.
      // Existing rows are filled from their snapshot; a row whose snapshot does not decode keeps its title and URL.
      try db.execute(sql: "ALTER TABLE archived_item ADD COLUMN search_text TEXT NOT NULL DEFAULT ''")
      let decoder = SidebarStorageFormat.makeDecoder()
      let rows = try Row.fetchAll(db, sql: "SELECT id, title, url, snapshot FROM archived_item")
      for row in rows {
        let id: String? = row["id"]
        let body: Data? = row["snapshot"]
        let text: String
        if let body, let snapshot = try? decoder.decode(NodeSnapshot.self, from: body) {
          text = ArchiveSearch.searchText(of: snapshot)
        } else {
          let title: String? = row["title"]
          let url: String? = row["url"]
          text = [title.map(SearchFold.name), url.map(SearchFold.address)].compactMap { $0 }.joined(separator: "\n")
        }
        try db.execute(sql: "UPDATE archived_item SET search_text = ? WHERE id = ?", arguments: [text, id])
      }
    }
    migrator.registerMigration("v5-archive-search-letters") { db in
      // #1262: `SearchFold` writes some letters plainly now. The stored text is folded once more, not read again from
      // the snapshot, so a row whose snapshot does not decode keeps what it was found by. Its addresses are encoded
      // and hold none of the letters.
      let letters = SearchFold.letters.keys.map(String.init)
      let condition = letters.map { _ in "instr(search_text, ?) > 0" }.joined(separator: " OR ")
      let ids = try String.fetchAll(db, sql: "SELECT id FROM archived_item WHERE \(condition)",
                                    arguments: StatementArguments(letters))
      let read = try db.makeStatement(sql: "SELECT search_text FROM archived_item WHERE id = ?")
      let write = try db.makeStatement(sql: "UPDATE archived_item SET search_text = ? WHERE id = ?")
      for id in ids {
        guard let text = try String.fetchOne(read, arguments: [id]) else { continue }
        try write.execute(arguments: [SearchFold.name(text), id])
      }
    }
    return migrator
  }
}

public enum ArktDatabaseError: Error, Hashable, Sendable {
  case integrityCheckFailed
  /// The file was migrated by a newer Arkt build (a downgrade). It is left untouched: not quarantined, not replaced.
  case newerSchema
}
