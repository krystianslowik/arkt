import Foundation
import GRDB

/// Notes in the database file itself that a schema update has begun (#126), so that it is known after Quit too. Kept
/// in `user_version`, a free number in the header of every SQLite file: it needs no table, and it goes wherever the
/// data goes, into copies and backups and aside with a damaged file.
///
/// Written after the copy of the old version and before the first migration. When it cannot be written, nothing is
/// converted. Removed once the data has loaded, or when the start that must report a failed copy is through
/// (`ArktDatabase.finishUpdate`).
struct UpdateMarker: Equatable {
  /// How many migrations the data had before the update, and how many it gets.
  var from: Int
  var to: Int
  /// Whether the data as it was at `from` has a copy.
  var hasCopy: Bool

  /// Some migrations are done, so the data is no longer the old version. False also when the old version has worked
  /// with the file since: then the update starts anew.
  func isConverted(_ applied: Int) -> Bool { applied > from }
  func isHalfConverted(_ applied: Int) -> Bool { applied > from && applied < to }

  private static let mark = 1 << 30
  private static let copyBit = 1 << 28

  private var number: Int { Self.mark | (hasCopy ? Self.copyBit : 0) | from << 12 | to }

  init(from: Int, to: Int, hasCopy: Bool) {
    precondition(0..<4096 ~= from && 0..<4096 ~= to)
    self.from = from
    self.to = to
    self.hasCopy = hasCopy
  }

  private init?(number: Int) {
    guard number & Self.mark != 0 else { return nil }
    self.init(from: number >> 12 & 0xFFF, to: number & 0xFFF, hasCopy: number & Self.copyBit != 0)
  }

  static func read(_ db: Database) throws -> UpdateMarker? {
    try Int.fetchOne(db, sql: "PRAGMA user_version").flatMap(Self.init(number:))
  }

  static func write(_ marker: UpdateMarker?, _ db: Database) throws {
    try db.execute(sql: "PRAGMA user_version = \(marker?.number ?? 0)")
  }

  /// Writes the marker before the first migration. `applied`: how many migrations the file had when it was copied. With
  /// more by now, another Arkt is converting it and the copy may not be the old version, so this start stops.
  func begin(_ db: Database, _ migrator: DatabaseMigrator, applied: Int) throws {
    guard try migrator.appliedIdentifiers(db).count == applied else { throw DatabaseError(resultCode: .SQLITE_BUSY) }
    try Self.write(self, db)
  }

  /// Whether the file at `url` holds half-converted data. False when it cannot be read.
  static func isHalfConverted(_ url: URL, _ migrator: DatabaseMigrator) -> Bool {
    var configuration = Configuration()
    configuration.readonly = true
    guard let queue = try? DatabaseQueue(path: url.path, configuration: configuration) else { return false }
    defer { try? queue.close() }
    let answer = try? queue.read { db in
      guard let marker = try read(db) else { return false }
      return marker.isHalfConverted(try migrator.appliedIdentifiers(db).count)
    }
    return answer ?? false
  }
}

extension ArktDatabase {
  /// Call when nothing can stop the start any more, so that `LaunchState.copyBeforeUpdateFailed` reaches the user.
  /// Until then every start says it again. Best effort: when it fails, the next start repeats the message.
  @concurrent
  public func finishUpdate() async {
    do {
      guard try await writer.read(UpdateMarker.read) != nil else { return }
      try await writer.write { try UpdateMarker.write(nil, $0) }
    } catch {
      ArktLaunch.log.error("update marker not removed \(String(describing: type(of: error)), privacy: .public)")
    }
  }
}
