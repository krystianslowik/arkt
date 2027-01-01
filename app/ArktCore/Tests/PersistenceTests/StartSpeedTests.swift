import Foundation
import GRDB
import Testing
@testable import Persistence
import Archive
import Boosts
import SidebarModel

/// What the files cost at the start of Arkt, in the order of `AppComposition.start` and split by phase. The window is
/// measured by the `StartSpeedTests` of ShellKit: only the app links both. Nothing is held under a limit; read the
/// numbers with one test in a process:
///
///     swift test --filter 'StartSpeedTests/start\('
@Suite(.serialized) struct StartSpeedTests {
  private static let now = Date(timeIntervalSinceReferenceDate: 800_100_000)

  /// A data folder as the last quit left it. `format`: the version of the stored sidebar.
  private static func fill(_ location: DatabaseLocation, with data: StartData,
                           format: Int = SidebarStorageFormat.currentVersion) async throws -> Sidebar {
    let sidebar = try data.sidebar()
    let state = try await ArktLaunch.openAndLoad(location, now: now - 100)
    _ = try await SidebarStore(database: state.database).save(sidebar, at: now - 90)
    _ = try await ArchiveStore(database: state.database).add(data.archive(), onConflict: .replace)
    if format != SidebarStorageFormat.currentVersion {
      let current = String(decoding: try SidebarStorageFormat.encode(sidebar), as: UTF8.self)
      let body = Data(current.replacing("\"version\":\(SidebarStorageFormat.currentVersion)",
                                        with: "\"version\":\(format)").utf8)
      try await state.database.writer.write {
        try $0.execute(sql: "UPDATE sidebar_snapshot SET format_version = ?, sha256 = ?, body = ?",
                       arguments: [format, SidebarStore.sha256(body), body])
      }
    }
    try state.database.close()
    let saved = try #require(await TabHistoryStore.open(in: location))
    try await saved.store.save(data.tabLists(of: sidebar).mapValues { $0 })
    try saved.store.writer.close()
    return sidebar
  }

  @Test(arguments: StartData.allCases) func start(_ data: StartData) async throws {
    try await start(data, format: SidebarStorageFormat.currentVersion)
  }

  /// The first start of a version with a newer sidebar format copies the database first (#1073).
  @Test func startAfterUpdate() async throws {
    try await start(.realistic, format: SidebarStorageFormat.currentVersion - 1)
  }

  private func start(_ data: StartData, format: Int) async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let sidebar = try await Self.fill(location, with: data, format: format)
      let isUpdate = format != SidebarStorageFormat.currentVersion

      var meter = PhaseMeter()
      let state = try await ArktLaunch.openAndLoad(location, now: Self.now)
      meter.end("open-and-load")
      let settings = SettingsStore(database: state.database)
      _ = try await settings.loadRecoveryPages(at: Self.now)
      meter.end("recovery-pages")
      _ = try await BoostStore(database: state.database).loadBoosts()
      meter.end("boosts")
      let lists = await TabHistoryStore.open(in: location)
      meter.end("tab-lists")
      await state.database.finishUpdate()
      meter.end("finish-update")
      _ = try await settings.loadArcImportRecord()   // stands for the record of the first run, a row of the same table
      meter.end("settings-row")
      // From here on the window is open.
      let archive = try await ArchiveStore(database: state.database).items()
      meter.end("later-archive-for-icons")
      _ = try await state.database.makeBackup(in: location, now: Self.now)
      meter.end("later-backup")
      print(meter.summary("start.files.\(data)\(isUpdate ? ".update" : "")", upTo: "settings-row"))

      #expect(state.outcome == .opened)
      #expect(state.sidebar == sidebar)
      #expect(state.sidebar?.nodes.values.count { if case .tab = $0.kind { true } else { false } }
        == data.tabCount + data.favoriteCount)
      #expect(lists?.lists.count == data.listCount)
      #expect(archive.items.count == data.archivedCount)
      #expect(try Backups.list(in: location.preUpdateBackupsDirectory).count == (isUpdate ? 1 : 0))
      #expect(try Backups.list(in: location.backupsDirectory).count == 1)
      try lists?.store.writer.close()
      try state.database.close()
    }
  }

  /// `open-and-load` in its parts.
  @Test(arguments: StartData.allCases) func openParts(_ data: StartData) async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let sidebar = try await Self.fill(location, with: data)
      var meter = PhaseMeter()
      let database = try ArktDatabase.open(at: location.databaseURL)
      meter.end("open-check-migrations")
      let stored = try #require(try await database.writer.read { try SidebarStore.fetchStored($0) })
      meter.end("read")
      let body = try SidebarStore.checkedBody(stored)
      meter.end("checksum")
      let loaded = try SidebarStorageFormat.decode(body)
      meter.end("decode")
      print(meter.summary("start.open.\(data)", upTo: "decode") + " bytes=\(body.count)")
      #expect(loaded == sidebar)
      try database.close()
    }
  }
}
