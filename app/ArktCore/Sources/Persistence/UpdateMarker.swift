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
  /// The note before this one could not be understood: until this update is through, nothing older is deleted.
  var isUnsure = false

  /// A number this version never writes: from a later one, or damaged. It counts as no update begun, and nothing is
  /// deleted.
  static let unknown = UpdateMarker(from: limit, to: limit, hasCopy: true, isUnsure: true)

  /// Some migrations are done, so the data is no longer the old version. False also when the old version has worked
  /// with the file since: then the update starts anew.
  func isConverted(_ applied: Int) -> Bool { applied > from }
  func isHalfConverted(_ applied: Int) -> Bool { applied > from && applied < to }

  // Bit 30 is always set, 27 to 29 hold the version of this layout, 26 is free, 25 is `isUnsure`, 24 is `hasCopy`, 12
  // to 23 are `from` and 0 to 11 are `to`. Give a changed layout the next version.
  private static let layout = 1 << 30 | 1 << 27
  private static let unsureBit = 1 << 25
  private static let copyBit = 1 << 24
  private static let limit = 0xFFF

  /// Counts out of range become a number that is read back as `unknown`.
  private var number: Int {
    Self.layout | (isUnsure ? Self.unsureBit : 0) | (hasCopy ? Self.copyBit : 0) | min(from, Self.limit) << 12
      | min(to, Self.limit)
  }

  /// Nil without a note.
  static func read(_ db: Database) throws -> UpdateMarker? {
    let number = try Int.fetchOne(db, sql: "PRAGMA user_version") ?? 0
    return number == 0 ? nil : UpdateMarker(number: number)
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

extension UpdateMarker {
  private init(number: Int) {
    let marker = UpdateMarker(
      from: number >> 12 & Self.limit, to: number & Self.limit, hasCopy: number & Self.copyBit != 0,
      isUnsure: number & Self.unsureBit != 0)
    self = marker.from < marker.to && marker.number == number ? marker : .unknown
  }
}

extension ArktDatabase {
  /// Call when nothing can stop the start any more, so that `LaunchState.copyBeforeUpdateFailed` reaches the user.
  /// Until then every start says it again. Best effort: when it fails, the next save that works does it. So only a
  /// start in which nothing could be saved at all is followed by one that repeats the message.
  @concurrent
  public func finishUpdate() async {
    do {
      if try await writer.read(UpdateMarker.read) != nil {
        try await writer.write { try UpdateMarker.write(nil, $0) }
      }
      updateNeedsFinish.set(false)
    } catch {
      updateNeedsFinish.set(true)
      ArktLaunch.log.error("update marker not removed \(String(describing: type(of: error)), privacy: .public)")
    }
  }
}
