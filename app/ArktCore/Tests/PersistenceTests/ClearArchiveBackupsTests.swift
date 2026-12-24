import Archive
import Foundation
import GRDB
import Synchronization
import Testing
@testable import Persistence
import SidebarModel

/// Clear Archive takes the entries out of the backups too and keeps every restore point (#1084).
struct ClearArchiveBackupsTests {
  static func at(_ seconds: Double) -> Date { ArktLaunchTests.at(seconds) }
  static let secret = "ClearedSecret"

  static func entry(_ index: Int) -> ArchivedItem {
    let url = URL(string: "https://example.com/\(secret)/\(index)")!
    return ArchivedItem(
      reason: .manual, archivedAt: at(Double(index)), source: .unknown,
      snapshot: NodeSnapshot(kind: .tab(TabItem(url: url, title: "\(secret) \(index)")), createdAt: at(0)))
  }

  /// A launched folder: three backups with different sidebars and a growing archive, and one copy from before an update
  /// (sidebar format 5) that holds entries as well.
  struct World {
    let location: DatabaseLocation
    let database: ArktDatabase
    var archive: ArchiveStore { ArchiveStore(database: database) }

    init(_ directory: URL) async throws {
      location = DatabaseLocation(directory: directory)
      try PreUpdateBackupTests.seedV5(location.databaseURL)
      let seeded = try ArktDatabase.open(at: location.databaseURL)
      _ = try await ArchiveStore(database: seeded).add([entry(0)], onConflict: .replace)
      try seeded.close()
      database = try await ArktLaunch.openAndLoad(location, now: at(0)).database
      for index in 1...3 {
        _ = try await SidebarStore(database: database).save(TestSidebars.make("s\(index)"), at: at(Double(index)))
        let items = (0..<40).map { entry(index * 100 + $0) }
        _ = try await archive.add(items, onConflict: .replace)
        _ = try await ArktLaunchTests.backup(database, location, at: Double(index))
      }
    }

    func backups() throws -> [URL] {
      try Backups.list(in: location.backupsDirectory) + Backups.list(in: location.preUpdateBackupsDirectory)
    }
  }

  /// What a restore point holds besides the archive.
  struct Point: Equatable {
    var sidebar: [Row]
    var settings: [Row]
    var migrations: [String]
  }

  static func read<T>(_ url: URL, _ body: (Database) throws -> T) throws -> T {
    var configuration = Configuration()
    configuration.readonly = true
    let queue = try DatabaseQueue(path: url.path, configuration: configuration)
    defer { try? queue.close() }
    return try queue.read(body)
  }

