@testable import ArcImport
import CoreTestSupport
import Foundation
import SQLite3
import Testing

/// Reading other browsers' bookmarks and history from private copies (#654).
struct BrowserProfileCopyTests {
  private typealias Schema = OtherBrowserSchema

  private static let bookmark = #"{"roots":{"bookmark_bar":{"type":"folder","children":["#
    + #"{"type":"url","name":"A","url":"https://a.example/","guid":"g","date_added":"13348540800000000"}]}}}"#

  // MARK: The copy

  @Test func onlyBookmarksAndHistoryAreCopiedAndTheSourceStaysAsItWas() async throws {
    try await OtherBrowserFolder.with { folder in
      let manifest = try FakeChromiumProfile.make(at: folder.root.appendingPathComponent("Default"))
      let before = try folder.state()
      let copy = try folder.copy(.chrome, "Default")
      let files = try FileManager.default.subpathsOfDirectory(atPath: folder.scratch.path)
        .filter { !$0.hasSuffix("profile") && $0.contains("/") }
      #expect(files.map { ($0 as NSString).lastPathComponent }.sorted() == ["Bookmarks", "History"])
      let mode = try FileManager.default.attributesOfItem(
        atPath: folder.scratch.appendingPathComponent(files[0]).path)[.posixPermissions] as? Int
      #expect(mode == 0o600)

      #expect(try copy.bookmarks().found.bookmarks.count == manifest.bookmarkCount)
      #expect(try copy.allHistory().summary.visits == manifest.visitCount)
      #expect(try folder.state() == before)
      copy.remove()
      #expect(try FileManager.default.contentsOfDirectory(atPath: folder.scratch.path) == [])
    }
  }

