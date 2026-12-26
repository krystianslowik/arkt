import Foundation
import GRDB
import SidebarModel
import os

/// The back and forward lists of the sidebar's tabs (#612), in a file of their own next to the database. Not a table in
/// the database: its backups would keep addresses the user deleted, and a damaged list must never cost the sidebar.
/// Only the user can read the file, and Time Machine leaves it out. An older Arkt does not know it.
public struct TabHistoryStore: TabHistorySaving {
  static let fileName = "TabHistory.sqlite"
  static let formatVersion = 1
  private static let log = Logger(subsystem: "dev.arkt.shell", category: "tab-history")

  let writer: DatabaseQueue

  public static func fileURL(in location: DatabaseLocation) -> URL {
    location.directory.appendingPathComponent(fileName, isDirectory: false)
  }

  /// Opens the file and reads every list. One that is damaged, unreadable or of another format is deleted and made
  /// anew: it holds only these lists, and a copy set aside would keep addresses nothing deletes any more. Nil when that
  /// fails too, or while another process writes to it; Arkt then runs without saved lists. On a disk that refuses the
  /// mark for Time Machine the lists are kept all the same.
  @concurrent
  public static func open(in location: DatabaseLocation) async
    -> (store: TabHistoryStore, lists: [NodeID: SavedTabHistory])?
  {
    dispatchPrecondition(condition: .notOnQueue(.main))
    let url = fileURL(in: location)
    do {
      return try openFile(at: url)
    } catch let error as DatabaseError where error.resultCode == .SQLITE_BUSY {
      log.error("tab lists in use")
      return nil
    } catch {
      log.error("tab lists unreadable \(String(describing: type(of: error)), privacy: .public)")
    }
    do {
      try removeFiles(at: url)
      return try openFile(at: url)
    } catch {
      log.error("tab lists unavailable \(String(describing: type(of: error)), privacy: .public)")
      return nil
    }
  }

  /// Deletes the file, if there is one.
  @concurrent
  public static func remove(in location: DatabaseLocation) async {
    do { try removeFiles(at: fileURL(in: location)) } catch {
      log.error("tab lists not removed \(String(describing: type(of: error)), privacy: .public)")
    }
  }

  private static func removeFiles(at url: URL) throws {
    for suffix in ["", "-journal", "-wal", "-shm"] {
      let file = url.deletingLastPathComponent().appendingPathComponent(fileName + suffix, isDirectory: false)
      do { try FileManager.default.removeItem(at: file) } catch CocoaError.fileNoSuchFile {}
    }
  }

  private static func openFile(at url: URL) throws -> (store: TabHistoryStore, lists: [NodeID: SavedTabHistory]) {
    try ArktDatabase.createPrivateDirectory(at: url.deletingLastPathComponent())
    // Before SQLite opens it, so it is never readable by others; SQLite gives its journal the same mode.
    let mode: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
    if FileManager.default.fileExists(atPath: url.path) {
      try FileManager.default.setAttributes(mode, ofItemAtPath: url.path)
    } else if !FileManager.default.createFile(atPath: url.path, contents: nil, attributes: mode) {
      throw CocoaError(.fileWriteUnknown)
    }
    var file = url
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    do { try file.setResourceValues(values) } catch {
      log.error("tab lists not left out of backups \(String(describing: type(of: error)), privacy: .public)")
    }

    var configuration = Configuration()
    configuration.busyMode = .timeout(1)
    configuration.prepareDatabase { db in
      try db.execute(sql: "PRAGMA secure_delete = ON")       // a deleted address is overwritten, not only unlinked
    }
    let queue = try DatabaseQueue(path: url.path, configuration: configuration)
    do {
      let version = try queue.read { try Int.fetchOne($0, sql: "PRAGMA user_version") }
      if version == 0 {
        try queue.write { db in
          try db.execute(sql: """
            CREATE TABLE tab_history (node_id TEXT PRIMARY KEY NOT NULL, body BLOB NOT NULL) STRICT;
            PRAGMA user_version = \(formatVersion);
            """)
        }
      } else if version != formatVersion {
        throw ArktDatabaseError.newerSchema
      }
      let check = try queue.read { try String.fetchOne($0, sql: "PRAGMA quick_check") }
      guard check == "ok" else { throw ArktDatabaseError.integrityCheckFailed }
      return (TabHistoryStore(writer: queue), try readLists(queue))
    } catch {
      try? queue.close()
      throw error
    }
  }

  /// A row that does not decode is deleted.
  private static func readLists(_ queue: DatabaseQueue) throws -> [NodeID: SavedTabHistory] {
    let decoder = SidebarStorageFormat.makeDecoder()
    var lists: [NodeID: SavedTabHistory] = [:]
    var damaged: [String] = []
    try queue.read { db in
      let rows = try Row.fetchCursor(db, sql: "SELECT node_id, body FROM tab_history")
      while let row = try rows.next() {
        let (id, body): (String, Data) = (row["node_id"], row["body"])
        if let node = NodeID(uuidString: id), let list = try? decoder.decode(SavedTabHistory.self, from: body) {
          lists[node] = list
        } else {
          damaged.append(id)
        }
      }
    }
    if !damaged.isEmpty {
      try queue.write { db in
        for id in damaged { try db.execute(sql: "DELETE FROM tab_history WHERE node_id = ?", arguments: [id]) }
      }
    }
    return lists
  }

  /// One transaction. A list is cut to its limits first; one with nothing left is deleted.
  @concurrent
  public func save(_ changes: [NodeID: SavedTabHistory?]) async throws {
    dispatchPrecondition(condition: .notOnQueue(.main))
    let encoder = SidebarStorageFormat.makeEncoder()
    let rows = try changes.map { node, list in
      (id: node.uuidString, body: try list?.limited().map { try encoder.encode($0) })
    }
    try await writer.write { db in
      for row in rows {
        if let body = row.body {
          try db.execute(sql: """
            INSERT INTO tab_history (node_id, body) VALUES (?, ?)
            ON CONFLICT(node_id) DO UPDATE SET body = excluded.body
            """, arguments: [row.id, body])
        } else {
          try db.execute(sql: "DELETE FROM tab_history WHERE node_id = ?", arguments: [row.id])
        }
      }
    }
  }
}
