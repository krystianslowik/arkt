import Compression
import Foundation

/// Reads single files of a ZIP archive into memory (#654). It writes nothing to disk, so no name in the archive can
/// lead anywhere; names that try to are left out all the same. Archives over 4 GB (ZIP64) are `tooLarge`.
struct ZipFile: Sendable {
  struct Entry: Sendable, Equatable {
    let name: String
    let size: Int
    fileprivate let packedSize: Int
    fileprivate let offset: Int
    fileprivate let method: Int
    fileprivate let checksum: UInt32

    var fileName: String { (name as NSString).lastPathComponent }
  }

  private static let maxDirectorySize = 16 << 20
  private static let chunk = 64 << 10

  let url: URL
  private let open: FileOpening
  /// The plain files, in the archive's order: no folders, links, encrypted files or unsafe names.
  let entries: [Entry]

  init(url: URL, open: @escaping FileOpening = FileHandle.init(forReadingFrom:)) throws {
    self.url = url
    self.open = open
    let handle: FileHandle
    do { handle = try open(url) } catch { throw BrowserReadProblem(opening: error) }
    defer { try? handle.close() }
    let length = Int(clamping: try Self.reading { try handle.seekToEnd() })
    // The end record is 22 bytes and a comment of at most 65,535. Without a comment nothing else is read here.
    var tail: [UInt8] = [], tailStart = 0, found: Int?
    for size in [22, 22 + 0xFFFF] where found == nil {
      tailStart = max(0, length - size)
      tail = try Self.bytes(handle, at: tailStart, count: length - tailStart)
      found = stride(from: tail.count - 22, through: 0, by: -1).first {
        tail.number(at: $0, bytes: 4) == 0x0605_4B50 && $0 + 22 + tail.number(at: $0 + 20, bytes: 2) == tail.count
      }
    }
    guard let end = found else { throw BrowserReadProblem.unknownFormat }
    let count = tail.number(at: end + 10, bytes: 2)
    let size = tail.number(at: end + 12, bytes: 4), start = tail.number(at: end + 16, bytes: 4)
    guard count != 0xFFFF, size != 0xFFFF_FFFF, start != 0xFFFF_FFFF, size <= Self.maxDirectorySize else {
      throw BrowserReadProblem.tooLarge
    }
    guard start + size <= tailStart + end else { throw BrowserReadProblem.damaged }

    let directory = try Self.bytes(handle, at: start, count: size)
    var entries: [Entry] = []
    var position = 0
    for _ in 0..<count {
      guard position + 46 <= directory.count, directory.number(at: position, bytes: 4) == 0x0201_4B50 else {
        throw BrowserReadProblem.damaged
      }
      let nameLength = directory.number(at: position + 28, bytes: 2)
      let next = position + 46 + nameLength + directory.number(at: position + 30, bytes: 2)
        + directory.number(at: position + 32, bytes: 2)
      guard next <= directory.count else { throw BrowserReadProblem.damaged }
      let name = String(decoding: directory[(position + 46)..<(position + 46 + nameLength)], as: UTF8.self)
      let isEncrypted = directory.number(at: position + 8, bytes: 2) & 1 != 0
      let isLink = (directory.number(at: position + 38, bytes: 4) >> 16) & 0o170000 == 0o120000
      if !isEncrypted, !isLink, Self.isSafeFile(name) {
        entries.append(
          Entry(
            name: name, size: directory.number(at: position + 24, bytes: 4),
            packedSize: directory.number(at: position + 20, bytes: 4),
            offset: directory.number(at: position + 42, bytes: 4),
            method: directory.number(at: position + 10, bytes: 2),
            checksum: UInt32(directory.number(at: position + 16, bytes: 4))))
      }
      position = next
    }
    self.entries = entries
  }