  @Test func theCopyGoesAwayWhenItsUserThrows() async throws {
    struct Stop: Error {}
    try await OtherBrowserFolder.with { folder in
      try folder.write(Self.bookmark, to: "P/Bookmarks")
      await #expect(throws: Stop.self) {
        try await BrowserProfileCopy.withCopy(of: folder.profile(.chrome, "P"), scratchParent: folder.scratch) { _ in
          throw Stop()
        }
      }
      #expect(try FileManager.default.contentsOfDirectory(atPath: folder.scratch.path) == [])
    }
  }

  /// A running browser keeps its newest visits in the file next to the database and holds a lock.
  @Test func aRunningBrowsersNewestVisitsAreRead() async throws {
    try await OtherBrowserFolder.with { folder in
      try folder.database("P/places.sqlite", "PRAGMA journal_mode = WAL;" + Schema.firefox)
      var browser: OpaquePointer?
      defer { sqlite3_close(browser) }
      #expect(sqlite3_open(folder.root.appendingPathComponent("P/places.sqlite").path, &browser) == SQLITE_OK)
      let sql = """
        PRAGMA locking_mode = EXCLUSIVE; PRAGMA wal_autocheckpoint = 0;
        INSERT INTO moz_places VALUES (1, 'https://new.example/', 'New', 1, 0, 0, 0, 'p');
        INSERT INTO moz_historyvisits VALUES (1, 0, 1, \(Schema.firefox(5)), 1);
        """
      #expect(sqlite3_exec(browser, sql, nil, nil, nil) == SQLITE_OK)
      let before = try folder.state()
      #expect(try folder.copy(.firefox, "P").allHistory().entries.map(\.url) == ["https://new.example/"])
      #expect(try folder.state() == before)
    }
  }

  /// A browser that crashed in the middle of a write leaves a half-written database and, next to it, what undoes that.
  @Test func aHalfFinishedWriteIsUndoneInTheCopy() async throws {
    try await OtherBrowserFolder.with { folder in
      try folder.database(
        "P/History",
        Schema.chromium + """
          WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 5000)
          INSERT INTO urls (id, url, title) SELECT i, 'https://kept.example/' || i, 'Kept' FROM n;
          INSERT INTO visits (url, visit_time, transition) VALUES (1, \(Schema.chromium(5)), 0);
          """)
      var browser: OpaquePointer?
      defer { sqlite3_close(browser) }
      let database = folder.root.appendingPathComponent("P/History")
      #expect(sqlite3_open(database.path, &browser) == SQLITE_OK)
      let sql = """
        PRAGMA cache_size = 1; PRAGMA cache_spill = 1; BEGIN;
        UPDATE urls SET url = 'https://half.example/' || id;
        """
      #expect(sqlite3_exec(browser, sql, nil, nil, nil) == SQLITE_OK)
      let half = Data("https://half.example/1Kept".utf8)
      #expect(try Data(contentsOf: database).range(of: half) != nil, "a part of the write is in the file")
      let before = try folder.state()
      #expect(try folder.copy(.chrome, "P").allHistory().entries.map(\.url) == ["https://kept.example/1"])
      #expect(try folder.state() == before)
    }
  }

  /// Some people keep their bookmarks elsewhere and link to them.
  @Test func aLinkedFileIsCopiedNotTheLink() async throws {
    try await OtherBrowserFolder.with { folder in
      try folder.write(Self.bookmark, to: "Synced/bookmarks.json")
      try folder.write("{}", to: "P/Preferences")
      let real = folder.root.appendingPathComponent("Synced/bookmarks.json")
      try FileManager.default.createSymbolicLink(
        at: folder.root.appendingPathComponent("P/Bookmarks"), withDestinationURL: real)
      let before = try folder.state()
      let copy = try folder.copy(.chrome, "P")
      #expect(try folder.state() == before)
      try FileManager.default.removeItem(at: real)
      #expect(try copy.bookmarks().found.bookmarks.map(\.url) == ["https://a.example/"])
    }
  }

  // MARK: Problems

  private func problem(_ body: () throws -> Void) -> BrowserReadProblem? {
    do { try body() } catch { return error as? BrowserReadProblem }
    return nil
  }

  @Test(arguments: [OtherBrowser.chrome, .firefox])
  func missingFilesAreMissing(_ browser: OtherBrowser) async throws {
    try await OtherBrowserFolder.with { folder in
      try folder.write("{}", to: "P/Preferences")
      let copy = try folder.copy(browser, "P")
      #expect(problem { _ = try copy.bookmarks() } == .missing)
      #expect(problem { _ = try copy.allHistory() } == .missing)
    }
  }

  @Test func aFileThatCannotBeCopiedSaysSo() async throws {
    struct Refused: Error {}
    try await OtherBrowserFolder.with { folder in
      try folder.write(Self.bookmark, to: "P/Bookmarks")
      try folder.write("x", to: "P/History")
      let copy = try BrowserProfileCopy.make(
        of: folder.profile(.chrome, "P"), scratchParent: folder.scratch, operations: .init { _, _ in throw Refused() })
      #expect(problem { _ = try copy.bookmarks() } == .couldNotCopy)
      #expect(problem { _ = try copy.allHistory() } == .couldNotCopy)
    }
  }

  @Test(arguments: [
    (POSIXError(.EPERM), BrowserReadProblem.noPermission), (POSIXError(.EACCES), .noPermission),
    (CocoaError(.fileReadNoPermission), .noPermission), (CocoaError(.fileWriteNoPermission), .noPermission),
    (NSError(domain: "Test", code: 1, userInfo: [NSUnderlyingErrorKey: POSIXError(.EPERM)]), .noPermission),
    (POSIXError(.ENOSPC), .couldNotCopy), (CocoaError(.fileWriteOutOfSpace), .couldNotCopy),
  ] as [(any Error, BrowserReadProblem)])
  func aRefusedCopyIsToldFromAnotherFailure(_ error: any Error, _ expected: BrowserReadProblem) async throws {
    try await OtherBrowserFolder.with { folder in
      try folder.write(Self.bookmark, to: "P/Bookmarks")
      let copy = try BrowserProfileCopy.make(
        of: folder.profile(.chrome, "P"), scratchParent: folder.scratch, operations: .init { _, _ in throw error })
      #expect(problem { _ = try copy.bookmarks() } == expected)
    }
  }

  /// With the errors macOS really gives. The other file still comes over.
  @Test func aFileWithoutPermissionSaysSo() async throws {
    try await OtherBrowserFolder.with { folder in
      try folder.write(Self.bookmark, to: "P/Bookmarks")
      try folder.write("x", to: "P/History")
      try folder.forbid("P/History")
      let copy = try folder.copy(.chrome, "P")
      #expect(problem { _ = try copy.allHistory() } == .noPermission)
      #expect(try copy.bookmarks().found.bookmarks.count == 1)
    }
  }

  @Test func aFileThatKeepsChangingSaysSo() async throws {
    try await OtherBrowserFolder.with { folder in
      try folder.write(Self.bookmark, to: "P/Bookmarks")
      let copy = try BrowserProfileCopy.make(
        of: folder.profile(.chrome, "P"), scratchParent: folder.scratch,
        operations: .init { source, destination in
          let handle = try FileHandle(forWritingTo: source)
          try handle.seekToEnd()
          try handle.write(contentsOf: Data([0x20]))
          try handle.close()
          try FileManager.default.copyItem(at: source, to: destination)
        })
      #expect(problem { _ = try copy.bookmarks() } == .keptChanging)
    }
  }

  @Test func damagedFilesAreDamaged() async throws {
    let garbage = String(repeating: "garbage ", count: 1_000)
    try await OtherBrowserFolder.with { folder in
      try folder.write(garbage, to: "C/Bookmarks")
      try folder.write(garbage, to: "C/History")
      try folder.write(garbage, to: "F/places.sqlite")
      let chrome = try folder.copy(.chrome, "C"), firefox = try folder.copy(.firefox, "F")
      #expect(problem { _ = try chrome.bookmarks() } == .damaged)
      #expect(problem { _ = try chrome.allHistory() } == .damaged)
      #expect(problem { _ = try firefox.bookmarks() } == .damaged)
      #expect(problem { _ = try firefox.allHistory() } == .damaged)
    }
  }

  @Test func aNewerVersionReadsUnlessWhatIsNeededIsGone() async throws {
    try await OtherBrowserFolder.with { folder in
      let more = "ALTER TABLE urls ADD COLUMN later TEXT; ALTER TABLE visits ADD COLUMN later TEXT;"
      let row = "INSERT INTO urls (id, url) VALUES (1, 'https://a.example/');"
        + "INSERT INTO visits (url, visit_time) VALUES (1, \(Schema.chromium(1)));"
      try folder.database("More/History", Schema.chromium + more + row)
      let entry = try #require(try folder.copy(.edge, "More").allHistory().entries.first)
      #expect(entry.title == "")
      #expect(entry.visitCount == 1)

      // The columns that are only nice to have.
      try folder.database(
        "Fewer/History",
        "CREATE TABLE urls (id INTEGER, url TEXT); CREATE TABLE visits (url INTEGER, visit_time INTEGER);" + row)
      #expect(try folder.copy(.edge, "Fewer").allHistory().entries == [entry])

      try folder.database("Other/History", "CREATE TABLE urls (id INTEGER, address TEXT); CREATE TABLE visits (a);")
      try folder.database("Other/places.sqlite", "CREATE TABLE places (a)")
      #expect(problem { _ = try folder.copy(.edge, "Other").allHistory() } == .unknownFormat)
      #expect(problem { _ = try folder.copy(.firefox, "Other").allHistory() } == .unknownFormat)
      #expect(problem { _ = try folder.copy(.firefox, "Other").bookmarks() } == .unknownFormat)
    }
  }

  @Test func aHugeBookmarksFileIsRefused() async throws {
    try await OtherBrowserFolder.with { folder in
      try folder.write("", to: "P/Bookmarks")
      // Takes no room on the disk.
      let handle = try FileHandle(forWritingTo: folder.root.appendingPathComponent("P/Bookmarks"))
      try handle.truncate(atOffset: UInt64(BrowserProfileCopy.maxBookmarksFileSize) + 1)
      try handle.close()
      #expect(problem { _ = try folder.copy(.chrome, "P").bookmarks() } == .tooLarge)
    }
  }

  // MARK: A bookmarks file the user chose

  @Test func aBookmarksFileIsReadAndStaysAsItWas() async throws {
    try await OtherBrowserFolder.with { folder in
      try folder.write(
        """
        <!DOCTYPE NETSCAPE-Bookmark-file-1>
        <TITLE>Bookmarks</TITLE><H1>Bookmarks</H1>
        <DL><p>
          <DT><H3 PERSONAL_TOOLBAR_FOLDER="true">Bookmarks bar</H3>
          <DL><p><DT><A HREF="https://me:secret@a.example/?x=1&amp;y=2" ICON="data:image/png;base64,AA">A</A></DL><p>
          <DT><A HREF="chrome://settings">Settings</A>
          <DT><A HREF="https://b.example/">B</A>
        </DL><p>
        """, to: "bookmarks.html")
      let before = try folder.state()
      let result = try BookmarksFile.read(folder.root.appendingPathComponent("bookmarks.html"))
      #expect(
        result.bookmarks.map { "\($0.root)|\($0.folderPath.joined(separator: "/"))|\($0.title)|\($0.url)" } == [
          "other|Bookmarks bar|A|https://a.example/?x=1&y=2", "other||B|https://b.example/",
        ])
      #expect(result.skippedNodes == 1)
      #expect(try folder.state() == before)
    }
  }

  @Test func theCleanupAtLaunchKeepsACopyInUse() async throws {
    try await OtherBrowserFolder.with { folder in
      try folder.write(Self.bookmark, to: "P/Bookmarks")
      let copy = try folder.copy(.chrome, "P")
      #expect(ArcProfileSnapshot.sweepStale(scratchParent: folder.scratch, now: .distantFuture) == 0)
      #expect(try copy.bookmarks().found.bookmarks.count == 1)
    }
  }

  @Test func aBookmarksFileThatCannotBeReadSaysWhy() async throws {
    try await OtherBrowserFolder.with { folder in
      func read(_ name: String) -> BrowserReadProblem? {
        problem { _ = try BookmarksFile.read(folder.root.appendingPathComponent(name)) }
      }
      #expect(read("none.html") == .couldNotCopy)
      try folder.write("", to: "empty.html")
      #expect(read("empty.html") == .damaged)
      try folder.write("<html><a href='https://a.example/'>A page</a></html>", to: "page.html")
      #expect(read("page.html") == .damaged)
      try folder.write("<DL></DL>", to: "forbidden.html")
      try folder.forbid("forbidden.html")
      #expect(read("forbidden.html") == .noPermission)
      try folder.write("<DL></DL>", to: "huge.html")
      let handle = try FileHandle(forWritingTo: folder.root.appendingPathComponent("huge.html"))
      try handle.truncate(atOffset: UInt64(BookmarksFile.maxSize) + 1)
      try handle.close()
      #expect(read("huge.html") == .tooLarge)
    }
  }

  /// A disk that goes away: the file opens, and then cannot be read. A handle that only writes stands for it.
  @Test func aFileThatOpensAndCannotBeReadIsNotCalledDamaged() async throws {
    try await OtherBrowserFolder.with { folder in
      try folder.write("<DL></DL>", to: "page.html")
      let file = folder.root.appendingPathComponent("page.html")
      #expect(problem { _ = try BookmarksFile.read(file, open: FileHandle.init(forWritingTo:)) } == .couldNotRead)
    }
  }

  // MARK: Chromium

  @Test func bothBookmarkFilesAreRead() async throws {
    try await OtherBrowserFolder.with { folder in
      try folder.write(Self.bookmark, to: "P/Bookmarks")
      let account = Self.bookmark.replacingOccurrences(of: "https://a.example/", with: "https://me:secret@b.example/x")
        .replacingOccurrences(of: "]}}}", with: #",{"type":"url","name":"S","url":"chrome://settings"}]}}}"#)
      try folder.write(account, to: "P/AccountBookmarks")
      let result = try folder.copy(.chrome, "P").bookmarks()
      #expect(result.found.bookmarks.map(\.url) == ["https://a.example/", "https://b.example/x"])
      #expect(result.found.skippedNodes == 1)
      #expect(result.problems == [:])
    }
  }

  @Test(arguments: [("EncryptedAccountBookmarks2", BrowserReadProblem.encrypted), ("AccountBookmarks", .damaged)])
  func aPartThatCannotBeReadDoesNotBlockTheOther(_ file: String, _ expected: BrowserReadProblem) async throws {
    try await OtherBrowserFolder.with { folder in
      try folder.write(Self.bookmark, to: "Local/Bookmarks")
      try folder.write("?", to: "Local/\(file)")
      let local = try folder.copy(.chrome, "Local").bookmarks()
      #expect(local.found.bookmarks.map(\.url) == ["https://a.example/"])
      #expect(local.problems == [.account: expected])

      try folder.write(Self.bookmark, to: "Account/AccountBookmarks")
      try folder.write("?", to: "Account/\(file.replacingOccurrences(of: "Account", with: ""))")
      let account = try folder.copy(.chrome, "Account").bookmarks()
      #expect(account.found.bookmarks.map(\.url) == ["https://a.example/"])
      #expect(account.problems == [.local: expected])

      try folder.write("?", to: "Neither/\(file)")
      #expect(problem { _ = try folder.copy(.chrome, "Neither").bookmarks() } == expected)
    }
  }

  /// The browser removes its encrypted copy later than it writes the plain one.
  @Test func anEncryptedFileNextToAPlainOneIsNoProblem() async throws {
    try await OtherBrowserFolder.with { folder in
      try folder.write(Self.bookmark, to: "P/Bookmarks")
      try folder.write("?", to: "P/EncryptedBookmarks2")
      let result = try folder.copy(.chrome, "P").bookmarks()
      #expect(result.found.bookmarks.count == 1)
      #expect(result.problems == [:])
    }
  }

  @Test func chromiumHistoryIsReadNewestFirstWithinTheWindow() async throws {
    try await OtherBrowserFolder.with { folder in
      try folder.database(
        "P/History",
        Schema.chromium + """
          INSERT INTO urls VALUES (1, 'https://old.example/', 'Old', 1, 0, 0, 0),
            (2, 'https://both.example/', 'Both', 7, 2, 0, 0),
            (3, 'https://me:pw@new.example/a?b=1#c', 'New', 1, 0, 0, 0),
            (4, 'chrome://version', 'Own', 1, 0, 0, 0);
          INSERT INTO visits (url, visit_time, transition) VALUES (1, \(Schema.chromium(99)), 0),
            (2, \(Schema.chromium(200)), 1), (2, \(Schema.chromium(50)), 0), (2, \(Schema.chromium(100)), 8),
            (3, \(Schema.chromium(300)), 0), (4, \(Schema.chromium(400)), 0), (9, \(Schema.chromium(400)), 0),
            (2, 0, 0);
          """)
      let (entries, _, summary) = try folder.copy(.brave, "P").allHistory(since: Schema.date(100))
      #expect(
        entries == [
          HistoryEntry(
            url: "https://new.example/a?b=1#c", title: "New", visitCount: 1, typedCount: 0, lastVisit: Schema.date(300),
            visits: [HistoryVisit(time: Schema.date(300), transition: .link)]),
          HistoryEntry(
            url: "https://both.example/", title: "Both", visitCount: 7, typedCount: 2, lastVisit: Schema.date(200),
            visits: [
              HistoryVisit(time: Schema.date(100), transition: .reload),
              HistoryVisit(time: Schema.date(200), transition: .typed),
            ]),
        ])
      #expect(summary == .init(addresses: 2, visits: 3, tooOld: 2, skipped: 3))
    }
  }

  /// A wrong clock wrote them. The engine clears by age, so such a visit would stay for decades.
  @Test func visitsFromTheFutureAreLeftOut() async throws {
    let future: Int64 = 2_000_000_000                                     // 2087
    try await OtherBrowserFolder.with { folder in
      try folder.database(
        "C/History",
        Schema.chromium + """
          INSERT INTO urls VALUES (1, 'https://a.example/', 'A', 2, 0, 0, 0),
            (2, 'https://b.example/', 'B', 1, 0, 0, 0);
          INSERT INTO visits (url, visit_time, transition) VALUES (1, \(Schema.chromium(5)), 0),
            (1, \(Schema.chromium(future)), 0), (2, \(Schema.chromium(future)), 0), (2, \(Int64.max), 0);
          """)
      try folder.database(
        "F/places.sqlite",
        Schema.firefox + """
          INSERT INTO moz_places VALUES (1, 'https://a.example/', 'A', 2, 0, 0, 0, 'a');
          INSERT INTO moz_historyvisits (place_id, visit_date, visit_type) VALUES (1, \(Schema.firefox(5)), 1),
            (1, \(Schema.firefox(future)), 1);
          INSERT INTO moz_bookmarks VALUES (10, 1, 1, 3, 0, 'A', \(Schema.firefox(future)), 0, 'bmA_________');
          """)
      let chrome = try folder.copy(.chrome, "C").allHistory()
      #expect(chrome.entries.map(\.lastVisit) == [Schema.date(5)])
      #expect(chrome.summary == .init(addresses: 1, visits: 1, skipped: 3))
      let firefox = try folder.copy(.firefox, "F")
      let history = try firefox.allHistory()
      #expect(history.entries.flatMap(\.visits).map(\.time) == [Schema.date(5)])
      #expect(history.summary == .init(addresses: 1, visits: 1, skipped: 1))
      #expect(try firefox.bookmarks().found.bookmarks.map(\.dateAdded) == [nil])
    }
  }

  @Test func aLongHistoryComesInBatches() async throws {
    try await OtherBrowserFolder.with { folder in
      try folder.database(
        "P/History",
        Schema.chromium + """
          WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 1000)
          INSERT INTO urls SELECT i, 'https://a.example/' || i, '', 3, 0, 0, 0 FROM n;
          WITH RECURSIVE n(i) AS (SELECT 0 UNION ALL SELECT i + 1 FROM n WHERE i < 2999)
          INSERT INTO visits SELECT NULL, i % 1000 + 1, \(Schema.chromium(0)) + i, 0, 0 FROM n;
          """)
      let copy = try folder.copy(.chrome, "P")
      let byAddress = try copy.allHistory(limits: .init(batchSize: 300, maxVisitsPerBatch: 25_000))
      #expect(byAddress.batches == [300, 300, 300, 100])
      #expect(byAddress.entries.map(\.url) == (1...1000).reversed().map { "https://a.example/\($0)" })
      #expect(byAddress.summary == .init(addresses: 1000, visits: 3000))
      let byVisit = try copy.allHistory(limits: .init(batchSize: 5_000, maxVisitsPerBatch: 1_200))
      #expect(byVisit.batches == [400, 400, 200])
    }
  }

  @Test func anErrorOfTheReceiverStopsTheReading() async throws {
    struct Full: Error {}
    try await OtherBrowserFolder.with { folder in
      _ = try FakeChromiumProfile.make(at: folder.root.appendingPathComponent("P"))
      let copy = try folder.copy(.chrome, "P")
      #expect(throws: Full.self) { try copy.history(since: .distantPast) { _ in throw Full() } }
    }
  }

  // MARK: Firefox

  @Test func firefoxHistoryLeavesOutWhatIsNotAPage() async throws {
    try await OtherBrowserFolder.with { folder in
      let kinds = (1...9).map { "(1, \(Schema.firefox(Int64($0))), \($0))" }.joined(separator: ", ")
      try folder.database(
        "P/places.sqlite",
        Schema.firefox + """
          INSERT INTO moz_places VALUES (1, 'https://a.example/', NULL, 9, 0, 1, 0, 'a'),
            (2, 'https://redirect.example/', 'R', 1, 1, 0, 0, 'b'), (3, 'about:config', 'C', 1, 0, 0, 0, 'c');
          INSERT INTO moz_historyvisits (place_id, visit_date, visit_type) VALUES \(kinds),
            (2, \(Schema.firefox(20)), 1), (3, \(Schema.firefox(20)), 1), (1, \(Schema.firefox(-5)), 1);
          """)
      let (entries, _, summary) = try folder.copy(.firefox, "P").allHistory(since: Schema.date(0))
      let entry = try #require(entries.first)
      #expect(entries.count == 1)
      #expect(entry.title == "" && entry.visitCount == 9 && entry.typedCount == 1)
      #expect(entry.visits.map { $0.time.timeIntervalSince(Schema.date(0)) } == [1, 2, 3, 5, 6, 9])
      #expect(entry.visits.map(\.transition) == [.link, .typed, .autoBookmark, .link, .link, .reload])
      #expect(summary == .init(addresses: 1, visits: 6, tooOld: 1, skipped: 5))
    }
  }

  @Test func firefoxBookmarksKeepFoldersAndOrderWithoutTags() async throws {
    try await OtherBrowserFolder.with { folder in
      let added = Schema.firefox(7)
      try folder.database(
        "P/places.sqlite",
        Schema.firefox + """
          INSERT INTO moz_places (id, url) VALUES (1, 'https://a.example/'), (2, 'https://me:pw@b.example/'),
            (3, 'place:sort=8');
          INSERT INTO moz_bookmarks VALUES (10, 1, 1, 3, 1, 'Second', \(added), 0, 'bmSecond____'),
            (11, 2, NULL, 3, 0, 'Folder', 0, 0, 'folder______'), (12, 1, 2, 11, 0, NULL, 0, 0, 'bmFirst_____'),
            (13, 3, NULL, 3, 2, '', 0, 0, 'line________'), (14, 1, 3, 2, 0, 'Recent', 0, 0, 'query_______'),
            (15, 1, 1, 5, 0, 'Other', 0, 0, 'bmOther_____'), (16, 1, 1, 6, 0, 'Phone', 0, 0, 'bmPhone_____'),
            (17, 2, NULL, 4, 0, 'tag', 0, 0, 'tag_________'), (18, 1, 1, 17, 0, NULL, 0, 0, 'tagged______');
          """)
      let result = try folder.copy(.firefox, "P").bookmarks().found
      #expect(
        result.bookmarks.map { "\($0.root)|\($0.folderPath.joined(separator: "/"))|\($0.title)|\($0.url)" } == [
          "bookmark_bar|Folder||https://b.example/", "bookmark_bar||Second|https://a.example/",
          "other||Other|https://a.example/", "synced||Phone|https://a.example/",
        ])
      #expect(result.skippedNodes == 1)
      #expect(result.bookmarks[1].dateAdded == Schema.date(7))
      #expect(result.bookmarks[0].dateAdded == nil)
      // Always the same id, so a second import finds the bookmark again; and one that Chromium takes.
      let ids = result.bookmarks.compactMap(\.guid)
      #expect(Set(ids).count == 4 && ids.allSatisfy { UUID(uuidString: $0) != nil })
      #expect(try folder.copy(.firefox, "P").bookmarks().found.bookmarks.compactMap(\.guid) == ids)
    }
  }

  /// In a damaged file a folder can be inside itself.
  @Test func aFolderInsideItselfEnds() async throws {
    try await OtherBrowserFolder.with { folder in
      try folder.database(
        "P/places.sqlite",
        Schema.firefox + """
          INSERT INTO moz_bookmarks VALUES (10, 2, NULL, 3, 0, 'A', 0, 0, 'a'), (11, 2, NULL, 10, 0, 'B', 0, 0, 'b');
          UPDATE moz_bookmarks SET parent = 11 WHERE id = 3;
          """)
      let result = try folder.copy(.firefox, "P").bookmarks().found
      #expect(result.bookmarks == [])
      #expect(result.skippedNodes == 1)
    }
  }

  // MARK: Addresses

  @Test(arguments: [
    ("https://name:secret@a.example/p?q=1#f", "https://a.example/p?q=1#f"),
    ("http://name@a.example", "http://a.example"),
    ("https://a.example/%41?x=@", "https://a.example/%41?x=@"), ("file:///tmp/a.html", "file:///tmp/a.html"),
    ("HTTPS://A.example/", "HTTPS://A.example/"), ("https:///nohost", nil), ("chrome://settings", nil),
    ("moz-extension://x/a", nil), ("javascript:alert(1)", nil), ("data:text/html,x", nil), ("about:blank", nil),
    ("", nil),
  ] as [(String, String?)])
  func onlyPagesComeOverAndWithoutUserNames(_ address: String, _ expected: String?) {
    #expect(ImportedAddress.cleaned(address) == expected)
  }
}
