import Foundation

/// A read-only scratch copy of the Arc profiles under a Chromium `User Data` root (#506).
///
/// The import readers (#508 to #510) open the copies, never Arc's own files, so Arc can keep running and nothing is
/// ever written to its profile. The copy lives in a `0700` directory with `0600` files and is removed on success, on
/// failure (`withSnapshot`) and at launch (`sweepStale`). The type reads file bytes only to copy them; it never
/// opens a database, never decodes content and never touches the Keychain.
public struct ArcProfileSnapshot: Sendable {
  public struct RootNotFound: Error, Equatable {}

  public enum SkipReason: Error, Sendable, Equatable, CustomStringConvertible {
    /// The file does not exist in the profile. Normal for profiles that never used a feature.
    case missing
    /// The copy failed twice, for example because the disk is full.
    case copyFailed
    /// The file's own permissions or macOS do not let Arkt read it.
    case noPermission
    /// The file (or its -wal/-shm/-journal) changed during both copy attempts, so a consistent copy was not possible.
    case changedWhileCopying

    public var description: String {
      switch self {
      case .missing: "missing"
      case .copyFailed: "copy failed"
      case .noPermission: "no permission"
      case .changedWhileCopying: "changed while copying"
      }
    }
  }

  public struct SkippedFile: Sendable, Equatable {
    public let file: String
    public let reason: SkipReason

    public init(file: String, reason: SkipReason) {
      self.file = file
      self.reason = reason
    }
  }

  public struct Profile: Sendable, Equatable {
    /// The source folder name, such as `Default` or `Profile 2`.
    public let name: String
    /// The scratch folder holding the copies, laid out like the source (`Network/Cookies` stays under `Network`).
    public let directory: URL
    /// Relative paths of the copied files, including any `-wal`, `-shm` and `-journal` companions.
    public let copied: [String]
    public let skipped: [SkippedFile]
  }

  /// File operations, injectable so tests can fail or disturb a copy deterministically.
  public struct Operations: Sendable {
    public var copy: @Sendable (_ source: URL, _ destination: URL) throws -> Void

    public init(copy: @escaping @Sendable (URL, URL) throws -> Void) {
      self.copy = {
        try copy($0, $1)
        ArcProfileSnapshot.unlock($1)
      }
    }

    public static let live = Operations(copy: { try FileManager.default.copyItem(at: $0, to: $1) })
  }

  /// Prefix of every scratch directory this type creates; `sweepStale` removes only directories with it.
  public static let directoryPrefix = "arkt-arc-snapshot-"

  /// Names the process, so that no other one takes the copy of a running import for a leftover.
  static func directoryName(process: Int32 = getpid()) -> String { "\(directoryPrefix)\(process)-\(UUID().uuidString)" }

  /// The scratch folder holding every profile copy.
  public let directory: URL
  public let profiles: [Profile]

  // MARK: - Locating

  /// Arc's standard profile root, `~/Library/Application Support/Arc/User Data`.
  public static func defaultRoot() -> URL {
    FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Application Support/Arc/User Data", isDirectory: true)
  }

  /// A directory under `root` is a profile when it holds a `Preferences` or `History` file. Sorted by name.
  public static func profileDirectories(in root: URL) -> [URL] {
    let children = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
    return children.filter { child in
      ["Preferences", "History"].contains { FileManager.default.fileExists(atPath: child.appendingPathComponent($0).path) }
    }.sorted { $0.lastPathComponent < $1.lastPathComponent }
  }

  // MARK: - Snapshot

  /// One entry of the copy list: the label shown when skipped, and the relative paths to try in order.
  struct Entry {
    let label: String
    let candidates: [String]
    let hasCompanions: Bool
  }

  private static let entries: [Entry] = [
    Entry(label: "History", candidates: ["History"], hasCompanions: true),
    Entry(label: "Login Data", candidates: ["Login Data"], hasCompanions: true),
    Entry(label: "Cookies", candidates: ["Network/Cookies", "Cookies"], hasCompanions: true),
    Entry(label: "Web Data", candidates: ["Web Data"], hasCompanions: true),
    Entry(label: "Bookmarks", candidates: ["Bookmarks"], hasCompanions: false),
    Entry(label: "Preferences", candidates: ["Preferences"], hasCompanions: false),
    Entry(label: "Secure Preferences", candidates: ["Secure Preferences"], hasCompanions: false),
  ]