  /// A file below the archive's own folder: no absolute path, no way up, no Mac metadata.
  static func isSafeFile(_ name: String) -> Bool {
    guard !name.isEmpty, !name.hasPrefix("/"), !name.hasSuffix("/"), !name.contains("\\"), !name.contains("\0") else {
      return false
    }
    let parts = name.split(separator: "/", omittingEmptySubsequences: false)
    return !parts.contains { $0.isEmpty || $0 == "." || $0 == ".." } && parts.first != "__MACOSX"
  }

  /// The whole file. It is never bigger than the archive says, nor than `limit`.
  func contents(of entry: Entry, limit: Int) throws -> Data {
    guard entry.size <= limit else { throw BrowserReadProblem.tooLarge }
    let data = try unpack(entry, upTo: entry.size + 1)
    guard data.count == entry.size, CRC32.of(data) == entry.checksum else { throw BrowserReadProblem.damaged }
    return data
  }

  /// The first `count` bytes, or all when there are fewer, read in steps of that size. The checksum is not checked.
  func beginning(of entry: Entry, count: Int) throws -> Data {
    let data = try unpack(entry, upTo: count)
    // A file cut short can end without an error.
    guard data.count >= min(entry.size, count) else { throw BrowserReadProblem.damaged }
    return data
  }

  private func unpack(_ entry: Entry, upTo limit: Int) throws -> Data {
    guard entry.method == 0 || entry.method == 8 else { throw BrowserReadProblem.unknownFormat }
    let handle: FileHandle
    do { handle = try open(url) } catch { throw BrowserReadProblem(opening: error) }
    defer { try? handle.close() }
    let header = try Self.bytes(handle, at: entry.offset, count: 30)
    guard header.number(at: 0, bytes: 4) == 0x0403_4B50 else { throw BrowserReadProblem.damaged }
    let start = entry.offset + 30 + header.number(at: 26, bytes: 2) + header.number(at: 28, bytes: 2)
    if entry.method == 0 { return Data(try Self.bytes(handle, at: start, count: min(entry.packedSize, limit))) }

    try Self.reading { try handle.seek(toOffset: UInt64(start)) }
    var left = entry.packedSize
    let chunk = min(Self.chunk, limit)
    // COMPRESSION_ZLIB is the bare deflate stream a ZIP holds.
    let filter: InputFilter<Data>
    var result = Data()
    do {
      filter = try InputFilter(.decompress, using: .zlib, bufferCapacity: chunk) { _ in
        guard left > 0, let part = try Self.reading({ try handle.read(upToCount: min(left, chunk)) }), !part.isEmpty
        else { return nil }
        left -= part.count
        return part
      }
      while result.count < limit, let part = try filter.readData(ofLength: min(chunk, limit - result.count)) {
        result.append(part)
      }
    } catch let problem as BrowserReadProblem {
      throw problem
    } catch { throw BrowserReadProblem.damaged }
    return result
  }

  /// The disk failed, not the archive.
  private static func reading<R>(_ body: () throws -> R) throws -> R {
    do { return try body() } catch { throw BrowserReadProblem.couldNotRead }
  }

  private static func bytes(_ handle: FileHandle, at offset: Int, count: Int) throws -> [UInt8] {
    var data = Data()
    try reading {
      try handle.seek(toOffset: UInt64(offset))
      while data.count < count, let part = try handle.read(upToCount: count - data.count), !part.isEmpty {
        data += part
      }
    }
    guard data.count == count else { throw BrowserReadProblem.damaged }
    return Array(data)
  }
}

extension [UInt8] {
  /// A little-endian number of up to four bytes; the caller has checked the range.
  fileprivate func number(at position: Int, bytes: Int) -> Int {
    (0..<bytes).reduce(0) { $0 | Int(self[position + $1]) << (8 * $1) }
  }
}

/// The checksum of a ZIP entry.
enum CRC32 {
  private static let table: [UInt32] = (0..<256).map { index in
    (0..<8).reduce(UInt32(index)) { value, _ in value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
  }

  static func of(_ data: Data) -> UInt32 {
    ~data.reduce(~UInt32(0)) { table[Int(($0 ^ UInt32($1)) & 0xFF)] ^ ($0 >> 8) }
  }
}
