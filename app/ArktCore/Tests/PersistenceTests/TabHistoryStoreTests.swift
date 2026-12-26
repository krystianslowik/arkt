import Foundation
import GRDB
import SidebarModel
import Testing

@testable import Persistence

/// The file with the back and forward lists (#612).
@Suite struct TabHistoryStoreTests {
  private struct World: ~Copyable {
    let location: DatabaseLocation
    var file: URL { TabHistoryStore.fileURL(in: location) }

    init() {
      let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("arkt-tab-history-\(UUID().uuidString)")
      location = DatabaseLocation(directory: folder)
    }
    deinit { try? FileManager.default.removeItem(at: location.directory) }
  }

  private func list(_ names: String...) throws -> SavedTabHistory {
    try #require(SavedTabHistory(
      entries: names.map { .init(url: URL(string: "https://\($0).example/")!, title: $0) }, current: 0,
      changed: Date(timeIntervalSinceReferenceDate: 800_000_000)))
  }

  @Test func listsComeBackAndADeletedOneIsGone() async throws {
    let world = World()
    let (first, second) = (UUID(), UUID())
    let opened = try #require(await TabHistoryStore.open(in: world.location))
    #expect(opened.lists.isEmpty)
    try await opened.store.save([first: list("a", "b"), second: list("c", "d")])
    try await opened.store.save([first: list("a", "e"), second: nil])
    try opened.store.writer.close()

    let again = try #require(await TabHistoryStore.open(in: world.location))
    #expect(again.lists == [first: try list("a", "e")])
  }

  @Test func aRemovedFileIsGoneAndRemovingNoneIsFine() async throws {
    let world = World()
    await TabHistoryStore.remove(in: world.location)
    let opened = try #require(await TabHistoryStore.open(in: world.location))
    try await opened.store.save([UUID(): list("a", "b")])
    try opened.store.writer.close()
    await TabHistoryStore.remove(in: world.location)
    #expect(!FileManager.default.fileExists(atPath: world.file.path))
  }

  @Test func onlyTheUserReadsTheFileAndTimeMachineLeavesItOut() async throws {
    let world = World()
    try ArktDatabase.createPrivateDirectory(at: world.location.directory)
    // Also for a file that was made readable meanwhile.
    #expect(FileManager.default.createFile(atPath: world.file.path, contents: nil,
                                           attributes: [.posixPermissions: 0o644]))
    _ = try #require(await TabHistoryStore.open(in: world.location))
    let mode = try FileManager.default.attributesOfItem(atPath: world.file.path)[.posixPermissions] as? Int
    #expect(mode == 0o600)
    #expect(try world.file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
  }

  @Test func aDeletedAddressIsNotLeftInTheFile() async throws {
    let world = World()
    let node = UUID()
    let opened = try #require(await TabHistoryStore.open(in: world.location))
    try await opened.store.save([node: list("secret-address", "b")])
    #expect(try Data(contentsOf: world.file).range(of: Data("secret-address".utf8)) != nil)
    try await opened.store.save([node: nil])
    #expect(try Data(contentsOf: world.file).range(of: Data("secret-address".utf8)) == nil)
  }

  @Test(arguments: ["not a database", ""]) func aDamagedFileIsMadeAnew(_ content: String) async throws {
    let world = World()
    try ArktDatabase.createPrivateDirectory(at: world.location.directory)
    try Data(content.utf8).write(to: world.file)
    let opened = try #require(await TabHistoryStore.open(in: world.location))
    #expect(opened.lists.isEmpty)
    try await opened.store.save([UUID(): list("a", "b")])
    #expect(try FileManager.default.contentsOfDirectory(atPath: world.location.directory.path)
      == [TabHistoryStore.fileName])
  }

  @Test func aFileOfAnotherFormatIsMadeAnew() async throws {
    let world = World()
    let node = UUID()
    let opened = try #require(await TabHistoryStore.open(in: world.location))
    try await opened.store.save([node: list("a", "b")])
    try await opened.store.writer.write { try $0.execute(sql: "PRAGMA user_version = 99") }
    try opened.store.writer.close()
    #expect(try #require(await TabHistoryStore.open(in: world.location)).lists.isEmpty)
  }

  @Test func aDamagedRowGoesAndTheOthersStay() async throws {
    let world = World()
    let node = UUID()
    let opened = try #require(await TabHistoryStore.open(in: world.location))
    try await opened.store.save([node: list("a", "b")])
    try await opened.store.writer.write { db in
      try db.execute(sql: "INSERT INTO tab_history VALUES ('x', x'00'), (?, x'7b7d')", arguments: [UUID().uuidString])
    }
    try opened.store.writer.close()
    let again = try #require(await TabHistoryStore.open(in: world.location))
    #expect(Array(again.lists.keys) == [node])
    #expect(try await again.store.writer.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM tab_history") } == 1)
  }

  /// A folder in the file's place that cannot be replaced: no store, and no error for the launch.
  @Test func aFileThatCannotBeMadeLeavesArktWithoutLists() async throws {
    let world = World()
    try Data().write(to: world.location.directory)       // the data folder is a file
    #expect(await TabHistoryStore.open(in: world.location) == nil)
  }
}
