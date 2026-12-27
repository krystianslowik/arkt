@testable import ArcImport
import Foundation
import Testing

/// Reading all that one source has for Arkt, in one go (#654).
struct BrowserDataFoundTests {
  private static func bookmark(_ address: String) -> String {
    #"{"roots": {"other": {"type": "folder", "name": "Other", "children": "#
      + #"[{"type": "url", "name": "A", "url": "\#(address)"}]}}}"#
  }

  /// Three visits of two addresses inside the window, one before it.
  private static let visits = OtherBrowserSchema.chromium + """
    INSERT INTO urls VALUES (1, 'https://a.example/', 'A', 2, 0, 0, 0), (2, 'https://b.example/', 'B', 1, 0, 0, 0);
    INSERT INTO visits VALUES (1, 1, \(OtherBrowserSchema.chromium(10)), 0, 0),
      (2, 1, \(OtherBrowserSchema.chromium(20)), 0, 0), (3, 2, \(OtherBrowserSchema.chromium(30)), 0, 0),
      (4, 2, \(OtherBrowserSchema.chromium(-10)), 0, 0);
    """

  private func read(
    _ folder: OtherBrowserFolder, _ browser: OtherBrowser = .chrome, limits: HistoryReader.Limits = .init()
  ) throws -> BrowserDataFound {
    try BrowserDataOrigin.profile(folder.profile(browser, "P"))
      .read(since: OtherBrowserSchema.date(0), scratchParent: folder.scratch, limits: limits)
  }

