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

  enum Case: CaseIterable { case live, liveWithJournal, journal }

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
      if which != .live { try Self.stopInTheMiddleOfAWrite(world.location.databaseURL) }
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
        case .failure: stopped += 1
        }
        let state = if let opened = try? outcome.get() { opened } else { try await Self.tryAgain(location) }
        guard case .restoredFromBackup(let name, _) = state.outcome else {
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
