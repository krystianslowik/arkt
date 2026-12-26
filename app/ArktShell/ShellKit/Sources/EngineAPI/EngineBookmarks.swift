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
    // An accent counts in an address: "paypal" must not find a look-alike host.
    let words = Self.words(of: text), addressWords = Self.words(of: text, foldsAccents: false)
    guard !words.isEmpty, limit > 0 else { return [] }
    var found: [BookmarkMatch] = []
    for bookmark in bookmarks where found.count < limit {
      let names = ([bookmark.title] + bookmark.folderPath).flatMap { Self.words(of: $0) }
      let address = Self.words(of: bookmark.url, foldsAccents: false)
      guard zip(words, addressWords).allSatisfy({ word, addressWord in
        names.contains { $0.hasPrefix(word) } || address.contains { $0.hasPrefix(addressWord) }
      }), let url = URL(string: bookmark.url) else { continue }
      found.append(BookmarkMatch(url: url, title: bookmark.title,
                                 folders: [BookmarkMatch.importFolder] + bookmark.folderPath))
    }
    return found
  }

  /// Runs of letters and digits, without case.
  private static func words(of text: String, foldsAccents: Bool = true) -> [String] {
    text.split { !($0.isLetter || $0.isNumber) }.map {
      $0.folding(options: foldsAccents ? [.caseInsensitive, .diacriticInsensitive] : .caseInsensitive, locale: nil)
    }
  }
}
