import ArcImport
import Compression
import CoreTestSupport
import CryptoKit
import Foundation
import SQLite3

/// Made-up folders and files of other browsers (#654). No test reads a real browser's folder.
struct OtherBrowserFolder {
  /// Stands for `~/Library/Application Support`.
  let root: URL
  /// Takes the copies, so a test can see that nothing is left.
  let scratch: URL

  static func with<R>(_ body: (OtherBrowserFolder) async throws -> R) async throws -> R {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("other-browsers-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: base) }
    let folder = OtherBrowserFolder(
      root: base.appendingPathComponent("root"), scratch: base.appendingPathComponent("scratch"))
    for url in [folder.root, folder.scratch] {
      try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    return try await body(folder)
  }

  func write(_ text: String, to path: String) throws { try write(Data(text.utf8), to: path) }

  func write(_ data: Data, to path: String) throws {
    let url = root.appendingPathComponent(path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url)
  }

  /// Nobody may read the file at `path` any more. It can still be deleted.
  func forbid(_ path: String) throws {
    try FileManager.default.setAttributes(
      [.posixPermissions: 0], ofItemAtPath: root.appendingPathComponent(path).path)
  }

  func database(_ path: String, _ sql: String) throws {
    try write(Data(), to: path)
    try ReaderTestSupport.execute(root.appendingPathComponent(path), sql)
  }

  func profile(_ browser: OtherBrowser, _ path: String) -> BrowserProfile {
    BrowserProfile(browser: browser, name: "Test", directory: root.appendingPathComponent(path))
  }

  func copy(_ browser: OtherBrowser, _ path: String) throws -> BrowserProfileCopy {
    try .make(of: profile(browser, path), scratchParent: scratch)
  }

  /// Every file below `root` with its content, permissions and time.
  func state() throws -> [String: String] {
    var result: [String: String] = [:]
    for path in try FileManager.default.subpathsOfDirectory(atPath: root.path) {
      let url = root.appendingPathComponent(path)
      let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
      let hash = (try? Data(contentsOf: url)).map { SHA256.hash(data: $0).description } ?? "folder"
      result[path] = "\(hash) \(attributes[.posixPermissions] ?? "") \(attributes[.modificationDate] ?? "")"
    }
    return result
  }
}

extension BrowserProfileCopy {
  /// The whole history in one list, with the size of each batch.
  func allHistory(
    since oldest: Date = .distantPast, limits: HistoryReader.Limits = .init()
  ) throws -> (entries: [HistoryEntry], batches: [Int], summary: RecentHistory.Summary) {
    var entries: [HistoryEntry] = [], batches: [Int] = []
    let summary = try history(since: oldest, limits: limits) {
      entries += $0
      batches.append($0.count)
    }
    return (entries, batches, summary)
  }
}

/// The tables as Chromium and Firefox write them, with the columns that matter here.
enum OtherBrowserSchema {
  static let chromium = """
    CREATE TABLE urls (id INTEGER PRIMARY KEY, url TEXT, title TEXT, visit_count INTEGER, typed_count INTEGER,
      last_visit_time INTEGER, hidden INTEGER);
    CREATE TABLE visits (id INTEGER PRIMARY KEY, url INTEGER, visit_time INTEGER, from_visit INTEGER,
      transition INTEGER);
    CREATE INDEX visits_url_index ON visits (url);
    """
  static let firefox = """
    CREATE TABLE moz_places (id INTEGER PRIMARY KEY, url TEXT, title TEXT, visit_count INTEGER, hidden INTEGER,
      typed INTEGER, last_visit_date INTEGER, guid TEXT);
    CREATE TABLE moz_historyvisits (id INTEGER PRIMARY KEY, from_visit INTEGER, place_id INTEGER, visit_date INTEGER,
      visit_type INTEGER);
    CREATE TABLE moz_bookmarks (id INTEGER PRIMARY KEY, type INTEGER, fk INTEGER, parent INTEGER, position INTEGER,
      title TEXT, dateAdded INTEGER, lastModified INTEGER, guid TEXT);
    INSERT INTO moz_bookmarks VALUES (1, 2, NULL, 0, 0, '', 0, 0, 'root________'),
      (2, 2, NULL, 1, 0, 'menu', 0, 0, 'menu________'), (3, 2, NULL, 1, 1, 'toolbar', 0, 0, 'toolbar_____'),
      (4, 2, NULL, 1, 2, 'tags', 0, 0, 'tags________'), (5, 2, NULL, 1, 3, 'unfiled', 0, 0, 'unfiled_____'),
      (6, 2, NULL, 1, 4, 'mobile', 0, 0, 'mobile______');
    """

  /// 2024-01-01 00:00:00 UTC plus `seconds`, in each browser's own microseconds.
  static func chromium(_ seconds: Int64) -> Int64 { ChromiumTime.webKit(fromUnixSeconds: 1_704_067_200 + seconds) }
  static func firefox(_ seconds: Int64) -> Int64 { (1_704_067_200 + seconds) * 1_000_000 }
  static func date(_ seconds: Double) -> Date { ReaderTestSupport.fixtureBase.addingTimeInterval(seconds) }
}

/// Writes ZIP archives, also ones no tool would write.
struct ZipWriter {
  var isPacked = true
  private(set) var data = Data()
  private var directory = Data()
  private var count = 0

  init() {}

  /// A cut that would leave the whole file tests nothing.
  struct NothingToCut: Error {}

  mutating func add(
    _ name: String, _ text: String, flags: Int = 0, mode: Int = 0o100644, statedSize: Int? = nil,
    checksum: UInt32? = nil, cutTo length: Int? = nil
  ) throws {
    let content = Data(text.utf8)
    let all = isPacked && !content.isEmpty ? try (content as NSData).compressed(using: .zlib) as Data : content
    if let length, length >= all.count { throw NothingToCut() }
    let packed = Data(all.prefix(length ?? all.count))
    let isDeflated = isPacked && !content.isEmpty
    var fields = Data()
    fields.add(20, 2); fields.add(flags, 2); fields.add(isDeflated ? 8 : 0, 2); fields.add(0, 4)
    fields.add(Int(checksum ?? Self.checksum(content)), 4)
    fields.add(packed.count, 4); fields.add(statedSize ?? content.count, 4)
    fields.add(name.utf8.count, 2); fields.add(0, 2)
    let offset = data.count
    data.add(0x0403_4B50, 4)
    data += fields + Data(name.utf8) + packed
    directory.add(0x0201_4B50, 4); directory.add(0x031E, 2)
    directory += fields
    directory.add(0, 2); directory.add(0, 2); directory.add(0, 2); directory.add(mode << 16, 4)
    directory.add(offset, 4)
    directory += Data(name.utf8)
    count += 1
  }

  func finished(comment: String = "") -> Data {
    var result = data + directory
    result.add(0x0605_4B50, 4); result.add(0, 4); result.add(count, 2); result.add(count, 2)
    result.add(directory.count, 4); result.add(data.count, 4); result.add(comment.utf8.count, 2)
    return result + Data(comment.utf8)
  }

  /// Written apart from the reader's, so a mistake there shows.
  private static func checksum(_ data: Data) -> UInt32 {
    var value: UInt32 = 0xFFFF_FFFF
    for byte in data {
      value ^= UInt32(byte)
      for _ in 0..<8 { value = value % 2 == 1 ? (value >> 1) ^ 0xEDB8_8320 : value >> 1 }
    }
    return value ^ 0xFFFF_FFFF
  }
}

extension Data {
  fileprivate mutating func add(_ value: Int, _ bytes: Int) {
    for index in 0..<bytes { append(UInt8(truncatingIfNeeded: value >> (8 * index))) }
  }
}
