import Foundation
import SQLite3
import Synchronization

/// A disk that fails below SQLite: reads of a chosen file fail from an offset on. SQLite's own file layer does all the
/// work; only `xRead` is wrapped. It becomes the default for the test process and leaves every other file alone.
enum FailingReads {
  /// What SQLite makes of EIO on macOS (`SQLITE_IOERR_CORRUPTFS`). `quick_check` reports it as text, and any other
  /// statement as plain `SQLITE_CORRUPT`.
  static let diskError: Int32 = 10 | (33 << 8)

  private struct Failure {
    var offset: Int64
    var onFailure: @Sendable () -> Void
  }

  private struct State {
    var failures: [String: Failure] = [:]
    /// Paths and wrapped methods by the address of the open file.
    var paths: [UInt: String] = [:]
    var originals: [UInt: UInt] = [:]
    var wrapped: [UInt: UInt] = [:]
  }

  private static let state = Mutex(State())

  /// While `body` runs, reads of `file` at `offset` or later fail; `onFailure` runs before each failed read.
  static func from<T>(
    _ offset: Int, of file: URL, onFailure: @escaping @Sendable () -> Void = {}, _ body: () async throws -> T
  ) async rethrows -> T {
    _ = installed
    let path = file.resolvingSymlinksInPath().path
    state.withLock { $0.failures[path] = Failure(offset: Int64(offset), onFailure: onFailure) }
    defer { state.withLock { $0.failures[path] = nil } }
    return try await body()
  }

  /// The address of SQLite's own file layer.
  private static let original = UInt(bitPattern: sqlite3_vfs_find(nil))

  private static let installed: Bool = {
    let vfs = UnsafeMutablePointer<sqlite3_vfs>.allocate(capacity: 1)
    vfs.initialize(to: UnsafeMutablePointer<sqlite3_vfs>(bitPattern: original)!.pointee)
    vfs.pointee.pNext = nil
    vfs.pointee.zName = UnsafePointer(strdup("failing-reads"))
    vfs.pointee.xOpen = { vfs, name, file, flags, outFlags in
      let open = UnsafeMutablePointer<sqlite3_vfs>(bitPattern: original)!.pointee.xOpen!
      let result = open(vfs, name, file, flags, outFlags)
      if result == SQLITE_OK, let name, let file { wrap(file, path: String(cString: name)) }
      return result
    }
    return sqlite3_vfs_register(vfs, 1) == SQLITE_OK
  }()

  private static func wrap(_ file: UnsafeMutablePointer<sqlite3_file>, path: String) {
    let methods = UInt(bitPattern: file.pointee.pMethods)
    let path = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    let wrapped = state.withLock { state in
      state.paths[UInt(bitPattern: file)] = path
      if let known = state.wrapped[methods] { return known }
      let copy = UnsafeMutablePointer<sqlite3_io_methods>.allocate(capacity: 1)
      copy.initialize(to: file.pointee.pMethods.pointee)
      copy.pointee.xRead = { file, buffer, count, offset in FailingReads.read(file, buffer, count, offset) }
      state.wrapped[methods] = UInt(bitPattern: copy)
      state.originals[UInt(bitPattern: copy)] = methods
      return UInt(bitPattern: copy)
    }
    file.pointee.pMethods = UnsafePointer(bitPattern: wrapped)
  }

  private static func read(
    _ file: UnsafeMutablePointer<sqlite3_file>?, _ buffer: UnsafeMutableRawPointer?, _ count: Int32, _ offset: Int64
  ) -> Int32 {
    let methods = UInt(bitPattern: file?.pointee.pMethods)
    let (failure, original) = state.withLock { state in
      (state.paths[UInt(bitPattern: file)].flatMap { state.failures[$0] }, state.originals[methods]!)
    }
    if let failure, offset >= failure.offset {
      failure.onFailure()
      return diskError
    }
    return UnsafePointer<sqlite3_io_methods>(bitPattern: original)!.pointee.xRead(file, buffer, count, offset)
  }
}
