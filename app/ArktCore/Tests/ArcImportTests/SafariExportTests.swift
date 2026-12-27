@testable import ArcImport
import Foundation
import Synchronization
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
    try with(data) { url in
      let export = try SafariExport(file: url)
      #expect(export.histories == [])
      #expect(export.unreadableFiles == 0, "not even opened")
    }
  }

  /// A card file with a translated name is looked into for its kind. Nothing of it, nor of the passwords, may come out:
  /// not in a result, not in the text of an error, and not in a log. The last ones are read as a history by their name.
  @Test(arguments: [
    (#"{"metadata":{"data_type":"payment_cards"},"payment_cards":[{"card_number":"4111SECRET"}]}"#, false),
    (#"{"metadata":{"data_type":"payment_cards"},"history":[{"url":4111000011110000}]}"#, false),
    (#"{"payment_cards":[{"card_number":4111000011110000}],"metadata":{"data_type":"payment_cards"}}"#, false),
    (#"{"payment_cards":[{"card_number":"4111SECRET","card_name":"\"data_type\":\"history\""}]}"#, true),
    (#"{"history":[{"url":4111000011110000,"time_usec":1}]}"#, true),
    (#"{"history":[{"url":"https://b.example/","time_usec":41110000111100004111000011110000}]}"#, true),
    (#"{"history":4111000011110000}"#, true), (#"["4111SECRET"]"#, true), ("4111000011110000", true),
  ])
  func secretsNeverComeOut(_ cards: String, _ isReadByName: Bool) throws {
    var zip = ZipWriter()
    try zip.add("Lesezeichen.html", Self.page)
    try zip.add("Verlauf.json", Self.history(#"{"url": "https://a.example/", "time_usec": 1704067200000000}"#))
    try zip.add("Zahlungskarten.json", cards)
    try zip.add("History cards.json", cards)
    try zip.add("Passwörter.csv", "Title,URL,Username,Password\na,https://a.example/,4111SECRET,4111SECRET")
    try with(zip.finished()) { url in
      let export = try SafariExport(file: url)
      #expect(export.histories == ["Verlauf"] + (isReadByName ? ["History cards"] : []))
      var seen = ""
      dump(export, to: &seen)
      dump(try export.bookmarks(), to: &seen)
      for index in export.histories.indices {
        do {
          dump(try export.history(index, since: .distantPast) { dump($0, to: &seen) }, to: &seen)
        } catch {
          #expect(index == 1)
          dump(error, to: &seen)
          seen += "\(error) \(error.localizedDescription) \((error as NSError).userInfo)"
        }
      }
      #expect(seen.contains("https://a.example/"))
      #expect(!seen.contains("41110000") && !seen.contains("SECRET"))
    }
  }

  /// The readers of the export have no way to log.
  @Test(arguments: ["SafariExport", "ZipFile", "BookmarksPage", "OtherBrowser"])
  func theReadersDoNotLog(_ file: String) throws {
    let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
    let text = try String(
      contentsOf: package.appendingPathComponent("Sources/ArcImport/OtherBrowsers/\(file).swift"), encoding: .utf8)
    for call in [
      "print(", "dump(", "fputs", "fatalError(", "assertionFailure(", "preconditionFailure(", "assert(",
      "precondition(", "NSLog", "Logger", ".log(", "os_log", "ImportLog", "stderr", "stdout", "standardError",
      "standardOutput",
    ] {
      #expect(!text.lowercased().contains(call.lowercased()), "\(call)")
    }
  }

  /// One bad file does not keep the others from being read.
  @Test func aDamagedFileDoesNotBlockTheOthers() throws {
    let good = Self.history(#"{"url": "https://a.example/", "time_usec": 1704067200000000}"#)
    var zip = ZipWriter()
    try zip.add("Zahlungskarten.json", String(repeating: "cards ", count: 100), cutTo: 0)
    try zip.add("History 2.json", good, cutTo: 5)
    try zip.add("Verlauf 2.json", good, cutTo: 5)
    try zip.add("Bookmarks.html", Self.page)
    try zip.add("Verlauf.json", good)
    var data = zip.finished()
    // The first file no longer starts as one.
    data[0] = 0
    try with(data) { url in
      let export = try SafariExport(file: url)
      #expect(export.unreadableFiles == 2)
      #expect(export.histories == ["History 2", "Verlauf"])
      #expect(try export.bookmarks().bookmarks.count == 3)
      #expect(problem { try export.history(0, since: .distantPast) { _ in } } == .damaged)
      #expect(try export.history(1, since: .distantPast) { _ in }.visits == 1)
    }

    var only = ZipWriter()
    try only.add("Verlauf.json", good)
    var broken = only.finished()
    broken[0] = 0
    #expect(try with(broken) { url in problem { try SafariExport(file: url) } } == .damaged)
  }

  @Test func datesFromTheFutureAreLeftOut() throws {
    var zip = ZipWriter()
    try zip.add(
      "Bookmarks.html",
      "<DL>" + ["3704067200", "inf", "1e300", "nan", "-5", "1704067200"].map {
        "<DT><A HREF=\"https://a.example/\" ADD_DATE=\"\($0)\">A</A>"
      }.joined() + "</DL>")
    try zip.add(
      "History.json",
      Self.history(
        """
        {"url": "https://a.example/", "time_usec": 1704067200000000},
        {"url": "https://b.example/", "time_usec": 3704067200000000},
        {"url": "https://c.example/", "time_usec": \(Int64.max)}
        """))
    try with(zip.finished()) { url in
      let export = try SafariExport(file: url)
      let dates = try export.bookmarks().bookmarks.map(\.dateAdded)
      #expect(dates == [nil, nil, nil, nil, nil, ReaderTestSupport.fixtureBase])
      var urls: [String] = []
      let summary = try export.history(0, since: .distantPast) { urls += $0.map(\.url) }
      #expect(urls == ["https://a.example/"])
      #expect(summary == .init(addresses: 1, visits: 1, skipped: 2))
    }
  }

  /// Each file is within its limit, all together are not: everything is kept in memory at once.
  @Test func allFilesTogetherHaveALimit() throws {
    var zip = ZipWriter()
    try zip.add("Bookmarks.html", "<DL></DL>", statedSize: SafariExport.maxFileSize)
    try zip.add("History.json", Self.history(""), statedSize: SafariExport.maxTotalSize - SafariExport.maxFileSize)
    try with(zip.finished()) { url in
      let histories = try SafariExport(file: url).histories
      #expect(histories == ["History"])
    }
    try zip.add("History - Work.json", Self.history(""))
    try with(zip.finished()) { url in #expect(problem { try SafariExport(file: url) } == .tooLarge) }
  }

  @Test func onlySoManyFilesAreLookedInto() throws {
    var zip = ZipWriter()
    for index in 0...SafariExport.maxJSONFiles { try zip.add("Verlauf \(index).json", Self.history("")) }
    #expect(try with(zip.finished()) { try SafariExport(file: $0).histories.count } == SafariExport.maxJSONFiles)
  }

  /// A closing tag without its opening one would read from the last title again: a wrong name, and forever on a page
  /// full of them.
  @Test func aStrayClosingTitleIsIgnored() throws {
    let page = #"<DL><H3>One</H3>x</H3><DL><A HREF="https://a.example/">A</A></DL></H3><DL><A HREF="b">B</A></DL></DL>"#
    let bookmarks = try BookmarksPage.read(Data(page.utf8)).bookmarks
    #expect(bookmarks.map(\.folderPath) == [["One"], []])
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
    let forbidden = try with(zip.finished()) { url in
      try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
      return problem { try SafariExport(file: url) }
    }
    #expect(forbidden == .noPermission)
  }

  /// A disk that goes away: before the archive is opened, or between that and a file in it.
  @Test(arguments: [0, 1, 2]) func anArchiveThatCannotBeReadIsNotCalledDamaged(_ opened: Int) throws {
    var zip = ZipWriter()
    try zip.add("Bookmarks.html", Self.page)
    try with(zip.finished()) { url in
      let count = Mutex(0)
      let result = problem {
        let export = try SafariExport(file: url) { url in
          let isGone = count.withLock { $0 += 1; return $0 > opened }
          return isGone ? try FileHandle(forWritingTo: url) : try FileHandle(forReadingFrom: url)
        }
        _ = try export.bookmarks()
      }
      #expect(result == (opened < 2 ? .couldNotRead : nil))
    }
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
    try zip.add("History 2.json", #"{"metadata": {}}"#)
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
    try zip.add("short.html", "content", statedSize: 500)
    try with(zip.finished()) { url in
      let file = try ZipFile(url: url)
      #expect(problem { try file.contents(of: file.entries[0], limit: 1_000) } == .damaged)
      #expect(problem { try file.contents(of: file.entries[1], limit: 1_999) } == .tooLarge)
      #expect(try file.contents(of: file.entries[1], limit: 2_000).count == 2_000)
      #expect(try file.beginning(of: file.entries[0], count: 100).count == 100)
      #expect(problem { try file.contents(of: file.entries[2], limit: 1_000) } == .damaged)
      #expect(problem { try file.contents(of: file.entries[3], limit: 1_000) } == .damaged)
      #expect(problem { try file.beginning(of: file.entries[3], count: 50) } == .damaged)
    }
  }

  /// The archive is whole, but a file in it stops early.
  @Test func aFileCutInTheMiddleIsDamaged() throws {
    let text = (0..<5_000).map { "line \($0 * 7919 % 10_007)" }.joined(separator: "\n")
    for length in [0, 1, 2, 10, 100, 1_000, 5_000] {
      var zip = ZipWriter()
      try zip.add("cut.html", text, cutTo: length)
      try with(zip.finished()) { url in
        let file = try ZipFile(url: url)
        #expect(problem { try file.contents(of: file.entries[0], limit: 1 << 20) } == .damaged, "\(length) bytes")
        // The start may still be readable; then all of it comes.
        if let start = try? file.beginning(of: file.entries[0], count: 50) {
          #expect(start == Data(text.utf8.prefix(50)), "\(length) bytes")
        }
      }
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
