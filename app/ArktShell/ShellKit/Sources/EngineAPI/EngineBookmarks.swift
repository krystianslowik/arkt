import Foundation

// The profile's bookmarks as the command bar finds them (#639). There is no other bookmarks surface: they come from the
// browser data import (`EngineImporting.importBookmarks`) and are only read here.

/// A bookmark that matches a text.
public struct BookmarkMatch: Hashable, Sendable {
  /// The folder an import writes into; it leads the `folders` of every imported bookmark.
  public static let importFolder = "Imported"

  public var url: URL
  /// The bookmark's own title; empty when it has none.
  public var title: String
  /// The names of the folders it is in, the outermost first, without the engine's own top folders ("Other bookmarks").
  public var folders: [String]

  public init(url: URL, title: String, folders: [String] = []) {
    self.url = url; self.title = title; self.folders = folders
  }
}

extension EngineClient {
  /// Default: none, for an engine whose bookmarks the shell cannot read.
  public func bookmarks(matching text: String, limit: Int) async -> [BookmarkMatch] { [] }
}

extension ImportRecording {
  /// The imported bookmarks by contract rule 35, in the order they were imported, for the engines without a profile.
  public func bookmarks(matching text: String, limit: Int) -> [BookmarkMatch] {
    let words = Self.words(of: text)
    guard !words.isEmpty, limit > 0 else { return [] }
    var found: [BookmarkMatch] = []
    for bookmark in bookmarks where found.count < limit {
      let own = ([bookmark.title, bookmark.url] + bookmark.folderPath).flatMap(Self.words(of:))
      guard words.allSatisfy({ word in own.contains { $0.hasPrefix(word) } }), let url = URL(string: bookmark.url)
      else { continue }
      found.append(BookmarkMatch(url: url, title: bookmark.title,
                                 folders: [BookmarkMatch.importFolder] + bookmark.folderPath))
    }
    return found
  }

  /// Runs of letters and digits, without case and accents.
  private static func words(of text: String) -> [Substring] {
    text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
      .split { !($0.isLetter || $0.isNumber) }
  }
}
