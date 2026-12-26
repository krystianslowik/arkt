@testable import ArcImport
import Foundation
import Testing

/// Reading the file Safari exports (#654).
struct SafariExportTests {
  private static let page = """
    <!DOCTYPE NETSCAPE-Bookmark-file-1>
    <!-- <DL><A HREF="https://comment.example/">No</A> -->
    <HTML><META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8"><Title>Bookmarks</Title>
    <H1>Bookmarks</H1>
    <DL><p>
      <DT><H3 FOLDED>Favorites</H3>
      <DL><p>
        <DT><A HREF="https://a.example/?x=1&amp;y=2">A &lt;b&gt; &#38; &#x26; &unknown; &</A>
        <DT><H3>In &amp; out</H3>
        <DL><p><DT><a href='https://me:pw@b.example/' add_date="1704067200">B</a></DL><p>
      </DL><p>
      <DT><A HREF="javascript:void(0)">Script</A>
      <DT><H3 id="com.apple.ReadingList">Reading List</H3>
      <DL><p><DT><A HREF=https://c.example/>C</A></DL><p>
    </DL><p>
    </HTML>
    """

  private static func history(_ items: String, kind: String = "history") -> String {
    #"{"metadata": {"browser_name": "Safari", "data_type" : "\#(kind)", "schema_version": 1}, "\#(kind)": [\#(items)]}"#
  }

