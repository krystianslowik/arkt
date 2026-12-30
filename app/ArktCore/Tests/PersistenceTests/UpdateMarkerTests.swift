import Foundation
import GRDB
import Testing
@testable import Persistence
import SidebarModel

/// What the note in `user_version` (`UpdateMarker`) may never do: stop a start, delete something, or say a thing twice.
struct UpdateMarkerTests {
  private typealias Copies = FailedPreUpdateCopyTests

  private static func at(_ seconds: Double) -> Date { ArktLaunchTests.at(seconds) }

  private static func number(_ url: URL) throws -> Int? {
    let queue = try DatabaseQueue(path: url.path)
    defer { try? queue.close() }
    return try queue.read { try Int.fetchOne($0, sql: "PRAGMA user_version") }
  }

  private static func setNumber(_ number: Int, _ url: URL) throws {
    let queue = try DatabaseQueue(path: url.path)
    defer { try? queue.close() }
    try queue.write { try $0.execute(sql: "PRAGMA user_version = \(number)") }
  }

  /// Another program that holds the right to write until `ROLLBACK`; the file can still be read.
  private static func lock(_ url: URL) throws -> DatabaseQueue {
    var configuration = Configuration()
    configuration.allowsUnsafeTransactions = true
    let queue = try DatabaseQueue(path: url.path, configuration: configuration)
    try queue.writeWithoutTransaction { try $0.execute(sql: "BEGIN IMMEDIATE") }
    return queue
  }

  /// The marker counts migrations, so what is released keeps its name and its place. A new one goes at the end, here
  /// too. Never combine released ones: that would make the count smaller.
  @Test func releasedMigrationsKeepTheirPlace() {
    let released = ["v1-sidebar", "v2-archive", "v3-settings", "v4-archive-search", "v5-archive-search-letters"]
    #expect(Array(ArktDatabase.migrator.migrations.prefix(released.count)) == released)
  }

  /// The copy is made before the marker is written: it is the old version, byte for byte in the header field too. The
  /// old version opens it, and a new update of it starts anew.
  @Test func theFirstCopyCarriesNoMarker() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let sidebar = TestSidebars.make("before")
      try await KeptCopyTests.seed(sidebar, location)
      await Copies.stop(location, at: 1, done: 2)
      let live = location.databaseURL
      #expect(try Self.number(live) != 0)
      let copy = try #require(try PreUpdateBackupTests.preUpdate(location).first)
      #expect(try Self.number(copy) == 0)

