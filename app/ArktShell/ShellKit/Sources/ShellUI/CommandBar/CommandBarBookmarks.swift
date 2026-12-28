import EngineAPI
import Foundation

/// The Bookmarks group (#639, design/command-bar/README.md, "Bookmarks"): the engine's answer for the text, which comes
/// after the keystroke's own rows. Bookmarks have no other place in the shell.
extension CommandBarResults {
  /// A bookmark the engine found.
  public struct Bookmark: Sendable, Equatable {
    public let url: URL
    public let title: String
    /// The folders around it, the outermost first, as the row shows them: "Reading > Later". Empty for none.
    public let folderPath: String
    let matchText: MatchText
    /// The names in `folderPath`.
    let folderText: WordStartMatch.Text
    /// Those and the import's own folder; nil when it is not in that folder.
    let importedText: WordStartMatch.Text?

    public init(url: URL, title: String, folders: [String] = []) {
      self.url = url; self.title = title
      // Every imported bookmark is in the import's folder: its name says nothing.
      let isImported = folders.first == BookmarkMatch.importFolder
      let shown = isImported ? folders.dropFirst() : folders[...]
      folderPath = shown.joined(separator: " > ")
      matchText = MatchText(title: title, url: url)
      folderText = WordStartMatch.Text(folderPath)
      importedText = isImported ? WordStartMatch.Text(folders.joined(separator: " > ")) : nil
    }

    public init(_ match: BookmarkMatch) { self.init(url: match.url, title: match.title, folders: match.folders) }

    /// Whether Return may open it. An imported "javascript:" bookmark would run in the page on screen.
    var isPage: Bool { ["http", "https", "file"].contains(url.scheme?.lowercased()) }
  }

  /// The rows below `rows`: at most three, the best match first, then the engine's order. An address that `rows` shows
  /// already, as a tab or a history page, and the page on screen are left out. A page open in a tab that `rows` does
  /// not show, because the tab is named differently, switches to that tab. A bookmark found only by the name of the
  /// import's own folder is left out: every imported one is in it, and no row shows it.
  static func bookmarkRows(_ match: WordStartMatch, _ input: Input, below rows: [Result]) -> [Result] {
    guard !input.bookmarks.isEmpty else { return [] }
    var shown: Set<URL> = []
    let shownTabs = Set(rows.compactMap { row in
      if case .switchTo(let node) = row.kind { node } else { nil }
    })
    var tabs: [URL: NodeID] = [:]
    for tab in input.openTabs {
      if tab.node == input.currentTab || shownTabs.contains(tab.node) { shown.insert(tab.url) }
      if tabs[tab.url] == nil { tabs[tab.url] = tab.node }
    }
    for row in rows { if case .history(let url) = row.kind { shown.insert(url) } }
    let ranked = input.bookmarks.enumerated().filter(\.element.isPage)
      .compactMap { index, bookmark -> (quality: Int, index: Int, bookmark: Bookmark)? in
        if let quality = match.quality(bookmark) { return (quality, index, bookmark) }
        return match.needsTheImportFolder(bookmark) ? nil : (WordStartMatch.unexplained, index, bookmark)
      }
      .sorted { ($0.quality, $0.index) < ($1.quality, $1.index) }
    var found: [Result] = []
    for (_, _, bookmark) in ranked where found.count < maxRowsPerGroup && shown.insert(bookmark.url).inserted {
      let tab = tabs[bookmark.url]
      var row = Result(kind: tab.map(Kind.switchTo) ?? .bookmark(bookmark.url),
                       title: HostDisplay.title(bookmark.title, for: bookmark.url), subtitle: shownURL(bookmark.url),
                       trailingHint: nil, removalID: nil)
      row.group = .bookmarks
      row.folderPath = bookmark.folderPath
      found.append(row)
    }
    return found
  }

  /// The selection after the bookmarks for the text arrived: the same row, wherever it is now, so Return does what it
  /// did before. A selected bookmark that is gone gives it back to the `initial` row, not to the one in its place.
  static func selectionAfterBookmarks(_ previous: Int, of old: [Result], in fresh: [Result], initial: Int?) -> Int? {
    guard old.indices.contains(previous) else { return initial }
    return fresh.firstIndex { $0.kind == old[previous].kind } ?? initial
  }
}

/// The last answer the bar got for a text. Until the next text is answered, those of its bookmarks that match that text
/// too stay, so the group does not go and come back with every key. No bookmark is shown for a text it does not match.
struct CommandBarBookmarkAnswer {
  /// Enough for three rows after the tabs and history pages among them are left out, and for the next keys.
  static let limit = 50

  private var text = ""
  private var bookmarks: [CommandBarResults.Bookmark] = []

  mutating func take(_ bookmarks: [CommandBarResults.Bookmark], for text: String) {
    self.bookmarks = bookmarks
    self.text = text
  }

  /// The bookmarks to show for `text` now.
  func bookmarks(for text: String) -> [CommandBarResults.Bookmark] {
    if text.isEmpty { return [] }
    if text == self.text { return bookmarks }
    let match = WordStartMatch(text)
    return bookmarks.filter { match.quality($0) != nil }
  }
}
