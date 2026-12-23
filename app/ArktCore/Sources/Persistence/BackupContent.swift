import CryptoKit
import Foundation
import GRDB

extension Backups {
  /// What a backup restores, for comparing two of them: file bytes also differ for reasons that are not content. The
  /// sidebar compares as stored and is never decoded into the model, which takes seconds for thousands of
  /// tabs.
  struct Content: Equatable {
    /// The stored sidebar; nil when none was saved.
    private let sidebar: Data?
    private let hasSidebarContent: Bool
    private let hasArchivedItems: Bool
    /// SHA-256 over every archive row and every setting.
    private let rows: String

    /// The parts of a sidebar document that say whether it is empty; the same in every format.
    private struct Outline: Decodable {
      struct Entry: Decodable { init(from decoder: any Decoder) {} }
      struct Favorites: Decodable { var items: [Entry] }
      var spaces: [Entry]
      var favorites: [Favorites]
    }

    /// A table added later must be read here too, or its changes alone will not lead to a backup.
    /// Throws for content this build cannot read: a damaged row, or a newer format.
    init(of source: some DatabaseReader) throws {
      let (stored, hasArchivedItems, rows) = try source.read { db in
        var hash = SHA256()
        var hasArchivedItems = false
        if try db.tableExists("archived_item") {
          hasArchivedItems = try Self.add("SELECT * FROM archived_item ORDER BY id", of: db, to: &hash)
        }
        if try db.tableExists("setting") {
          _ = try Self.add("SELECT key, value FROM setting ORDER BY key", of: db, to: &hash)
        }
        let rows = hash.finalize().map { String(format: "%02x", $0) }.joined()
        return (try SidebarStore.fetchStored(db), hasArchivedItems, rows)
      }
      if let stored {
        let outline = try JSONDecoder().decode(Outline.self, from: try SidebarStore.checkedBody(stored))
        hasSidebarContent = !(outline.spaces.isEmpty && outline.favorites.allSatisfy(\.items.isEmpty))
      } else {
        hasSidebarContent = false
      }
      self.sidebar = stored?.body
      self.hasArchivedItems = hasArchivedItems
      self.rows = rows
    }

    /// No user data: no Space, no node and no `archived_item` row. Archive rows only come from real use or a real
    /// import, so counting them cannot let a seeded empty sidebar start evicting real backups. Rows in `setting`
    /// (archive thresholds, `autoArchiveStartedAt`, import record) deliberately do not count here (#100): an empty
    /// install that only resolved `autoArchiveStartedAt` or changed a preference holds no browsing data and must not
    /// evict older backups that do. A schema without `archived_item` (v1) has only the sidebar. Content that cannot be
    /// read has no `Content` and is backed up: skipping it must never risk skipping user data.
    var isEmpty: Bool { !hasArchivedItems && !hasSidebarContent }

    func hasSameSidebar(as other: Content) -> Bool { sidebar == other.sidebar }

    /// The same but for tabs' `lastActiveAt`. A document in another format is different.
    func differsOnlyInActivity(from other: Content) -> Bool {
      guard rows == other.rows, let sidebar = withoutActivity(), let otherSidebar = other.withoutActivity() else {
        return false
      }
      return sidebar.isEqual(otherSidebar)
    }

    private func withoutActivity() -> NSDictionary? {
      func strip(_ value: Any) -> Any {
        if let object = value as? [String: Any] {
          return object.filter { $0.key != "lastActiveAt" }.mapValues(strip)
        }
        if let array = value as? [Any] { return array.map(strip) }
        return value
      }
      guard let sidebar, let document = try? JSONSerialization.jsonObject(with: sidebar) else { return nil }
      return strip(document) as? NSDictionary
    }

    /// Hashes each column's name, type, length and value. Returns whether there was a row.
    private static func add(_ sql: String, of db: Database, to hash: inout SHA256) throws -> Bool {
      var found = false
      let cursor = try Row.fetchCursor(db, sql: sql)
      while let row = try cursor.next() {
        found = true
        for (column, value) in row {
          let (type, bytes): (String, Data) = switch value.storage {
          case .null: ("null", Data())
          case .int64(let number): ("int", Data(String(number).utf8))
          case .double(let number): ("real", Data(String(number).utf8))
          case .string(let text): ("text", Data(text.utf8))
          case .blob(let data): ("blob", data)
          }
          hash.update(data: Data("\(column) \(type) \(bytes.count) ".utf8))
          hash.update(data: bytes)
        }
      }
      return found
    }
  }
}
