import Archive
import Foundation
import GRDB
import Testing
@testable import Persistence
import SidebarModel

/// The copy made before a newer format can be written (#1073), and the rules that keep good copies in the rotation.
struct PreUpdateBackupTests {
  static let day: Double = 24 * 60 * 60
  static func at(_ seconds: Double) -> Date { ArktLaunchTests.at(seconds) }

  static func frozenV5() throws -> Data {
    let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("SidebarModelTests/Fixtures/sidebar-v5.json")
    return try Data(contentsOf: fixture)
  }

  /// A database as the release with sidebar format 5 left it: the current schema and the frozen document.
  static func seedV5(_ url: URL) throws {
    let body = try frozenV5()
    let queue = try DatabaseQueue(path: url.path)
    defer { try? queue.close() }
    try ArktDatabase.migrator.migrate(queue)
    try queue.write { try storeV5(body, in: $0) }
  }

  static func storeV5(_ body: Data, in db: Database) throws {
    try db.execute(sql: "DELETE FROM sidebar_snapshot")
    try db.execute(
      sql: "INSERT INTO sidebar_snapshot (id, format_version, saved_at, sha256, body) VALUES (1, 5, 0, ?, ?)",
      arguments: [SidebarStore.sha256(body), body])
  }

  /// A format 5 database with one Space `title` and nothing in it.
  static func putV5(title: String, at url: URL) throws {
    try seedV5(url)
    var sidebar = Sidebar()
    sidebar.addSpace(title: title)
    let current = String(decoding: try SidebarStorageFormat.encode(sidebar), as: UTF8.self)
    let body = Data(current.replacing("\"version\":\(SidebarStorageFormat.currentVersion)", with: "\"version\":5").utf8)
    let queue = try DatabaseQueue(path: url.path)
    defer { try? queue.close() }
    try queue.write { try storeV5(body, in: $0) }
  }

  /// A format 5 database whose sidebar has a valid checksum but that this build cannot decode.
  static func putUndecodable(at url: URL) throws {
    try seedV5(url)
    let queue = try DatabaseQueue(path: url.path)
    defer { try? queue.close() }
    try queue.write { try storeV5(Data(#"{"favorites":[],"spaces":[{"bad":1}],"version":5}"#.utf8), in: $0) }
  }

  /// Format version and body as stored in the file at `url`, read without migrating it.
  static func stored(_ url: URL) throws -> (version: Int?, body: Data?) {
    var configuration = Configuration()
    configuration.readonly = true
    let queue = try DatabaseQueue(path: url.path, configuration: configuration)
    defer { try? queue.close() }
    let row = try queue.read { try SidebarStore.fetchStored($0) }
    return (row?.formatVersion, row?.body)
  }

  static func preUpdate(_ location: DatabaseLocation) throws -> [URL] {
    try Backups.list(in: location.preUpdateBackupsDirectory)
  }

  static func archivedTab() -> ArchivedItem {
    ArchivedItem(
      reason: .manual, archivedAt: at(0), source: .unknown,
      snapshot: NodeSnapshot(
        kind: .tab(TabItem(url: URL(string: "https://example.com/archived")!, title: "Archived")), createdAt: at(0)))
  }

  /// Closes `state` and damages a page of a table only `quick_check` reads.
  static func damageAnUnreadPage(_ state: LaunchState, _ location: DatabaseLocation) throws {
    let (count, size) = try state.database.writer.write { db in
      try db.execute(sql: "CREATE TABLE filler (x TEXT)")
      for index in 0..<200 {
        try db.execute(
          sql: "INSERT INTO filler (x) VALUES (?)", arguments: [String(repeating: "x", count: 500) + "\(index)"])
      }
      return (try Int.fetchOne(db, sql: "PRAGMA page_count") ?? 0, try Int.fetchOne(db, sql: "PRAGMA page_size") ?? 0)
    }
    try state.database.close()
    try corrupt(location.databaseURL, at: UInt64((count - 1) * size + 3), with: [0xFF, 0xFF])
  }

  // MARK: - Before an update

  @Test func anOlderSidebarFormatIsCopiedBeforeLaunchReturnsAndOutlivesTheRotation() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      try Self.seedV5(location.databaseURL)
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(0))
      defer { try? state.database.close() }
      #expect(state.outcome == .opened)

      // Nothing can save before `openAndLoad` returns, and the copy is complete by then.
      let copy = try #require(try Self.preUpdate(location).first)
      let body = try Self.frozenV5()
      #expect(try Self.stored(copy) == (5, body))

      let store = SidebarStore(database: state.database)
      for second in 1...7 {
        _ = try await store.save(TestSidebars.make("\(second)"), at: Self.at(Double(second)))
        _ = try await ArktLaunchTests.backup(state.database, location, at: Double(second))
      }
      #expect(try Self.stored(location.databaseURL).version == SidebarStorageFormat.currentVersion)
      #expect(try Backups.list(in: location.backupsDirectory).count == DatabaseLocation.backupsKept)
      #expect(try Self.preUpdate(location) == [copy])
      #expect(try Self.stored(copy) == (5, body))
    }
  }

