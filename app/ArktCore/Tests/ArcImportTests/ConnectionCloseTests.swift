@testable import ArcImport
import Foundation
import SQLite3
import Testing

/// Each reader connection is closed once, also when the file cannot be opened (#1083). A second close of the same
/// connection can hit one that another thread has just opened at the freed address.
struct ConnectionCloseTests {
  /// The result of every close, in order.
  private final class Closes {
    private(set) var codes: [Int32] = []

    func close(_ handle: OpaquePointer?) -> Int32 {
      // Nil would be a no-op for SQLite: the connection of the failed open would be lost.
      let code = handle == nil ? SQLITE_MISUSE : sqlite3_close(handle)
      codes.append(code)
      return code
    }
  }

  private func missingFile() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("no-such-\(UUID().uuidString)")
  }

  private func withDatabase(_ body: (URL) throws -> Void) throws {
    let url = missingFile()
    defer { try? FileManager.default.removeItem(at: url) }
    var handle: OpaquePointer?
    #expect(sqlite3_open(url.path, &handle) == SQLITE_OK)
    #expect(sqlite3_exec(handle, "CREATE TABLE t (a)", nil, nil, nil) == SQLITE_OK)
    #expect(sqlite3_close(handle) == SQLITE_OK)
    try body(url)
  }

  @Test func aFailedOpenClosesItsConnectionOnce() {
    let closes = Closes()
    #expect(throws: ChromiumReadError.cannotOpen(SQLITE_CANTOPEN)) {
      _ = try ChromiumDatabase(url: missingFile(), close: closes.close)
    }
    #expect(closes.codes == [SQLITE_OK])
  }

  @Test func aFailedOpenOfTheHistoryClosesItsConnectionOnce() {
    let closes = Closes()
    #expect(throws: HistoryReader.ReadError.cannotOpen(code: SQLITE_CANTOPEN)) {
      _ = try HistoryReader.Database(missingFile(), close: closes.close)
    }
    #expect(closes.codes == [SQLITE_OK])
  }

  @Test func anOpenDatabaseIsClosedOnceAtItsEnd() throws {
    try withDatabase { url in
      let closes = Closes()
      do {
        let database = try ChromiumDatabase(url: url, close: closes.close)
        #expect(try database.columns(of: "t") == ["a"])
      }
      #expect(closes.codes == [SQLITE_OK])
    }
  }

  @Test func anOpenHistoryIsClosedOnceAtItsEnd() throws {
    try withDatabase { url in
      let closes = Closes()
      do {
        let database = try HistoryReader.Database(url, close: closes.close)
        #expect(try database.columns(of: "t") == ["a"])
      }
      #expect(closes.codes == [SQLITE_OK])
    }
  }
}
