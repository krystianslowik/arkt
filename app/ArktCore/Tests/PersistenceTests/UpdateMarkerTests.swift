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

  /// Everything under `Backups`, by name.
  private static func files(_ location: DatabaseLocation) throws -> Set<String> {
    Set(try FileManager.default.subpathsOfDirectory(atPath: location.backupsDirectory.path))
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

  /// Arkt starts and says nothing, and that start deletes nothing, whether an update is due or not. After it, the
  /// number is gone, so that backups do not pile up for good.
  @Test(arguments: unknown, [0, 2])
  func anUnknownNumberDeletesNothing(number: Int, steps: Int) async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let sidebar = TestSidebars.make("before")
      try await KeptCopyTests.seed(sidebar, location)
      _ = try Copies.putCopies(location)
      _ = try await Copies.putBackups(location, at: 1...5)
      try Self.setNumber(number, location.databaseURL)
      let before = try Self.files(location)

      let late = Self.at(90 * 86_400)  // by now every copy has expired
      let state = try await ArktLaunch.openAndLoad(location, now: late, migrator: Copies.steps(steps))
      #expect(state.outcome == .opened)
      #expect(state.sidebar == sidebar)
      #expect(!state.copyBeforeUpdateFailed)
      await state.database.finishUpdate()
      _ = try await ArktLaunchTests.backup(state.database, location, at: 90 * 86_400 + 1)
      #expect(try Self.files(location).isSuperset(of: before))
      try state.database.close()
      #expect(try Self.number(location.databaseURL) == 0)
    }
  }

  /// The update that follows stops halfway: the starts after it still know that something could not be read.
  @Test func anUnknownNumberIsNotForgottenHalfway() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      try await KeptCopyTests.seed(TestSidebars.make("before"), location)
      _ = try Copies.putCopies(location)
      try Self.setNumber(7, location.databaseURL)
      for done in 0...3 { await Copies.stop(location, at: Double(5 + done), done: done) }
      let before = try Self.files(location)
      for second in 9...10 {  // the first of them quits before the window is there
        let state = try await ArktLaunch.openAndLoad(location, now: Self.at(Double(second)), migrator: Copies.steps(4))
        #expect(!state.copyBeforeUpdateFailed)
        #expect(try await Copies.marker(state.database)?.isUnsure == true)
        try state.database.close()
        #expect(try Self.files(location).isSuperset(of: before))
      }
    }
  }

  /// The data does not load, so a backup takes its place. The number is in the data set aside, or in that backup:
  /// neither that start, nor the next when it was quit too early, deletes anything.
  @Test(arguments: [true, false])
  func anUnknownNumberInDataSetAsideDeletesNothing(isInBackup: Bool) async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      _ = try Copies.putCopies(location)
      let backups = try await Copies.putBackups(location, at: 5...9)
      if isInBackup {
        try Data("no database".utf8).write(to: location.databaseURL)
      } else {
        try await KeptCopyTests.seed(TestSidebars.make("spoiled"), location)
      }
      try Self.setNumber(7, isInBackup ? backups[0] : location.databaseURL)
      // A copy that does not load moves to `Kept`; the names stay.
      func names() throws -> Set<String> {
        Set(try Self.files(location).map { ($0 as NSString).lastPathComponent })
      }
      let before = try names()
      for second in [10.0, 12.0] {
        let state = try await ArktLaunch.openAndLoad(
          location, now: Self.at(second), migrator: KeptCopyTests.spoiling("spoiled"))
        if second == 10 {
          guard case .restoredFromBackup(backups[0].lastPathComponent, .some) = state.outcome else {
            Issue.record("unexpected outcome \(state.outcome)")
            return
          }
        } else {
          #expect(state.outcome == .opened)
        }
        #expect(!state.copyBeforeUpdateFailed)
        _ = try await SidebarStore(database: state.database).save(
          TestSidebars.make("\(second)"), at: Self.at(second))
        _ = try await ArktLaunchTests.backup(state.database, location, at: second + 1)
        try state.database.close()
        #expect(try names().isSuperset(of: before))
      }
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
