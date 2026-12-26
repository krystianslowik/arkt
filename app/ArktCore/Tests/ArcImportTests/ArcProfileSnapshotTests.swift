@testable import ArcImport
import CoreTestSupport
import CryptoKit
import Foundation
import Synchronization
import Testing

struct ArcProfileSnapshotTests {
  // MARK: - Helpers

  private struct Workspace {
    let base: URL
    let root: URL
    let scratch: URL
    let profile: URL

    func remove() { try? FileManager.default.removeItem(at: base) }
  }

  private func makeWorkspace(profiles: [String] = ["Default"]) throws -> Workspace {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("snapshot-tests-\(UUID().uuidString)")
    let root = base.appendingPathComponent("User Data", isDirectory: true)
    let scratch = base.appendingPathComponent("scratch", isDirectory: true)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    for name in profiles {
      _ = try FakeChromiumProfile.make(at: root.appendingPathComponent(name, isDirectory: true))
    }
    return Workspace(base: base, root: root, scratch: scratch, profile: root.appendingPathComponent(profiles[0]))
  }

  private func write(_ text: String, to url: URL) throws {
    try Data(text.utf8).write(to: url)
  }

  /// Relative path to SHA-256 of every file under `directory`.
  private func hashes(of directory: URL) throws -> [String: String] {
    var result: [String: String] = [:]
    let walker = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey])
    while let url = walker?.nextObject() as? URL {
      guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
      let digest = SHA256.hash(data: try Data(contentsOf: url))
      result[String(url.path.dropFirst(directory.path.count))] = digest.map { String(format: "%02x", $0) }.joined()
    }
    return result
  }

  private func permissions(_ url: URL) throws -> Int {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    return (attributes[.posixPermissions] as? Int ?? -1) & 0o777
  }

  private func scratchEntries(_ workspace: Workspace) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: workspace.scratch.path)) ?? []).sorted()
  }

  private struct Boom: Error {}

  // MARK: - Locating

  @Test func locatesProfileDirectoriesSortedAndIgnoresOthers() throws {
    let workspace = try makeWorkspace(profiles: ["Profile 2", "Default"])
    defer { workspace.remove() }
    try FileManager.default.createDirectory(
      at: workspace.root.appendingPathComponent("Crashpad"), withIntermediateDirectories: true)
    try write("x", to: workspace.root.appendingPathComponent("Local State"))
    let found = ArcProfileSnapshot.profileDirectories(in: workspace.root)
    #expect(found.map(\.lastPathComponent) == ["Default", "Profile 2"])
  }

  // MARK: - Copying

  @Test func copiesProfileFilesAndSkipsMissingOnesWithAReason() throws {
    let workspace = try makeWorkspace()
    defer { workspace.remove() }
    try write("wal", to: workspace.profile.appendingPathComponent("History-wal"))
    try write("shm", to: workspace.profile.appendingPathComponent("History-shm"))
    let snapshot = try ArcProfileSnapshot.make(root: workspace.root, scratchParent: workspace.scratch)
    defer { snapshot.remove() }

    let profile = try #require(snapshot.profiles.first)
    #expect(profile.name == "Default")
    #expect(
      profile.copied.sorted() == [
        "Bookmarks", "History", "History-shm", "History-wal", "Login Data", "Network/Cookies", "Preferences",
        "Secure Preferences",
      ])
    #expect(profile.skipped == [.init(file: "Web Data", reason: .missing)])
    for name in profile.copied {
      let source = workspace.profile.appendingPathComponent(name)
      let copy = profile.directory.appendingPathComponent(name)
      #expect(try Data(contentsOf: copy) == Data(contentsOf: source))
    }
  }

  // MARK: - Links

  /// Content, permissions and time of `url` and of everything below it.
  private func state(of url: URL) throws -> [String: String] {
    var result: [String: String] = [:]
    for name in [""] + ((try? FileManager.default.subpathsOfDirectory(atPath: url.path)) ?? []) {
      let item = name.isEmpty ? url : url.appendingPathComponent(name)
      let attributes = try FileManager.default.attributesOfItem(atPath: item.path)
      let content = (try? Data(contentsOf: item)).map { SHA256.hash(data: $0).description } ?? "no file"
      result[name] = "\(content) \(attributes[.posixPermissions] ?? "") \(attributes[.modificationDate] ?? "")"
    }
    return result
  }

  /// Moves `name` out of the profile, readable by all, and leaves a link to it.
  private func moveAndLink(_ name: String, to folder: URL, in workspace: Workspace) throws {
    let link = workspace.profile.appendingPathComponent(name)
    let real = folder.appendingPathComponent("real-" + name)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try FileManager.default.moveItem(at: link, to: real)
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: real.path)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
  }

  @Test func aLinkedFileIsCopiedAndItsTargetStaysAsItWas() throws {
    let workspace = try makeWorkspace()
    defer { workspace.remove() }
    let elsewhere = workspace.base.appendingPathComponent("elsewhere")
    try moveAndLink("Bookmarks", to: elsewhere, in: workspace)
    try moveAndLink("History", to: elsewhere, in: workspace)
    // SQLite keeps the companions next to the real file.
    try write("wal", to: elsewhere.appendingPathComponent("real-History-wal"))
    let before = try state(of: workspace.base)

    let snapshot = try ArcProfileSnapshot.make(
      root: workspace.root, scratchParent: FileManager.default.temporaryDirectory)
    defer { snapshot.remove() }
    #expect(try state(of: workspace.base) == before)
    let profile = try #require(snapshot.profiles.first)
    for (name, original) in [
      ("Bookmarks", "real-Bookmarks"), ("History", "real-History"), ("History-wal", "real-History-wal"),
    ] {
      let copy = profile.directory.appendingPathComponent(name)
      #expect(profile.copied.contains(name))
      #expect(try FileManager.default.attributesOfItem(atPath: copy.path)[.type] as? FileAttributeType == .typeRegular)
      #expect(try permissions(copy) == 0o600)
      #expect(try Data(contentsOf: copy) == Data(contentsOf: elsewhere.appendingPathComponent(original)))
    }
  }

  @Test func aLinkedCompanionIsCopiedAndItsTargetStaysAsItWas() throws {
    let workspace = try makeWorkspace()
    defer { workspace.remove() }
    try write("wal", to: workspace.profile.appendingPathComponent("History-wal"))
    try moveAndLink("History-wal", to: workspace.base.appendingPathComponent("elsewhere"), in: workspace)
    let before = try state(of: workspace.base)

    let snapshot = try ArcProfileSnapshot.make(
      root: workspace.root, scratchParent: FileManager.default.temporaryDirectory)
    defer { snapshot.remove() }
    #expect(try state(of: workspace.base) == before)
    let copy = try #require(snapshot.profiles.first).directory.appendingPathComponent("History-wal")
    #expect(try FileManager.default.attributesOfItem(atPath: copy.path)[.type] as? FileAttributeType == .typeRegular)
    #expect(try Data(contentsOf: copy) == Data("wal".utf8))
  }

  @Test func aFileSwappedForALinkWhileCopyingIsSkippedAndTheTargetStaysAsItWas() throws {
    let workspace = try makeWorkspace()
    defer { workspace.remove() }
    let other = workspace.base.appendingPathComponent("other")
    try write("private", to: other)
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: other.path)
    let operations = ArcProfileSnapshot.Operations(copy: { source, destination in
      guard source.lastPathComponent == "Bookmarks" else {
        return try FileManager.default.copyItem(at: source, to: destination)
      }
      try FileManager.default.createSymbolicLink(at: destination, withDestinationURL: other)
    })
    let snapshot = try ArcProfileSnapshot.make(
      root: workspace.root, scratchParent: workspace.scratch, operations: operations)
    defer { snapshot.remove() }
    #expect(try permissions(other) == 0o644)
    #expect(try Data(contentsOf: other) == Data("private".utf8))
    let profile = try #require(snapshot.profiles.first)
    #expect(profile.skipped.contains(.init(file: "Bookmarks", reason: .copyFailed)))
    #expect(profile.copied.contains("History"))
  }

  /// The folder would lose its permission to be opened.
  @Test func aLinkToAFolderIsSkippedAndTheFolderStaysAsItWas() throws {
    let workspace = try makeWorkspace()
    defer { workspace.remove() }
    let folder = workspace.base.appendingPathComponent("folder")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try write("private", to: folder.appendingPathComponent("file"))
    let link = workspace.profile.appendingPathComponent("Bookmarks")
    try FileManager.default.removeItem(at: link)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
    let before = try state(of: folder)
    let copied = Mutex<[String]>([])
    let operations = ArcProfileSnapshot.Operations(copy: { source, destination in
      copied.withLock { $0.append(source.lastPathComponent) }
      try FileManager.default.copyItem(at: source, to: destination)
    })

    let snapshot = try ArcProfileSnapshot.make(
      root: workspace.root, scratchParent: workspace.scratch, operations: operations)
    defer { snapshot.remove() }
    #expect(try permissions(folder) == 0o755)
    #expect(try state(of: folder) == before)
    #expect(!copied.withLock { $0.contains("folder") }, "a whole folder is not even copied")
    let profile = try #require(snapshot.profiles.first)
    #expect(profile.skipped.contains(.init(file: "Bookmarks", reason: .copyFailed)))
    #expect(profile.copied.contains("History"))
  }

  @Test func aLinkThatLeadsNowhereIsMissing() throws {
    let workspace = try makeWorkspace()
    defer { workspace.remove() }
    let link = workspace.profile.appendingPathComponent("Bookmarks")
    try FileManager.default.removeItem(at: link)
    let nowhere = workspace.base.appendingPathComponent("nowhere")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: nowhere)

    let snapshot = try ArcProfileSnapshot.make(root: workspace.root, scratchParent: workspace.scratch)
    defer { snapshot.remove() }
    let profile = try #require(snapshot.profiles.first)
    #expect(profile.skipped.contains(.init(file: "Bookmarks", reason: .missing)))
    #expect(profile.copied.contains("History"))
    #expect(!FileManager.default.fileExists(atPath: nowhere.path))
  }

  @Test func legacyCookiesLocationIsUsedWhenNetworkCookiesIsMissing() throws {
    let workspace = try makeWorkspace()
    defer { workspace.remove() }
    let network = workspace.profile.appendingPathComponent("Network/Cookies")
    try FileManager.default.moveItem(at: network, to: workspace.profile.appendingPathComponent("Cookies"))
    let snapshot = try ArcProfileSnapshot.make(root: workspace.root, scratchParent: workspace.scratch)
    defer { snapshot.remove() }
    let profile = try #require(snapshot.profiles.first)
    #expect(profile.copied.contains("Cookies"))
    #expect(!profile.skipped.contains { $0.file.contains("Cookies") })
  }

  @Test func aProfileWithOnlyPreferencesSkipsEverythingElseWithoutFailing() throws {
    let workspace = try makeWorkspace()
    defer { workspace.remove() }
    let only = workspace.root.appendingPathComponent("Profile 1", isDirectory: true)
    try FileManager.default.createDirectory(at: only, withIntermediateDirectories: true)
    try write("{}", to: only.appendingPathComponent("Preferences"))
    let snapshot = try ArcProfileSnapshot.make(root: workspace.root, scratchParent: workspace.scratch)
    defer { snapshot.remove() }
    let profile = try #require(snapshot.profiles.first { $0.name == "Profile 1" })
    #expect(profile.copied == ["Preferences"])
    #expect(profile.skipped.map(\.file).sorted() == ["Bookmarks", "Cookies", "History", "Login Data", "Secure Preferences", "Web Data"])
    #expect(profile.skipped.allSatisfy { $0.reason == .missing })
  }

  @Test func missingRootThrowsAndLeavesNoScratch() throws {
    let workspace = try makeWorkspace()
    defer { workspace.remove() }
    let missing = workspace.base.appendingPathComponent("nope")
    #expect(throws: ArcProfileSnapshot.RootNotFound.self) {
      try ArcProfileSnapshot.make(root: missing, scratchParent: workspace.scratch)
    }
    #expect(scratchEntries(workspace).isEmpty)
  }

  // MARK: - Read-only guarantee and permissions

  @Test func sourceFilesAreByteIdenticalAndNoFileIsAddedToTheSource() throws {
    let workspace = try makeWorkspace(profiles: ["Default", "Profile 1"])
    defer { workspace.remove() }
    try write("wal", to: workspace.profile.appendingPathComponent("History-wal"))
    let before = try hashes(of: workspace.root)
    let snapshot = try ArcProfileSnapshot.make(root: workspace.root, scratchParent: workspace.scratch)
    #expect(try hashes(of: workspace.root) == before)
    snapshot.remove()
    #expect(try hashes(of: workspace.root) == before)
  }

  @Test func scratchDirectoriesAre0700AndCopiesAre0600() throws {
    let workspace = try makeWorkspace()
    defer { workspace.remove() }
    let snapshot = try ArcProfileSnapshot.make(root: workspace.root, scratchParent: workspace.scratch)
    defer { snapshot.remove() }
    let profile = try #require(snapshot.profiles.first)
    #expect(try permissions(snapshot.directory) == 0o700)
    #expect(try permissions(profile.directory) == 0o700)
    #expect(try permissions(profile.directory.appendingPathComponent("Network")) == 0o700)
    for name in profile.copied {
      #expect(try permissions(profile.directory.appendingPathComponent(name)) == 0o600)
    }
  }

  @Test func sourcePermissionsAreNotChanged() throws {
    let workspace = try makeWorkspace()
    defer { workspace.remove() }
    let history = workspace.profile.appendingPathComponent("History")
    try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: history.path)
    let snapshot = try ArcProfileSnapshot.make(root: workspace.root, scratchParent: workspace.scratch)
    defer { snapshot.remove() }
    #expect(try permissions(history) == 0o444)
  }

  // MARK: - Cleanup

  @Test func removeDeletesTheScratchDirectory() throws {
    let workspace = try makeWorkspace()
    defer { workspace.remove() }
    let snapshot = try ArcProfileSnapshot.make(root: workspace.root, scratchParent: workspace.scratch)
    #expect(FileManager.default.fileExists(atPath: snapshot.directory.path))
    snapshot.remove()
    #expect(scratchEntries(workspace).isEmpty)
  }

  @Test func withSnapshotCleansUpOnSuccess() async throws {
    let workspace = try makeWorkspace()
    defer { workspace.remove() }
    let count = try await ArcProfileSnapshot.withSnapshot(root: workspace.root, scratchParent: workspace.scratch) {
      #expect(FileManager.default.fileExists(atPath: $0.directory.path))
      return $0.profiles.count
    }
    #expect(count == 1)
    #expect(scratchEntries(workspace).isEmpty)
  }

  @Test func withSnapshotCleansUpWhenTheBodyThrows() async throws {
    let workspace = try makeWorkspace()
    defer { workspace.remove() }
    await #expect(throws: Boom.self) {
      try await ArcProfileSnapshot.withSnapshot(root: workspace.root, scratchParent: workspace.scratch) { _ in
        throw Boom()
      }
    }
    #expect(scratchEntries(workspace).isEmpty)
  }

  private func setLocked(_ isLocked: Bool, _ url: URL) throws {
    try FileManager.default.setAttributes([.immutable: isLocked], ofItemAtPath: url.path)
  }

  private func isLocked(_ url: URL) throws -> Bool {
    try FileManager.default.attributesOfItem(atPath: url.path)[.immutable] as? Bool ?? false
  }

  @Test func aLockedFileIsCopiedStaysLockedAndItsCopyIsDeleted() throws {
    let workspace = try makeWorkspace()
    defer { workspace.remove() }
    let names = ["History", "History-wal", "History-shm"]
    let sources = names.map { workspace.profile.appendingPathComponent($0) }
    for source in sources.dropFirst() { try write("x", to: source) }
    for source in sources { try setLocked(true, source) }
    defer { for source in sources { try? setLocked(false, source) } }

    let snapshot = try ArcProfileSnapshot.make(root: workspace.root, scratchParent: workspace.scratch)
    let profile = try #require(snapshot.profiles.first)
    for (name, source) in zip(names, sources) {
      let copy = try #require(profile.copiedFile(name))
      #expect(try permissions(copy) == 0o600)
      #expect(try !isLocked(copy))
      #expect(try Data(contentsOf: copy) == Data(contentsOf: source))
    }
    snapshot.remove()
    #expect(scratchEntries(workspace).isEmpty)
    for source in sources { #expect(try isLocked(source)) }
  }

  /// A lock that comes over with a copy that then fails.
  @Test func aLockedPartOfAFailedCopyIsDeleted() throws {
    let workspace = try makeWorkspace()
    defer { workspace.remove() }
    let operations = ArcProfileSnapshot.Operations(copy: { source, destination in
      try FileManager.default.copyItem(at: source, to: destination)
      guard source.lastPathComponent == "History" else { return }
      try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: destination.path)
      throw Boom()
    })
    let snapshot = try ArcProfileSnapshot.make(
      root: workspace.root, scratchParent: workspace.scratch, operations: operations)
    #expect(snapshot.profiles.first?.copiedFile("History") == nil)
    snapshot.remove()
    #expect(scratchEntries(workspace).isEmpty)
  }

  /// A folder that took the file's place while copying, with a locked file and a link to one outside in it.
  @Test func aLockedFileInASwappedInFolderIsDeletedAndALinkInItIsNotFollowed() throws {
    let workspace = try makeWorkspace()
    defer { workspace.remove() }
    let other = workspace.base.appendingPathComponent("other")
    try write("private", to: other)
    try setLocked(true, other)
    defer { try? setLocked(false, other) }
    let operations = ArcProfileSnapshot.Operations(copy: { source, destination in
      guard source.lastPathComponent == "Bookmarks" else {
        return try FileManager.default.copyItem(at: source, to: destination)
      }
      try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
      let file = destination.appendingPathComponent("file")
      try Data("x".utf8).write(to: file)
      try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: file.path)
      try FileManager.default.createSymbolicLink(
        at: destination.appendingPathComponent("link"), withDestinationURL: other)
      throw Boom()
    })
    let snapshot = try ArcProfileSnapshot.make(
      root: workspace.root, scratchParent: workspace.scratch, operations: operations)
    snapshot.remove()
    #expect(scratchEntries(workspace).isEmpty)
    #expect(try isLocked(other))
  }

  /// The lock of the file a link leads to is not Arkt's to take off.
  @Test func aFileSwappedForALinkToALockedFileLeavesTheLock() throws {
    let workspace = try makeWorkspace()
    defer { workspace.remove() }
    let other = workspace.base.appendingPathComponent("other")
    try write("private", to: other)
    try setLocked(true, other)
    defer { try? setLocked(false, other) }
    let operations = ArcProfileSnapshot.Operations(copy: { source, destination in
      guard source.lastPathComponent == "Bookmarks" else {
        return try FileManager.default.copyItem(at: source, to: destination)
      }
      try FileManager.default.createSymbolicLink(at: destination, withDestinationURL: other)
    })
    let snapshot = try ArcProfileSnapshot.make(
      root: workspace.root, scratchParent: workspace.scratch, operations: operations)
    snapshot.remove()
    #expect(scratchEntries(workspace).isEmpty)
    #expect(try isLocked(other))
  }

  /// No process has this number.
  private static let ended = Int32.max

  private func makeLeftover(_ name: String, in workspace: Workspace) throws -> URL {
    let folder = workspace.scratch.appendingPathComponent(name).appendingPathComponent("Default")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appendingPathComponent("History")
    try write("x", to: file)
    return file
  }

  @Test func staleSweepRemovesTheCopiesOfEndedProcessesAlsoLockedOnes() throws {
    let workspace = try makeWorkspace()
    defer { workspace.remove() }
    let prefix = ArcProfileSnapshot.directoryPrefix
    _ = try makeLeftover("\(prefix)\(Self.ended)-\(UUID().uuidString)", in: workspace)
    let locked = try makeLeftover("\(prefix)\(Self.ended)-\(UUID().uuidString)", in: workspace)
    try setLocked(true, locked)
    defer { try? setLocked(false, locked) }

    #expect(ArcProfileSnapshot.sweepStale(scratchParent: workspace.scratch) == 2)
    #expect(scratchEntries(workspace).isEmpty)
  }

  /// Process 1 always runs, and belongs to another user.
  @Test func staleSweepKeepsTheCopiesOfRunningProcesses() throws {
    let workspace = try makeWorkspace()
    defer { workspace.remove() }
    let own = try ArcProfileSnapshot.make(root: workspace.root, scratchParent: workspace.scratch)
    defer { own.remove() }
    let other = "\(ArcProfileSnapshot.directoryPrefix)1-\(UUID().uuidString)"
    _ = try makeLeftover(other, in: workspace)

    #expect(ArcProfileSnapshot.sweepStale(scratchParent: workspace.scratch, now: .distantFuture) == 0)
    #expect(scratchEntries(workspace) == [own.directory.lastPathComponent, other].sorted())
  }

  /// The number of an ended process is given to another one some day. A minute is left for a clock that was set back.
  @Test func staleSweepRemovesACopyThatIsOlderThanTheProcessWithItsNumber() throws {
    let workspace = try makeWorkspace()
    defer { workspace.remove() }
    func makeCopy(of process: Int32, beforeItsStart seconds: Double) throws -> String {
      let name = "\(ArcProfileSnapshot.directoryPrefix)\(process)-\(UUID().uuidString)"
      _ = try makeLeftover(name, in: workspace)
      let start = try #require(ArcProfileSnapshot.startDate(of: process))
      try FileManager.default.setAttributes(
        [.creationDate: start.addingTimeInterval(-seconds)],
        ofItemAtPath: workspace.scratch.appendingPathComponent(name).path)
      return name
    }
    let kept = [try makeCopy(of: 1, beforeItsStart: 50), try makeCopy(of: getpid(), beforeItsStart: 1_000)]
    _ = try makeCopy(of: 1, beforeItsStart: 70)

    #expect(ArcProfileSnapshot.sweepStale(scratchParent: workspace.scratch) == 1)
    #expect(scratchEntries(workspace) == kept.sorted())
  }

  /// Earlier versions left the process out of the name, so a new copy of theirs can be in use.
  @Test func staleSweepRemovesTheCopiesOfEarlierVersionsAfterADay() throws {
    let workspace = try makeWorkspace()
    defer { workspace.remove() }
    let made = Date(timeIntervalSince1970: 1_800_000_000)
    let name = "\(ArcProfileSnapshot.directoryPrefix)\(UUID().uuidString)"
    _ = try makeLeftover(name, in: workspace)
    try FileManager.default.setAttributes(
      [.creationDate: made], ofItemAtPath: workspace.scratch.appendingPathComponent(name).path)
    func sweep(after hours: Double) -> Int {
      ArcProfileSnapshot.sweepStale(scratchParent: workspace.scratch, now: made.addingTimeInterval(hours * 60 * 60))
    }

    #expect(sweep(after: 23) == 0)
    #expect(scratchEntries(workspace) == [name])
    #expect(sweep(after: 25) == 1)
    #expect(scratchEntries(workspace).isEmpty)
  }

  @Test func staleSweepLeavesWhatArktDidNotMake() throws {
    let workspace = try makeWorkspace()
    defer { workspace.remove() }
    let prefix = ArcProfileSnapshot.directoryPrefix
    let names = [
      "something-else", prefix + "notes", "\(prefix)\(Self.ended)-notes", "\(prefix)-5-\(UUID().uuidString)",
    ]
    for name in names { _ = try makeLeftover(name, in: workspace) }
    let link = "\(prefix)\(Self.ended)-\(UUID().uuidString)"
    try FileManager.default.createSymbolicLink(
      at: workspace.scratch.appendingPathComponent(link), withDestinationURL: workspace.profile)

    #expect(ArcProfileSnapshot.sweepStale(scratchParent: workspace.scratch, now: .distantFuture) == 0)
    #expect(scratchEntries(workspace) == (names + [link]).sorted())
    #expect(FileManager.default.fileExists(atPath: workspace.profile.appendingPathComponent("History").path))
  }

  // MARK: - Retry

  @Test func aFailedCopyThatLeftALockedPartIsRetried() throws {
    let workspace = try makeWorkspace()
    defer { workspace.remove() }
    let calls = Mutex(0)
    let operations = ArcProfileSnapshot.Operations(copy: { source, destination in
      try FileManager.default.copyItem(at: source, to: destination)
      guard source.lastPathComponent == "History", calls.withLock({ $0 += 1; return $0 }) == 1 else { return }
      try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: destination.path)
      throw Boom()
    })
    let snapshot = try ArcProfileSnapshot.make(
      root: workspace.root, scratchParent: workspace.scratch, operations: operations)
    defer { snapshot.remove() }
    let profile = try #require(snapshot.profiles.first)
    #expect(profile.copied.contains("History"))
    #expect(calls.withLock { $0 } == 2)
  }

  @Test func aCopyThatFailsOnceIsRetriedOnce() throws {
    let workspace = try makeWorkspace()
    defer { workspace.remove() }
    let calls = Mutex(0)
    let operations = ArcProfileSnapshot.Operations(copy: { source, destination in
      let isHistory = source.lastPathComponent == "History"
      if isHistory, calls.withLock({ $0 += 1; return $0 }) == 1 { throw Boom() }
      try FileManager.default.copyItem(at: source, to: destination)
    })
    let snapshot = try ArcProfileSnapshot.make(
      root: workspace.root, scratchParent: workspace.scratch, operations: operations)
    defer { snapshot.remove() }
    let profile = try #require(snapshot.profiles.first)
    #expect(profile.copied.contains("History"))
    #expect(calls.withLock { $0 } == 2)
  }

  @Test func aCopyThatFailsTwiceIsSkippedWithAReasonAndLeavesNoPartialFile() throws {
    let workspace = try makeWorkspace()
    defer { workspace.remove() }
    let calls = Mutex(0)
    let operations = ArcProfileSnapshot.Operations(copy: { source, destination in
      if source.lastPathComponent == "History" {
        calls.withLock { $0 += 1 }
        try Data("partial".utf8).write(to: destination)
        throw Boom()
      }
      try FileManager.default.copyItem(at: source, to: destination)
    })
    let snapshot = try ArcProfileSnapshot.make(
      root: workspace.root, scratchParent: workspace.scratch, operations: operations)
    defer { snapshot.remove() }
    let profile = try #require(snapshot.profiles.first)
    #expect(calls.withLock { $0 } == 2)
    #expect(!profile.copied.contains("History"))
    #expect(profile.skipped.contains { $0.file == "History" && $0.reason == .copyFailed })
    #expect(!FileManager.default.fileExists(atPath: profile.directory.appendingPathComponent("History").path))
  }

  @Test func aFileChangingDuringTheCopyIsRetriedOnce() throws {
    let workspace = try makeWorkspace()
    defer { workspace.remove() }
    let calls = Mutex(0)
    let operations = ArcProfileSnapshot.Operations(copy: { source, destination in
      if source.lastPathComponent == "History", calls.withLock({ $0 += 1; return $0 }) == 1 {
        let handle = try FileHandle(forWritingTo: source)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data([0]))
        try handle.close()
      }
      try FileManager.default.copyItem(at: source, to: destination)
    })
    let snapshot = try ArcProfileSnapshot.make(
      root: workspace.root, scratchParent: workspace.scratch, operations: operations)
    defer { snapshot.remove() }
    let profile = try #require(snapshot.profiles.first)
    let source = workspace.profile.appendingPathComponent("History")
    #expect(profile.copied.contains("History"))
    #expect(calls.withLock { $0 } == 2)
    #expect(try Data(contentsOf: profile.directory.appendingPathComponent("History")) == Data(contentsOf: source))
  }

  @Test func aFileThatKeepsChangingIsSkippedAfterOneRetry() throws {
    let workspace = try makeWorkspace()
    defer { workspace.remove() }
    let calls = Mutex(0)
    let operations = ArcProfileSnapshot.Operations(copy: { source, destination in
      if source.lastPathComponent == "History" {
        calls.withLock { $0 += 1 }
        let handle = try FileHandle(forWritingTo: source)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data([0]))
        try handle.close()
      }
      try FileManager.default.copyItem(at: source, to: destination)
    })
    let snapshot = try ArcProfileSnapshot.make(
      root: workspace.root, scratchParent: workspace.scratch, operations: operations)
    defer { snapshot.remove() }
    let profile = try #require(snapshot.profiles.first)
    #expect(calls.withLock { $0 } == 2)
    #expect(profile.skipped.contains { $0.file == "History" && $0.reason == .changedWhileCopying })
    #expect(!FileManager.default.fileExists(atPath: profile.directory.appendingPathComponent("History").path))
  }
}