  @Test func theCurrentFormatIsNotCopied() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let first = try await ArktLaunch.openAndLoad(location, now: Self.at(0))
      _ = try await SidebarStore(database: first.database).save(TestSidebars.make("a"), at: Self.at(1))
      try first.database.close()
      let second = try await ArktLaunch.openAndLoad(location, now: Self.at(2))
      defer { try? second.database.close() }
      #expect(!FileManager.default.fileExists(atPath: location.preUpdateBackupsDirectory.path))
    }
  }

  @Test func aPendingSchemaMigrationIsCopiedOutsideTheRotation() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      do {
        let queue = try DatabaseQueue(path: location.databaseURL.path)
        defer { try? queue.close() }
        try ArktDatabase.migrator.migrate(queue, upTo: "v3-settings")
        let body = try SidebarStorageFormat.encode(TestSidebars.make("v3"))
        try await queue.write { db in
          try db.execute(
            sql: "INSERT INTO sidebar_snapshot (id, format_version, saved_at, sha256, body) VALUES (1, ?, 0, ?, ?)",
            arguments: [SidebarStorageFormat.currentVersion, SidebarStore.sha256(body), body])
        }
      }
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(0))
      defer { try? state.database.close() }
      let copy = try #require(try Self.preUpdate(location).first)
      let copied = try DatabaseQueue(path: copy.path)
      defer { try? copied.close() }
      #expect(try await copied.read { try ArktDatabase.migrator.completedMigrations($0) }.last == "v3-settings")
      #expect(try Backups.list(in: location.backupsDirectory).isEmpty)
    }
  }

  @Test func launchesWithoutASaveMakeOneCopy() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      try Self.seedV5(location.databaseURL)
      for second in 0..<4 {
        try await ArktLaunch.openAndLoad(location, now: Self.at(Double(second))).database.close()
      }
      #expect(try Self.preUpdate(location).map(\.lastPathComponent) == [Backups.fileName(for: Self.at(0))])
    }
  }

  @Test func theNewestTwoCopiesAreKept() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      for second in 0..<3 {  // each time as if an older Arkt had saved another sidebar
        try? FileManager.default.removeItem(at: location.databaseURL)
        try Self.putV5(title: "\(second)", at: location.databaseURL)
        try await ArktLaunch.openAndLoad(location, now: Self.at(Double(second))).database.close()
      }
      #expect(
        try Self.preUpdate(location).map(\.lastPathComponent)
          == [Backups.fileName(for: Self.at(2)), Backups.fileName(for: Self.at(1))])
    }
  }

  /// Until the first save, launches after a schema migration find the old sidebar format in a migrated file. Their
  /// other changes must not push out the copy from before the migration.
  @Test func launchesBeforeTheFirstSaveKeepTheCopyFromBeforeTheMigration() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let body = try Self.frozenV5()
      do {
        let queue = try DatabaseQueue(path: location.databaseURL.path)
        defer { try? queue.close() }
        try ArktDatabase.migrator.migrate(queue, upTo: "v3-settings")
        try await queue.write { try Self.storeV5(body, in: $0) }
      }
      for second in 0..<4 {
        let state = try await ArktLaunch.openAndLoad(location, now: Self.at(Double(second)))
        _ = try await ArchiveStore(database: state.database).add([Self.archivedTab()], onConflict: .keepExisting)
        try state.database.close()
      }
      let copy = try #require(try Self.preUpdate(location).last)
      let copied = try DatabaseQueue(path: copy.path)
      defer { try? copied.close() }
      #expect(try await copied.read { try ArktDatabase.migrator.completedMigrations($0) }.last == "v3-settings")
      #expect(try Self.preUpdate(location).count == 1)
    }
  }

  @Test func anExpiredCopyDoesNotStandInForANewOne() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      try Self.seedV5(location.databaseURL)
      try await ArktLaunch.openAndLoad(location, now: Self.at(0)).database.close()
      try await ArktLaunch.openAndLoad(location, now: Self.at(31 * Self.day)).database.close()
      #expect(try Self.preUpdate(location).map(\.lastPathComponent) == [Backups.fileName(for: Self.at(31 * Self.day))])
    }
  }

  @Test func aLeftoverTempFileIsRemovedAtLaunch() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let folder = location.preUpdateBackupsDirectory
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try Data("x".utf8).write(to: folder.appendingPathComponent(".Arkt-20260101T000000000Z.sqlite.tmp"))
      try await ArktLaunch.openAndLoad(location, now: Self.at(0)).database.close()
      #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }
  }

  @Test func aFailedCopyDoesNotStopTheLaunch() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      try Self.seedV5(location.databaseURL)
      try FileManager.default.createDirectory(at: location.backupsDirectory, withIntermediateDirectories: true)
      try Data("in the way".utf8).write(to: location.preUpdateBackupsDirectory)
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(0))
      defer { try? state.database.close() }
      #expect(state.outcome == .opened)
      #expect(state.sidebar?.nodes.isEmpty == false)
    }
  }

  @Test func aDamagedSidebarIsNotCopiedOverAGoodCopy() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      try Self.seedV5(location.databaseURL)
      try await ArktLaunch.openAndLoad(location, now: Self.at(0)).database.close()
      let good = try Self.preUpdate(location)
      let queue = try DatabaseQueue(path: location.databaseURL.path)
      try await queue.write { try $0.execute(sql: "UPDATE sidebar_snapshot SET body = ?", arguments: [Data("bad".utf8)]) }
      try queue.close()
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(1))
      defer { try? state.database.close() }
      #expect(state.outcome == .restoredFromBackup(
        fileName: Backups.fileName(for: Self.at(0)), quarantinedAs: "Arkt.sqlite.corrupt-\(Backups.stamp(Self.at(1)))"))
      #expect(try Self.preUpdate(location) == good)
    }
  }

  /// A bad migration spoils the live file in place, so the copy is the only good data left: a later build with the
  /// migration put right restores it.
  @Test func aBadMigrationLeavesTheCopyForALaterBuild() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      try Self.seedV5(location.databaseURL)
      var bad = ArktDatabase.migrator
      bad.registerMigration("v5-test") { try $0.execute(sql: "UPDATE sidebar_snapshot SET body = x'00'") }
      var fixed = ArktDatabase.migrator
      fixed.registerMigration("v5-test") { try $0.execute(sql: "CREATE TABLE marker (id INTEGER PRIMARY KEY) STRICT") }

      let rejected = try await ArktLaunch.openAndLoad(location, now: Self.at(0), migrator: bad)
      try rejected.database.close()
      guard case .recreatedEmpty = rejected.outcome else {
        Issue.record("unexpected outcome \(rejected.outcome)")
        return
      }
      let copy = try #require(try Backups.list(in: location.keptBackupsDirectory).first)
      let body = try Self.frozenV5()
      #expect(try Self.stored(copy) == (5, body))

      try FileManager.default.removeItem(at: location.databaseURL)
      let restored = try await ArktLaunch.openAndLoad(location, now: Self.at(1), migrator: fixed)
      defer { try? restored.database.close() }
      #expect(restored.outcome == .restoredFromBackup(fileName: copy.lastPathComponent, quarantinedAs: nil))
      #expect(try restored.sidebar == SidebarStorageFormat.decode(body))
    }
  }

  /// Content that cannot be read for another reason than damage to the sidebar is a failed copy: the launch goes on,
  /// and the older copies stay.
  @Test func aFailedReadRemovesNoExpiredCopy() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      try Self.seedV5(location.databaseURL)
      let first = try await ArktLaunch.openAndLoad(location, now: Self.at(0))
      try await first.database.writer.write {  // passes `quick_check`, but the archive cannot be read
        try $0.execute(sql: "DROP TABLE archived_item; CREATE TABLE archived_item (other TEXT)")
      }
      #expect(throws: DatabaseError.self) { try Backups.Content(of: first.database.writer) }
      try first.database.close()
      let expired = try Self.preUpdate(location)
      #expect(expired.count == 1)
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(31 * Self.day))
      defer { try? state.database.close() }
      #expect(state.outcome == .opened)
      #expect(try Self.preUpdate(location) == expired)
    }
  }

  @Test func aRestoredBackupInAnOlderFormatIsCopiedToo() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      try FileManager.default.createDirectory(at: location.backupsDirectory, withIntermediateDirectories: true)
      try Self.seedV5(location.backupsDirectory.appendingPathComponent(Backups.fileName(for: Self.at(0))))
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(1))
      defer { try? state.database.close() }
      let copy = try #require(try Self.preUpdate(location).first)
      #expect(try Self.stored(copy).version == 5)
    }
  }

  // MARK: - Restore order

  /// A backup file holding the frozen document, or a current one named `title`.
  private static func put(_ title: String?, in directory: URL, at seconds: Double) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent(Backups.fileName(for: at(seconds)))
    try seedV5(url)
    guard let title else { return }
    let body = try SidebarStorageFormat.encode(TestSidebars.make(title))
    let queue = try DatabaseQueue(path: url.path)
    defer { try? queue.close() }
    try queue.write { db in
      try db.execute(
        sql: "UPDATE sidebar_snapshot SET format_version = ?, sha256 = ?, body = ?",
        arguments: [SidebarStorageFormat.currentVersion, SidebarStore.sha256(body), body])
    }
  }

  @Test(arguments: [(rolling: 2.0, preUpdate: 1.0), (rolling: 1.0, preUpdate: 2.0)])
  func theNewestCopyIsRestoredWhereverItIs(rolling: Double, preUpdate: Double) async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      try Self.put("rolling", in: location.backupsDirectory, at: rolling)
      try Self.put(nil, in: location.preUpdateBackupsDirectory, at: preUpdate)
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(3))
      defer { try? state.database.close() }
      #expect(state.outcome == .restoredFromBackup(fileName: Backups.fileName(for: Self.at(2)), quarantinedAs: nil))
      let frozen = try SidebarStorageFormat.decode(try Self.frozenV5())
      #expect((state.sidebar == frozen) == (preUpdate > rolling))
    }
  }

  @Test func anUnusablePreUpdateCopyStaysWhereItExpires() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      try Self.put("rolling", in: location.backupsDirectory, at: 1)
      let bad = location.preUpdateBackupsDirectory.appendingPathComponent(Backups.fileName(for: Self.at(2)))
      try FileManager.default.createDirectory(at: location.preUpdateBackupsDirectory, withIntermediateDirectories: true)
      try Data("not sqlite".utf8).write(to: bad)
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(3))
      defer { try? state.database.close() }
      #expect(state.outcome == .restoredFromBackup(fileName: Backups.fileName(for: Self.at(1)), quarantinedAs: nil))
      #expect(try Self.preUpdate(location) == [bad])
    }
  }

  /// A pre-update folder or copy that cannot be read does not stand in the way of a good rolling backup.
  @Test(arguments: [true, false])
  func aBrokenPreUpdateFolderDoesNotBlockTheRestore(folderIsAFile: Bool) async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      try Self.put("rolling", in: location.backupsDirectory, at: 1)
      let folder = location.preUpdateBackupsDirectory
      let copy = folder.appendingPathComponent(Backups.fileName(for: Self.at(2)))
      if folderIsAFile {
        try Data("in the way".utf8).write(to: folder)
      } else {
        try Self.put(nil, in: folder, at: 2)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: copy.path)
      }
      try Data("not sqlite".utf8).write(to: location.databaseURL)
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(3))
      defer { try? state.database.close() }
      guard case .restoredFromBackup(let name, _) = state.outcome else {
        Issue.record("unexpected outcome \(state.outcome)")
        return
      }
      #expect(name == Backups.fileName(for: Self.at(1)))
    }
  }

  /// Restore attempts write, prune and expire nothing: the good copy is still there when its turn comes.
  @Test func undecodableBackupsDoNotPushOutTheGoodCopies() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let folder = location.preUpdateBackupsDirectory
      let now = 40 * Self.day
      try Self.put(nil, in: folder, at: 1)  // past its 30 days, and the only good one
      try Self.put("unused", in: folder, at: 0)
      for second in 2...4 {
        let url = location.backupsDirectory.appendingPathComponent(Backups.fileName(for: Self.at(Double(second))))
        try Self.putUndecodable(at: url)
      }
      try Self.putUndecodable(at: location.databaseURL)
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(now))
      defer { try? state.database.close() }
      guard case .restoredFromBackup(let name, _) = state.outcome else {
        Issue.record("unexpected outcome \(state.outcome)")
        return
      }
      #expect(name == Backups.fileName(for: Self.at(1)))
      // One fresh copy of what was restored; the one of what could not be read is kept apart (#1087). After damage the
      // start itself removes none (#126), so the expired ones go with the first backup.
      let copies = try Self.preUpdate(location)
      #expect(copies.map(\.lastPathComponent) == [now + 0.001, 1, 0].map { Backups.fileName(for: Self.at($0)) })
      _ = try await state.database.makeBackup(in: location, now: Self.at(now + 1))
      #expect(try Self.preUpdate(location) == [copies[0]])
      #expect(try Backups.list(in: location.keptBackupsDirectory).map(\.lastPathComponent)
        == [Backups.fileName(for: Self.at(now))])
      #expect(try Self.stored(try #require(copies.first)).body == Self.frozenV5())
    }
  }

  // MARK: - Removal

  @Test func copiesGoAfterThirtyDays() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      try Self.seedV5(location.databaseURL)
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(0))
      defer { try? state.database.close() }
      _ = try await SidebarStore(database: state.database).save(TestSidebars.make("new"), at: Self.at(1))
      _ = try await state.database.makeBackup(in: location, now: Self.at(30 * Self.day))
      #expect(try Self.preUpdate(location).count == 1)
      // The content is unchanged, so this writes no backup; the expired copy still goes.
      _ = try await state.database.makeBackup(in: location, now: Self.at(30 * Self.day + 1))
      #expect(try Self.preUpdate(location).isEmpty)
      #expect(try Backups.list(in: location.backupsDirectory).count == 1)
    }
  }

  @Test func clearArchiveKeepsTheCopies() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      try Self.seedV5(location.databaseURL)
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(0))
      defer { try? state.database.close() }
      let rolling = try await ArktLaunchTests.backup(state.database, location, at: 1)
      let copies = try Self.preUpdate(location)
      #expect(copies.count == 1)
      let archive = ArchiveStore(database: state.database)
      _ = try await archive.add([Self.archivedTab()], onConflict: .replace)
      try await archive.removeAll()
      #expect(try await archive.count() == 0)
      #expect(try Self.preUpdate(location) == copies)
      #expect(try Backups.list(in: location.backupsDirectory) == [rolling])
    }
  }

  @Test func clearArchiveClearsNothingWhenTheCopiesCannotBeCleaned() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      try Self.seedV5(location.databaseURL)
      let seeded = try ArktDatabase.open(at: location.databaseURL)
      _ = try await ArchiveStore(database: seeded).add([Self.archivedTab()], onConflict: .replace)
      try seeded.close()
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(0))
      defer { try? state.database.close() }
      let archive = ArchiveStore(database: state.database)
      let folder = location.preUpdateBackupsDirectory.path
      try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
      defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder) }
      await #expect(throws: (any Error).self) { try await archive.removeAll() }
      #expect(try await archive.count() == 1)
      #expect(try Self.preUpdate(location).count == 1)
    }
  }

  // MARK: - Rotation

  @Test func unchangedContentWritesNoBackup() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(0))
      defer { try? state.database.close() }
      _ = try await SidebarStore(database: state.database).save(TestSidebars.make("a"), at: Self.at(1))
      let first = try #require(try await state.database.makeBackup(in: location, now: Self.at(2)))
      #expect(try await state.database.makeBackup(in: location, now: Self.at(3)) == nil)
      #expect(try Backups.list(in: location.backupsDirectory) == [first])

      // An archived item and a setting are content too.
      _ = try await ArchiveStore(database: state.database).add([Self.archivedTab()], onConflict: .replace)
      #expect(try await state.database.makeBackup(in: location, now: Self.at(4)) != nil)
      _ = try await SettingsStore(database: state.database).resolveAutoArchiveStart(now: Self.at(5))
      #expect(try await state.database.makeBackup(in: location, now: Self.at(6)) != nil)
    }
  }

  /// Every quit stamps the visible tabs, so launches in a row differ in activity times only: the newest backup is
  /// replaced and the older ones keep their places.
  @Test func newActivityTimesReplaceTheNewestBackup() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(0))
      defer { try? state.database.close() }
      let store = SidebarStore(database: state.database)
      _ = try await store.save(TestSidebars.make("older"), at: Self.at(1))
      let older = try #require(try await state.database.makeBackup(in: location, now: Self.at(1)))
      var sidebar = TestSidebars.make("current")
      let tab = try #require(sidebar.nodes.keys.first)
      for second in 2...8 {
        try sidebar.updateTab(tab, lastActiveAt: Self.at(Double(second)))
        _ = try await store.save(sidebar, at: Self.at(Double(second)))
        let made = try #require(try await state.database.makeBackup(in: location, now: Self.at(Double(second))))
        #expect(try Backups.list(in: location.backupsDirectory) == [made, older])
        #expect(try Self.stored(made).body == SidebarStorageFormat.encode(sidebar))
      }
      try sidebar.updateTab(tab, title: "Renamed", lastActiveAt: Self.at(9))
      _ = try await store.save(sidebar, at: Self.at(9))
      _ = try await state.database.makeBackup(in: location, now: Self.at(9))
      #expect(try Backups.list(in: location.backupsDirectory).count == 3)
    }
  }

  /// Four real states and then five launches that only stamp a tab: the four older backups stay as they were.
  @Test func fiveLaunchesWithNewActivityTimesLeaveTheOlderBackupsAlone() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      var older: [URL: Data] = [:]
      var sidebar = TestSidebars.make("current")
      let tab = try #require(sidebar.nodes.keys.first)
      for launch in 1...9 {
        let now = Self.at(Double(launch) * Self.day)
        let state = try await ArktLaunch.openAndLoad(location, now: now)
        defer { try? state.database.close() }
        let store = SidebarStore(database: state.database)
        if launch <= 4 {
          _ = try await store.save(TestSidebars.make("state \(launch)"), at: now)
        } else {
          try sidebar.updateTab(tab, lastActiveAt: now)
          _ = try await store.save(sidebar, at: now)
        }
        let made = try #require(try await state.database.makeBackup(in: location, now: now))
        if launch <= 4 { older[made] = try Data(contentsOf: made) }
      }
      let kept = try Backups.list(in: location.backupsDirectory)
      #expect(kept.first?.lastPathComponent == Backups.fileName(for: Self.at(9 * Self.day)))
      #expect(Set(kept.dropFirst()) == Set(older.keys))
      for (url, bytes) in older { #expect(try Data(contentsOf: url) == bytes) }
    }
  }

  enum Change: CaseIterable { case title, order, setting, archive, unreadableNewest }

  /// New activity times together with any other change, or next to a newest backup that cannot be read, take a slot of
  /// their own.
  @Test(arguments: Change.allCases)
  func activityTimesWithAnythingElseKeepTheNewestBackup(change: Change) async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(0))
      defer { try? state.database.close() }
      let store = SidebarStore(database: state.database)
      var sidebar = Sidebar()
      let space = sidebar.addSpace(title: "Space")
      let url = try #require(URL(string: "https://example.com"))
      let first = try sidebar.addTab(url: url, title: "First", in: .today(space))
      _ = try sidebar.addTab(url: url, title: "Second", in: .today(space))
      _ = try await store.save(sidebar, at: Self.at(1))
      let newest = try #require(try await state.database.makeBackup(in: location, now: Self.at(1)))

      try sidebar.updateTab(first, lastActiveAt: Self.at(2))
      switch change {
      case .title: try sidebar.updateTab(first, title: "Renamed")
      case .order:
        let snapshot = try #require(sidebar.snapshot(of: first))
        let before = sidebar.children(of: .today(space))
        sidebar.remove(first)
        try sidebar.insert(snapshot, in: .today(space), at: before.first == first ? 1 : 0)
        #expect(sidebar.children(of: .today(space)) == before.reversed())
      case .setting: _ = try await SettingsStore(database: state.database).resolveAutoArchiveStart(now: Self.at(2))
      case .archive:
        _ = try await ArchiveStore(database: state.database).add([Self.archivedTab()], onConflict: .keepExisting)
      case .unreadableNewest: try Data("not sqlite".utf8).write(to: newest)
      }
      _ = try await store.save(sidebar, at: Self.at(2))
      let made = try #require(try await state.database.makeBackup(in: location, now: Self.at(2)))
      #expect(try Backups.list(in: location.backupsDirectory) == [made, newest])
    }
  }

  /// The backup to replace goes only after the new one is checked and in place.
  @Test func aFailedReplacementKeepsTheNewestBackup() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(0))
      let store = SidebarStore(database: state.database)
      var sidebar = TestSidebars.make("a")
      _ = try await store.save(sidebar, at: Self.at(1))
      let newest = try #require(try await state.database.makeBackup(in: location, now: Self.at(1)))
      try sidebar.updateTab(try #require(sidebar.nodes.keys.first), lastActiveAt: Self.at(2))
      _ = try await store.save(sidebar, at: Self.at(2))
      try Self.damageAnUnreadPage(state, location)
      let damaged = ArktDatabase(writer: try DatabaseQueue(path: location.databaseURL.path))
      defer { try? damaged.close() }
      await #expect(throws: ArktDatabaseError.integrityCheckFailed) {
        try await damaged.makeBackup(in: location, now: Self.at(3))
      }
      #expect(try Backups.list(in: location.backupsDirectory) == [newest])
    }
  }

  /// A save between the comparison and the copy: the finished copy decides, so the older state is not lost.
  @Test func aSaveDuringTheBackupKeepsTheNewestBackup() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let database = try ArktDatabase.inMemory()
      let store = SidebarStore(database: database)
      var sidebar = TestSidebars.make("a")
      _ = try await store.save(sidebar, at: Self.at(1))
      let newest = try #require(try await database.makeBackup(in: location, now: Self.at(1)))
      let tab = try #require(sidebar.nodes.keys.first)
      try sidebar.updateTab(tab, lastActiveAt: Self.at(2))
      _ = try await store.save(sidebar, at: Self.at(2))
      try sidebar.updateTab(tab, title: "Renamed")
      let body = try SidebarStorageFormat.encode(sidebar)
      let made = try Backups.write(from: database.writer, to: location.backupsDirectory, now: Self.at(3)) {
        try database.writer.write { db in
          try db.execute(
            sql: "UPDATE sidebar_snapshot SET sha256 = ?, body = ?", arguments: [SidebarStore.sha256(body), body])
        }
      }
      #expect(try Backups.list(in: location.backupsDirectory) == [try #require(made), newest])
    }
  }

  /// The newest backup equals the content where it is read but fails `quick_check` elsewhere: launch would refuse it.
  @Test func aDamagedNewestBackupDoesNotCountAsEqual() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(0))
      _ = try await SidebarStore(database: state.database).save(TestSidebars.make("a"), at: Self.at(1))
      try Self.damageAnUnreadPage(state, location)
      try FileManager.default.createDirectory(at: location.backupsDirectory, withIntermediateDirectories: true)
      let damaged = location.backupsDirectory.appendingPathComponent(Backups.fileName(for: Self.at(1)))
      try FileManager.default.copyItem(at: location.databaseURL, to: damaged)
      let good = try ArktDatabase.inMemory()
      let body = try #require(try Self.stored(damaged).body)
      try await good.writer.write { db in
        try db.execute(
          sql: "INSERT INTO sidebar_snapshot (id, format_version, saved_at, sha256, body) VALUES (1, ?, 0, ?, ?)",
          arguments: [SidebarStorageFormat.currentVersion, SidebarStore.sha256(body), body])
      }
      let made = try #require(try await good.makeBackup(in: location, now: Self.at(2)))
      #expect(try Backups.list(in: location.backupsDirectory) == [made, damaged])
    }
  }

  /// A name that fits the pattern but is no date (month 99) is no newest stamp to count up from.
  @Test func aNameThatIsNoDateDoesNotStopABackup() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      try FileManager.default.createDirectory(at: location.backupsDirectory, withIntermediateDirectories: true)
      let odd = location.backupsDirectory.appendingPathComponent("Arkt-20269999T000000000Z.sqlite")
      try Data("x".utf8).write(to: odd)
      let database = try ArktDatabase.inMemory()
      _ = try await SidebarStore(database: database).save(TestSidebars.make("a"), at: Self.at(1))
      let made = try #require(try await database.makeBackup(in: location, now: Self.at(2)))
      #expect(made.lastPathComponent == Backups.fileName(for: Self.at(2)))
    }
  }

  /// The clock was ahead when the earlier files were written: a new one still sorts as the newest of both folders.
  @Test func aNewBackupIsTheNewestAfterTheClockWasSetBack() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      for day in 100...104 { try Self.put("\(day)", in: location.backupsDirectory, at: Double(day) * Self.day) }
      for day in 105...106 {
        try Self.put("\(day)", in: location.preUpdateBackupsDirectory, at: Double(day) * Self.day)
      }
      try Self.seedV5(location.databaseURL)
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(0))
      let copy = try #require(try Self.preUpdate(location).first)
      #expect(try Self.stored(copy).version == 5)
      var sidebar = TestSidebars.make("saved")
      let store = SidebarStore(database: state.database)
      for second in 1...2 {  // the second one replaces the first
        try sidebar.updateTab(try #require(sidebar.nodes.keys.first), lastActiveAt: Self.at(Double(second)))
        _ = try await store.save(sidebar, at: Self.at(Double(second)))
        let made = try #require(try await state.database.makeBackup(in: location, now: Self.at(Double(second))))
        #expect(try Backups.list(in: location.backupsDirectory).first == made)
      }
      #expect(try Backups.list(in: location.backupsDirectory).count == DatabaseLocation.backupsKept)
      try state.database.close()
      try FileManager.default.removeItem(at: location.databaseURL)
      let restored = try await ArktLaunch.openAndLoad(location, now: Self.at(3))
      defer { try? restored.database.close() }
      #expect(restored.sidebar == sidebar)
    }
  }

  /// Launch would refuse such a backup as a whole, and `quick_check` does not see the damage.
  @Test func aSidebarThatFailsItsChecksumIsNotBackedUp() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let database = try ArktDatabase.inMemory()
      let store = SidebarStore(database: database)
      for second in 1...5 {
        _ = try await store.save(TestSidebars.make("\(second)"), at: Self.at(Double(second)))
        _ = try await ArktLaunchTests.backup(database, location, at: Double(second))
      }
      let kept = try Backups.list(in: location.backupsDirectory)
      try await database.writer.write {
        try $0.execute(sql: "UPDATE sidebar_snapshot SET body = ?", arguments: [Data("bad".utf8)])
      }
      await #expect(throws: SidebarStoreError.checksumMismatch) {
        try await database.makeBackup(in: location, now: Self.at(6))
      }
      let names = try FileManager.default.contentsOfDirectory(atPath: location.backupsDirectory.path)
      #expect(Set(names) == Set(kept.map(\.lastPathComponent)))  // all five, and no temp file

      _ = try await store.save(TestSidebars.make("repaired"), at: Self.at(7))
      let made = try #require(try await database.makeBackup(in: location, now: Self.at(7)))
      #expect(try Backups.list(in: location.backupsDirectory) == [made] + kept.prefix(4))
    }
  }

  /// A newer format is not damage: it is copied, as before.
  @Test func aNewerSidebarFormatIsStillBackedUp() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let database = try ArktDatabase.inMemory()
      _ = try await SidebarStore(database: database).save(TestSidebars.make("a"), at: Self.at(1))
      try await database.writer.write {
        try $0.execute(
          sql: "UPDATE sidebar_snapshot SET format_version = ?", arguments: [SidebarStorageFormat.currentVersion + 1])
      }
      #expect(try await database.makeBackup(in: location, now: Self.at(2)) != nil)
    }
  }

  /// A stored empty sidebar, in any shape, is nothing to back up; Favorites without a Space are.
  @Test(arguments: [
    (#"{"favorites":[],"spaces":[],"version":5}"#, false),
    (#"{"favorites":[{"items":[],"profile":"default"}],"spaces":[],"version":5}"#, false),
    (#"{"favorites":[{"items":[{"any":1}],"profile":"default"}],"spaces":[],"version":5}"#, true),
    (#"{"favorites":[],"spaces":[{"any":1}],"version":5}"#, true),
  ])
  func onlyAnEmptySidebarCountsAsNoContent(document: String, hasContent: Bool) async throws {
    let database = try ArktDatabase.inMemory()
    try await database.writer.write { try Self.storeV5(Data(document.utf8), in: $0) }
    #expect(try Backups.Content(of: database.writer).isEmpty == !hasContent)
  }

  @Test func aDamagedCopyNeverTakesAPlaceInTheRotation() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(0))
      let store = SidebarStore(database: state.database)
      for second in 1...5 {
        _ = try await store.save(TestSidebars.make("\(second)"), at: Self.at(Double(second)))
        _ = try await ArktLaunchTests.backup(state.database, location, at: Double(second))
      }
      let kept = try Backups.list(in: location.backupsDirectory)
      #expect(kept.count == DatabaseLocation.backupsKept)
      _ = try await store.save(TestSidebars.make("changed"), at: Self.at(6))
      try Self.damageAnUnreadPage(state, location)

      let damaged = ArktDatabase(writer: try DatabaseQueue(path: location.databaseURL.path))
      defer { try? damaged.close() }
      await #expect(throws: ArktDatabaseError.integrityCheckFailed) {
        try await damaged.makeBackup(in: location, now: Self.at(7))
      }
      #expect(try Backups.list(in: location.backupsDirectory) == kept)
      let names = try FileManager.default.contentsOfDirectory(atPath: location.backupsDirectory.path)
      #expect(names.count == kept.count)  // no temp file left
    }
  }
}
