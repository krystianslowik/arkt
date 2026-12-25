import Foundation
import GRDB
import Synchronization
import Testing
@testable import Persistence
import SidebarModel

/// A disk that cannot read a file is no damaged file (#1156): the launch fails with the file where it is, and the user
/// can try again. SQLite often calls such a failure corruption.
struct LaunchReadFailureTests {
  typealias World = ClearArchiveBackupsTests.World
  static let at = ClearArchiveBackupsTests.at

  static func tree(_ directory: URL) throws -> [String] {
    try FileManager.default.subpathsOfDirectory(atPath: directory.path).sorted()
  }

  static func tryAgain(_ location: DatabaseLocation) async throws -> LaunchState {
    try await ArktLaunch.openAndLoad(location, now: at(21))
  }

  /// Leaves the live file as a stop in the middle of a write does: half of a large change is in it, and the journal
  /// that takes it back lies beside it.
  static func stopInTheMiddleOfAWrite(_ live: URL) throws {
    let journal = URL(fileURLWithPath: live.path + "-journal")
    var files: [(URL, Data)] = []
    let queue = try DatabaseQueue(path: live.path)
    try queue.writeWithoutTransaction { db in
      // More than the page cache holds, so that SQLite writes the changed pages before the commit.
      try db.execute(sql: """
        PRAGMA cache_size = 1; PRAGMA cache_spill = 1;
        BEGIN;
        UPDATE sidebar_snapshot SET body = zeroblob(length(body));
        INSERT INTO setting (key, value, updated_at) VALUES ('large', zeroblob(8000000), 0);
        """)
      files = try [live, journal].map { ($0, try Data(contentsOf: $0)) }
      try db.execute(sql: "ROLLBACK")
    }
    try queue.close()
    for (url, bytes) in files { try bytes.write(to: url) }
    try #require(try Backups.isDamaged(live), "without its journal the file alone looks damaged")
  }

  enum Case: CaseIterable { case live, liveWithJournal, journal, liveWithDamagedWriteVersion }

  /// Launches while the disk fails at read `number` of `file`. `gone`: from then on nothing can read the file any more,
  /// until the launch is over; otherwise the disk failed only for a moment.
  static func launch(
    _ location: DatabaseLocation, failing file: URL, at number: Int, gone: Bool
  ) async -> (outcome: Result<LaunchState, any Error>, hasFailed: Bool) {
    let failed = Mutex(false)
    let outcome = await FailingReads.of(file, when: { read, _ in
      guard gone ? read >= number : read == number else { return false }
      failed.withLock { $0 = true }
      if gone { chmod(file.path, 0) }
      return true
    }) { await Result { try await ArktLaunch.openAndLoad(location, now: at(20)) } }
    chmod(file.path, 0o600)
    return (outcome, failed.withLock { $0 })
  }

