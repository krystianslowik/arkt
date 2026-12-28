import Archive
import Foundation
import GRDB
import Testing
@testable import Persistence
import SidebarModel

struct ArchiveStoreTests {
  static func at(_ seconds: Double) -> Date { Date(timeIntervalSinceReferenceDate: 800_000_000 + seconds) }

  static func tab(
    _ title: String, url: String, source: ArchiveSource, reason: ArchiveReason = .manual,
    section: ArchivedSection? = nil, at seconds: Double, id: NodeID = NodeID()
  ) -> ArchivedItem {
    let snapshot = NodeSnapshot(
      id: id, kind: .tab(TabItem(url: URL(string: url)!, title: title)), createdAt: Self.at(0.25))
    return ArchivedItem(
      reason: reason, archivedAt: Self.at(seconds), source: source, section: section, snapshot: snapshot)
  }

  @Test func addThenFetchNewestFirst() async throws {
    let store = ArchiveStore(database: try ArktDatabase.inMemory())
    let old = Self.tab("Old", url: "https://example.com/o", source: .unknown, at: 1)
    let new = Self.tab("New", url: "https://example.com/n", source: .unknown, at: 2.5)
    #expect(try await store.add([old, new], onConflict: .replace) == 2)
    #expect(try await store.items().items == [new, old])
    #expect(try await store.count() == 2)
    #expect(try await store.items(limit: 1).items == [new])
  }

