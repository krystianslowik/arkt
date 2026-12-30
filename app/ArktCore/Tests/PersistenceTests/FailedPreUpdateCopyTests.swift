import Foundation
import GRDB
import Testing
@testable import Persistence
import SidebarModel

/// The copy from before an update could not be written (#126): Arkt starts, the result says so, and the backups that
/// were there stay.
struct FailedPreUpdateCopyTests {
  static func at(_ seconds: Double) -> Date { ArktLaunchTests.at(seconds) }

  /// Runs `body` while nothing can be written into `Backups`; what is in there can still be read.
  private static func withReadOnlyBackups<T>(
    _ location: DatabaseLocation, _ body: () async throws -> T
  ) async throws -> T {
    let backups = location.backupsDirectory
    try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: backups.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: backups.path) }
    return try await body()
  }

  private static func rolling(_ location: DatabaseLocation, at seconds: Double) throws -> URL {
    try FileManager.default.createDirectory(at: location.backupsDirectory, withIntermediateDirectories: true)
    return location.backupsDirectory.appendingPathComponent(Backups.fileName(for: at(seconds)))
  }

  /// A rolling backup of this version at each of `seconds`, titled with its number.
  private static func putBackups(_ location: DatabaseLocation, at seconds: ClosedRange<Int>) async throws -> [URL] {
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
      try state.database.close()

      // Once: the next start has nothing to copy, or can copy it.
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
      let copy = CopyBeforeUpdate()
      try await Self.withReadOnlyBackups(location) {
        try await ArktLaunch.openAndLoad(location, now: Self.at(1), migrator: KeptCopyTests.corrected, copy: copy)
          .database.close()
      }
      let state = try await ArktLaunch.openAndLoad(
        location, now: Self.at(2), migrator: KeptCopyTests.corrected, copy: copy)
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
      let copy = CopyBeforeUpdate()
      await #expect(throws: DatabaseError.self) {
        try await Self.withReadOnlyBackups(location) {
          _ = try await ArktLaunch.openAndLoad(location, now: Self.at(1), migrator: stopped, copy: copy)
        }
      }
      let state = try await ArktLaunch.openAndLoad(
        location, now: Self.at(2), migrator: KeptCopyTests.corrected, copy: copy)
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
}