  /// The disk fails at one read of the live file or its journal, at every read of the launch in turn. For a moment: the
  /// launch gets over it, or the user can try again. For good: it stops. Never is anything set aside.
  @Test(arguments: Case.allCases, [false, true])
  func aFailedReadNeverSetsTheLiveFileAside(_ which: Case, gone: Bool) async throws {
    try await withTemporaryDirectory { directory in
      let original = directory.appendingPathComponent("original", isDirectory: true)
      try FileManager.default.createDirectory(at: original, withIntermediateDirectories: true)
      let world = try await World(original)
      let sidebar = try #require(try await SidebarStore(database: world.database).load())
      try world.database.close()
      switch which {
      case .live: break
      case .liveWithJournal, .journal: try Self.stopInTheMiddleOfAWrite(world.location.databaseURL)
      case .liveWithDamagedWriteVersion: try corrupt(world.location.databaseURL, at: 18, with: [0xFF])
      }
      var (stopped, gotOver) = (0, 0)
      for number in 0... {
        let folder = directory.appendingPathComponent("launch \(number)", isDirectory: true)
        try FileManager.default.copyItem(at: original, to: folder)
        let location = DatabaseLocation(directory: folder)
        let live = location.databaseURL
        let file = which == .journal ? URL(fileURLWithPath: live.path + "-journal") : live
        let (outcome, hasFailed) = await Self.launch(location, failing: file, at: number, gone: gone)
        let tree = try Self.tree(folder)
        #expect(!tree.contains { $0.contains("corrupt-") || $0.contains("Unusable") }, "read \(number)")
        switch outcome {
        case .success: if hasFailed { gotOver += 1 }
        case .failure(let error):
          stopped += 1
          #expect(!ArktLaunch.isCorruption(error), "read \(number)")
        }
        let state = if let opened = try? outcome.get() { opened } else { try await Self.tryAgain(location) }
        #expect(state.outcome == .opened, "read \(number)")
        #expect(state.sidebar == sidebar, "read \(number)")
        #expect(try await ArchiveStore(database: state.database).count() == 121, "read \(number)")
        try state.database.close()
        try FileManager.default.removeItem(at: folder)
        guard hasFailed else { break }
      }
      #expect(gone || which == .journal ? stopped > 3 : gotOver > 3)
    }
  }

  /// The live file is damaged, and the disk fails while the newest backup is tried, under the live name: no backup is
  /// set aside, and none is passed over for an older one.
  @Test(arguments: [false, true])
  func aFailedReadNeverSetsABackupAside(gone: Bool) async throws {
    try await withTemporaryDirectory { directory in
      let original = directory.appendingPathComponent("original", isDirectory: true)
      try FileManager.default.createDirectory(at: original, withIntermediateDirectories: true)
      let world = try await World(original)
      try world.database.close()
      let names = try world.backups().map(\.lastPathComponent)
      try Data("not a database".utf8).write(to: world.location.databaseURL)
      var (stopped, gotOver) = (0, 0)
      for number in 0... {
        let folder = directory.appendingPathComponent("launch \(number)", isDirectory: true)
        try FileManager.default.copyItem(at: original, to: folder)
        let location = DatabaseLocation(directory: folder)
        let (outcome, hasFailed) = await Self.launch(
          location, failing: location.databaseURL, at: number, gone: gone)
        switch outcome {
        case .success: if hasFailed { gotOver += 1 }
        case .failure:
          stopped += 1
          // "Nothing was changed" (#1169): the damaged file is back in its place.
          #expect(try Data(contentsOf: location.databaseURL) == Data("not a database".utf8), "read \(number)")
          #expect(try !Self.tree(folder).contains { $0.contains("corrupt-") }, "read \(number)")
        }
        let state = if let opened = try? outcome.get() { opened } else { try await Self.tryAgain(location) }
        guard case .restoredFromBackup(let name, .some) = state.outcome else {
          Issue.record("read \(number): \(state.outcome)")
          return
        }
        #expect(name == names[0], "read \(number)")
        let backups = try Backups.list(in: location.backupsDirectory)
          + Backups.list(in: location.preUpdateBackupsDirectory)
        #expect(backups.map(\.lastPathComponent) == names, "read \(number)")
        try state.database.close()
        try FileManager.default.removeItem(at: folder)
        guard hasFailed else { break }
      }
      #expect(gone ? stopped > 3 : gotOver > 3)
    }
  }

