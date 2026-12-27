import Foundation

/// A bookmarks page the user exported from any browser and chose: also the way out when a browser keeps its bookmarks
/// encrypted (#654).
public enum BookmarksFile {
  static let maxSize = 256 << 20

  /// The bookmarks that are pages, without user names and passwords in their addresses. All are under the root `other`,
  /// with the page's folders. The file is only read. Throws `BrowserReadProblem`: `damaged` when it is no bookmarks
  /// page, `couldNotCopy` when it is gone. Reading blocks on disk: call it off the main actor.
  public static func read(_ file: URL) throws -> BookmarksReader.Result {
    try read(file, open: FileHandle.init(forReadingFrom:))
  }

  static func read(_ file: URL, open: FileOpening) throws -> BookmarksReader.Result {
    do {
      return try BookmarksPage.read(LimitedFile.read(file, limit: maxSize, open: open)).cleaned()
    } catch BrowserReadProblem.missing {
      throw BrowserReadProblem.couldNotCopy                 // the user chose it, so no browser failed to save it
    } catch { throw BrowserReadProblem(error) }
  }
}

/// Reads a bookmarks page, the HTML file browsers have exchanged bookmarks in since Netscape: `<DL>` is a folder's
/// list, `<H3>` its title and `<A HREF>` a bookmark. Closing tags of items are optional, so this follows the tags and
/// builds no document.
enum BookmarksPage {
  static func read(_ data: Data) throws -> BookmarksReader.Result {
    let bytes = [UInt8](data)
    var result = BookmarksReader.Result()
    /// The open lists' folder titles; nil for the page's own list.
    var folders: [String?] = []
    var nextFolder: String?
    var link: [String: String]?
    var isList = false
    /// Where the text of the open title or link starts. A closing tag without an opening one is ignored: reading back
    /// to an earlier title each time would take forever on a page full of them.
    var titleStart: Int?
    var linkStart = 0
    var position = 0

    while let open = bytes[position...].firstIndex(of: UInt8(ascii: "<")) {
      if bytes[open...].starts(with: "<!--".utf8) {
        position = end(of: "-->", in: bytes, from: open + 4) ?? bytes.count
        continue
      }
      guard let tag = tag(in: bytes, at: open) else { break }
      position = tag.end
      switch tag.name {
      case "dl":
        isList = true
        folders.append(nextFolder)
        nextFolder = nil
      case "/dl":
        _ = folders.popLast()
      case "h3":
        titleStart = tag.end
      case "/h3":
        guard let start = titleStart else { break }
        titleStart = nil
        nextFolder = text(bytes[start..<open])
      case "a":
        link = tag.attributes
        linkStart = tag.end
      case "/a":
        guard let attributes = link else { break }
        link = nil
        guard let address = attributes["href"], !address.isEmpty, folders.count < BookmarksReader.maxDepth else {
          result.skippedNodes += 1
          break
        }
        result.bookmarks.append(
          BookmarkRecord(
            root: "other", folderPath: folders.compactMap { $0 }, title: text(bytes[linkStart..<open]),
            url: address, guid: nil,
            dateAdded: attributes["add_date"].flatMap(Double.init).flatMap {
              $0 > 0 ? Date(timeIntervalSince1970: $0) : nil
            }))
      default: break
      }
    }
    guard isList else { throw BrowserReadProblem.damaged }
    return result
  }

  private static func end(of mark: String, in bytes: [UInt8], from start: Int) -> Int? {
    let mark = Array(mark.utf8)
    guard start + mark.count <= bytes.count else { return nil }
    return (start...(bytes.count - mark.count)).first { bytes[$0] == mark[0] && bytes[$0...].starts(with: mark) }
      .map { $0 + mark.count }
  }

  private static func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || (0x09...0x0D).contains(byte) }

  /// The tag that starts at `start`: its lowercased name (`/a` for a closing one), its attributes and the place after
  /// it. Nil when the page ends inside it.
  private static func tag(
    in bytes: [UInt8], at start: Int
  ) -> (name: String, attributes: [String: String], end: Int)? {
    let close = UInt8(ascii: ">"), equals = UInt8(ascii: "=")
    var at = start + 1
    func word(until stop: (UInt8) -> Bool) -> String {
      let from = at
      while at < bytes.count, !stop(bytes[at]) { at += 1 }
      return String(decoding: bytes[from..<at], as: UTF8.self)
    }
    let name = word { isSpace($0) || $0 == close }.lowercased()
    var attributes: [String: String] = [:]
    while at < bytes.count {
      if isSpace(bytes[at]) { at += 1; continue }
      if bytes[at] == close { return (name, attributes, at + 1) }
      let key = word { isSpace($0) || $0 == close || $0 == equals }.lowercased()
      guard at < bytes.count, bytes[at] == equals else { continue }
      at += 1
      guard at < bytes.count else { return nil }
      let quote = bytes[at]
      if quote == UInt8(ascii: "\"") || quote == UInt8(ascii: "'") {
        at += 1
        attributes[key] = decoded(word { $0 == quote })
        at += 1
      } else {
        attributes[key] = decoded(word { isSpace($0) || $0 == close })
      }
    }
    return nil
  }

  private static func text(_ bytes: ArraySlice<UInt8>) -> String {
    decoded(String(decoding: bytes, as: UTF8.self)).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static let names = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{A0}"]

  /// `text` with `&amp;`, `&#38;` and `&#x26;` read. Anything else after an `&` stays as it is.
  static func decoded(_ text: String) -> String {
    guard text.contains("&") else { return text }
    var result = ""
    var rest = text[...]
    while let mark = rest.firstIndex(of: "&") {
      result += rest[..<mark]
      rest = rest[rest.index(after: mark)...]
      guard let end = rest.prefix(10).firstIndex(of: ";"), let character = character(rest[..<end]) else {
        result += "&"
        continue
      }
      result += character
      rest = rest[rest.index(after: end)...]
    }
    return result + rest
  }

  private static func character(_ name: Substring) -> String? {
    guard name.hasPrefix("#") else { return names[String(name)] }
    let digits = name.dropFirst()
    let code = digits.first == "x" || digits.first == "X" ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
    return code.flatMap(Unicode.Scalar.init).map { String(Character($0)) }
  }
}