  private func leftovers(_ folder: OtherBrowserFolder) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: folder.scratch.path)
  }

  @Test func aProfileGivesBookmarksAndTheRecentVisitsAndLeavesNoCopy() async throws {
    try await OtherBrowserFolder.with { folder in
      try folder.write(Self.bookmark("https://a.example/"), to: "P/Bookmarks")
      try folder.database("P/History", Self.visits)
      let found = try read(folder, limits: .init(batchSize: 1))
      #expect(found.bookmarks.value.map(\.url) == ["https://a.example/"])
      #expect(found.bookmarks.problem == nil)
      #expect(found.history.value.map { $0.map(\.url) } == [["https://b.example/"], ["https://a.example/"]])
      #expect(found.visits == 3)
      #expect(found.histories == 1)
      #expect(try leftovers(folder).isEmpty)
    }
  }

  /// What the import does not offer is not opened: files that can't be read are no problem then.
  @Test(arguments: [OtherBrowser.chrome, .firefox]) func bookmarksAreNotReadUnlessAskedFor(
    _ browser: OtherBrowser
  ) async throws {
    try await OtherBrowserFolder.with { folder in
      if browser == .firefox {
        try folder.database(
          "P/places.sqlite",
          OtherBrowserSchema.firefox + """
            INSERT INTO moz_places VALUES (1, 'https://a.example/', 'A', 1, 0, 0, 0, 'a');
            INSERT INTO moz_historyvisits VALUES (1, 0, 1, \(OtherBrowserSchema.firefox(10)), 1);
            INSERT INTO moz_bookmarks VALUES (10, 1, 1, 3, 0, 'A', 0, 0, 'bmA_________');
            """)
      } else {
        try folder.database("P/History", Self.visits)
        try folder.write(Self.bookmark("https://a.example/"), to: "P/Bookmarks")
        try folder.write("", to: "P/EncryptedAccountBookmarks2")
        let copy = try BrowserProfileCopy.make(
          of: folder.profile(browser, "P"), scratchParent: folder.scratch, includesBookmarks: false)
        #expect(throws: BrowserReadProblem.couldNotCopy) { try copy.bookmarks() }   // no copy was made
        copy.remove()
        try folder.forbid("P/Bookmarks")
      }
      let found = try BrowserDataOrigin.profile(folder.profile(browser, "P"))
        .read(since: OtherBrowserSchema.date(0), scratchParent: folder.scratch, includesBookmarks: false)
      #expect(found.bookmarks == .init([]))
      #expect(found.visits == (browser == .firefox ? 1 : 3) && found.history.problem == nil)
    }
  }

  @Test func aProfileWithNothingSavedHasNothingAndNoProblem() async throws {
    try await OtherBrowserFolder.with { folder in
      try folder.write("{}", to: "P/Preferences")
      let found = try read(folder)
      #expect(found == BrowserDataFound())
    }
  }

  @Test func oneDamagedFileDoesNotKeepTheOtherOut() async throws {
    try await OtherBrowserFolder.with { folder in
      try folder.write("no JSON", to: "P/Bookmarks")
      try folder.database("P/History", Self.visits)
      let found = try read(folder)
      #expect(found.bookmarks.problem == .damaged)
      #expect(found.bookmarks.value.isEmpty)
      #expect(found.visits == 3)
      #expect(found.history.problem == nil)
    }
  }

  @Test func bookmarksThatAreReadInPartSaySo() async throws {
    try await OtherBrowserFolder.with { folder in
      try folder.write(Self.bookmark("https://a.example/"), to: "P/Bookmarks")
      try folder.write("no JSON", to: "P/AccountBookmarks")
      let found = try read(folder)
      #expect(found.bookmarks.value.count == 1)
      #expect(found.bookmarks.problem == .damaged)
    }
  }

  @Test func aCancelStopsTheReadingAndLeavesNoCopy() async throws {
    try await OtherBrowserFolder.with { folder in
      try folder.database("P/History", Self.visits)
      let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try read(folder)
      }
      await #expect(throws: CancellationError.self) { try await task.value }
      #expect(try leftovers(folder).isEmpty)
    }
  }

  // MARK: Files

  private static func history(_ address: String) -> String {
    #"{"metadata": {"data_type": "history"}, "history": [{"url": "\#(address)", "time_usec": 1704067300000000}]}"#
  }

  @Test func safarisFileGivesTheHistoryOfEveryProfile() async throws {
    try await OtherBrowserFolder.with { folder in
      var zip = ZipWriter()
      try zip.add("Bookmarks.html", "<DL><A HREF='https://a.example/'>A</A></DL>")
      try zip.add("History.json", Self.history("https://b.example/"))
      try zip.add("History - Work.json", Self.history("https://c.example/"))
      try zip.add("History - Old.json", "{")
      try folder.write(zip.finished(), to: "export.zip")
      let found = try BrowserDataOrigin.safariExport(folder.root.appendingPathComponent("export.zip"))
        .read(since: OtherBrowserSchema.date(0), scratchParent: folder.scratch)
      #expect(found.bookmarks.value.count == 1)
      #expect(found.history.value.flatMap { $0.map(\.url) } == ["https://b.example/", "https://c.example/"])
      #expect(found.visits == 2)
      #expect(found.histories == 3)
      #expect(found.history.problem == .damaged)
    }
  }

  @Test func aFileThatIsNotWhatWasAskedForIsAnError() async throws {
    try await OtherBrowserFolder.with { folder in
      try folder.write("text", to: "text.html")
      let file = folder.root.appendingPathComponent("text.html")
      for (origin, problem) in [
        (BrowserDataOrigin.safariExport(file), BrowserReadProblem.unknownFormat), (.bookmarksPage(file), .damaged),
      ] {
        #expect(throws: problem) { try origin.read(since: .distantPast, scratchParent: folder.scratch) }
      }
    }
  }

  @Test func aBookmarksPageHasNoHistory() async throws {
    try await OtherBrowserFolder.with { folder in
      try folder.write("<DL><A HREF='https://a.example/'>A</A></DL>", to: "page.html")
      let found = try BrowserDataOrigin.bookmarksPage(folder.root.appendingPathComponent("page.html"))
        .read(since: .distantPast, scratchParent: folder.scratch)
      #expect(found.bookmarks.value.map(\.url) == ["https://a.example/"])
      #expect(found.histories == 0)
    }
  }
}
