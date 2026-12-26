import Boosts
import Foundation
import GRDB

/// The Boosts (#645) in the `setting` table, one row each under `boost/<site>`: no migration, so an older build still
/// opens the file, and backups have them, as they compare and copy the whole table.
///
/// The user's own code may be in a row, so an unreadable one is never replaced by a default: loading leaves it alone,
/// and a new Boost for its site moves it to `unreadable-boost/<site>` first, with a number behind it when an earlier
/// one is there.
public struct BoostStore: BoostStoring {
  static let prefix = "boost/"
  static let unreadablePrefix = "unreadable-boost/"
  let database: ArktDatabase

  public init(database: ArktDatabase) { self.database = database }

  @concurrent
  public func loadBoosts() async throws -> [Boost] {
    dispatchPrecondition(condition: .notOnQueue(.main))
    let rows = try await database.writer.read { db in
      // "0" follows "/": every key with the prefix, by the primary key's index.
      try Row.fetchAll(db, sql: "SELECT key, value FROM setting WHERE key >= 'boost/' AND key < 'boost0' ORDER BY key")
        .map { (key: $0["key"] as String, value: $0["value"] as Data) }
    }
    let boosts = rows.compactMap { Self.decode($0.value, key: $0.key) }
    if boosts.count != rows.count {
      ArktLaunch.log.error("boosts not readable: \(rows.count - boosts.count, privacy: .public)")
    }
    return boosts
  }

  @concurrent
  public func save(_ boost: Boost, at date: Date) async throws {
    dispatchPrecondition(condition: .notOnQueue(.main))
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let value = try encoder.encode(boost), key = Self.prefix + boost.site, site = boost.site
    let updatedAt = date.timeIntervalSinceReferenceDate
    try await database.writer.write { db in
      let stored = try Data.fetchOne(db, sql: "SELECT value FROM setting WHERE key = ?", arguments: [key])
      if let stored, Self.decode(stored, key: key) == nil {
        var free = Self.unreadablePrefix + site, number = 1
        while try Int.fetchOne(db, sql: "SELECT 1 FROM setting WHERE key = ?", arguments: [free]) != nil {
          number += 1
          free = "\(Self.unreadablePrefix)\(site)#\(number)"
        }
        try db.execute(sql: "UPDATE setting SET key = ? WHERE key = ?", arguments: [free, key])
      }
      try db.execute(
        sql: """
          INSERT INTO setting (key, value, updated_at) VALUES (?, ?, ?)
          ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at
          """,
        arguments: [key, value, updatedAt])
    }
  }

  @concurrent
  public func removeBoost(of site: String) async throws {
    dispatchPrecondition(condition: .notOnQueue(.main))
    try await database.writer.write { db in
      try db.execute(sql: "DELETE FROM setting WHERE key = ?", arguments: [Self.prefix + site])
    }
  }

  /// Nil for a value that is no Boost, or the one of another site than its key says: it must not run there.
  private static func decode(_ value: Data, key: String) -> Boost? {
    guard let boost = try? JSONDecoder().decode(Boost.self, from: value), prefix + boost.site == key else { return nil }
    return boost
  }
}