  /// #610: in the format every build reads. A build that does not know the profile finds the page as before.
  @Test func theProfileOfALittleArktPageIsKeptInTheSameFormat() async throws {
    let database = try ArktDatabase.inMemory()
    let store = ArchiveStore(database: database)
    var item = Self.tab("Little", url: "https://example.com/l", source: .littleArc, at: 1)
    item.profile = "work"
    #expect(try await store.add([item], onConflict: .replace) == 1)
    #expect(try await store.items().items == [item])
    let row = try #require(try await database.writer.read { db in
      try Row.fetchOne(db, sql: "SELECT format_version, snapshot FROM archived_item").map {
        (version: $0["format_version"] as Int?, body: $0["snapshot"] as Data?)
      }
    })
    #expect(row.version == 1)
    #expect(try SidebarStorageFormat.makeDecoder().decode(NodeSnapshot.self, from: try #require(row.body))
            == item.snapshot)
  }

  /// #610: a tab archived before its Space was deleted, and the Space's own tabs, still know the profile after a restart.
  @Test func theRowsOfADeletedSpaceKnowItsProfileAfterARestart() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("arkt.sqlite")
    var sidebar = Sidebar()
    let work = try sidebar.addProfile(name: "Work")
    let home = sidebar.addSpace(title: "Home"), old = sidebar.addSpace(title: "Old", profile: work)
    let office = sidebar.addSpace(title: "Office", profile: work)
    let url = try #require(URL(string: "https://example.com/a"))
    let before = try sidebar.addTab(url: url, title: "Before", in: .today(old))
    _ = try sidebar.addTab(url: url, title: "With it", in: .pinned(old))
    var items = [try Archiver.archive(before, from: &sidebar, reason: .auto, at: Self.at(1))]
    items += Archiver.removeSpace(old, from: &sidebar, at: Self.at(2))
    do {
      let database = try ArktDatabase.open(at: file)
      _ = try await ArchiveStore(database: database).add(items, onConflict: .replace)
      try database.close()
    }
    let read = try await ArchiveStore(database: try ArktDatabase.open(at: file)).items().items
    #expect(read.count == 2)
    for item in read {
      #expect(item.profile == work)
      #expect(Archiver.destination(of: item, in: sidebar, fallbackSpace: home).location == .today(office))
    }
  }

  /// A row from before, and one whose profile cannot be read: Default's page, and never a lost one.
  @Test(arguments: ["", ",\"profile\":7"])
  func aLittleArktRowWithoutAProfileIsRead(_ added: String) async throws {
    let database = try ArktDatabase.inMemory()
    let store = ArchiveStore(database: database)
    let item = Self.tab("Little", url: "https://example.com/l", source: .littleArc, at: 1)
    _ = try await store.add([item], onConflict: .replace)
    let plain = String(decoding: try SidebarStorageFormat.makeEncoder().encode(item.snapshot), as: UTF8.self)
    let body = Data((String(plain.dropLast()) + added + "}").utf8)
    try await database.writer.write { try $0.execute(sql: "UPDATE archived_item SET snapshot = ?", arguments: [body]) }
    #expect(try await store.items().items == [item])
  }

  /// #612: neither in the snapshot, nor in the address and search columns, also for a tab inside a folder.
  @Test func aUserNameAndPasswordInAnAddressAreNotWritten() async throws {
    let database = try ArktDatabase.inMemory()
    let store = ArchiveStore(database: database)
    let tab = Self.tab("Page", url: "https://someone:secret@example.com/a", source: .unknown, at: 2)
    let folder = ArchivedItem(
      reason: .manual, archivedAt: Self.at(1), source: .unknown, section: nil,
      snapshot: NodeSnapshot(kind: .folder(FolderItem(title: "Folder")), createdAt: Self.at(0),
                             children: [tab.snapshot.withFreshIDs()]))
    #expect(try await store.add([tab, folder], onConflict: .replace) == 2)
    let rows = try await database.writer.read { db in
      try Row.fetchAll(db, sql: "SELECT url, CAST(snapshot AS TEXT) AS body, search_text FROM archived_item")
        .map { [$0["url"] as String?, $0["body"] as String?, $0["search_text"] as String?] }
    }
    #expect(rows.count == 2)
    for text in rows.joined().compactMap({ $0 }) {
      #expect(!text.contains("someone") && !text.contains("secret"))
    }
    let items = try await store.items().items
    #expect(items.map(\.id) == [tab.id, folder.id])
    #expect(items.first?.url?.absoluteString == "https://example.com/a")
  }

  /// Entries archived in one call are a microsecond apart (#1085): the dates come back exactly, and the last archived
  /// stands on top, against the order of the ids, also after the database was closed and in pages.
  @Test func entriesAMicrosecondApartKeepTheirOrder() async throws {
    try await withTemporaryDirectory { directory in
      let url = directory.appendingPathComponent("arkt.sqlite")
      let run = (0..<1000).map { index in
        Self.tab("T\(index)", url: "https://example.com/\(index)", source: .unknown, at: Double(index) * 0.000_001,
                 id: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index))!)
      }
      let next = Self.tab("Next", url: "https://example.com/next", source: .unknown, at: 0.002)
      let expected = [next] + run.reversed()
      let first = try ArktDatabase.open(at: url)
      _ = try await ArchiveStore(database: first).add(run, onConflict: .replace)
      _ = try await ArchiveStore(database: first).add([next], onConflict: .replace)
      #expect(try await ArchiveStore(database: first).items().items == expected)
      try first.close()

      let second = try ArktDatabase.open(at: url)
      #expect(try await ArchiveStore(database: second).items().items == expected)
      #expect(try await ArchiveStore(database: second).items(limit: 200).items == Array(expected.prefix(200)))
      try second.close()
    }
  }

  /// The entries of a deleted Space follow its rows, the last one on top, also after the database was closed (#1110).
  @Test func entriesOfARemovedSpaceKeepTheirOrder() async throws {
    try await withTemporaryDirectory { directory in
      let url = directory.appendingPathComponent("arkt.sqlite")
      var sidebar = Sidebar()
      let space = sidebar.addSpace(title: "Work")
      var rows: [NodeID] = []
      for section in [Location.pinned(space), .today(space)] {
        for index in 0..<10 {
          let page = URL(string: "https://example.com/\(index)")!
          rows.append(try sidebar.addTab(url: page, title: "T\(index)", in: section))
        }
      }
      let items = Archiver.removeSpace(space, from: &sidebar, at: Self.at(0))
      let first = try ArktDatabase.open(at: url)
      _ = try await ArchiveStore(database: first).add(items, onConflict: .replace)
      try first.close()

      let second = try ArktDatabase.open(at: url)
      #expect(try await ArchiveStore(database: second).items().items.map(\.id) == rows.reversed())
      try second.close()
    }
  }

  /// `.keepExisting` (Arc re-import): a repeat is ignored and the stored entry is kept, also within one batch.
  @Test func keepExistingIgnoresRepeats() async throws {
    let store = ArchiveStore(database: try ArktDatabase.inMemory())
    let id = NodeID()
    let first = Self.tab("A", url: "https://example.com/a", source: .unknown, at: 1, id: id)
    let newer = Self.tab("B", url: "https://example.com/b", source: .littleArc, reason: .auto, at: 2, id: id)
    #expect(try await store.add([first], onConflict: .keepExisting) == 1)
    #expect(try await store.add([newer], onConflict: .keepExisting) == 0)
    #expect(try await store.add([newer, newer], onConflict: .keepExisting) == 0)
    #expect(try await store.items().items == [first])
    let other = Self.tab("C", url: "https://example.com/c", source: .unknown, at: 3)
    #expect(try await store.add([other, other, first], onConflict: .keepExisting) == 1)
    #expect(try await store.count() == 2)
  }

  /// `.replace` (the default, app archive events): the newest write of an id wins, every column included.
  @Test func replaceOverwritesTheStoredEntry() async throws {
    let store = ArchiveStore(database: try ArktDatabase.inMemory())
    let id = NodeID()
    let first = Self.tab("A", url: "https://example.com/a", source: .space(SpaceID()), section: .today, at: 1, id: id)
    let newer = Self.tab(
      "B", url: "https://example.com/b", source: .littleArc, reason: .auto, section: .favorites(profile: "p"), at: 2,
      id: id)
    #expect(try await store.add([first], onConflict: .replace) == 1)
    #expect(try await store.add([newer], onConflict: .replace) == 1)
    #expect(try await store.items().items == [newer])
    #expect(try await store.items(matching: ArchiveFilter(text: "example.com/b")).items == [newer])
    #expect(try await store.items(matching: ArchiveFilter(text: "example.com/a")).items.isEmpty)
    #expect(try await store.count() == 1)
  }

  /// D4a F1: the section an item was archived from survives the store, for every kind and for nil (unknown).
  @Test(arguments: [nil, .pinned, .today, .favorites(profile: "Work profile")] as [ArchivedSection?])
  func sectionRoundTrips(_ section: ArchivedSection?) async throws {
    let store = ArchiveStore(database: try ArktDatabase.inMemory())
    let source: ArchiveSource = section == nil ? .unknown : .space(SpaceID())
    let item = Self.tab("A", url: "https://example.com/a", source: source, section: section, at: 1)
    _ = try await store.add([item], onConflict: .replace)
    let stored = try await store.items().items
    #expect(stored == [item])
    #expect(stored.first?.section == section)
  }

  /// The table rejects section and source columns that disagree, so a damaged write cannot slip in.
  @Test func schemaRejectsInconsistentSectionAndSourceColumns() async throws {
    let database = try ArktDatabase.inMemory()
    let insert = { (sourceKind: String, spaceID: String?, sectionKind: String?, profile: String?) in
      try await database.writer.write { db in
        try db.execute(
          sql: """
            INSERT INTO archived_item (id, format_version, reason, archived_at, source_kind, source_space_id,
              section_kind, section_profile, title, url, snapshot)
            VALUES (?, 1, 'manual', 0, ?, ?, ?, ?, 't', NULL, x'7b7d')
            """,
          arguments: [UUID().uuidString, sourceKind, spaceID, sectionKind, profile])
      }
    }
    await #expect(throws: DatabaseError.self) { try await insert("unknown", nil, "favorites", nil) }
    await #expect(throws: DatabaseError.self) { try await insert("unknown", nil, "pinned", "p") }
    await #expect(throws: DatabaseError.self) { try await insert("unknown", nil, nil, "p") }
    await #expect(throws: DatabaseError.self) { try await insert("unknown", nil, "elsewhere", nil) }
    await #expect(throws: DatabaseError.self) { try await insert("space", nil, nil, nil) }
    await #expect(throws: DatabaseError.self) { try await insert("littleArc", UUID().uuidString, nil, nil) }
    await #expect(throws: Never.self) { try await insert("space", UUID().uuidString, "favorites", "p") }
  }

  @Test func archivedItemTableIsStrict() async throws {
    let database = try ArktDatabase.inMemory()
    let strict = try await database.writer.read { db in
      try Row.fetchOne(db, sql: "SELECT strict FROM pragma_table_list WHERE name = 'archived_item'")?["strict"]
        as Int?
    }
    #expect(strict == 1)
  }

  /// BH-088: filter by Space.
  @Test func filtersBySpace() async throws {
    let store = ArchiveStore(database: try ArktDatabase.inMemory())
    let (s1, s2) = (SpaceID(), SpaceID())
    let a = Self.tab("A", url: "https://example.com/a", source: .space(s1), at: 1)
    let b = Self.tab("B", url: "https://example.com/b", source: .space(s2), at: 2)
    _ = try await store.add([a, b], onConflict: .replace)
    #expect(try await store.items(matching: ArchiveFilter(source: .space(s1))).items == [a])
  }

  /// BH-088, BH-138: filter by Little Arc.
  @Test func filtersByLittleArc() async throws {
    let store = ArchiveStore(database: try ArktDatabase.inMemory())
    let little = Self.tab("L", url: "https://example.com/l", source: .littleArc, at: 1)
    let other = Self.tab("U", url: "https://example.com/u", source: .unknown, at: 2)
    _ = try await store.add([little, other], onConflict: .replace)
    #expect(try await store.items(matching: ArchiveFilter(source: .littleArc)).items == [little])
  }

  /// BH-088: filter by close type.
  @Test func filtersByReason() async throws {
    let store = ArchiveStore(database: try ArktDatabase.inMemory())
    let auto = Self.tab("Auto", url: "https://example.com/1", source: .unknown, reason: .auto, at: 1)
    let manual = Self.tab("Manual", url: "https://example.com/2", source: .unknown, at: 2)
    _ = try await store.add([auto, manual], onConflict: .replace)
    #expect(try await store.items(matching: ArchiveFilter(reason: .auto)).items == [auto])
  }

  /// BH-087: search matches title or URL, case-insensitively; LIKE wildcards in the query are literal.
  @Test func textSearchMatchesTitleAndURL() async throws {
    let store = ArchiveStore(database: try ArktDatabase.inMemory())
    let byTitle = Self.tab("Quarterly Report", url: "https://example.com/1", source: .unknown, at: 1)
    let byURL = Self.tab("x", url: "https://docs.example.org/report", source: .unknown, at: 2)
    let percent = Self.tab("100% done", url: "https://example.com/3", source: .unknown, at: 3)
    let backslash = Self.tab("a\\b", url: "https://example.com/4", source: .unknown, at: 4)
    _ = try await store.add([byTitle, byURL, percent, backslash], onConflict: .replace)
    #expect(try await store.items(matching: ArchiveFilter(text: "REPORT")).items == [byURL, byTitle])
    #expect(try await store.items(matching: ArchiveFilter(text: "0%")).items == [percent])
    #expect(try await store.items(matching: ArchiveFilter(text: "_")).items.isEmpty)
    #expect(try await store.items(matching: ArchiveFilter(text: "a\\b")).items == [backslash])
    #expect(try await store.items(matching: ArchiveFilter(text: "")).items.count == 4)
  }

  @Test func filtersCombine() async throws {
    let store = ArchiveStore(database: try ArktDatabase.inMemory())
    let space = SpaceID()
    let match = Self.tab("Report", url: "https://example.com/1", source: .space(space), reason: .auto, at: 1)
    _ = try await store.add([
      match,
      Self.tab("Report", url: "https://example.com/2", source: .space(space), at: 2),
      Self.tab("Report", url: "https://example.com/3", source: .littleArc, reason: .auto, at: 3),
      Self.tab("Other", url: "https://example.com/4", source: .space(space), reason: .auto, at: 4),
    ], onConflict: .replace)
    let filter = ArchiveFilter(source: .space(space), reason: .auto, text: "report")
    #expect(try await store.items(matching: filter).items == [match])
  }

  @Test func removeDeletesRestoredItems() async throws {
    let store = ArchiveStore(database: try ArktDatabase.inMemory())
    let a = Self.tab("A", url: "https://example.com/a", source: .unknown, at: 1)
    let b = Self.tab("B", url: "https://example.com/b", source: .unknown, at: 2)
    _ = try await store.add([a, b], onConflict: .replace)
    try await store.remove([])
    try await store.remove([a.id, NodeID()])
    #expect(try await store.items().items == [b])
  }

  /// BH-087: Clear Archive.
  @Test func removeAllClearsTheArchive() async throws {
    let store = ArchiveStore(database: try ArktDatabase.inMemory())
    _ = try await store.add([Self.tab("A", url: "https://example.com/a", source: .unknown, at: 1)], onConflict: .replace)
    try await store.removeAll()
    #expect(try await store.count() == 0)
  }

  /// Archive rows carry the snapshot's own format version, not the sidebar document's: sidebar format 2 (Space icons)
  /// did not change `NodeSnapshot`. Snapshot format 2 adds a node icon (#339) and format 3 a split's title (#787);
  /// each row is stamped with the oldest version that holds it, so older builds keep reading every row they can.
  @Test func archivedRowsAreStampedWithTheSnapshotFormatVersion() async throws {
    let database = try ArktDatabase.inMemory()
    let store = ArchiveStore(database: database)
    var item = Self.tab("A", url: "https://example.com/a", source: .unknown, at: 1)
    item.snapshot.customIcon = .symbol("star")
    _ = try await store.add([item], onConflict: .replace)
    let itemID = item.id
    let stamped = try await database.writer.read { db in
      try Int.fetchOne(
        db, sql: "SELECT format_version FROM archived_item WHERE id = ?", arguments: [itemID.uuidString])
    }
    #expect(stamped == 2, "a node icon needs version 2, and nothing newer")
    #expect(ArchiveStore.snapshotFormatVersion == 3)
    #expect(try await store.items().items == [item])
  }

  /// Frozen payload emitted by the format-1 encoder at e8380ee, before node icon overrides existed.
  /// Insert the old bytes directly so this test cannot silently adopt the current snapshot encoding.
  @Test func formatOneSnapshotWithoutCustomIconsRemainsReadable() async throws {
    let database = try ArktDatabase.inMemory()
    let store = ArchiveStore(database: database)
    let rootID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    let childID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
    let body = Data(#"""
      {"children":[{"children":[],"createdAt":800000000.25,
      "id":"00000000-0000-0000-0000-000000000002",
      "kind":{"tab":{"title":"Legacy tab","url":"https://example.com/legacy"},"type":"tab"}}],
      "createdAt":800000000,"id":"00000000-0000-0000-0000-000000000001",
      "kind":{"folder":{"title":"Legacy folder"},"type":"folder"}}
      """#.utf8)
    try await database.writer.write { db in
      try db.execute(
        sql: """
          INSERT INTO archived_item (id, format_version, reason, archived_at, source_kind, title, snapshot)
          VALUES (?, 1, 'manual', 800000001, 'unknown', 'Legacy folder', ?)
          """,
        arguments: [rootID.uuidString, body])
    }
    let child = NodeSnapshot(
      id: childID, kind: .tab(TabItem(url: URL(string: "https://example.com/legacy")!, title: "Legacy tab")),
      createdAt: Self.at(0.25))
    let snapshot = NodeSnapshot(
      id: rootID, kind: .folder(FolderItem(title: "Legacy folder")), createdAt: Self.at(0), children: [child])
    let expected = ArchivedItem(reason: .manual, archivedAt: Self.at(1), source: .unknown, snapshot: snapshot)

    #expect(try await store.items() == ArchivePage(items: [expected], unreadable: 0))
    let version = try await database.writer.read { db in
      try Int.fetchOne(db, sql: "SELECT format_version FROM archived_item WHERE id = ?", arguments: [rootID.uuidString])
    }
    #expect(version == 1)
  }

  @Test func unreadableRowsAreSkipped() async throws {
    let database = try ArktDatabase.inMemory()
    let store = ArchiveStore(database: database)
    let good = Self.tab("A", url: "https://example.com/a", source: .unknown, at: 1)
    _ = try await store.add([good], onConflict: .replace)
    let mismatchedID = try SidebarStorageFormat.makeEncoder().encode(good.snapshot)
    let newer = Self.tab("N", url: "https://example.com/n", source: .unknown, at: 2)
    let newerBody = try SidebarStorageFormat.makeEncoder().encode(newer.snapshot)
    try await database.writer.write { db in
      // Undecodable snapshot, a newer format version, and a snapshot whose id is not the row's id.
      try db.execute(
        sql: """
          INSERT INTO archived_item (id, format_version, reason, archived_at, source_kind, title, snapshot)
          VALUES (?, 1, 'manual', 0, 'unknown', 't', x'00'),
                 (?, 99, 'manual', 0, 'unknown', 't', ?),
                 (?, 1, 'manual', 0, 'unknown', 't', ?)
          """,
        arguments: [
          UUID().uuidString, newer.id.uuidString, newerBody, UUID().uuidString, mismatchedID,
        ])
    }
    #expect(try await store.items() == ArchivePage(items: [good], unreadable: 3))
    #expect(try await store.count() == 4)
  }

  /// A renamed split keeps its name in the Archive, so a restore brings it back named (#787).
  @Test func aSplitTitleRoundTrips() async throws {
    let store = ArchiveStore(database: try ArktDatabase.inMemory())
    let pane = NodeSnapshot(kind: .tab(TabItem(url: URL(string: "https://example.com/p")!, title: "P")),
                            createdAt: Self.at(0))
    let split = NodeSnapshot(
      kind: .split(SplitItem(orientation: .vertical, widthFactors: [0.5, 0.5], title: "Research")),
      createdAt: Self.at(0), children: [pane, pane.withFreshIDs()])
    let item = ArchivedItem(reason: .manual, archivedAt: Self.at(1), source: .unknown, snapshot: split)
    _ = try await store.add([item], onConflict: .replace)
    #expect(try await store.items().items == [item])
  }

  /// Each row is stamped with the oldest version that holds it: 3 when a split somewhere in its snapshot has a title,
  /// else 2 when a node has a custom icon, else 1. An unnamed split, a named split inside a folder and an icon are
  /// told apart.
  @Test func eachRowIsStampedWithTheOldestVersionThatHoldsIt() async throws {
    let database = try ArktDatabase.inMemory()
    let store = ArchiveStore(database: database)
    let pane = NodeSnapshot(kind: .tab(TabItem(url: URL(string: "https://example.com/p")!, title: "P")),
                            createdAt: Self.at(0))
    func split(_ title: String?) -> NodeSnapshot {
      NodeSnapshot(kind: .split(SplitItem(orientation: .horizontal, widthFactors: [0.5, 0.5], title: title)),
                   createdAt: Self.at(0), children: [pane.withFreshIDs(), pane.withFreshIDs()])
    }
    let unnamed = ArchivedItem(reason: .manual, archivedAt: Self.at(1), source: .unknown, snapshot: split(nil))
    let named = ArchivedItem(reason: .manual, archivedAt: Self.at(2), source: .unknown, snapshot: split("Research"))
    let folder = NodeSnapshot(kind: .folder(FolderItem(title: "F")), createdAt: Self.at(0),
                              children: [pane.withFreshIDs(), split("Inner")])
    let nested = ArchivedItem(reason: .manual, archivedAt: Self.at(3), source: .unknown, snapshot: folder)
    var iconSnapshot = split(nil)
    iconSnapshot.children[0].customIcon = .symbol("star")
    let iconOnly = ArchivedItem(reason: .manual, archivedAt: Self.at(4), source: .unknown, snapshot: iconSnapshot)
    var bothSnapshot = split("Both")
    bothSnapshot.customIcon = .emoji("A")
    let both = ArchivedItem(reason: .manual, archivedAt: Self.at(5), source: .unknown, snapshot: bothSnapshot)
    _ = try await store.add([unnamed, named, nested, iconOnly, both], onConflict: .replace)
    let stamps = try await database.writer.read { db in
      try Dictionary(uniqueKeysWithValues: Row.fetchAll(db, sql: "SELECT id, format_version FROM archived_item")
        .map { (row: Row) -> (String, Int) in (row["id"], row["format_version"]) })
    }
    #expect(stamps == [unnamed.id.uuidString: 1, named.id.uuidString: 3, nested.id.uuidString: 3,
                       iconOnly.id.uuidString: 2, both.id.uuidString: 3])
    #expect(try await store.items().items == [both, iconOnly, nested, named, unnamed])
  }

  /// A split `title` key is not part of snapshot formats 1 and 2: such a row that holds one is read without it. A
  /// version 2 row keeps its node icons; a version 1 row has none in its format.
  @Test(arguments: [1, 2])
  func anOlderRowIgnoresASplitTitle(version: Int) async throws {
    let database = try ArktDatabase.inMemory()
    let store = ArchiveStore(database: database)
    let pane = NodeSnapshot(kind: .tab(TabItem(url: URL(string: "https://example.com/p")!, title: "P")),
                            createdAt: Self.at(0))
    var split = NodeSnapshot(
      kind: .split(SplitItem(orientation: .horizontal, widthFactors: [0.5, 0.5], title: "Research")),
      createdAt: Self.at(0), children: [pane, pane.withFreshIDs()])
    if version == 2 { split.children[0].customIcon = .symbol("star") }
    let item = ArchivedItem(reason: .manual, archivedAt: Self.at(1), source: .unknown, snapshot: split)
    _ = try await store.add([item], onConflict: .replace)
    let itemID = item.id
    try await database.writer.write { db in
      try db.execute(sql: "UPDATE archived_item SET format_version = ? WHERE id = ?",
                     arguments: [version, itemID.uuidString])
    }
    let read = try #require(try await store.items().items.first)
    guard case .split(let stored) = read.snapshot.kind else { Issue.record("not a split"); return }
    #expect(stored.title == nil)
    #expect(stored.widthFactors == [0.5, 0.5])
    #expect(read.snapshot.children[0].customIcon == (version == 2 ? SpaceIcon.symbol("star") : nil))
  }

  @Test func folderAndSplitSnapshotsRoundTrip() async throws {
    let store = ArchiveStore(database: try ArktDatabase.inMemory())
    func tab(_ title: String) -> NodeSnapshot {
      NodeSnapshot(
        kind: .tab(TabItem(
          url: URL(string: "https://example.com/\(title)")!, title: title, customTitle: "Custom \(title)",
          lastActiveAt: Self.at(0.125))),
        createdAt: Self.at(0.5))
    }
    let split = NodeSnapshot(
      kind: .split(SplitItem(orientation: .horizontal, widthFactors: [0.3, 0.7])), createdAt: Self.at(0),
      children: [tab("L"), tab("R")])
    let folder = NodeSnapshot(
      kind: .folder(FolderItem(title: "F")), createdAt: Self.at(0), children: [tab("C"), split])
    let items = [
      ArchivedItem(reason: .manual, archivedAt: Self.at(1), source: .space(SpaceID()), section: .pinned,
                   snapshot: folder),
      ArchivedItem(reason: .auto, archivedAt: Self.at(2), source: .space(SpaceID()), section: .today,
                   snapshot: split.withFreshIDs()),
    ]
    _ = try await store.add(items, onConflict: .replace)
    #expect(try await store.items().items == items.reversed())
  }

  /// The snapshot column holds the canonical D1 encoding of the snapshot (sorted keys, deterministic bytes).
  @Test func snapshotColumnIsTheCanonicalNodeSnapshotEncoding() async throws {
    let database = try ArktDatabase.inMemory()
    let item = Self.tab("A", url: "https://example.com/a/b", source: .unknown, at: 1)
    _ = try await ArchiveStore(database: database).add([item], onConflict: .replace)
    let stored = try await database.writer.read { db in
      try Data.fetchOne(db, sql: "SELECT snapshot FROM archived_item")
    }
    #expect(stored == (try SidebarStorageFormat.makeEncoder().encode(item.snapshot)))
  }

  @MainActor
  @Test func callsFromTheMainActorRunOffTheMainThread() async throws {
    let store = ArchiveStore(database: try ArktDatabase.inMemory())
    _ = try await store.add([Self.tab("A", url: "https://example.com/a", source: .unknown, at: 1)], onConflict: .replace)
    #expect(try await store.items().items.count == 1)
    #expect(try await store.count() == 1)
    try await store.removeAll()
  }

  /// An existing v1 file is backed up before `v2-archive` runs; a current file is not backed up again.
  @Test func openingAV1FileBacksItUpBeforeTheArchiveMigration() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let sidebar = TestSidebars.make("v1")
      do {
        let queue = try DatabaseQueue(path: location.databaseURL.path)
        try ArktDatabase.migrator.migrate(queue, upTo: "v1-sidebar")
        try queue.close()
        let v1 = try ArktDatabase(writer: DatabaseQueue(path: location.databaseURL.path))
        _ = try await SidebarStore(database: v1).save(sidebar, at: Self.at(1))
        try v1.close()
      }
      let first = try await ArktLaunch.openAndLoad(location, now: Self.at(5))
      #expect(first.outcome == .opened)
      #expect(first.sidebar == sidebar)
      #expect(try await first.database.writer.read { try ArktDatabase.migrator.completedMigrations($0) }
        == ["v1-sidebar", "v2-archive", "v3-settings", "v4-archive-search", "v5-archive-search-letters"])
      try first.database.close()

      let made = try Backups.list(in: location.preUpdateBackupsDirectory)
      #expect(made.count == 1)
      var readOnly = Configuration()
      readOnly.readonly = true
      let backup = try DatabaseQueue(path: try #require(made.first).path, configuration: readOnly)
      #expect(try await backup.read { try $0.tableExists("archived_item") } == false)
      #expect(try await backup.read { try ArktDatabase.migrator.completedMigrations($0) } == ["v1-sidebar"])
      try backup.close()

      let second = try await ArktLaunch.openAndLoad(location, now: Self.at(6))  // already current: no new backup
      try second.database.close()
      #expect(try Backups.list(in: location.preUpdateBackupsDirectory).count == 1)
    }
  }

  /// Archive rows are user data: a database holding only archived items is backed up, and the backup holds them.
  @Test func archiveOnlyDatabaseIsBackedUp() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(0))
      defer { try? state.database.close() }
      #expect(state.outcome == .created)
      _ = try await SidebarStore(database: state.database).save(Sidebar(), at: Self.at(1))
      let item = Self.tab("A", url: "https://example.com/a", source: .unknown, at: 1)
      _ = try await ArchiveStore(database: state.database).add([item], onConflict: .replace)
      let made = try #require(try await state.database.makeBackup(in: location, now: Self.at(2)))
      let backup = try ArktDatabase.open(at: made)
      defer { try? backup.close() }
      #expect(try await ArchiveStore(database: backup).items().items == [item])
    }
  }

  @Test func emptySidebarAndEmptyArchiveAreStillSkipped() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let state = try await ArktLaunch.openAndLoad(location, now: Self.at(0))
      defer { try? state.database.close() }
      #expect(try await state.database.makeBackup(in: location, now: Self.at(1)) == nil)  // no sidebar row
      _ = try await SidebarStore(database: state.database).save(Sidebar(), at: Self.at(2))
      #expect(try await state.database.makeBackup(in: location, now: Self.at(3)) == nil)  // empty sidebar row
      let item = Self.tab("A", url: "https://example.com/a", source: .unknown, at: 1)
      let store = ArchiveStore(database: state.database)
      _ = try await store.add([item], onConflict: .replace)
      try await store.remove([item.id])
      #expect(try await state.database.makeBackup(in: location, now: Self.at(4)) == nil)  // archive emptied again
      #expect(try Backups.list(in: location.backupsDirectory).isEmpty)
    }
  }

  /// An older schema without `archived_item` falls back to the sidebar check.
  @Test func v1SchemaWithoutArchiveTableFallsBackToTheSidebarCheck() async throws {
    let queue = try DatabaseQueue()
    try ArktDatabase.migrator.migrate(queue, upTo: "v1-sidebar")
    #expect(try Backups.Content(of: queue).isEmpty)
    _ = try await SidebarStore(database: ArktDatabase(writer: queue)).save(TestSidebars.make("a"), at: Self.at(1))
    #expect(try !Backups.Content(of: queue).isEmpty)
  }

  /// Writes a row whose snapshot does not decode.
  static func insertUnreadable(_ database: ArktDatabase, at seconds: Double) async throws {
    let archivedAt = Self.at(seconds).timeIntervalSinceReferenceDate
    try await database.writer.write { db in
      try db.execute(
        sql: """
          INSERT INTO archived_item (id, format_version, reason, archived_at, source_kind, title, snapshot)
          VALUES (?, 1, 'manual', ?, 'unknown', 't', x'00')
          """,
        arguments: [UUID().uuidString, archivedAt])
    }
  }

  /// A limited page skips unreadable rows, keeps fetching until it has `limit` readable items, and reports the skips.
  @Test func limitedPageFillsPastUnreadableRows() async throws {
    let database = try ArktDatabase.inMemory()
    let store = ArchiveStore(database: database)
    let items = (1...4).map { Self.tab("T\($0)", url: "https://example.com/\($0)", source: .unknown, at: Double($0)) }
    _ = try await store.add(items, onConflict: .replace)
    try await Self.insertUnreadable(database, at: 2.5)
    let page = try await store.items(limit: 3)
    #expect(page.items == [items[3], items[2], items[1]])
    #expect(page.unreadable == 1)
    let all = try await store.items()
    #expect(all.items == items.reversed())
    #expect(all.unreadable == 1)
    let short = try await store.items(limit: 2)  // stops before reaching the unreadable row
    #expect(short.items == [items[3], items[2]])
    #expect(short.unreadable == 0)
    #expect(try await store.items(limit: 10).items.count == 4)
    #expect(try await store.items(limit: 0) == ArchivePage(items: [], unreadable: 0))
  }

  @Test func limitedPageWithManyUnreadableRowsInARow() async throws {
    let database = try ArktDatabase.inMemory()
    let store = ArchiveStore(database: database)
    let old = Self.tab("Old", url: "https://example.com/o", source: .unknown, at: 1)
    let new = Self.tab("New", url: "https://example.com/n", source: .unknown, at: 9)
    _ = try await store.add([old, new], onConflict: .replace)
    for second in 2...6 { try await Self.insertUnreadable(database, at: Double(second)) }
    try await Self.insertUnreadable(database, at: 9)  // same archived_at as `new`: the id breaks the tie
    let page = try await store.items(limit: 2)
    #expect(page.items == [new, old])
    #expect(page.unreadable == 6)
  }
}
