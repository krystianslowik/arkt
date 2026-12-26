import Archive
import Foundation
import GRDB
import Testing
@testable import Persistence
import SidebarModel

/// The copy from before an update whose migrated data did not load (#1087), and the update to sidebar format 7 (#611).
struct KeptCopyTests {
  static func at(_ seconds: Double) -> Date { ArktLaunchTests.at(seconds) }
  static let day = PreUpdateBackupTests.day

  /// This build's schema and one more migration, which spoils a stored sidebar that holds `text`.
  static func spoiling(_ text: String = "") -> DatabaseMigrator {
    var migrator = ArktDatabase.migrator
    migrator.registerMigration("v5-test") {
      try $0.execute(
        sql: "UPDATE sidebar_snapshot SET body = x'00' WHERE instr(CAST(body AS TEXT), ?) > 0 OR ? = ''",
        arguments: [text, text])
    }
    return migrator
  }

  /// The same migration, put right.
  static var corrected: DatabaseMigrator {
    var migrator = ArktDatabase.migrator
    migrator.registerMigration("v5-test") { try $0.execute(sql: "CREATE TABLE marker (id INTEGER) STRICT") }
    return migrator
  }

  static func kept(_ location: DatabaseLocation) throws -> [URL] { try Backups.list(in: location.keptBackupsDirectory) }

  /// A database of the version before, with `sidebar` and an archived tab.
  static func seed(_ sidebar: Sidebar, _ location: DatabaseLocation) async throws {
    let database = try ArktDatabase.open(at: location.databaseURL)
    _ = try await SidebarStore(database: database).save(sidebar, at: at(0))
    _ = try await ArchiveStore(database: database).add([PreUpdateBackupTests.archivedTab()], onConflict: .replace)
    try database.close()
  }