      // Put back by hand, with no other copy left.
      try FileManager.default.removeItem(at: live)
      try FileManager.default.moveItem(at: copy, to: live)
      let old = try await ArktLaunch.openAndLoad(location, now: Self.at(2))
      #expect(old.outcome == .opened)
      #expect(old.sidebar == sidebar)
      #expect(!old.copyBeforeUpdateFailed)
      try old.database.close()

      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(3), migrator: Copies.steps(4))
      defer { try? state.database.close() }
      #expect(state.outcome == .opened)
      #expect(!state.copyBeforeUpdateFailed)
      #expect(
        try PreUpdateBackupTests.preUpdate(location).map(\.lastPathComponent) == [Backups.fileName(for: Self.at(3))])
    }
  }

  /// Numbers this version never writes: a foreign one, the mark alone, a later layout, one bit too many, an update that
  /// leads nowhere, and a negative one.
  static let unknown = [
    7, 1 << 30, 1 << 30 | 2 << 27 | 1 << 12 | 5, 1 << 30 | 1 << 27 | 1 << 26 | 1 << 12 | 5,
    1 << 30 | 1 << 27 | 5 << 12 | 5, -1,
  ]

  /// Such a number is no note: Arkt starts, says nothing, and removes old copies and backups as always, whether an
  /// update is due or not.
  @Test(arguments: unknown, [0, 2])
  func anUnknownNumberIsNoNote(number: Int, steps: Int) async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let sidebar = TestSidebars.make("before")
      try await KeptCopyTests.seed(sidebar, location)
      let copies = try Copies.putCopies(location)
      let backups = try await Copies.putBackups(location, at: 1...5)
      try Self.setNumber(number, location.databaseURL)

      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(6), migrator: Copies.steps(steps))
      defer { try? state.database.close() }
      #expect(state.outcome == .opened)
      #expect(state.sidebar == sidebar)
      #expect(!state.copyBeforeUpdateFailed)
      let left = try PreUpdateBackupTests.preUpdate(location)
      if steps == 0 { #expect(left == copies) } else { #expect(left.count == 2 && left[1] == copies[0]) }
      let made = try await ArktLaunchTests.backup(state.database, location, at: 7)
      #expect(try Backups.list(in: location.backupsDirectory) == [made] + backups.dropLast())
    }
  }

  /// More than 30 days between the stop and the start that works, which may have only the note left to remove. The copy
  /// is the only one of the old version: it stays for as long as that start runs, and expires after it.
  @Test(arguments: [true, false])
  func theStartThatFinishesAnUpdateExpiresNoCopy(isConverted: Bool) async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      try await KeptCopyTests.seed(TestSidebars.make("before"), location)
      await Copies.stop(location, at: 1, done: 3)
      let copy = try PreUpdateBackupTests.preUpdate(location)
      #expect(copy.count == 1)
      if isConverted {
        let queue = try DatabaseQueue(path: location.databaseURL.path)
        try Copies.steps(4).migrate(queue)
        try queue.close()
      }
      let late = 31 * PreUpdateBackupTests.day
      for start in 0...1 {
        let now = late + Double(start) * 10
        let state = try await ArktLaunch.openAndLoad(location, now: Self.at(now), migrator: Copies.steps(4))
        #expect(!state.copyBeforeUpdateFailed)
        #expect(try PreUpdateBackupTests.preUpdate(location) == copy)
        await state.database.finishUpdate()
        _ = try await state.database.makeBackup(in: location, now: Self.at(now + 1))
        #expect(try PreUpdateBackupTests.preUpdate(location) == (start == 0 ? copy : []))
        try state.database.close()
      }
    }
  }

  /// An update that begins and finishes in one start has its new copy, so expired ones go as always.
  @Test func aNewUpdateRemovesExpiredCopies() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      try await KeptCopyTests.seed(TestSidebars.make("before"), location)
      _ = try Copies.putCopies(location)
      let now = Self.at(31 * PreUpdateBackupTests.day)
      let state = try await ArktLaunch.openAndLoad(location, now: now, migrator: Copies.steps(2))
      defer { try? state.database.close() }
      #expect(try PreUpdateBackupTests.preUpdate(location).map(\.lastPathComponent) == [Backups.fileName(for: now)])
    }
  }

  /// The copy failed, the update stopped, and then the file was damaged so badly that its note cannot be read. The copy
  /// of the restored backup removes no older one.
  @Test func aDamagedFileCostsNoOlderCopy() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      try await KeptCopyTests.seed(TestSidebars.make("before"), location)
      let older = try Copies.putCopies(location)
      _ = try await Copies.putBackups(location, at: 5...5)
      let folder = location.preUpdateBackupsDirectory.path
      try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: folder)
      defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: folder) }
      await Copies.stop(location, at: 6, done: 1)
      try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: folder)
      try corrupt(location.databaseURL, at: 0, with: [0xFF, 0xFF])

      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(7), migrator: Copies.steps(4))
      defer { try? state.database.close() }
      guard case .restoredFromBackup(_, .some) = state.outcome else {
        Issue.record("unexpected outcome \(state.outcome)")
        return
      }
      #expect(Array(try PreUpdateBackupTests.preUpdate(location).dropFirst()) == older)
    }
  }

  /// The marker could not be removed: another program holds the file, or the disk is full. The start goes on, and the
  /// first save that works removes it, so the message does not come a second time.
  @Test(arguments: [true, false])
  func aMarkerThatStaysIsRemovedWithTheNextSave(hasCopy: Bool) async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let live = location.databaseURL
      try await KeptCopyTests.seed(TestSidebars.make("before"), location)
      let count = ArktDatabase.migrator.migrations.count
      try await DatabaseQueue(path: live.path).write {
        try UpdateMarker.write(UpdateMarker(from: count - 1, to: count, hasCopy: hasCopy), $0)
      }
      let other = try Self.lock(live)
      defer { try? other.close() }
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(1))
      #expect(state.outcome == .opened)
      #expect(state.copyBeforeUpdateFailed == !hasCopy)
      await state.database.finishUpdate()
      try await other.writeWithoutTransaction { try $0.execute(sql: "ROLLBACK") }
      #expect(try Self.number(live) != 0)

      _ = try await SidebarStore(database: state.database).save(TestSidebars.make("before"), at: Self.at(2))
      #expect(try Self.number(live) == 0)
      try state.database.close()
      let next = try await ArktLaunch.openAndLoad(location, now: Self.at(3))
      defer { try? next.database.close() }
      #expect(!next.copyBeforeUpdateFailed)
    }
  }

  /// A save before the message is out leaves the marker where it is.
  @Test func aSaveAloneDoesNotFinishTheUpdate() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      try await KeptCopyTests.seed(TestSidebars.make("before"), location)
      let state = try await Copies.withReadOnlyBackups(location) {
        try await ArktLaunch.openAndLoad(location, now: Self.at(1), migrator: Copies.steps(1))
      }
      _ = try await SidebarStore(database: state.database).save(TestSidebars.make("changed"), at: Self.at(2))
      try state.database.close()
      let next = try await ArktLaunch.openAndLoad(location, now: Self.at(3), migrator: Copies.steps(1))
      defer { try? next.database.close() }
      #expect(next.copyBeforeUpdateFailed)
    }
  }

  /// Without an update there is nothing to note: the file keeps its bytes, and a start works while another program
  /// holds the right to write.
  @Test(arguments: [true, false])
  func aNormalStartWritesNothing(isLocked: Bool) async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let live = location.databaseURL
      try await KeptCopyTests.seed(TestSidebars.make("before"), location)
      let bytes = try Data(contentsOf: live)
      let long = Date(timeIntervalSinceReferenceDate: 1000)
      try FileManager.default.setAttributes([.modificationDate: long], ofItemAtPath: live.path)
      let other = isLocked ? try Self.lock(live) : nil
      defer { try? other?.close() }
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(1))
      #expect(state.outcome == .opened)
      await state.database.finishUpdate()
      try state.database.close()
      #expect(try Data(contentsOf: live) == bytes)
      let modified = try FileManager.default.attributesOfItem(atPath: live.path)[.modificationDate] as? Date
      #expect(modified == long)
    }
  }
}