  static func point(_ url: URL) throws -> Point {
    try read(url) { db in
      Point(
        sidebar: try Row.fetchAll(db, sql: "SELECT * FROM sidebar_snapshot"),
        settings: try Row.fetchAll(db, sql: "SELECT * FROM setting ORDER BY key"),
        migrations: try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations ORDER BY identifier"))
    }
  }

  static func entries(_ url: URL) throws -> Int {
    try read(url) { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM archived_item") ?? 0 }
  }

  static func holdsSecret(_ url: URL) throws -> Bool {
    try Data(contentsOf: url).range(of: Data(secret.utf8)) != nil
  }

  static func names(_ directory: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
  }

  // MARK: - Cleaning

  @Test func everyRestorePointStaysWithoutTheEntries() async throws {
    try await withTemporaryDirectory { directory in
      let world = try await World(directory)
      defer { try? world.database.close() }
      let backups = try world.backups()
      let before = try backups.map(Self.point)
      try #require(backups.count == 4)
      #expect(try backups.allSatisfy { try Self.entries($0) > 0 && Self.holdsSecret($0) }, "fixture")

      try await world.archive.removeAll()

      #expect(try await world.archive.count() == 0)
      #expect(try world.backups() == backups)
      #expect(try backups.map(Self.point) == before)
      for backup in backups {
        #expect(try Self.entries(backup) == 0)
        #expect(try !Self.holdsSecret(backup), "not in the raw file either")
        #expect(try Self.read(backup) { try String.fetchOne($0, sql: "PRAGMA quick_check") } == "ok")
      }
      #expect(try Self.names(world.location.preUpdateBackupsDirectory).count == 1, "no temp file")
      #expect(try Self.names(world.location.backupsDirectory).count == 4, "three backups and BeforeUpdate")
    }
  }

  /// A backup copies the live file page by page, so a deleted entry must not stay in a free page there.
  @Test func aBackupAfterTheClearHoldsNoTraceOfTheEntries() async throws {
    try await withTemporaryDirectory { directory in
      let world = try await World(directory)
      defer { try? world.database.close() }
      let before = try await world.database.writer.read { try Int.fetchOne($0, sql: "PRAGMA secure_delete") }
      try await world.archive.removeAll()
      #expect(try !Self.holdsSecret(world.location.databaseURL))
      let next = try await ArktLaunchTests.backup(world.database, world.location, at: 10)
      #expect(try !Self.holdsSecret(next))
      let after = try await world.database.writer.read { try Int.fetchOne($0, sql: "PRAGMA secure_delete") }
      #expect(after == before, "only for the clear")
    }
  }

  /// Free pages of a backup without entries can still hold what was removed earlier.
  @Test func leftoversOfEntriesRemovedEarlierGoToo() async throws {
    try await withTemporaryDirectory { directory in
      let world = try await World(directory)
      defer { try? world.database.close() }
      try await world.database.writer.write { try $0.execute(sql: "DELETE FROM archived_item") }
      let backup = try await ArktLaunchTests.backup(world.database, world.location, at: 10)
      try #require(try Self.entries(backup) == 0 && Self.holdsSecret(backup))
      try await world.archive.removeAll()
      #expect(try !Self.holdsSecret(backup))
    }
  }

  @Test func aSecondClearLeavesTheBackupsAsTheyAre() async throws {
    try await withTemporaryDirectory { directory in
      let world = try await World(directory)
      defer { try? world.database.close() }
      try await world.archive.removeAll()
      let cleaned = try world.backups().map { try Data(contentsOf: $0) }
      try await world.archive.removeAll()
      #expect(try world.backups().map { try Data(contentsOf: $0) } == cleaned)
    }
  }

  @Test func clearsAndBackupsAtTheSameTimeLeaveNoEntries() async throws {
    try await withTemporaryDirectory { directory in
      let world = try await World(directory)
      defer { try? world.database.close() }
      try await withThrowingTaskGroup(of: Void.self) { group in
        for index in 0..<8 {
          group.addTask {
            if index.isMultiple(of: 2) {
              try await world.archive.removeAll()
            } else {
              _ = try await world.database.makeBackup(in: world.location, now: Self.at(20 + Double(index)))
            }
          }
        }
        try await group.waitForAll()
      }
      for backup in try world.backups() { #expect(try Self.entries(backup) == 0) }
      #expect(try await world.archive.count() == 0)
    }
  }

  /// The copy from before an update stays what the older version can open: nothing is migrated.
  @Test(arguments: ["v1-sidebar", "v2-archive", "v3-settings"])
  func anOlderSchemaIsCleanedWithoutAMigration(_ last: String) async throws {
    try await withTemporaryDirectory { directory in
      let world = try await World(directory)
      defer { try? world.database.close() }
      let old = world.location.preUpdateBackupsDirectory
        .appendingPathComponent(Backups.fileName(for: Self.at(-5)), isDirectory: false)
      let body = try SidebarStorageFormat.encode(TestSidebars.make("old"))
      let queue = try DatabaseQueue(path: old.path)
      try ArktDatabase.migrator.migrate(queue, upTo: last)
      try await queue.write { db in
        try PreUpdateBackupTests.storeV5(body, in: db)
        guard last != "v1-sidebar" else { return }
        try db.execute(
          sql: """
            INSERT INTO archived_item (id, format_version, reason, archived_at, source_kind, title, snapshot)
            VALUES ('a', 1, 'manual', 0, 'unknown', ?, x'00')
            """, arguments: [Self.secret])
      }
      try queue.close()
      let sql = "SELECT sql FROM sqlite_master WHERE sql IS NOT NULL ORDER BY name"
      let schema = try Self.read(old) { try String.fetchAll($0, sql: sql) }

      try await world.archive.removeAll()

      #expect(try PreUpdateBackupTests.stored(old) == (5, body))
      #expect(try Self.read(old) { try String.fetchAll($0, sql: sql) } == schema)
      #expect(try Self.read(old) { try ArktDatabase.migrator.completedMigrations($0) }.last == last)
      #expect(try !Self.holdsSecret(old))
    }
  }

  /// Arkt never writes a backup without user data, and at launch it would come before an older one with tabs.
  @Test func aBackupWithNothingButEntriesIsRemoved() async throws {
    try await withTemporaryDirectory { directory in
      let world = try await World(directory)
      defer { try? world.database.close() }
      let others = try world.backups()
      _ = try await SidebarStore(database: world.database).save(Sidebar(), at: Self.at(10))
      let empty = try await ArktLaunchTests.backup(world.database, world.location, at: 10)
      try await world.archive.removeAll()
      #expect(try world.backups() == others)
      #expect(!FileManager.default.fileExists(atPath: empty.path))
    }
  }

  /// Tabs that were archived while the backup's sidebar still had them (#213) must not come back with the entries gone.
  @Test func aTabArchivedBeforeTheSidebarSaveStaysAwayAfterARestore() async throws {
    try await withTemporaryDirectory { directory in
      let world = try await World(directory)
      var sidebar = TestSidebars.make("pending")
      let space = try #require(sidebar.spaceOrder.first)
      let tab = try sidebar.addTab(url: URL(string: "https://example.com/p")!, title: "P", in: .today(space))
      _ = try await SidebarStore(database: world.database).save(sidebar, at: Self.at(9))
      let item = try Archiver.archive(tab, from: &sidebar, reason: .manual, at: Self.at(9))
      _ = try await world.archive.add([item], onConflict: .replace)
      _ = try await ArktLaunchTests.backup(world.database, world.location, at: 10)
      try await world.archive.removeAll()
      try world.database.close()
      try FileManager.default.removeItem(at: world.location.databaseURL)
      let state = try await ArktLaunch.openAndLoad(world.location, now: Self.at(20))
      defer { try? state.database.close() }
      #expect(state.sidebar == sidebar)
      #expect(try await ArchiveStore(database: state.database).count() == 0)
    }
  }

  // MARK: - Stops and failures

  /// What a kill leaves: the folder as it is at every step of the clear, launched again with and without its live file.
  @Test func aStopAtAnyStepLeavesEveryRestorePointUsable() async throws {
    try await withTemporaryDirectory { directory in
      let live = directory.appendingPathComponent("live", isDirectory: true)
      try FileManager.default.createDirectory(at: live, withIntermediateDirectories: true)
      let world = try await World(live)
      let before = try world.backups().map(Self.point)
      let names = try world.backups().map(\.lastPathComponent)
      let stored = try PreUpdateBackupTests.stored(world.backups()[0])
      let newest = try SidebarStorageFormat.decode(try #require(stored.body))
      let stops = Mutex<[(step: Backups.ClearStep, folder: URL)]>([])
      try await world.archive.removeAll { step in
        try stops.withLock { stops in
          let folder = directory.appendingPathComponent("stop\(stops.count)", isDirectory: true)
          try FileManager.default.copyItem(at: world.location.directory, to: folder)
          stops.append((step, folder))
        }
      }
      try world.database.close()
      let seen = stops.withLock { $0 }
      let ofOneBackup: [Backups.ClearStep] = [.copied, .cleaned, .replaced]
      #expect(seen.map(\.step) == (0..<4).flatMap { _ in ofOneBackup } + [.beforeLive, .beforeVacuum])
      for (index, stop) in seen.enumerated() {
        let location = DatabaseLocation(directory: stop.folder)
        let backups = try Backups.list(in: location.backupsDirectory)
          + Backups.list(in: location.preUpdateBackupsDirectory)
        #expect(backups.map(\.lastPathComponent) == names)
        #expect(try backups.map(Self.point) == before)
        let done = (index + 1) / 3
        #expect(try backups.map { try Self.entries($0) == 0 } == (0..<4).map { $0 < done }, "stop \(index)")
        let left = stop.step == .beforeVacuum ? 0 : 121

        let opened = try await ArktLaunch.openAndLoad(location, now: Self.at(20))
        #expect(opened.outcome == .opened)
        #expect(try await ArchiveStore(database: opened.database).count() == left, "the user can clear again")
        try opened.database.close()
        #expect(try !Self.names(location.backupsDirectory).contains { $0.hasPrefix(".") })
        #expect(try !Self.names(location.preUpdateBackupsDirectory).contains { $0.hasPrefix(".") })

        try FileManager.default.removeItem(at: location.databaseURL)
        let restored = try await ArktLaunch.openAndLoad(location, now: Self.at(21))
        #expect(restored.outcome == .restoredFromBackup(fileName: names[0], quarantinedAs: nil))
        #expect(restored.sidebar == newest)
        try restored.database.close()
      }
    }
  }

  /// A step that fails, as on a full disk: the Archive stays, no backup is lost, and the next clear finishes.
  @Test(arguments: [Backups.ClearStep.copied, .cleaned, .replaced, .beforeLive], [1, 4])
  func aFailedStepClearsNothingAndCanBeRepeated(_ step: Backups.ClearStep, _ occurrence: Int) async throws {
    try await withTemporaryDirectory { directory in
      let world = try await World(directory)
      defer { try? world.database.close() }
      let backups = try world.backups()
      let before = try backups.map(Self.point)
      let failsAt = step == .beforeLive ? 1 : occurrence
      let count = Mutex(0)
      await #expect(throws: DatabaseError.self) {
        try await world.archive.removeAll { reached in
          guard reached == step, count.withLock({ $0 += 1; return $0 }) == failsAt else { return }
          throw DatabaseError(resultCode: .SQLITE_FULL)
        }
      }
      #expect(try await world.archive.count() == 121)
      #expect(try world.backups() == backups)
      #expect(try backups.map(Self.point) == before)
      #expect(try Self.names(world.location.preUpdateBackupsDirectory).count == 1, "no temp file")
      #expect(try Self.names(world.location.backupsDirectory).count == 4, "no temp file")

      try await world.archive.removeAll()
      #expect(try await world.archive.count() == 0)
      #expect(try world.backups().allSatisfy { try Self.entries($0) == 0 })
    }
  }

  /// No permission is no damage: the backup stays, the copy from before an update too, and nothing is cleared.
  @Test(arguments: [false, true])
  func aFileThatMayNotBeReadStaysAndStopsTheClear(preUpdate: Bool) async throws {
    try await withTemporaryDirectory { directory in
      let world = try await World(directory)
      defer { try? world.database.close() }
      let locked = try #require(preUpdate ? world.backups().last : world.backups().first)
      let bytes = try Data(contentsOf: locked)
      try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
      await #expect(throws: (any Error).self) { try await world.archive.removeAll() }
      #expect(try await world.archive.count() == 121)
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: locked.path)
      #expect(try Data(contentsOf: locked) == bytes)
    }
  }

  // MARK: - Files that are not cleaned

  /// A damaged backup does not stop the clear and stays as it is, in the rotation and from before an update. It goes at
  /// its normal time.
  @Test(arguments: ["garbage", "checksum", "page", "write version", "read version"])
  func aDamagedFileDoesNotStopTheClear(_ damage: String) async throws {
    try await withTemporaryDirectory { directory in
      let world = try await World(directory)
      defer { try? world.database.close() }
      let backups = try world.backups()
      for backup in [backups[1], backups[3]] {
        switch damage {
        case "garbage": try Data("not a database".utf8).write(to: backup)
        case "write version": try corrupt(backup, at: 18, with: [0xFF])
        case "read version": try corrupt(backup, at: 19, with: [0xFF])
        case "checksum":
          let queue = try DatabaseQueue(path: backup.path)
          try await queue.write { try $0.execute(sql: "UPDATE sidebar_snapshot SET body = x'00'") }
          try queue.close()
        default:
          let (root, size) = try Self.read(backup) { db in
            (try #require(try Int.fetchOne(db, sql: "SELECT rootpage FROM sqlite_master WHERE name = 'archived_item'")),
             try #require(try Int.fetchOne(db, sql: "PRAGMA page_size")))
          }
          try corrupt(backup, at: UInt64((root - 1) * size), with: [0xFF, 0xFF, 0xFF, 0xFF])
        }
      }
      let bytes = try [backups[1], backups[3]].map { try Data(contentsOf: $0) }
      try await world.archive.removeAll()
      #expect(try await world.archive.count() == 0)
      #expect(try world.backups() == backups)
      #expect(try [backups[1], backups[3]].map { try Data(contentsOf: $0) } == bytes)
      #expect(try Self.entries(backups[0]) == 0)
      #expect(try Self.entries(backups[2]) == 0)

      _ = try await ArktLaunchTests.backup(world.database, world.location, at: 29 * 86_400)
      #expect(FileManager.default.fileExists(atPath: backups[3].path))
      _ = try await ArktLaunchTests.backup(world.database, world.location, at: 31 * 86_400)
      #expect(!FileManager.default.fileExists(atPath: backups[3].path), "30 days after it was made")
    }
  }

  @Test func filesFromANewerBuildAndFilesSetAsideStayByteForByte() async throws {
    try await withTemporaryDirectory { directory in
      let world = try await World(directory)
      defer { try? world.database.close() }
      let backups = try world.backups()
      try markAsMigratedByANewerBuild(backups[1])
      try markAsMigratedByANewerBuild(backups[3])
      let unusable = Backups.unusableDirectory(in: world.location.backupsDirectory)
      try FileManager.default.createDirectory(at: unusable, withIntermediateDirectories: true)
      let setAside = unusable.appendingPathComponent(backups[0].lastPathComponent)
      let quarantined = directory.appendingPathComponent("Arkt.sqlite.corrupt-20260101T000000000Z")
      for copy in [setAside, quarantined] { try FileManager.default.copyItem(at: backups[0], to: copy) }
      let untouched = [backups[1], backups[3], setAside, quarantined]
      let bytes = try untouched.map { try Data(contentsOf: $0) }
      try await world.archive.removeAll()
      #expect(try untouched.map { try Data(contentsOf: $0) } == bytes)
      #expect(try await world.archive.count() == 0)
      #expect(try Self.entries(backups[0]) == 0)
    }
  }

  /// A sidebar this build cannot read, but whose checksum is intact, counts as user data: the backup stays with it.
  @Test(arguments: [5, 999])
  func aBackupWhoseSidebarCannotBeReadStays(formatVersion: Int) async throws {
    try await withTemporaryDirectory { directory in
      let world = try await World(directory)
      defer { try? world.database.close() }
      let backup = try world.backups()[0]
      let body = Data(#"{"favorites":[],"spaces":7}"#.utf8)
      let queue = try DatabaseQueue(path: backup.path)
      try await queue.write { db in
        try PreUpdateBackupTests.storeV5(body, in: db)
        try db.execute(sql: "UPDATE sidebar_snapshot SET format_version = ?", arguments: [formatVersion])
      }
      try queue.close()
      try await world.archive.removeAll()
      #expect(try world.backups().contains(backup))
      #expect(try PreUpdateBackupTests.stored(backup) == (formatVersion, body))
      #expect(try Self.entries(backup) == 0)
    }
  }

  /// A cleaned copy that lost anything but the entries never takes the place of the backup.
  @Test func aCopyThatDiffersIsNotUsed() async throws {
    try await withTemporaryDirectory { directory in
      let world = try await World(directory)
      defer { try? world.database.close() }
      let backups = try world.backups()
      let bytes = try backups.map { try Data(contentsOf: $0) }
      let temp = world.location.backupsDirectory
        .appendingPathComponent(".\(backups[0].lastPathComponent).tmp", isDirectory: false)
      await #expect(throws: Backups.ClearError.copyDiffers) {
        try await world.archive.removeAll { step in
          guard step == .copied else { return }
          let other = try DatabaseQueue(path: temp.path)
          try other.write { try $0.execute(sql: "DELETE FROM sidebar_snapshot") }
          try other.close()
        }
      }
      #expect(try backups.map { try Data(contentsOf: $0) } == bytes)
      #expect(try await world.archive.count() == 121)
      #expect(!FileManager.default.fileExists(atPath: temp.path))
    }
  }

  /// The disk fails at one read of a backup, at every read of the whole clear in turn, and either works again after it
  /// or not. SQLite often calls that corruption. The clear stops with every backup and the Archive as they were, or it
  /// got over the failure, and then the backup is cleaned.
  @Test(arguments: [false, true], [false, true])
  func aFailedReadNeverCostsABackup(preUpdate: Bool, recovers: Bool) async throws {
    try await withTemporaryDirectory { directory in
      let world = try await World(directory)
      defer { try? world.database.close() }
      let backups = try world.backups()
      let points = try backups.map(Self.point)
      let backup = preUpdate ? backups[3] : backups[0]
      let bytes = try Data(contentsOf: backup)
      let failed = Mutex<[Int64]>([])
      var stops = 0
      for number in 0... {
        failed.withLock { $0 = [] }
        let outcome = await FailingReads.of(backup, when: { read, offset in
          guard recovers ? read == number : read >= number else { return false }
          failed.withLock { $0.append(offset) }
          return true
        }) { await Result { try await world.archive.removeAll() } }
        #expect(try world.backups() == backups, "read \(number)")
        #expect(try backups.map(Self.point) == points, "read \(number)")
        #expect(try !Self.names(backup.deletingLastPathComponent()).contains { $0.hasPrefix(".") }, "no temp file")
        if number == 0 { #expect(failed.withLock { $0.first } == 0, "the first page") }
        switch outcome {
        case .failure:
          stops += 1
          #expect(try Data(contentsOf: backup) == bytes, "read \(number)")
          #expect(try await world.archive.count() > 0, "read \(number)")
        case .success:
          #expect(try Self.entries(backup) == 0, "read \(number)")
          #expect(try await world.archive.count() == 0, "read \(number)")
          guard failed.withLock({ !$0.isEmpty }) else {
            #expect(stops > 20, "the failures reached the check and the copy")
            return
          }
          try bytes.write(to: backup)
          _ = try await world.archive.add([Self.entry(1)], onConflict: .replace)
        }
      }
    }
  }

  /// Every file Arkt makes has the rollback journal in its header; `Backups.isDamaged` reads the bytes in memory, where
  /// SQLite has no WAL mode.
  @Test func noFileIsInWALMode() async throws {
    try await withTemporaryDirectory { directory in
      let world = try await World(directory)
      defer { try? world.database.close() }
      let files = try world.backups() + [world.location.databaseURL]
      for file in files { #expect(try Data(contentsOf: file)[18...19] == Data([1, 1])) }
      try await world.archive.removeAll()
      for file in files { #expect(try Data(contentsOf: file)[18...19] == Data([1, 1])) }

      let backup = files[0]
      let queue = try DatabaseQueue(path: backup.path)
      try await queue.writeWithoutTransaction { try $0.execute(sql: "PRAGMA journal_mode = WAL") }
      try queue.close()
      #expect(try Data(contentsOf: backup)[18...19] == Data([2, 2]))
      #expect(try !Backups.isDamaged(backup))
      try corrupt(backup, at: 4096, with: Array(repeating: 0xFF, count: 200))
      #expect(try Backups.isDamaged(backup))
    }
  }

  /// Only these results of SQLite are damage, with their extended codes; everything else keeps the file.
  @Test func onlyCorruptResultsAreDamage() {
    let damage: [ResultCode] = [.SQLITE_CORRUPT, .SQLITE_CORRUPT_INDEX, .SQLITE_NOTADB]
    let outside: [ResultCode] = [
      .SQLITE_IOERR, .SQLITE_IOERR_READ, .SQLITE_IOERR_SHORT_READ, .SQLITE_FULL, .SQLITE_CANTOPEN, .SQLITE_PERM,
      .SQLITE_BUSY, .SQLITE_LOCKED, .SQLITE_NOMEM, .SQLITE_READONLY, .SQLITE_AUTH, .SQLITE_ERROR,
    ]
    #expect(damage.allSatisfy { ArktLaunch.isCorruption(DatabaseError(resultCode: $0)) })
    #expect(!outside.contains { ArktLaunch.isCorruption(DatabaseError(resultCode: $0)) })
    #expect(!ArktLaunch.isCorruption(CocoaError(.fileReadUnknown)))
  }

  // MARK: - The live file

  /// Entries removed one by one before the clear stay readable in free pages, and the next backup would copy them.
  @Test func entriesRemovedBeforeTheClearLeaveTheLiveFileToo() async throws {
    try await withTemporaryDirectory { directory in
      let world = try await World(directory)
      defer { try? world.database.close() }
      _ = try await world.archive.add((0..<2000).map { Self.entry(1000 + $0) }, onConflict: .replace)
      try await world.database.writer.write {
        try $0.execute(sql: "DELETE FROM archived_item WHERE archived_at > 1200")
      }
      try #require(try Self.holdsSecret(world.location.databaseURL))
      try await world.archive.removeAll()
      #expect(try !Self.holdsSecret(world.location.databaseURL))
      let next = try await ArktLaunchTests.backup(world.database, world.location, at: 10)
      #expect(try !Self.holdsSecret(next))
      let steps = Mutex<[Backups.ClearStep]>([])
      try await world.archive.removeAll { step in steps.withLock { $0.append(step) } }
      #expect(steps.withLock { $0 } == [.beforeLive, .beforeVacuum], "nothing left to rewrite")
    }
  }

  @Test func aFailedVacuumDoesNotFailTheClear() async throws {
    try await withTemporaryDirectory { directory in
      let world = try await World(directory)
      defer { try? world.database.close() }
      try await world.archive.removeAll { step in
        if step == .beforeVacuum { throw DatabaseError(resultCode: .SQLITE_FULL) }
      }
      #expect(try await world.archive.count() == 0)
      #expect(try !Self.holdsSecret(world.location.databaseURL))
    }
  }

  // MARK: - Saves meanwhile

  /// A save at any step of the clear, also the last one of a quit, needs the database but never the backup lock: the
  /// clear holds the lock here until the save has returned.
  @Test func aSaveDoesNotWaitForTheClear() async throws {
    try await withTemporaryDirectory { directory in
      let world = try await World(directory)
      defer { try? world.database.close() }
      let store = SidebarStore(database: world.database)
      let queue = OwnQueue()
      let sidebars = (0..<14).map { TestSidebars.make("save \($0)") }
      try await world.archive.removeAll { _ in
        let sidebar = sidebars[queue.saved.withLock { $0 }]
        let done = DispatchSemaphore(value: 0)
        Task.detached(executorPreference: queue) {
          if case .written? = try? await store.save(sidebar, at: Self.at(5)) { queue.saved.withLock { $0 += 1 } }
          done.signal()
        }
        try #require(done.wait(timeout: .now() + 60) == .success, "the save waits for the clear")
      }
      #expect(queue.saved.withLock { $0 } == 14, "at every step")
      #expect(try await store.load() == sidebars[13])
      #expect(try await world.archive.count() == 0)
    }
  }

  /// Not the shared pool: the tests beside this one can block all of its threads on the backup lock.
  private final class OwnQueue: TaskExecutor {
    private let queue = DispatchQueue(label: "save during a clear")
    let saved = Mutex(0)  // here, as Swift 6.3 takes no local Mutex in a detached task
    func enqueue(_ job: consuming ExecutorJob) {
      let job = UnownedJob(job)
      queue.async { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
    }
  }

  /// Saves that arrive during the delete and the vacuum wait their turn on the one database queue.
  @Test func savesDuringClearsAllSucceed() async throws {
    try await withTemporaryDirectory { directory in
      let world = try await World(directory)
      defer { try? world.database.close() }
      let store = SidebarStore(database: world.database)
      let clears = Task {
        for _ in 0..<20 {
          _ = try await world.archive.add((0..<50).map(Self.entry), onConflict: .replace)
          try await world.archive.removeAll()
        }
      }
      for index in 0..<100 {
        let sidebar = TestSidebars.make("save \(index)")
        #expect(try await store.save(sidebar, at: Self.at(Double(index))) == .written)
        #expect(try await store.load() == sidebar)
      }
      try await clears.value
      #expect(try await world.archive.count() == 0)
    }
  }
}

extension Result where Failure == any Error {
  fileprivate init(_ body: () async throws -> Success) async {
    do { self = .success(try await body()) } catch { self = .failure(error) }
  }
}