  @Test func itOutlivesExpiryClearArchiveAndLaterUpdates() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      try await Self.seed(TestSidebars.make("before"), location)
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(1), migrator: Self.spoiling())
      defer { try? state.database.close() }
      guard case .recreatedEmpty = state.outcome else {
        Issue.record("unexpected outcome \(state.outcome)")
        return
      }
      #expect(try PreUpdateBackupTests.preUpdate(location).isEmpty)
      let copy = try #require(try Self.kept(location).first)
      let bytes = try Data(contentsOf: copy)

      // The user starts again, much later than a copy usually lasts.
      let later = Self.at(100 * Self.day)
      _ = try await SidebarStore(database: state.database).save(TestSidebars.make("new"), at: later)
      _ = try await state.database.makeBackup(in: location, now: later)
      Backups.prunePreUpdate(in: location.preUpdateBackupsDirectory, now: later)
      _ = try await ArchiveStore(database: state.database).add([PreUpdateBackupTests.archivedTab()], onConflict: .replace)
      try await ArchiveStore(database: state.database).removeAll()
      #expect(try Self.kept(location) == [copy])
      #expect(try Data(contentsOf: copy) == bytes)
    }
  }

  // MARK: - Deleting it with Clear Archive

  /// Only kept copies are listed and deleted: no file of the user's, no folder or link, no other backup, and nothing a
  /// made-up name points to.
  @Test func onlyKeptCopiesAreDeleted() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let files = FileManager.default
      let archive = ArchiveStore(database: try ArktDatabase.open(at: location.databaseURL))
      defer { try? archive.database.close() }
      #expect(try await archive.keptCopies().isEmpty)

      let kept = location.keptBackupsDirectory
      let unusable = Backups.unusableDirectory(in: location.backupsDirectory)
      for folder in [kept, unusable] { try files.createDirectory(at: folder, withIntermediateDirectories: true) }
      let (first, second) = (Backups.fileName(for: Self.at(1)), Backups.fileName(for: Self.at(2)))
      let again = first.replacingOccurrences(of: ".sqlite", with: "-2.sqlite")          // `moveLocked`, a taken name
      for name in [first, second, again] { try Data("ours".utf8).write(to: kept.appendingPathComponent(name)) }

      let others = [
        kept.appendingPathComponent("notes.txt"),
        kept.appendingPathComponent(first.replacingOccurrences(of: ".sqlite", with: " copy.sqlite")),
        kept.appendingPathComponent("Arkt-20269999T000000000Z.sqlite"),
        location.preUpdateBackupsDirectory.appendingPathComponent(first),
        location.preUpdateBackupsDirectory.appendingPathComponent(Backups.fileName(for: Self.at(3))),
        location.backupsDirectory.appendingPathComponent(first), unusable.appendingPathComponent(first),
        directory.appendingPathComponent("target.sqlite"),
      ]
      for file in others { try Data("not ours".utf8).write(to: file) }
      let folder = kept.appendingPathComponent(Backups.fileName(for: Self.at(4)), isDirectory: true)
      try files.createDirectory(at: folder, withIntermediateDirectories: true)
      let link = kept.appendingPathComponent(Backups.fileName(for: Self.at(5)))
      try files.createSymbolicLink(at: link, withDestinationURL: try #require(others.last))

      let copies = try await archive.keptCopies()
      #expect(copies.map(\.name) == [second, first, again])
      #expect(copies.map(\.date) == [Self.at(2), Self.at(1), Self.at(1)])

      let madeUp = ["../\(first)", "notes.txt", Backups.fileName(for: Self.at(3)), folder.lastPathComponent,
                    link.lastPathComponent].map { KeptCopy(name: $0, date: Self.at(1)) }
      try await archive.deleteKeptCopies(madeUp)
      #expect(try await archive.keptCopies() == copies)
      try await archive.deleteKeptCopies([copies[0]])
      #expect(try await archive.keptCopies() == Array(copies.dropFirst()), "only the one that was named")
      try await archive.deleteKeptCopies(copies)                                        // one is gone already

      #expect(try await archive.keptCopies().isEmpty)
      for file in others { #expect(try Data(contentsOf: file) == Data("not ours".utf8), "\(file.lastPathComponent)") }
      #expect(files.fileExists(atPath: folder.path))
      #expect(try files.destinationOfSymbolicLink(atPath: link.path) == others.last?.path)
      #expect(files.fileExists(atPath: location.databaseURL.path))
    }
  }

  /// A `Kept` or `BeforeUpdate` folder that is a link leads elsewhere: nothing is listed or deleted, and that is an
  /// error, not "no copy". So is a folder that cannot be read.
  @Test(arguments: ["Kept", "BeforeUpdate"])
  func aLinkedFolderIsNotFollowed(name: String) async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory.appendingPathComponent("data", isDirectory: true))
      let archive = ArchiveStore(database: try ArktDatabase.open(at: location.databaseURL))
      defer { try? archive.database.close() }
      let isKept = name == "Kept"
      let elsewhere = directory.appendingPathComponent("elsewhere", isDirectory: true)
      let folder = isKept ? elsewhere : elsewhere.appendingPathComponent("Kept", isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let file = folder.appendingPathComponent(Backups.fileName(for: Self.at(1)))
      try Data().write(to: file)
      let link = isKept ? location.keptBackupsDirectory : location.preUpdateBackupsDirectory
      try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
      try FileManager.default.createSymbolicLink(at: link, withDestinationURL: elsewhere)
      await #expect(throws: (any Error).self) { try await archive.keptCopies() }
      let copy = KeptCopy(name: file.lastPathComponent, date: Self.at(1))
      await #expect(throws: (any Error).self) { try await archive.deleteKeptCopies([copy]) }
      #expect(FileManager.default.fileExists(atPath: file.path))
    }
  }

  @Test(.enabled(if: getuid() != 0, "root may do everything"))
  func aCopyThatCannotBeDeletedIsReportedAndStays() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let archive = ArchiveStore(database: try ArktDatabase.open(at: location.databaseURL))
      defer { try? archive.database.close() }
      let kept = location.keptBackupsDirectory
      try FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
      try Data().write(to: kept.appendingPathComponent(Backups.fileName(for: Self.at(1))))
      try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: kept.path)
      defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: kept.path) }
      let copies = try await archive.keptCopies()
      #expect(copies.count == 1)
      await #expect(throws: (any Error).self) { try await archive.deleteKeptCopies(copies) }
      #expect(try await archive.keptCopies() == copies)
      try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: kept.path)
      await #expect(throws: (any Error).self) { try await archive.keptCopies() }
    }
  }

  /// The steps in `docs/restore-after-update.md`, with a corrected version and with the one from before the update.
  @Test(arguments: [true, false])
  func theWrittenStepsBringItBack(corrected: Bool) async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let sidebar = TestSidebars.make("before")
      try await Self.seed(sidebar, location)
      let failed = try await ArktLaunch.openAndLoad(location, now: Self.at(1), migrator: Self.spoiling())
      _ = try await SidebarStore(database: failed.database).save(TestSidebars.make("new"), at: Self.at(2))
      _ = try await ArktLaunchTests.backup(failed.database, location, at: 3)
      try failed.database.close()
      #expect(!FileManager.default.fileExists(atPath: location.databaseURL.path + "-journal"))

      let aside = directory.appendingPathComponent("aside.sqlite")
      try FileManager.default.moveItem(at: location.databaseURL, to: aside)
      let copy = try #require(try Self.kept(location).first)
      try FileManager.default.copyItem(at: copy, to: location.databaseURL)

      let state = try await ArktLaunch.openAndLoad(
        location, now: Self.at(4), migrator: corrected ? Self.corrected : ArktDatabase.migrator)
      defer { try? state.database.close() }
      #expect(state.outcome == .opened)
      #expect(state.sidebar == sidebar)
      #expect(try await ArchiveStore(database: state.database).count() == 1)
      #expect(try Self.kept(location) == [copy])
    }
  }

  /// An older backup loads where the newest data does not: the newest data is still kept.
  @Test func itIsKeptWhenAnOlderBackupLoads() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let database = try ArktDatabase.open(at: location.databaseURL)
      _ = try await SidebarStore(database: database).save(TestSidebars.make("fine"), at: Self.at(0))
      let older = try await ArktLaunchTests.backup(database, location, at: 1)
      try database.close()
      let newest = TestSidebars.make("spoiled")
      try await Self.seed(newest, location)
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(2), migrator: Self.spoiling("spoiled"))
      defer { try? state.database.close() }
      guard case .restoredFromBackup(older.lastPathComponent, _) = state.outcome else {
        Issue.record("unexpected outcome \(state.outcome)")
        return
      }
      let copy = try #require(try Self.kept(location).first)
      #expect(try PreUpdateBackupTests.stored(copy).body == SidebarStorageFormat.encode(newest))
    }
  }

  /// A stop after the live file was set aside, before a new one was there: the next launch finds the same and still has
  /// one copy.
  @Test func aLaunchAfterAStopKeepsTheOneCopy() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      try await Self.seed(TestSidebars.make("before"), location)
      for second in 1...3 {
        try await ArktLaunch.openAndLoad(location, now: Self.at(Double(second)), migrator: Self.spoiling())
          .database.close()
        #expect(try Self.kept(location).map(\.lastPathComponent) == [Backups.fileName(for: Self.at(1))])
        try FileManager.default.removeItem(at: location.databaseURL)
      }
    }
  }

  // MARK: - Sidebar format 7

  /// A database with the frozen format 6 document, as the version before profiles left it.
  static func seedV6(_ location: DatabaseLocation) throws -> Data {
    let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("SidebarModelTests/Fixtures/sidebar-v6.json")
    let body = try Data(contentsOf: fixture)
    try store(body, in: location)
    return body
  }

  static func store(_ body: Data, in location: DatabaseLocation) throws {
    let queue = try DatabaseQueue(path: location.databaseURL.path)
    defer { try? queue.close() }
    try ArktDatabase.migrator.migrate(queue)
    try queue.write {
      try $0.execute(
        sql: "INSERT INTO sidebar_snapshot (id, format_version, saved_at, sha256, body) VALUES (1, 6, 0, ?, ?)",
        arguments: [SidebarStore.sha256(body), body])
    }
  }

  /// Old database in, same sidebar out. Until the first save the file stays in format 6, so the older version can still
  /// open it, and launches that stop before a save make one copy.
  @Test func aFormat6SidebarStaysTheSame() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let body = try Self.seedV6(location)
      for second in 1...3 {
        try await ArktLaunch.openAndLoad(location, now: Self.at(Double(second))).database.close()
        #expect(try PreUpdateBackupTests.stored(location.databaseURL) == (6, body))
      }
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(4))
      let sidebar = try #require(state.sidebar)
      #expect(sidebar == (try SidebarStorageFormat.decode(body)))
      #expect(sidebar.spaceOrder.map { sidebar.spaces[$0]?.profile } == ["default", "work"])
      #expect(sidebar.profiles == [.default, Profile(id: "work", name: "work", color: 1)])
      #expect(try await SidebarStore(database: state.database).save(sidebar, at: Self.at(5)) == .written)
      let backup = try await ArktLaunchTests.backup(state.database, location, at: 6)
      try state.database.close()

      #expect(try PreUpdateBackupTests.stored(location.databaseURL).version == SidebarStorageFormat.currentVersion)
      let copies = try PreUpdateBackupTests.preUpdate(location)
      #expect(copies.map(\.lastPathComponent) == [Backups.fileName(for: Self.at(1))])
      #expect(try PreUpdateBackupTests.stored(try #require(copies.first)) == (6, body))
      let reopened = try await ArktLaunch.openAndLoad(location, now: Self.at(7))
      defer { try? reopened.database.close() }
      #expect(reopened.sidebar == sidebar)
      #expect(try SidebarStorageFormat.decode(try #require(try PreUpdateBackupTests.stored(backup).body)) == sidebar)
    }
  }

  /// `Kept` cannot be made: the launch goes on, and the copy stays where it was.
  @Test func aCopyThatCannotBeMovedDoesNotBlockTheLaunch() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      try await Self.seed(TestSidebars.make("before"), location)
      try FileManager.default.createDirectory(at: location.preUpdateBackupsDirectory, withIntermediateDirectories: true)
      try Data().write(to: location.keptBackupsDirectory)
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(1), migrator: Self.spoiling())
      defer { try? state.database.close() }
      guard case .recreatedEmpty = state.outcome else {
        Issue.record("unexpected outcome \(state.outcome)")
        return
      }
      #expect(try PreUpdateBackupTests.preUpdate(location).map(\.lastPathComponent)
        == [Backups.fileName(for: Self.at(1))])
    }
  }

  /// A format 6 document this build cannot read: the untouched file is set aside, and `Kept` has a copy of it, newer
  /// than one from an earlier update that does not load either. That one is kept with a wrong write version too, which
  /// a launch puts right (#1170).
  @Test(arguments: [false, true])
  func aFormat6SidebarThatDoesNotLoadIsTheNewestKeptCopy(hasWrongWriteVersion: Bool) async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let old = location.preUpdateBackupsDirectory.appendingPathComponent(Backups.fileName(for: Self.at(0)))
      try FileManager.default.createDirectory(at: location.preUpdateBackupsDirectory, withIntermediateDirectories: true)
      try PreUpdateBackupTests.putUndecodable(at: old)
      if hasWrongWriteVersion { try corrupt(old, at: 18, with: [9]) }
      let body = Data(#"{"favorites":[],"spaces":[{"bad":1}],"version":6}"#.utf8)
      try Self.store(body, in: location)
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(1))
      defer { try? state.database.close() }
      guard case .recreatedEmpty(let name?) = state.outcome else {
        Issue.record("unexpected outcome \(state.outcome)")
        return
      }
      #expect(try PreUpdateBackupTests.stored(directory.appendingPathComponent(name)) == (6, body))
      let kept = try Self.kept(location)
      #expect(kept.map(\.lastPathComponent) == [Self.at(1), Self.at(0)].map(Backups.fileName))
      #expect(try PreUpdateBackupTests.stored(try #require(kept.first)) == (6, body))
      #expect(try PreUpdateBackupTests.preUpdate(location).isEmpty)
    }
  }

  /// Profiles and the Spaces and Favorites that name them come back from a backup.
  @Test func aBackupKeepsTheProfiles() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(0))
      var sidebar = TestSidebars.make("a")
      let work = try sidebar.addProfile(name: "Work")
      sidebar.addSpace(title: "Work", profile: work)
      try sidebar.addTab(url: URL(string: "https://example.com/w")!, title: "W", in: .favorites(profile: work))
      _ = try await SidebarStore(database: state.database).save(sidebar, at: Self.at(1))
      _ = try await ArktLaunchTests.backup(state.database, location, at: 2)
      try sidebar.renameProfile(work, to: "Job")
      _ = try await SidebarStore(database: state.database).save(sidebar, at: Self.at(3))
      #expect(try await state.database.makeBackup(in: location, now: Self.at(4)) != nil)  // a new name is a change
      try state.database.close()
      try FileManager.default.removeItem(at: location.databaseURL)
      let restored = try await ArktLaunch.openAndLoad(location, now: Self.at(5))
      defer { try? restored.database.close() }
      #expect(restored.sidebar == sidebar)
    }
  }
}