  /// The live file, or a journal without one, was set aside, and then the newest backup cannot be read: the launch
  /// stops with everything where it was, and the next one names the file it sets aside (#1169).
  @Test(arguments: [true, false])
  func aLaunchThatStopsAfterSettingAsidePutsItBack(hasLive: Bool) async throws {
    try await withTemporaryDirectory { directory in
      let world = try await World(directory)
      try world.database.close()
      let live = world.location.databaseURL
      let journal = URL(fileURLWithPath: live.path + "-journal")
      try FileManager.default.removeItem(at: live)
      let file = hasLive ? live : journal
      try Data("not a database".utf8).write(to: file)
      let before = try Self.tree(directory)
      let newest = try world.backups()[0]
      chmod(newest.path, 0)
      await #expect(throws: (any Error).self) {
        _ = try await ArktLaunch.openAndLoad(world.location, now: Self.at(20))
      }
      chmod(newest.path, 0o600)
      #expect(try Self.tree(directory) == before)
      #expect(try Data(contentsOf: file) == Data("not a database".utf8))
      let state = try await Self.tryAgain(world.location)
      defer { try? state.database.close() }
      guard case .restoredFromBackup(newest.lastPathComponent, let quarantined) = state.outcome else {
        Issue.record("\(state.outcome)")
        return
      }
      #expect((quarantined != nil) == hasLive)
    }
  }

  /// There is no backup, and the disk is full when the new database is made: no empty file stays under the live name,
  /// where the next launch would take it for the user's data.
  @Test func aNewDatabaseThatCannotBeMadeLeavesTheDamagedFile() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let garbage = Data("not a database".utf8)
      try garbage.write(to: location.databaseURL)
      var migrator = ArktDatabase.migrator
      migrator.registerMigration("v5-test") { _ in throw DatabaseError(resultCode: .SQLITE_FULL) }
      await #expect(throws: DatabaseError.self) {
        _ = try await ArktLaunch.openAndLoad(location, now: Self.at(20), migrator: migrator)
      }
      #expect(try Self.tree(directory) == ["Arkt.sqlite"])
      #expect(try Data(contentsOf: location.databaseURL) == garbage)
    }
  }

  /// The live file is a link to a disk that is not there: nothing is made in its place, so the launch works again
  /// once the disk is back.
  @Test func aLinkWhoseTargetIsMissingStays() async throws {
    try await withTemporaryDirectory { directory in
      let disk = directory.appendingPathComponent("disk", isDirectory: true)
      let location = DatabaseLocation(directory: directory.appendingPathComponent("data", isDirectory: true))
      try FileManager.default.createDirectory(at: location.directory, withIntermediateDirectories: true)
      let target = disk.appendingPathComponent("Arkt.sqlite").path
      try FileManager.default.createSymbolicLink(atPath: location.databaseURL.path, withDestinationPath: target)
      await #expect(throws: (any Error).self) {
        _ = try await ArktLaunch.openAndLoad(location, now: Self.at(20))
      }
      #expect(try FileManager.default.destinationOfSymbolicLink(atPath: location.databaseURL.path) == target)
      #expect(try Self.tree(location.directory) == ["Arkt.sqlite"])
    }
  }

  /// A file set aside goes back with its journal, but never over a file that has taken its place meanwhile.
  @Test(arguments: [false, true])
  func puttingBackNeverReplacesAFile(isTaken: Bool) async throws {
    try await withTemporaryDirectory { directory in
      let live = directory.appendingPathComponent("Arkt.sqlite")
      let journal = directory.appendingPathComponent("Arkt.sqlite-journal")
      try Data("damaged".utf8).write(to: live)
      try Data("journal".utf8).write(to: journal)
      let name = try ArktLaunch.quarantine(live, journal: journal, in: directory, now: Self.at(20))
      #expect(try Self.tree(directory) == [name, name + "-journal"])
      if isTaken { try Data("other".utf8).write(to: live) }
      ArktLaunch.putBack(name, live, journal: journal, in: directory)
      if isTaken {
        #expect(try Self.tree(directory) == ["Arkt.sqlite", name, name + "-journal"])
        #expect(try Data(contentsOf: live) == Data("other".utf8))
        #expect(try Data(contentsOf: directory.appendingPathComponent(name)) == Data("damaged".utf8))
      } else {
        #expect(try Self.tree(directory) == ["Arkt.sqlite", "Arkt.sqlite-journal"])
        #expect(try Data(contentsOf: live) == Data("damaged".utf8))
        #expect(try Data(contentsOf: journal) == Data("journal".utf8))
      }
    }
  }

  /// The journal moved, and then the database cannot: the journal goes back, or the next launch would miss it.
  @Test func aFileThatCannotBeSetAsideKeepsItsJournal() async throws {
    try await withTemporaryDirectory { directory in
      let journal = directory.appendingPathComponent("Arkt.sqlite-journal")
      try Data("journal".utf8).write(to: journal)
      #expect(throws: (any Error).self) {
        _ = try ArktLaunch.quarantine(
          directory.appendingPathComponent("Arkt.sqlite"), journal: journal, in: directory, now: Self.at(20))
      }
      #expect(try Self.tree(directory) == ["Arkt.sqlite-journal"])
    }
  }

  // MARK: - A damaged write version (#1170)

  /// After the repair the file is looked at again. Still not writable: the launch stops, and that is no damage.
  @Test(arguments: [false, true])
  func theFileIsCheckedAgainAfterTheRepair(spoils: Bool) async throws {
    try await withTemporaryDirectory { directory in
      let world = try await World(directory)
      // Pages that only `quick_check` reads.
      try await world.database.writer.write {
        try $0.execute(sql: "CREATE TABLE filler (x BLOB); INSERT INTO filler VALUES (zeroblob(500)), (zeroblob(500))")
        for _ in 0..<8 { try $0.execute(sql: "INSERT INTO filler SELECT x FROM filler") }
      }
      try world.database.close()
      let live = world.location.databaseURL
      try corrupt(live, at: 18, with: [0xFF])
      let error = #expect(throws: (any Error).self) {
        _ = try ArktDatabase.open(at: live, migrator: ArktDatabase.migrator, repair: { file in
          if spoils {
            try Backups.repairWriteVersion(of: file)
            let lastPage = try Data(contentsOf: file).count - 4096
            try corrupt(file, at: UInt64(lastPage) + 3, with: [0xFF, 0xFF])
          }
          return true
        })
      }
      let thrown = try #require(error)
      #expect(ArktLaunch.isCorruption(thrown) == spoils)
    }
  }

  /// The live file may be a link: the file it points to is replaced, also in one step, and the link stays.
  @Test func aLinkedFileIsPutRightWhereItIs() async throws {
    try await withTemporaryDirectory { directory in
      let disk = directory.appendingPathComponent("disk", isDirectory: true)
      let data = directory.appendingPathComponent("data", isDirectory: true)
      for folder in [disk, data] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      }
      let world = try await World(data)
      try world.database.close()
      let live = world.location.databaseURL
      let target = disk.appendingPathComponent("Arkt.sqlite")
      try FileManager.default.moveItem(at: live, to: target)
      try FileManager.default.createSymbolicLink(at: live, withDestinationURL: target)
      try corrupt(target, at: 18, with: [0xFF])
      let bytes = try Data(contentsOf: target)
      try Data("left by a stop".utf8).write(to: disk.appendingPathComponent(ArktLaunch.stagingName))
      try Backups.repairWriteVersion(of: live) { _ in
        let current = try Data(contentsOf: target)
        #expect(current == bytes)
      }
      #expect(try FileManager.default.destinationOfSymbolicLink(atPath: live.path) == target.path)
      #expect(try Self.tree(disk) == ["Arkt.sqlite"])
      let state = try await ArktLaunch.openAndLoad(world.location, now: Self.at(20))
      #expect(state.outcome == .opened)
      try await Self.expectChangesToLast(state, world.location)
    }
  }

  /// Saves something and launches again: it is still there.
  static func expectChangesToLast(_ state: LaunchState, _ location: DatabaseLocation) async throws {
    try await state.database.writer.write {
      try $0.execute(sql: "INSERT INTO setting (key, value, updated_at) VALUES ('kept', x'00', 0)")
    }
    try state.database.close()
    let again = try await tryAgain(location)
    defer { try? again.database.close() }
    #expect(again.outcome == .opened)
    #expect(try await again.database.writer.read {
      try Int.fetchOne($0, sql: "SELECT count(*) FROM setting WHERE key = 'kept'")
    } == 1)
  }

  /// SQLite would open the file for reading only. The data is intact and newer than any backup, so it stays, and
  /// changes are saved again; also with an update pending, and with a journal to roll back.
  @Test(arguments: ["plain", "update", "journal"])
  func aDamagedWriteVersionIsPutRight(_ kind: String) async throws {
    try await withTemporaryDirectory { directory in
      let world = try await World(directory)
      let live = world.location.databaseURL
      let sidebar = try #require(try await SidebarStore(database: world.database).load())
      try world.database.close()
      if kind == "journal" { try Self.stopInTheMiddleOfAWrite(live) }
      try corrupt(live, at: 18, with: [0xFF])
      var migrator = ArktDatabase.migrator
      if kind == "update" { migrator.registerMigration("v5-test") { try $0.execute(sql: "CREATE TABLE later (id)") } }
      let state = try await ArktLaunch.openAndLoad(world.location, now: Self.at(20), migrator: migrator)
      #expect(state.outcome == .opened)
      #expect(state.sidebar == sidebar)
      #expect(try await ArchiveStore(database: state.database).count() == 121)
      #expect(try !Self.tree(directory).contains { $0.contains("corrupt-") })
      if kind == "update" {
        #expect(try await state.database.writer.read { try $0.tableExists("later") })
        try state.database.close()
      } else {
        try await Self.expectChangesToLast(state, world.location)
      }
    }
  }

  /// Only that byte may be wrong. With any other damage the file is no candidate: it is set aside as it is, and a
  /// backup is restored.
  @Test(arguments: ["index", "sidebar", "read version"])
  func aWriteVersionIsNotPutRightInAFileWithOtherDamage(_ other: String) async throws {
    try await withTemporaryDirectory { directory in
      let world = try await World(directory)
      try await world.database.writer.write { db in
        if other == "sidebar" { try db.execute(sql: "UPDATE sidebar_snapshot SET sha256 = 'wrong'") }
      }
      try world.database.close()
      let live = world.location.databaseURL
      if other == "index" { try Self.damageAnIndex(of: live) }
      try corrupt(live, at: 18, with: other == "read version" ? [0xFF, 2] : [0xFF])
      let bytes = try Data(contentsOf: live)
      let state = try await ArktLaunch.openAndLoad(world.location, now: Self.at(20))
      defer { try? state.database.close() }
      guard case .restoredFromBackup(_, let quarantined?) = state.outcome else {
        Issue.record("\(state.outcome)")
        return
      }
      #expect(try Data(contentsOf: directory.appendingPathComponent(quarantined)) == bytes)
    }
  }

  /// Every byte but that one is the same afterwards, and so are the permissions.
  @Test func puttingTheWriteVersionRightChangesOneByte() async throws {
    try await withTemporaryDirectory { directory in
      let world = try await World(directory)
      try world.database.close()
      let live = world.location.databaseURL
      let bytes = try Data(contentsOf: live)
      #expect(bytes[18] == 1 && bytes[19] == 1, "what Arkt writes")
      chmod(live.path, 0o600)
      for version in [UInt8](3...255) {
        try corrupt(live, at: 18, with: [version])
        try Backups.repairWriteVersion(of: live)
        #expect(try Data(contentsOf: live) == bytes, "\(version)")
      }
      let mode = try FileManager.default.attributesOfItem(atPath: live.path)[.posixPermissions] as? Int
      #expect(mode == 0o600)
    }
  }

  /// The user's file is replaced in one step, and only by a copy that was read back. Arkt killed before that: the file
  /// is as it was, and the next launch does it again. The same when the disk is full or did not store what was written.
  @Test(arguments: ["killed", "failed", "stored wrongly", "half written"])
  func aRepairThatIsInterruptedLeavesTheFile(_ how: String) async throws {
    try await withTemporaryDirectory { directory in
      let folder = directory.appendingPathComponent("data", isDirectory: true)
      let killed = directory.appendingPathComponent("killed", isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let world = try await World(folder)
      try world.database.close()
      let live = world.location.databaseURL
      try corrupt(live, at: 18, with: [0xFF])
      let (bytes, before) = (try Data(contentsOf: live), try Self.tree(folder))
      let repair = {
        try Backups.repairWriteVersion(of: live) { copy in
          #expect(try Data(contentsOf: live) == bytes)
          switch how {
          case "killed": try FileManager.default.copyItem(at: folder, to: killed)
          case "failed": throw CocoaError(.fileWriteOutOfSpace)
          case "stored wrongly": try corrupt(copy, at: 5000, with: [0xAB, 0xCD, 0xEF])
          default: try bytes.prefix(bytes.count / 2).write(to: copy)
          }
        }
      }
      if how == "killed" { try repair() } else {
        #expect(throws: CocoaError.self) { try repair() }
        #expect(try Data(contentsOf: live) == bytes)
        #expect(try Self.tree(folder) == before)
      }
      let location = DatabaseLocation(directory: how == "killed" ? killed : folder)
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(20))
      #expect(state.outcome == .opened)
      #expect(try await ArchiveStore(database: state.database).count() == 121)
      #expect(try !Self.tree(location.directory).contains { $0.contains("restoring") })
      try await Self.expectChangesToLast(state, location)
    }
  }

  /// A backup with the same damage is as good as the live file.
  @Test func aBackupWithADamagedWriteVersionIsRestoredAndTakesChanges() async throws {
    try await withTemporaryDirectory { directory in
      let world = try await World(directory)
      try world.database.close()
      let newest = try world.backups()[0]
      try corrupt(newest, at: 18, with: [0xFF])
      try Data("not a database".utf8).write(to: world.location.databaseURL)
      let state = try await ArktLaunch.openAndLoad(world.location, now: Self.at(20))
      guard case .restoredFromBackup(newest.lastPathComponent, .some) = state.outcome else {
        Issue.record("\(state.outcome)")
        return
      }
      try await Self.expectChangesToLast(state, world.location)
    }
  }

  /// A file that is read-only because of its permissions is not damaged: it opens as before and is not touched. With a
  /// damaged write version as well it cannot be put right, so the launch stops.
  @Test(arguments: [false, true])
  func aFileThatMayNotBeWrittenIsLeftAlone(isDamaged: Bool) async throws {
    try await withTemporaryDirectory { directory in
      let world = try await World(directory)
      try world.database.close()
      let live = world.location.databaseURL
      if isDamaged { try corrupt(live, at: 18, with: [0xFF]) }
      let (bytes, before) = (try Data(contentsOf: live), try Self.tree(directory))
      chmod(live.path, 0o400)
      defer { chmod(live.path, 0o600) }
      if isDamaged {
        await #expect(throws: (any Error).self) {
          _ = try await ArktLaunch.openAndLoad(world.location, now: Self.at(20))
        }
      } else {
        let state = try await ArktLaunch.openAndLoad(world.location, now: Self.at(20))
        #expect(state.outcome == .opened)
        try state.database.close()
      }
      #expect(try Data(contentsOf: live) == bytes)
      #expect(try Self.tree(directory) == before)
    }
  }

  /// A file from a newer build is not touched, whatever its write version.
  @Test func aNewerFileKeepsItsDamagedWriteVersion() async throws {
    try await withTemporaryDirectory { directory in
      let world = try await World(directory)
      try await world.database.writer.write {
        try $0.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v99-later')")
      }
      try world.database.close()
      let live = world.location.databaseURL
      try corrupt(live, at: 18, with: [0xFF])
      let bytes = try Data(contentsOf: live)
      await #expect(throws: ArktDatabaseError.newerSchema) {
        _ = try await ArktLaunch.openAndLoad(world.location, now: Self.at(20))
      }
      #expect(try Data(contentsOf: live) == bytes)
    }
  }

  // MARK: - Damage that is easy to miss

  /// Points the index entry of a setting that every launch looks up to a row that does not exist. `quick_check` passes.
  static func damageAnIndex(of file: URL) throws {
    let key = SidebarStore.pendingArchiveRemovalsKey
    let queue = try DatabaseQueue(path: file.path)
    let (root, size) = try queue.writeWithoutTransaction { db in
      for name in ["other", key] {
        try db.execute(
          sql: "INSERT OR REPLACE INTO setting (key, value, updated_at) VALUES (?, x'5b5d', 0)", arguments: [name])
      }
      return (
        try #require(try Int.fetchOne(
          db, sql: "SELECT rootpage FROM sqlite_master WHERE name = 'sqlite_autoindex_setting_1'")),
        try #require(try Int.fetchOne(db, sql: "PRAGMA page_size")))
    }
    try queue.close()
    let page = ((root - 1) * size)..<(root * size)
    let entry = try #require(try Data(contentsOf: file).range(of: Data(key.utf8), in: page))
    try corrupt(file, at: UInt64(entry.upperBound), with: [99])  // the row id follows the key
    #expect(try ClearArchiveBackupsTests.read(file) { try String.fetchOne($0, sql: "PRAGMA quick_check") } == "ok")
    #expect(try Backups.isDamaged(file))
  }

  /// `index`, or the read version in the header (byte 19): SQLite refuses the file, and it must not pass as a WAL file.
  static func damage(_ part: String, of file: URL) throws {
    if part == "index" { try damageAnIndex(of: file) } else { try corrupt(file, at: 19, with: [0xFF]) }
  }

  @Test(arguments: ["index", "read version"])
  func aDamagedLiveFileIsSetAsideAndABackupRestored(_ part: String) async throws {
    try await withTemporaryDirectory { directory in
      let world = try await World(directory)
      try world.database.close()
      let live = world.location.databaseURL
      try Self.damage(part, of: live)
      let bytes = try Data(contentsOf: live)
      let state = try await ArktLaunch.openAndLoad(world.location, now: Self.at(20))
      defer { try? state.database.close() }
      guard case .restoredFromBackup(let name, let quarantined?) = state.outcome else {
        Issue.record("\(state.outcome)")
        return
      }
      #expect(try name == world.backups()[0].lastPathComponent)
      #expect(try Data(contentsOf: directory.appendingPathComponent(quarantined)) == bytes)
    }
  }

  @Test(arguments: ["index", "read version"])
  func aDamagedBackupMakesWayForAnOlderOne(_ part: String) async throws {
    try await withTemporaryDirectory { directory in
      let world = try await World(directory)
      try world.database.close()
      let backups = try world.backups()
      try Self.damage(part, of: backups[0])
      try Data("not a database".utf8).write(to: world.location.databaseURL)
      let state = try await ArktLaunch.openAndLoad(world.location, now: Self.at(20))
      defer { try? state.database.close() }
      guard case .restoredFromBackup(let name, _) = state.outcome else {
        Issue.record("\(state.outcome)")
        return
      }
      #expect(name == backups[1].lastPathComponent)
      #expect(try world.backups() == Array(backups.dropFirst()))
    }
  }

  /// Corruption that no look at the bytes finds, here from a migration that rejects one file: the second try ends the
  /// same way, so it is damage. It must not stop every launch for good.
  @Test(arguments: [false, true])
  func corruptionReportedTwiceIsDamage(inABackup: Bool) async throws {
    try await withTemporaryDirectory { directory in
      let world = try await World(directory)
      try world.database.close()
      let backups = try world.backups()
      let live = world.location.databaseURL
      let rejected = inABackup ? backups[0] : live
      if inABackup { try Data("not a database".utf8).write(to: live) }
      let queue = try DatabaseQueue(path: rejected.path)
      try await queue.write {
        try $0.execute(sql: "INSERT INTO setting (key, value, updated_at) VALUES ('rejected', x'00', 0)")
      }
      try queue.close()
      #expect(try !Backups.isDamaged(rejected))
      let tries = Mutex(0)
      var migrator = ArktDatabase.migrator
      migrator.registerMigration("v5-test") { db in
        guard try Row.fetchOne(db, sql: "SELECT 1 FROM setting WHERE key = 'rejected'") != nil else { return }
        tries.withLock { $0 += 1 }
        throw DatabaseError(resultCode: .SQLITE_CORRUPT)
      }
      let state = try await ArktLaunch.openAndLoad(world.location, now: Self.at(20), migrator: migrator)
      defer { try? state.database.close() }
      // The copy made of the live file before the migration is tried like any backup, also twice.
      #expect(tries.withLock { $0 } == (inABackup ? 2 : 4))
      guard case .restoredFromBackup(let name, .some) = state.outcome else {
        Issue.record("\(state.outcome)")
        return
      }
      #expect(name == backups[inABackup ? 1 : 0].lastPathComponent)
    }
  }

  // MARK: - A failure during the load

  /// The file passes the check, the copy before the update is made, and then the disk fails while the sidebar is
  /// loaded. The sidebar is larger than SQLite's page cache, so that the load has to read it from the disk again. The
  /// second try adds no copy, and none of unreadable data is left.
  enum Failure: CaseIterable { case once, everyTime, gone, goneAtTheSecondTry }

  @Test(arguments: Failure.allCases)
  func aFailureDuringTheLoad(_ failure: Failure) async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let live = location.databaseURL
      try PreUpdateBackupTests.putV5(title: String(repeating: "long title ", count: 600_000), at: live)
      let bytes = try Data(contentsOf: live)
      let failures = Mutex(0)
      let outcome = await FailingReads.of(live, when: { _, offset in
        guard offset >= bytes.count / 2, (try? PreUpdateBackupTests.preUpdate(location))?.isEmpty == false
        else { return false }
        return failures.withLock { failures in
          guard failure != .once || failures == 0 else { return false }
          failures += 1
          if failure == .gone || failure == .goneAtTheSecondTry && failures == 2 { chmod(live.path, 0) }
          return true
        }
      }) { await Result { try await ArktLaunch.openAndLoad(location, now: Self.at(20)) } }
      chmod(live.path, 0o600)
      #expect(failures.withLock { $0 } > 0)
      let copies = try PreUpdateBackupTests.preUpdate(location)
      switch failure {
      case .once:
        let opened = try outcome.get()
        #expect(opened.outcome == .opened)
        #expect(opened.sidebar?.spaceOrder.count == 1)
        #expect(copies.count == 1)
        try opened.database.close()
      case .everyTime:  // the file can be read, only SQLite cannot
        let opened = try outcome.get()
        guard case .recreatedEmpty(let quarantined?) = opened.outcome else {
          Issue.record("\(opened.outcome)")
          return
        }
        #expect(try Data(contentsOf: directory.appendingPathComponent(quarantined)) == bytes)
        #expect(copies.isEmpty, "the file set aside holds the same")
        try opened.database.close()
      case .gone, .goneAtTheSecondTry:
        #expect(throws: (any Error).self) { try outcome.get() }
        #expect(try Data(contentsOf: live) == bytes)
        #expect(copies.count == 1, "the last good copy while the disk fails")
        let again = try await Self.tryAgain(location)
        #expect(again.outcome == .opened)
        #expect(try PreUpdateBackupTests.preUpdate(location) == copies)
        try again.database.close()
      }
    }
  }
}