  private func with<R>(_ zip: Data, _ body: (URL) throws -> R) throws -> R {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID().uuidString).zip")
    defer { try? FileManager.default.removeItem(at: url) }
    try zip.write(to: url)
    return try body(url)
  }

  private func problem<R>(_ body: () throws -> R) -> BrowserReadProblem? {
    do { _ = try body() } catch { return error as? BrowserReadProblem }
    return nil
  }

  @Test(arguments: [true, false])
  func bookmarksAndEveryProfilesHistoryAreRead(_ isPacked: Bool) throws {
    var zip = ZipWriter()
    zip.isPacked = isPacked
    try zip.add("Bookmarks.html", Self.page)
    try zip.add("Passwords.csv", "Title,URL,Username,Password\nx,y,z,secret")
    try zip.add(
      "History.json",
      Self.history(
        """
        {"url": "https://old.example/", "time_usec": 1704067199000000, "visits_count": 1},
        {"url": "https://me:pw@a.example/", "title": "A", "time_usec": 1704067200000000, "visits_count": 4},
        {"url": "https://b.example/", "time_usec": 1704067300000000},
        {"url": "https://failed.example/", "time_usec": 1704067300000000, "latest_visit_was_load_failure": true},
        {"url": "favorites://", "time_usec": 1704067300000000}, {"title": "no address"}
        """))
    try zip.add("PaymentCards.json", Self.history("", kind: "payment_cards"))
    try zip.add("Verlauf - Arbeit.json", Self.history(""))
    try zip.add("Erweiterungen.json", Self.history("", kind: "extensions"))
    try with(zip.finished(comment: "made by a test")) { url in
      let export = try SafariExport(file: url)
      #expect(export.histories == ["History", "Verlauf - Arbeit"])

      let bookmarks = try export.bookmarks()
      #expect(
        bookmarks.bookmarks.map { "\($0.folderPath.joined(separator: "/"))|\($0.title)|\($0.url)" } == [
          "Favorites|A <b> & & &unknown; &|https://a.example/?x=1&y=2", "Favorites/In & out|B|https://b.example/",
          "Reading List|C|https://c.example/",
        ])
      #expect(bookmarks.bookmarks.allSatisfy { $0.root == "other" && $0.guid == nil })
      #expect(bookmarks.bookmarks[1].dateAdded == ReaderTestSupport.fixtureBase)
      #expect(bookmarks.skippedNodes == 1)

      var batches: [[HistoryEntry]] = []
      let summary = try export.history(
        0, since: ReaderTestSupport.fixtureBase, limits: .init(batchSize: 1, maxVisitsPerBatch: 10)
      ) { batches.append($0) }
      #expect(batches.map(\.count) == [1, 1])
      let entries = batches.flatMap(\.self)
      #expect(entries.map(\.url) == ["https://b.example/", "https://a.example/"])
      #expect(entries.map(\.visitCount) == [1, 4])
      #expect(entries[1].title == "A")
      #expect(entries[1].visits == [HistoryVisit(time: ReaderTestSupport.fixtureBase, transition: .link)])
      #expect(summary == .init(addresses: 2, visits: 2, tooOld: 1, skipped: 3))
      #expect(try export.history(1, since: .distantPast) { _ in Issue.record("nothing to hand over") } == .init())
    }
  }

  /// Files with secrets are broken here in a way that shows as an error as soon as one is unpacked.
  @Test func filesWithSecretsAreNotUnpacked() throws {
    var zip = ZipWriter()
    try zip.add("Bookmarks.html", Self.page)
    for name in ["Passwords.csv", "PaymentCards.json", "Extensions.json"] { try zip.add(name, "secret") }
    var data = zip.finished()
    for name in ["Passwords.csv", "PaymentCards.json", "Extensions.json"] {
      let header = try #require(data.range(of: Data(name.utf8))).lowerBound - 30
      data[header] = 0
    }
    #expect(try with(data) { try SafariExport(file: $0).histories } == [])
  }

  /// A card file with a translated name is looked into for its kind. Nothing of it, nor of the passwords, may come out:
  /// not in a result, not in the text of an error, and not in a log.
  @Test(arguments: [
    #"{"metadata":{"data_type":"payment_cards"},"payment_cards":[{"card_number":"SECRET"}]}"#,
    #"{"payment_cards":[{"card_number":"SECRET"}],"metadata":{"data_type":"payment_cards"}}"#,
    #"{"payment_cards":[{"card_number":"SECRET","card_name":"\"data_type\":\"history\""}]}"#,
    #"["SECRET"]"#, "SECRET",
  ])
  func secretsNeverComeOut(_ cards: String) throws {
    var zip = ZipWriter()
    try zip.add("Lesezeichen.html", Self.page)
    try zip.add("Verlauf.json", Self.history(#"{"url": "https://a.example/", "time_usec": 1704067200000000}"#))
    try zip.add("Zahlungskarten.json", cards)
    // Named like a history, so it is read as one and fails.
    try zip.add("History cards.json", cards)
    try zip.add("Passwörter.csv", "Title,URL,Username,Password\na,https://a.example/,SECRET,SECRET")
    try with(zip.finished()) { url in
      let export = try SafariExport(file: url)
      #expect(export.histories == ["Verlauf", "History cards"])
      var seen = ""
      dump(export, to: &seen)
      dump(try export.bookmarks(), to: &seen)
      dump(try export.history(0, since: .distantPast) { dump($0, to: &seen) }, to: &seen)
      do {
        try export.history(1, since: .distantPast) { dump($0, to: &seen) }
        Issue.record("the card file was read as a history")
      } catch {
        #expect(error as? BrowserReadProblem == .damaged)
        dump(error, to: &seen)
        seen += "\(error) \(error.localizedDescription) \((error as NSError).userInfo)"
      }
      #expect(seen.contains("https://a.example/"))
      #expect(!seen.contains("SECRET"))
    }
  }

  /// The readers of the export have no way to log.
  @Test(arguments: ["SafariExport", "ZipFile", "BookmarksPage"])
  func theReadersDoNotLog(_ file: String) throws {
    let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
    let text = try String(
      contentsOf: package.appendingPathComponent("Sources/ArcImport/OtherBrowsers/\(file).swift"), encoding: .utf8)
    for call in ["print(", "dump(", "NSLog", "Logger", "os_log", "ImportLog", "stderr", "standardError"] {
      #expect(!text.contains(call), "\(call)")
    }
  }

  @Test func theKindIsFoundOnlyWhereItIsStated() {
    func kind(_ text: String) -> String? { SafariExport.kind(in: Data(text.utf8)) }
    #expect(kind(Self.history("")) == "history")
    #expect(kind(#"{"metadata":{"data_type":"payment_cards""#) == "payment_cards")
    #expect(kind(#"{"metadata":{"data_type":"hist"#) == nil)
    #expect(kind(#"{"data_type":null,"x":"history"}"#) == nil)
    #expect(kind("history") == nil)
  }

  @Test func otherFilesAreNotAnExport() throws {
    #expect(try with(Data("no archive".utf8)) { url in problem { try SafariExport(file: url) } } == .unknownFormat)
    #expect(try with(Data()) { url in problem { try SafariExport(file: url) } } == .unknownFormat)
    var zip = ZipWriter()
    try zip.add("Passwords.csv", "secret")
    #expect(try with(zip.finished()) { url in problem { try SafariExport(file: url) } } == .unknownFormat)
    #expect(problem { try SafariExport(file: URL(fileURLWithPath: "/no-such-\(UUID().uuidString)")) } == .couldNotCopy)
  }

  @Test func whatIsNotThereIsMissing() throws {
    var zip = ZipWriter()
    try zip.add("History.json", Self.history(""))
    try with(zip.finished()) { url in
      let export = try SafariExport(file: url)
      #expect(problem { try export.bookmarks() } == .missing)
      #expect(problem { try export.history(1, since: .distantPast) { _ in } } == .missing)
    }
  }

  @Test func damagedContentIsDamaged() throws {
    var zip = ZipWriter()
    try zip.add("Bookmarks.html", "no list")
    try zip.add("History.json", "{")
    try zip.add("History 2.json", Self.history("", kind: "extensions"))
    try with(zip.finished()) { url in
      let export = try SafariExport(file: url)
      #expect(problem { try export.bookmarks() } == .damaged)
      #expect(problem { try export.history(0, since: .distantPast) { _ in } } == .damaged)
      #expect(problem { try export.history(1, since: .distantPast) { _ in } } == .damaged)
    }
  }

  // MARK: The archive

  @Test(arguments: [
    "../Bookmarks.html", "/Bookmarks.html", "a/../../Bookmarks.html", "a//b.html", "./b.html", "..\\b.html",
    "__MACOSX/b.html", "folder.html/",
  ])
  func namesThatLeadAwayAreLeftOut(_ name: String) throws {
    var zip = ZipWriter()
    try zip.add(name, Self.page)
    try zip.add("Export/ok.html", Self.page)
    #expect(try with(zip.finished()) { try ZipFile(url: $0).entries.map(\.name) } == ["Export/ok.html"])
  }

  @Test func linksAndEncryptedFilesAreLeftOut() throws {
    var zip = ZipWriter()
    try zip.add("link.html", "/etc/hosts", mode: 0o120777)
    try zip.add("locked.html", "x", flags: 1)
    #expect(try with(zip.finished()) { try ZipFile(url: $0).entries } == [])
  }

  /// A small archive can hold a file far bigger than it states.
  @Test func aFileIsNeverBiggerThanStatedOrAllowed() throws {
    var zip = ZipWriter()
    try zip.add("bomb.html", String(repeating: "a", count: 5_000_000), statedSize: 10)
    try zip.add("big.html", String(repeating: "a", count: 2_000))
    try zip.add("wrong.html", "content", checksum: 1)
    try with(zip.finished()) { url in
      let file = try ZipFile(url: url)
      #expect(problem { try file.contents(of: file.entries[0], limit: 1_000) } == .damaged)
      #expect(problem { try file.contents(of: file.entries[1], limit: 1_999) } == .tooLarge)
      #expect(try file.contents(of: file.entries[1], limit: 2_000).count == 2_000)
      #expect(try file.beginning(of: file.entries[0], count: 100).count == 100)
      #expect(problem { try file.contents(of: file.entries[2], limit: 1_000) } == .damaged)
    }
  }

  /// Cut anywhere, an archive gives an error and never a crash.
  @Test func aCutArchiveIsAnError() throws {
    var zip = ZipWriter()
    try zip.add("Bookmarks.html", Self.page)
    let whole = zip.finished()
    for length in stride(from: 0, to: whole.count, by: 7) {
      for data in [whole.prefix(length), whole.suffix(length)] {
        try with(Data(data)) { url in
          #expect(problem { try SafariExport(file: url).bookmarks() } != nil, "\(length) bytes")
        }
      }
    }
  }
}
