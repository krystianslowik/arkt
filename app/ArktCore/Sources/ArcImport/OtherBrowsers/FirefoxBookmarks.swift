import Foundation

/// Reads the bookmarks in Firefox's `places.sqlite` (#654) into the records of the Chromium reader.
enum FirefoxBookmarks {
  /// Firefox's fixed folders, and the Chromium root each one becomes. The fifth one holds tags, which are not
  /// bookmarks of their own.
  private static let roots = [
    ("toolbar_____", "bookmark_bar"), ("menu________", "other"), ("unfiled_____", "other"), ("mobile______", "synced"),
  ]

  private struct Node {
    let id: Int64
    let isFolder: Bool
    let title: String
    let url: String?
    let guid: String?
    let added: Date?
  }

  static func read(from url: URL) throws -> BookmarksReader.Result {
    let database = try ChromiumDatabase(url: url)
    let present = try database.columns(of: "moz_bookmarks")
    let needed = ["id", "type", "fk", "parent", "title", "guid"]
    guard present.isSuperset(of: needed) else {
      throw ChromiumReadError.missingColumns(table: "moz_bookmarks", columns: needed.filter { !present.contains($0) })
    }
    guard try database.columns(of: "moz_places").isSuperset(of: ["id", "url"]) else {
      throw ChromiumReadError.missingColumns(table: "moz_places", columns: ["id", "url"])
    }
    let added = present.contains("dateAdded") ? "b.dateAdded" : "NULL"
    let order = present.contains("position") ? "b.parent, b.position, b.id" : "b.parent, b.id"
    var rows = try database.query(
      """
      SELECT b.id, b.type, b.parent, b.title, b.guid, \(added), p.url
      FROM moz_bookmarks b LEFT JOIN moz_places p ON p.id = b.fk ORDER BY \(order)
      """, columns: ["id", "type", "parent", "title", "guid", "added", "url"])

    var children: [Int64: [Node]] = [:]
    var folders: [String: Int64] = [:]
    while try rows.next() {
      // 1 is a bookmark, 2 a folder, 3 a line between them.
      guard let id = rows.int("id"), let type = rows.int("type"), type == 1 || type == 2 else { continue }
      let guid = rows.text("guid")
      if type == 2, let guid { folders[guid] = id }
      let micros = rows.int("added") ?? 0
      children[rows.int("parent") ?? 0, default: []].append(
        Node(
          id: id, isFolder: type == 2, title: rows.text("title") ?? "", url: rows.text("url"), guid: guid,
          added: micros > 0 ? Date(timeIntervalSince1970: Double(micros) / 1_000_000) : nil))
    }

    var result = BookmarksReader.Result()
    for (guid, root) in roots {
      guard let id = folders[guid] else { continue }
      visit(id, of: children, root: root, path: [], depth: 1, into: &result)
    }
    return result
  }

  private static func visit(
    _ folder: Int64, of children: [Int64: [Node]], root: String, path: [String], depth: Int,
    into result: inout BookmarksReader.Result
  ) {
    for node in children[folder] ?? [] {
      if node.isFolder {
        // Also ends a damaged tree that leads back into itself.
        guard depth < BookmarksReader.maxDepth else {
          result.skippedNodes += 1
          continue
        }
        visit(node.id, of: children, root: root, path: path + [node.title], depth: depth + 1, into: &result)
      } else if let url = node.url {
        // Chromium takes only a UUID; Firefox's ids are shorter.
        let guid = node.guid.map { StableID.uuid(forArcID: "firefox:\($0)").uuidString.lowercased() }
        result.bookmarks.append(
          BookmarkRecord(root: root, folderPath: path, title: node.title, url: url, guid: guid, dateAdded: node.added))
      } else {
        result.skippedNodes += 1
      }
    }
  }
}
