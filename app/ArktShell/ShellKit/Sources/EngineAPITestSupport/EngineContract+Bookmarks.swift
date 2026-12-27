import EngineAPI
import Foundation

// MARK: - Rule 35 (#639): bookmarks by text

extension EngineContract {
  private static func engineWithBookmarks(_ h: EngineHarness) async throws -> any EngineClient {
    let engine = h.makeEngine()
    guard let importing = engine as? any EngineImporting else { throw ContractNotApplicable(driver: "EngineImporting") }
    let result = await importing.importBookmarks([
      EngineImportContract.bookmark("Quillwort field notes", url: "https://herbarium.example/quill",
                                    path: ["Zymurgy", "Later"]),
      EngineImportContract.bookmark("Quagmire walks", url: "https://trails.example/north"),
      EngineImportContract.bookmark("Quarry map", url: "https://maps.example/quarry", path: ["Zymurgy"]),
      EngineImportContract.bookmark("G\u{119}\u{15B} na jeziorze", url: "https://lake.example/birds",
                                    path: ["Ksi\u{105}\u{17C}ki"]),
      EngineImportContract.bookmark("Wharf stall", url: "https://p\u{E0}ypal.example/"),
      EngineImportContract.bookmark("\u{17B}\u{F3}\u{142}w b\u{142}otny", url: "https://turtle.example/",
                                    path: ["\u{141}\u{105}ki"]),
    ])
    try require(result.failed == 0, "six bookmarks to find: \(result)")
    return engine
  }

  public static func bookmarksAreFoundByWordStarts(_ h: EngineHarness) async throws {
    let engine = try await engineWithBookmarks(h)
    for (text, titles) in [
      ("quillw", ["Quillwort field notes"]), ("FIELD quill", ["Quillwort field notes"]),
      ("herbar", ["Quillwort field notes"]), ("trails", ["Quagmire walks"]),
      ("zymur", ["Quarry map", "Quillwort field notes"]), ("quarry zymur", ["Quarry map"]),
      ("ges", ["G\u{119}\u{15B} na jeziorze"]), ("g\u{119}\u{15B}", ["G\u{119}\u{15B} na jeziorze"]),
      ("ksiazki", ["G\u{119}\u{15B} na jeziorze"]), ("wharf", ["Wharf stall"]), ("paypal", []),
      ("zolw", ["\u{17B}\u{F3}\u{142}w b\u{142}otny"]),
      ("\u{17C}\u{F3}\u{142}w laki", ["\u{17B}\u{F3}\u{142}w b\u{142}otny"]),
      ("imported", []), ("illwort", []), ("quillwort walks", []), ("", []), ("  ", []),
    ] as [(String, [String])] {
      let found = await engine.bookmarks(matching: text, limit: 10).map(\.title).sorted()
      try require(found == titles, "bookmarks for \"\(text)\": \(found)")
    }
  }

  public static func bookmarksNameTheirFoldersAndKeepTheLimit(_ h: EngineHarness) async throws {
    let engine = try await engineWithBookmarks(h)
    let nested = await engine.bookmarks(matching: "quillwort", limit: 10)
    try require(nested == [BookmarkMatch(url: URL(string: "https://herbarium.example/quill")!,
                                         title: "Quillwort field notes",
                                         folders: [BookmarkMatch.importFolder, "Zymurgy", "Later"])],
                "address, title and folders, the outermost first: \(nested)")
    for (limit, count) in [(0, 0), (1, 1), (2, 2), (10, 3)] {
      let found = await engine.bookmarks(matching: "qu", limit: limit).count
      try require(found == count, "at most \(limit) bookmarks: \(found)")
    }
  }

  /// #101: the import writes into Default.
  public static func bookmarksStayInTheirProfile(_ h: EngineHarness) async throws {
    let engine = try await engineWithBookmarks(h)
    let ofDefault = await engine.bookmarks(matching: "qu", limit: 10)
    let named = await engine.bookmarks(matching: "qu", limit: 10, of: .default)
    try require(ofDefault.count == 3 && named == ofDefault, "Default's are the ones without a profile: \(named)")
    guard engine.offersProfiles else { throw ContractNotApplicable(driver: "profiles (only Default is offered)") }
    let other = EngineProfileID("contract-\(UUID().uuidString.lowercased())")
    let isThere = await engine.openProfile(other)
    try require(isThere, "the other profile opens")
    let found = await engine.bookmarks(matching: "qu", limit: 10, of: other)
    try require(found.isEmpty, "no bookmark of Default in another profile: \(found)")
    try require(await engine.deleteProfile(other), "the profile goes again")
  }
}