  /// Copies the profile files under `root` into a new scratch directory inside `scratchParent`.
  ///
  /// Throws `RootNotFound` when `root` is not a directory. Any other failure removes the partial scratch directory
  /// before rethrowing. Files that cannot be copied are reported in `Profile.skipped`, never thrown.
  public static func make(
    root: URL, scratchParent: URL = FileManager.default.temporaryDirectory, operations: Operations = .live
  ) throws -> ArcProfileSnapshot {
    let files = FileManager.default
    var isDirectory: ObjCBool = false
    guard files.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
      throw RootNotFound()
    }
    let scratch = scratchParent.appendingPathComponent(directoryName(), isDirectory: true)
    do {
      try createPrivateDirectory(scratch)
      var profiles: [Profile] = []
      for source in profileDirectories(in: root) {
        let destination = scratch.appendingPathComponent(source.lastPathComponent, isDirectory: true)
        try createPrivateDirectory(destination)
        profiles.append(try copyProfile(from: source, to: destination, entries: entries, operations: operations))
      }
      return ArcProfileSnapshot(directory: scratch, profiles: profiles)
    } catch {
      delete(scratch)
      throw error
    }
  }

  /// Copies only `entries` of the one folder `source`: another browser's profile (#654), by the same rules.
  static func make(
    copying entries: [Entry], from source: URL, scratchParent: URL, operations: Operations
  ) throws -> ArcProfileSnapshot {
    let scratch = scratchParent.appendingPathComponent(directoryName(), isDirectory: true)
    do {
      let destination = scratch.appendingPathComponent("profile", isDirectory: true)
      try createPrivateDirectory(scratch)
      try createPrivateDirectory(destination)
      let profile = try copyProfile(from: source, to: destination, entries: entries, operations: operations)
      return ArcProfileSnapshot(directory: scratch, profiles: [profile])
    } catch {
      delete(scratch)
      throw error
    }
  }

  /// Runs `body` on a fresh snapshot and removes the scratch directory afterwards, whether `body` returns or throws.
  public static func withSnapshot<Result>(
    root: URL, scratchParent: URL = FileManager.default.temporaryDirectory, operations: Operations = .live,
    _ body: (ArcProfileSnapshot) async throws -> Result
  ) async throws -> Result {
    let snapshot = try make(root: root, scratchParent: scratchParent, operations: operations)
    defer { snapshot.remove() }
    return try await body(snapshot)
  }

  /// Deletes the scratch directory. Safe to call more than once.
  public func remove() {
    Self.delete(directory)
  }

  /// Removes scratch directories left behind by a crashed or killed run, and never one that a running process made.
  /// Called once at launch. Returns how many were removed.
  @discardableResult
  public static func sweepStale(
    scratchParent: URL = FileManager.default.temporaryDirectory, now: Date = Date()
  ) -> Int {
    let files = FileManager.default
    let children = (try? files.contentsOfDirectory(at: scratchParent, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
    var removed = 0
    for child in children where isLeftover(child, now: now) {
      guard (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
      if delete(child) { removed += 1 }
    }
    return removed
  }

  /// Whether `url` is named like a scratch directory and no import can be using it: its process ended, or
  /// the number now belongs to one that started later, by more than a minute because the clock can be set back. Earlier
  /// versions left the process out of the name; their copies go after a day.
  private static func isLeftover(_ url: URL, now: Date) -> Bool {
    let name = url.lastPathComponent
    guard name.hasPrefix(directoryPrefix),
      let made = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate
    else { return false }
    let rest = name.dropFirst(directoryPrefix.count)
    if UUID(uuidString: String(rest)) != nil { return now.timeIntervalSince(made) > 24 * 60 * 60 }
    let parts = rest.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
    guard parts.count == 2, let process = Int32(parts[0]), process > 0, UUID(uuidString: String(parts[1])) != nil
    else { return false }
    if process == getpid() { return false }
    if kill(process, 0) != 0, errno == ESRCH { return true }
    return startDate(of: process).map { $0.timeIntervalSince(made) > 60 } ?? false
  }

  static func startDate(of process: Int32) -> Date? {
    var query = [CTL_KERN, KERN_PROC, KERN_PROC_PID, process]
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    guard sysctl(&query, UInt32(query.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
    let start = info.kp_proc.p_un.__p_starttime
    return Date(timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000)
  }

  /// Deletes `url`, one of Arkt's own copies, also when files in it are locked. Whether it is gone.
  @discardableResult
  private static func delete(_ url: URL) -> Bool {
    let files = FileManager.default
    unlock(url)
    if (try? files.removeItem(at: url)) != nil { return true }
    for name in (try? files.subpathsOfDirectory(atPath: url.path)) ?? [] { unlock(url.appendingPathComponent(name)) }
    return (try? files.removeItem(at: url)) != nil
  }

  /// Takes the lock set in the Finder off a copy: it comes over with the file, and a locked file can be neither changed
  /// nor deleted. A link is not followed, so the browser's own file keeps its lock.
  private static func unlock(_ copy: URL) {
    var info = stat()
    guard lstat(copy.path, &info) == 0 else { return }
    let locks = UInt32(UF_IMMUTABLE | UF_APPEND)
    if info.st_flags & locks != 0 { _ = lchflags(copy.path, info.st_flags & ~locks) }
  }

  // MARK: - Copying

  private static func copyProfile(
    from source: URL, to destination: URL, entries: [Entry], operations: Operations
  ) throws -> Profile {
    var copied: [String] = []
    var skipped: [SkippedFile] = []
    for entry in entries {
      guard let path = entry.candidates.first(where: { exists(source.appendingPathComponent($0)) }) else {
        skipped.append(SkippedFile(file: entry.label, reason: .missing))
        continue
      }
      let group = entry.hasCompanions ? [path, path + "-wal", path + "-shm", path + "-journal"] : [path]
      switch copyGroup(group, from: source, to: destination, operations: operations) {
      case .success(let names): copied += names
      case .failure(let reason): skipped.append(SkippedFile(file: path, reason: reason))
      }
    }
    return Profile(name: source.lastPathComponent, directory: destination, copied: copied, skipped: skipped)
  }

  private struct Fingerprint: Equatable {
    let size: Int
    let modified: Date?
    let isFile: Bool
  }

  private static func fingerprints(_ names: [String], at url: (String) -> URL) -> [String: Fingerprint] {
    var result: [String: Fingerprint] = [:]
    for name in names {
      guard let attributes = try? FileManager.default.attributesOfItem(atPath: url(name).path)
      else { continue }
      result[name] = Fingerprint(
        size: (attributes[.size] as? NSNumber)?.intValue ?? -1, modified: attributes[.modificationDate] as? Date,
        isFile: attributes[.type] as? FileAttributeType == .typeRegular)
    }
    return result
  }

  /// Copies a database and its companions as one unit, retrying the whole unit once when a copy fails or a source
  /// file changes while it is being read. Partial copies are removed before a retry and before giving up.
  private static func copyGroup(
    _ names: [String], from source: URL, to destination: URL, operations: Operations
  ) -> Result<[String], SkipReason> {
    // Links are followed: the copy of a link leads to the browser's own file, and so do the permissions set below. The
    // companions of a linked database are next to the real one.
    let first = source.appendingPathComponent(names[0]).resolvingSymlinksInPath().path
    func original(_ name: String) -> URL {
      URL(fileURLWithPath: first + name.dropFirst(names[0].count)).resolvingSymlinksInPath()
    }
    var failure: SkipReason = .copyFailed
    for _ in 0..<2 {
      let before = fingerprints(names, at: original)
      guard before.values.allSatisfy(\.isFile) else { return .failure(.copyFailed) }
      var done: [String] = []
      var problem: SkipReason?
      for name in names where before[name] != nil {
        let target = destination.appendingPathComponent(name)
        do {
          try createPrivateDirectory(target.deletingLastPathComponent())
          try operations.copy(original(name), target)
          // The file can have been swapped for a link since the look at it above.
          let type = try FileManager.default.attributesOfItem(atPath: target.path)[.type] as? FileAttributeType
          guard type == .typeRegular else { throw CocoaError(.fileReadUnknown) }
          try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
          done.append(name)
        } catch {
          problem = isRefusal(error) ? .noPermission : .copyFailed
          delete(target)
          break
        }
      }
      if problem == nil, fingerprints(names, at: original) == before { return .success(done) }
      failure = problem ?? .changedWhileCopying
      for name in names { delete(destination.appendingPathComponent(name)) }
    }
    return .failure(failure)
  }

  /// Whether `error`, or one it is based on, says that Arkt may not read a file. `copyItem` reports a source it may
  /// not read as a missing permission to write.
  static func isRefusal(_ error: any Error) -> Bool {
    let error = error as NSError
    switch (error.domain, error.code) {
    case (NSCocoaErrorDomain, NSFileReadNoPermissionError), (NSCocoaErrorDomain, NSFileWriteNoPermissionError),
      (NSPOSIXErrorDomain, Int(EPERM)), (NSPOSIXErrorDomain, Int(EACCES)):
      return true
    default:
      return (error.userInfo[NSUnderlyingErrorKey] as? any Error).map(isRefusal) ?? false
    }
  }

  private static func exists(_ url: URL) -> Bool {
    FileManager.default.fileExists(atPath: url.path)
  }

  /// Creates `url` (and missing parents) and sets it to `0700`.
  private static func createPrivateDirectory(_ url: URL) throws {
    try FileManager.default.createDirectory(
      at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
  }
}
