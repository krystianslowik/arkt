import Foundation
import GRDB
import Testing
@testable import Persistence
import SidebarModel

/// The copy from before an update could not be written (#126): Arkt starts, the result says so, and the backups that
/// were there stay.
struct FailedPreUpdateCopyTests {
  static func at(_ seconds: Double) -> Date { ArktLaunchTests.at(seconds) }

  /// Runs `body` while nothing can be written into `Backups`; what is in there can still be read, unless
  /// `permissions` say otherwise.
  static func withReadOnlyBackups<T>(
    _ location: DatabaseLocation, permissions: Int = 0o500, _ body: () async throws -> T
  ) async throws -> T {
    let backups = location.backupsDirectory
    try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
    try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: backups.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: backups.path) }
    return try await body()
  }

  static func rolling(_ location: DatabaseLocation, at seconds: Double) throws -> URL {
    try FileManager.default.createDirectory(at: location.backupsDirectory, withIntermediateDirectories: true)
    return location.backupsDirectory.appendingPathComponent(Backups.fileName(for: at(seconds)))
  }

  /// A rolling backup of this version at each of `seconds`, titled with its number.
  static func putBackups(_ location: DatabaseLocation, at seconds: ClosedRange<Int>) async throws -> [URL] {
    for second in seconds {
      let database = try ArktDatabase.open(at: try rolling(location, at: Double(second)))
      _ = try await SidebarStore(database: database).save(TestSidebars.make("\(second)"), at: at(Double(second)))
      try database.close()
    }
    return try Backups.list(in: location.backupsDirectory)
  }

  /// Leaves the archive in a file unreadable, though the file passes `quick_check` and its sidebar loads.
  private static func breakArchive(_ url: URL) throws {
    let queue = try DatabaseQueue(path: url.path)
    defer { try? queue.close() }
    try queue.write { try $0.execute(sql: "DROP TABLE archived_item; CREATE TABLE archived_item (other TEXT)") }
  }

  // MARK: - What the result says

  @Test(arguments: [true, false])
  func aNormalStartSaysThatTheCopyFailed(changesSchema: Bool) async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      if changesSchema {
        try await KeptCopyTests.seed(TestSidebars.make("before"), location)
      } else {
        try PreUpdateBackupTests.seedV5(location.databaseURL)
      }
      let migrator = changesSchema ? KeptCopyTests.corrected : ArktDatabase.migrator
      let state = try await Self.withReadOnlyBackups(location) {
        try await ArktLaunch.openAndLoad(location, now: Self.at(1), migrator: migrator)
      }
      #expect(state.outcome == .opened)
      #expect(state.sidebar?.nodes.isEmpty == false)
      #expect(state.copyBeforeUpdateFailed)
      // Once: the start is through, and the next one has nothing to copy, or can copy it.
      await state.database.finishUpdate()
      try state.database.close()

      let next = try await ArktLaunch.openAndLoad(location, now: Self.at(2), migrator: migrator)
      defer { try? next.database.close() }
      #expect(!next.copyBeforeUpdateFailed)
    }
  }

  @Test func aRestoredBackupSaysThatTheCopyFailed() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let backup = try Self.rolling(location, at: 0)
      try PreUpdateBackupTests.seedV5(backup)
      let state = try await Self.withReadOnlyBackups(location) {
        try await ArktLaunch.openAndLoad(location, now: Self.at(1))
      }
      defer { try? state.database.close() }
      #expect(state.outcome == .restoredFromBackup(fileName: backup.lastPathComponent, quarantinedAs: nil))
      #expect(state.copyBeforeUpdateFailed)
    }
  }

  /// The converted data does not load, and there is no copy of it: that must not get lost with the file set aside.
  @Test(arguments: [true, false])
  func convertedDataThatDoesNotLoadSaysThatTheCopyFailed(hasBackup: Bool) async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      if hasBackup { _ = try await Self.putBackups(location, at: 0...0) }
      try await KeptCopyTests.seed(TestSidebars.make("spoiled"), location)
      let state = try await Self.withReadOnlyBackups(location) {
        try await ArktLaunch.openAndLoad(location, now: Self.at(1), migrator: KeptCopyTests.spoiling("spoiled"))
      }
      defer { try? state.database.close() }
      switch state.outcome {
      case .restoredFromBackup(_, .some): #expect(hasBackup)
      case .recreatedEmpty(.some): #expect(!hasBackup)
      default: Issue.record("unexpected outcome \(state.outcome)")
      }
      #expect(state.copyBeforeUpdateFailed)
    }
  }

  /// Nothing was converted: the file set aside is the old version itself.
  @Test func dataSetAsideAsItWasNeedsNoCopy() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      _ = try await Self.putBackups(location, at: 0...0)
      try PreUpdateBackupTests.putUndecodable(at: location.databaseURL)
      let state = try await Self.withReadOnlyBackups(location) {
        try await ArktLaunch.openAndLoad(location, now: Self.at(1))
      }
      defer { try? state.database.close() }
      guard case .restoredFromBackup(_, let name?) = state.outcome else {
        Issue.record("unexpected outcome \(state.outcome)")
        return
      }
      #expect(try PreUpdateBackupTests.stored(directory.appendingPathComponent(name)).version == 5)
      #expect(!state.copyBeforeUpdateFailed)
    }
  }

  /// A kept copy never expires, so restoring it needs no second one.
  @Test func aRestoredKeptCopyNeedsNoOther() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let kept = location.keptBackupsDirectory
      try FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
      let copy = kept.appendingPathComponent(Backups.fileName(for: Self.at(0)))
      try PreUpdateBackupTests.seedV5(copy)
      try Self.breakArchive(copy)  // so it cannot be copied
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(1))
      defer { try? state.database.close() }
      #expect(state.outcome == .restoredFromBackup(fileName: copy.lastPathComponent, quarantinedAs: nil))
      #expect(try PreUpdateBackupTests.preUpdate(location).isEmpty)
      #expect(!state.copyBeforeUpdateFailed)
    }
  }

  @Test func aStartThatNeedsNoCopySaysNothing() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      try await Self.withReadOnlyBackups(location) {
        let new = try await ArktLaunch.openAndLoad(location, now: Self.at(0))
        #expect(new.outcome == .created && !new.copyBeforeUpdateFailed)
        try new.database.close()
        // A pending update, and no user data to lose.
        let empty = try await ArktLaunch.openAndLoad(location, now: Self.at(1), migrator: KeptCopyTests.corrected)
        #expect(empty.outcome == .opened && !empty.copyBeforeUpdateFailed)
        try empty.database.close()
        try FileManager.default.removeItem(at: location.databaseURL)
        try await KeptCopyTests.seed(TestSidebars.make("current"), location)
        let current = try await ArktLaunch.openAndLoad(location, now: Self.at(2))
        #expect(current.outcome == .opened && !current.copyBeforeUpdateFailed)
        try current.database.close()
      }
    }
  }

  @Test func aCopyThatWorkedSaysNothing() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      try PreUpdateBackupTests.seedV5(location.databaseURL)
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(0))
      defer { try? state.database.close() }
      #expect(try PreUpdateBackupTests.preUpdate(location).count == 1)
      #expect(!state.copyBeforeUpdateFailed)
    }
  }

  /// Try Again after a later step of the start failed: the data is converted by then, so only the first try knows.
  @Test func tryAgainStillSaysThatTheCopyFailed() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      try await KeptCopyTests.seed(TestSidebars.make("before"), location)
      try await Self.withReadOnlyBackups(location) {
        try await ArktLaunch.openAndLoad(location, now: Self.at(1), migrator: KeptCopyTests.corrected)
          .database.close()
      }
      let state = try await ArktLaunch.openAndLoad(
        location, now: Self.at(2), migrator: KeptCopyTests.corrected)
      defer { try? state.database.close() }
      #expect(state.copyBeforeUpdateFailed)
    }
  }

  /// A full disk can stop the copy and the update. Once there is space, Try Again makes the copy after all.
  @Test func tryAgainThatMakesTheCopySaysNothing() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      try await KeptCopyTests.seed(TestSidebars.make("before"), location)
      var stopped = ArktDatabase.migrator
      stopped.registerMigration("v5-test") { _ in throw DatabaseError(resultCode: .SQLITE_FULL) }
      await #expect(throws: DatabaseError.self) {
        try await Self.withReadOnlyBackups(location) {
          _ = try await ArktLaunch.openAndLoad(location, now: Self.at(1), migrator: stopped)
        }
      }
      let state = try await ArktLaunch.openAndLoad(
        location, now: Self.at(2), migrator: KeptCopyTests.corrected)
      defer { try? state.database.close() }
      #expect(try PreUpdateBackupTests.preUpdate(location).count == 1)
      #expect(!state.copyBeforeUpdateFailed)
    }
  }

  // MARK: - What the backups made during this start remove

  /// The backups from before stay, and the new ones take turns among themselves. The oldest state is then still there
  /// for the steps in `docs/restore-after-update.md`: the version from before the update opens it.
  @Test func noOlderBackupIsRemoved() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let older = try await Self.putBackups(location, at: 1...5)
      try await KeptCopyTests.seed(TestSidebars.make("before"), location)
      let state = try await Self.withReadOnlyBackups(location) {
        try await ArktLaunch.openAndLoad(location, now: Self.at(6), migrator: KeptCopyTests.corrected)
      }
      var made: [URL] = []
      for second in 7...14 {
        made.insert(try await ArktLaunchTests.backup(state.database, location, at: Double(second)), at: 0)
      }
      try state.database.close()
      #expect(try Backups.list(in: location.backupsDirectory) == made.prefix(DatabaseLocation.backupsKept) + older)

      try FileManager.default.removeItem(at: location.databaseURL)
      try FileManager.default.copyItem(at: older[0], to: location.databaseURL)
      let back = try await ArktLaunch.openAndLoad(location, now: Self.at(20))
      defer { try? back.database.close() }
      #expect(back.outcome == .opened)
      let body = try #require(try PreUpdateBackupTests.stored(older[0]).body)
      let before = try SidebarStorageFormat.decode(body)
      #expect(back.sidebar == before)
    }
  }

  /// A new backup that differs in activity times only takes the place of the newest one, but not of one from before.
  @Test func newActivityTimesDoNotReplaceAnOlderBackup() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let older = try await Self.putBackups(location, at: 1...1)
      try FileManager.default.copyItem(at: older[0], to: location.databaseURL)
      let state = try await Self.withReadOnlyBackups(location) {
        try await ArktLaunch.openAndLoad(location, now: Self.at(2), migrator: KeptCopyTests.corrected)
      }
      defer { try? state.database.close() }
      var sidebar = try #require(state.sidebar)
      let tab = try #require(sidebar.nodes.keys.first)
      var newest: URL?
      for second in 3...5 {
        try sidebar.updateTab(tab, lastActiveAt: Self.at(Double(second)))
        _ = try await SidebarStore(database: state.database).save(sidebar, at: Self.at(Double(second)))
        newest = try await state.database.makeBackup(in: location, now: Self.at(Double(second)))
      }
      let made = try #require(newest)
      #expect(try Backups.list(in: location.backupsDirectory) == [made] + older)
    }
  }

  /// An expired copy from an earlier update is older state too.
  @Test func noExpiredCopyIsRemoved() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      try PreUpdateBackupTests.seedV5(location.databaseURL)
      try await ArktLaunch.openAndLoad(location, now: Self.at(0)).database.close()
      let expired = try PreUpdateBackupTests.preUpdate(location)
      #expect(expired.count == 1)
      try Self.breakArchive(location.databaseURL)
      let later = 31 * PreUpdateBackupTests.day
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(later))
      defer { try? state.database.close() }
      #expect(state.copyBeforeUpdateFailed)
      _ = try await state.database.makeBackup(in: location, now: Self.at(later + 1))
      #expect(try PreUpdateBackupTests.preUpdate(location) == expired)
    }
  }

  /// `Backups` could not even be listed at the start: the first backup that can list it takes that list, so the new
  /// ones still take turns.
  @Test func nothingIsRemovedWhenTheOlderBackupsAreUnknown() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let older = try await Self.putBackups(location, at: 1...5)
      try await KeptCopyTests.seed(TestSidebars.make("before"), location)
      let state = try await Self.withReadOnlyBackups(location, permissions: 0) {
        try await ArktLaunch.openAndLoad(location, now: Self.at(6), migrator: KeptCopyTests.corrected)
      }
      defer { try? state.database.close() }
      #expect(state.copyBeforeUpdateFailed)
      var made: [URL] = []
      for second in 7...14 {
        made.insert(try await ArktLaunchTests.backup(state.database, location, at: Double(second)), at: 0)
      }
      #expect(try Backups.list(in: location.backupsDirectory) == made.prefix(DatabaseLocation.backupsKept) + older)
    }
  }

  // MARK: - An update that stops halfway

  /// This version and `count` more migrations. The one after `done` stops on a full disk; nil: none does.
  static func steps(_ count: Int, done: Int? = nil) -> DatabaseMigrator {
    var migrator = ArktDatabase.migrator
    for step in 0..<count {
      migrator.registerMigration("test-\(step)") { db in
        if step == done { throw DatabaseError(resultCode: .SQLITE_FULL) }
        try db.execute(sql: "INSERT INTO setting (key, value, updated_at) VALUES ('step-\(step)', x'00', 0)")
      }
    }
    return migrator
  }

  /// Three copies from earlier updates, one more than a launch keeps.
  static func putCopies(_ location: DatabaseLocation) throws -> [URL] {
    let folder = location.preUpdateBackupsDirectory
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for second in 0..<3 {
      try PreUpdateBackupTests.putV5(
        title: "\(second)", at: folder.appendingPathComponent(Backups.fileName(for: at(Double(second)))))
    }
    return try PreUpdateBackupTests.preUpdate(location)
  }

  /// The first migration was saved and the second was not. Try Again can copy, but only half-converted data: the old
  /// version has no copy, and the older copies stay.
  @Test func aCopyOfHalfConvertedDataIsNoCopyOfTheOldVersion() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      try await KeptCopyTests.seed(TestSidebars.make("before"), location)
      let older = try Self.putCopies(location)
      let backups = try await Self.putBackups(location, at: 1...5)
      let folder = location.preUpdateBackupsDirectory.path
      try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: folder)
      defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: folder) }
      await #expect(throws: DatabaseError.self) {
        _ = try await ArktLaunch.openAndLoad(
          location, now: Self.at(6), migrator: Self.steps(2, done: 1))
      }
      try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: folder)

      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(7), migrator: Self.steps(2))
      defer { try? state.database.close() }
      #expect(state.outcome == .opened)
      #expect(state.copyBeforeUpdateFailed)
      #expect(try PreUpdateBackupTests.preUpdate(location) == older)
      let made = try await ArktLaunchTests.backup(state.database, location, at: 8)
      #expect(try Backups.list(in: location.backupsDirectory) == [made] + backups)
    }
  }

  /// The copy of the old version worked. Tries that stop halfway must not push it out with copies of their own.
  @Test func halfConvertedDataDoesNotPushOutTheCopyOfTheOldVersion() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      try await KeptCopyTests.seed(TestSidebars.make("before"), location)
      for done in 1...3 {
        await #expect(throws: DatabaseError.self) {
          _ = try await ArktLaunch.openAndLoad(
            location, now: Self.at(Double(done)), migrator: Self.steps(4, done: done))
        }
      }
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(4), migrator: Self.steps(4))
      defer { try? state.database.close() }
      #expect(!state.copyBeforeUpdateFailed)
      #expect(
        try PreUpdateBackupTests.preUpdate(location).map(\.lastPathComponent) == [Backups.fileName(for: Self.at(1))])
    }
  }

  /// Half-converted data that then does not load: its copy is the best there is, so it is kept.
  @Test func theCopyOfHalfConvertedDataIsKeptWhenTheRestSpoilsIt() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      try await KeptCopyTests.seed(TestSidebars.make("before"), location)
      _ = try await Self.withReadOnlyBackups(location) {
        await #expect(throws: DatabaseError.self) {
          _ = try await ArktLaunch.openAndLoad(
            location, now: Self.at(1), migrator: Self.steps(2, done: 1))
        }
      }
      var spoiling = Self.steps(1)
      spoiling.registerMigration("test-1") { try $0.execute(sql: "UPDATE sidebar_snapshot SET body = x'00'") }
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(2), migrator: spoiling)
      defer { try? state.database.close() }
      guard case .recreatedEmpty = state.outcome else {
        Issue.record("unexpected outcome \(state.outcome)")
        return
      }
      #expect(state.copyBeforeUpdateFailed)
      #expect(try KeptCopyTests.kept(location).count == 1)
    }
  }

  /// The schema was changed without a copy. Until the first save the sidebar still waits for its own update, and a copy
  /// for that one, made or failed, says nothing about the schema.
  @Test func aLaterCopyOfTheSidebarAloneIsNotEnough() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      try PreUpdateBackupTests.seedV5(location.databaseURL)
      func start(_ second: Double) async throws -> LaunchState {
        try await ArktLaunch.openAndLoad(
          location, now: Self.at(second), migrator: KeptCopyTests.corrected)
      }
      for second in 1...2 {
        try await Self.withReadOnlyBackups(location) { try await start(Double(second)).database.close() }
      }
      let state = try await start(3)
      defer { try? state.database.close() }
      #expect(state.copyBeforeUpdateFailed)
      #expect(try PreUpdateBackupTests.preUpdate(location).isEmpty)
    }
  }

  // MARK: - A restored backup

  /// The converted data had no copy and does not load. The copy of the restored backup works, but removes none of the
  /// older ones.
  @Test func theCopyOfARestoredBackupRemovesNoOlderCopy() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let older = try Self.putCopies(location)
      let backup = try await Self.putBackups(location, at: 5...5)[0]
      try await KeptCopyTests.seed(TestSidebars.make("spoiled"), location)
      try Self.breakArchive(location.databaseURL)  // so it cannot be copied
      let state = try await ArktLaunch.openAndLoad(
        location, now: Self.at(6), migrator: KeptCopyTests.spoiling("spoiled"))
      defer { try? state.database.close() }
      guard case .restoredFromBackup(backup.lastPathComponent, .some) = state.outcome else {
        Issue.record("unexpected outcome \(state.outcome)")
        return
      }
      #expect(state.copyBeforeUpdateFailed)
      let copies = try PreUpdateBackupTests.preUpdate(location)
      #expect(copies.count == 4 && Array(copies.dropFirst()) == older)
    }
  }

  /// The backup could be read for the restore, but not opened again for the copy: SQLite needs to write next to a file
  /// in WAL mode.
  @Test func aRestoredBackupThatCannotBeOpenedAgainIsAFailedCopy() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let backup = try Self.rolling(location, at: 0)
      try PreUpdateBackupTests.seedV5(backup)
      try corrupt(backup, at: 18, with: [2, 2])
      let state = try await Self.withReadOnlyBackups(location) {
        try await ArktLaunch.openAndLoad(location, now: Self.at(1))
      }
      defer { try? state.database.close() }
      #expect(state.outcome == .restoredFromBackup(fileName: backup.lastPathComponent, quarantinedAs: nil))
      #expect(state.copyBeforeUpdateFailed)
    }
  }

  // MARK: - Quit in between

  /// Stops at step `done` of four, as on a full disk. The next start is a new one: nothing is kept in memory.
  static func stop(_ location: DatabaseLocation, at second: Double, done: Int) async {
    await #expect(throws: DatabaseError.self) {
      _ = try await ArktLaunch.openAndLoad(location, now: at(second), migrator: steps(4, done: done))
    }
  }

  static func marker(_ database: ArktDatabase) async throws -> UpdateMarker? {
    try await database.writer.read(UpdateMarker.read)
  }

  /// The copy worked, and older ones are there. However often the update stops, they all stay until the data loads;
  /// then the newest two good ones do.
  @Test func anUnfinishedUpdateKeepsItsFirstCopy() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      try await KeptCopyTests.seed(TestSidebars.make("before"), location)
      let older = try Self.putCopies(location)
      for done in 1...3 {
        await Self.stop(location, at: Double(5 + done), done: done)
        #expect(try Set(PreUpdateBackupTests.preUpdate(location)).isSuperset(of: older))
      }
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(9), migrator: Self.steps(4))
      defer { try? state.database.close() }
      #expect(!state.copyBeforeUpdateFailed)
      #expect(try await Self.marker(state.database) == nil)
      #expect(
        try PreUpdateBackupTests.preUpdate(location).map(\.lastPathComponent)
          == [Backups.fileName(for: Self.at(6)), older[0].lastPathComponent])
    }
  }

  /// The copy failed, and the app was quit. The start where the data loads says so, and protects what is there.
  @Test func aFailedCopyIsSaidAfterQuit() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      try await KeptCopyTests.seed(TestSidebars.make("before"), location)
      let older = try Self.putCopies(location)
      let backups = try await Self.putBackups(location, at: 1...5)
      let folder = location.preUpdateBackupsDirectory.path
      try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: folder)
      defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: folder) }
      await Self.stop(location, at: 6, done: 1)
      try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: folder)
      for _ in 1...2 { await Self.stop(location, at: 7, done: 1) }  // the disk stays full

      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(8), migrator: Self.steps(4))
      #expect(state.copyBeforeUpdateFailed)
      #expect(try PreUpdateBackupTests.preUpdate(location) == older)
      await state.database.finishUpdate()
      let made = try await ArktLaunchTests.backup(state.database, location, at: 9)
      #expect(try Backups.list(in: location.backupsDirectory) == [made] + backups)
      try state.database.close()

      let next = try await ArktLaunch.openAndLoad(location, now: Self.at(10), migrator: Self.steps(4))
      defer { try? next.database.close() }
      #expect(!next.copyBeforeUpdateFailed)
    }
  }

  /// The converted data did not load, a backup was restored, and then the start stopped: the file that knew is set
  /// aside, so the restored one must know. The same for a new empty one.
  @Test(arguments: [true, false])
  func aFailedCopyOfDataSetAsideIsSaidAfterQuit(hasBackup: Bool) async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      if hasBackup { _ = try await Self.putBackups(location, at: 0...0) }
      try await KeptCopyTests.seed(TestSidebars.make("spoiled"), location)
      let migrator = KeptCopyTests.spoiling("spoiled")
      try await Self.withReadOnlyBackups(location) {
        try await ArktLaunch.openAndLoad(location, now: Self.at(1), migrator: migrator).database.close()
      }
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(2), migrator: migrator)
      defer { try? state.database.close() }
      #expect(state.outcome == .opened)
      #expect(state.copyBeforeUpdateFailed)
    }
  }

  /// Stopped before the first migration was done: the file is still the old version. The user went back to it and
  /// changed something, so the update starts anew, with a new copy.
  @Test func goingBackToTheOldVersionStartsAnew() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      try await KeptCopyTests.seed(TestSidebars.make("before"), location)
      try await Self.withReadOnlyBackups(location) { await Self.stop(location, at: 1, done: 0) }
      let old = try await ArktLaunch.openAndLoad(location, now: Self.at(2))
      #expect(!old.copyBeforeUpdateFailed)
      let changed = TestSidebars.make("changed")
      _ = try await SidebarStore(database: old.database).save(changed, at: Self.at(3))
      try old.database.close()

      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(4), migrator: Self.steps(4))
      defer { try? state.database.close() }
      #expect(!state.copyBeforeUpdateFailed)
      let copy = try #require(try PreUpdateBackupTests.preUpdate(location).first)
      #expect(copy.lastPathComponent == Backups.fileName(for: Self.at(4)))
      #expect(try PreUpdateBackupTests.stored(copy).body == SidebarStorageFormat.encode(changed))
    }
  }

  /// A marker nobody removed, and a still newer version: its update makes its own copy, which stays, and an unsaid
  /// failure is said.
  @Test(arguments: [true, false])
  func aStaleMarkerDoesNotSpoilTheNextUpdate(hasCopy: Bool) async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      try await KeptCopyTests.seed(TestSidebars.make("before"), location)
      let first = try await ArktLaunch.openAndLoad(location, now: Self.at(1), migrator: Self.steps(1))
      let count = Self.steps(1).migrations.count
      try await first.database.writer.write {
        try UpdateMarker.write(UpdateMarker(from: count - 1, to: count, hasCopy: hasCopy), $0)
      }
      try first.database.close()
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(2), migrator: Self.steps(2))
      defer { try? state.database.close() }
      #expect(state.copyBeforeUpdateFailed == !hasCopy)
      let newest = try PreUpdateBackupTests.preUpdate(location).first
      #expect(newest?.lastPathComponent == Backups.fileName(for: Self.at(2)))
    }
  }

  /// What a full disk does to the marker: when it cannot be written, nothing is converted.
  @Test func nothingIsConvertedWithoutTheMarker() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      try await KeptCopyTests.seed(TestSidebars.make("before"), location)
      let bytes = try Data(contentsOf: location.databaseURL)
      #expect(throws: DatabaseError.self) {
        _ = try ArktDatabase.open(at: location.databaseURL, migrator: Self.steps(1), beforeUpdate: { _, _ in
          throw DatabaseError(resultCode: .SQLITE_FULL)
        })
      }
      #expect(try Data(contentsOf: location.databaseURL) == bytes)
    }
  }

  @Test func theMarkerIsReadBack() async throws {
    let database = try ArktDatabase.inMemory()
    for marker in [
      UpdateMarker(from: 0, to: 4095, hasCopy: true), UpdateMarker(from: 6, to: 7, hasCopy: false),
    ] {
      try await database.writer.write { try UpdateMarker.write(marker, $0) }
      #expect(try await Self.marker(database) == marker)
    }
    await database.finishUpdate()
    #expect(try await Self.marker(database) == nil)
    // More migrations than fit: no trap, and nothing false is read back.
    try await database.writer.write { try UpdateMarker.write(UpdateMarker(from: 5000, to: 5001, hasCopy: true), $0) }
    #expect(try await Self.marker(database) == nil)
  }

  /// Another Arkt converted something after this one made its copy: this one stops and leaves the other's marker.
  @Test func aSecondArktDoesNotOverwriteTheMarker() async throws {
    let database = try ArktDatabase.inMemory()
    let migrator = ArktDatabase.migrator
    let count = migrator.migrations.count
    let first = UpdateMarker(from: count - 1, to: count, hasCopy: true)
    try await database.writer.write { try UpdateMarker.write(first, $0) }
    let second = UpdateMarker(from: count - 1, to: count, hasCopy: false)
    await #expect(throws: DatabaseError.self) {
      try await database.writer.write { try second.begin($0, migrator, applied: count - 1) }
    }
    #expect(try await Self.marker(database) == first)
  }

  /// The data was missing, so a backup from before the update was restored and copied: nothing is left to say, now or
  /// later, and older copies are removed as always.
  @Test func aRestoredBackupWithACopyLeavesNoMarker() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let older = try Self.putCopies(location)
      _ = try await Self.putBackups(location, at: 5...5)
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(6), migrator: Self.steps(2))
      guard case .restoredFromBackup = state.outcome else {
        Issue.record("unexpected outcome \(state.outcome)")
        return
      }
      #expect(!state.copyBeforeUpdateFailed)
      let copies = try PreUpdateBackupTests.preUpdate(location)
      #expect(copies.count == 2 && copies[1] == older[0])
      #expect(try await Self.marker(state.database) == nil)
      try state.database.close()
      let next = try await ArktLaunch.openAndLoad(location, now: Self.at(7), migrator: Self.steps(2))
      defer { try? next.database.close() }
      #expect(!next.copyBeforeUpdateFailed)
    }
  }
}
