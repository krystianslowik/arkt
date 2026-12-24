import Foundation
import GRDB
import Testing
@testable import Persistence

struct RecoveryPageStateTests {
  @Test func recordsSurviveDatabaseReopenAndCleanQuitClearing() async throws {
    try await withTemporaryDirectory { directory in
      let url = directory.appendingPathComponent("Arkt.sqlite")
      let source = UUID()
      let peek = RecoveryPageRecord(title: "Peek", url: URL(string: "https://example.invalid/peek")!,
                                    kind: .peek, sourceNode: source)
      let little = RecoveryPageRecord(title: "Window", url: URL(string: "https://example.invalid/little")!,
                                      kind: .littleArkt, sourceNode: nil)
      let date = Date(timeIntervalSinceReferenceDate: 800_000_000)
      do {
        let database = try ArktDatabase.open(at: url)
        let settings = SettingsStore(database: database)
        try await settings.save(RecoveryPageState(pages: [peek, little]), at: date)
        try database.close()
      }
      do {
        let database = try ArktDatabase.open(at: url)
        let settings = SettingsStore(database: database)
        #expect(try await settings.load(RecoveryPageState.self).pages == [peek, little])
        try await settings.save(RecoveryPageState(pages: []), at: date.addingTimeInterval(1))
        try database.close()
      }
      let database = try ArktDatabase.open(at: url)
      defer { try? database.close() }
      #expect(try await SettingsStore(database: database).load(RecoveryPageState.self).pages.isEmpty)
    }
  }

  /// #1070: the disk after a crash at each point of a quit, and after "Stay". A page whose quit entry is in the Archive
  /// is there only; one whose entry was not written, or was taken back, is offered.
  @Test func aLaunchOffersAPageOnlyWhenTheArchiveLacksItsQuitEntry() async throws {
    let database = try ArktDatabase.inMemory()
    let settings = SettingsStore(database: database)
    let archive = ArchiveStore(database: database)
    let entry = ArchiveStoreTests.tab("Landed", url: "https://example.invalid/landed", source: .littleArc, at: 1)
    let date = Date(timeIntervalSinceReferenceDate: 800_000_000)
    func page(_ path: String, _ entry: UUID?) -> RecoveryPageRecord {
      RecoveryPageRecord(title: path, url: URL(string: "https://example.invalid/\(path)")!, kind: .littleArkt,
                         archiveEntry: entry)
    }
    let state = RecoveryPageState(pages: [page("landed", entry.id), page("lost", UUID()), page("open", nil)])

    try await settings.save(state, at: date)
    #expect(try await settings.loadRecoveryPages(at: date) == state, "no entry was written")

    _ = try await archive.add([entry], onConflict: .replace)
    #expect(try await settings.loadRecoveryPages(at: date).pages.map(\.title) == ["lost", "open"])
    try await archive.remove([entry.id])                       // the user restores or deletes the entry
    #expect(try await settings.loadRecoveryPages(at: date).pages.map(\.title) == ["lost", "open"], "stays dropped")

    try await settings.save(state, at: date)                   // after "Stay": the entry is taken back
    #expect(try await settings.loadRecoveryPages(at: date) == state)
  }

  /// A full disk at launch: the pages still load, without the one the Archive has.
  @Test func aFailedStoreDoesNotFailTheLoad() async throws {
    let database = try ArktDatabase.inMemory()
    let settings = SettingsStore(database: database)
    let entry = ArchiveStoreTests.tab("Landed", url: "https://example.invalid/landed", source: .littleArc, at: 1)
    let date = Date(timeIntervalSinceReferenceDate: 800_000_000)
    let state = RecoveryPageState(pages: [entry.id, nil].map {
      RecoveryPageRecord(title: $0 == nil ? "open" : "landed", url: URL(string: "https://example.invalid")!,
                         kind: .littleArkt, archiveEntry: $0)
    })
    try await settings.save(state, at: date)
    _ = try await ArchiveStore(database: database).add([entry], onConflict: .replace)
    try await database.writer.write { db in
      for event in ["INSERT", "UPDATE"] {
        try db.execute(sql: """
          CREATE TRIGGER fail_\(event) BEFORE \(event) ON setting BEGIN SELECT RAISE(ABORT, 'test'); END
          """)
      }
    }

    #expect(try await settings.loadRecoveryPages(at: date).pages.map(\.title) == ["open"])
    #expect(try await settings.load(RecoveryPageState.self) == state, "fixture: the store failed")
  }

  @Test func recordsWithoutAnArchiveEntryStillLoad() throws {
    let old = Data(#"{"pages":[{"kind":"littleArkt","title":"A","url":"https:\/\/example.invalid"}]}"#.utf8)
    let state = try JSONDecoder().decode(RecoveryPageState.self, from: old)
    #expect(state.pages.map(\.title) == ["A"])
    #expect(state.pages.first?.archiveEntry == nil)
  }
}

@MainActor
struct RecoveryPageWriterTests {
  private func state(_ title: String) -> RecoveryPageState {
    RecoveryPageState(pages: [RecoveryPageRecord(title: title, url: URL(string: "https://example.invalid")!,
                                                 kind: .littleArkt)])
  }

  @Test func writesInSubmissionOrderAndFlushesNewest() async {
    let store = ControlledRecoveryStore()
    let writer = RecoveryPageWriter(store: store, initial: .defaultValue, timeout: .seconds(60))
    writer.schedule(state("first"))
    await store.waitForFirst()
    writer.schedule(state("second"))
    #expect(await store.titles == ["first"])
    await store.releaseFirst()
    #expect(await writer.flush())
    let titles = await store.titles
    #expect(titles.first == "first")
    #expect(titles.last == "second")
    #expect(!writer.needsFlush)
  }

  @Test func failedWriteStaysPendingAndFlushRetries() async {
    let store = ControlledRecoveryStore(failFirst: true)
    let writer = RecoveryPageWriter(store: store, initial: .defaultValue, timeout: .seconds(60))
    writer.schedule(state("retry"))
    await store.waitForFirst()
    await store.releaseFirst()
    for _ in 0..<10_000 {
      if writer.lastWriteFailed { break }
      await Task.yield()
    }
    #expect(writer.lastWriteFailed)
    #expect(writer.needsFlush)
    #expect(await writer.flush())
    #expect(!writer.needsFlush)
    #expect(!writer.lastWriteFailed)
  }
}

private actor ControlledRecoveryStore: RecoveryPageSaving {
  enum Failure: Error { case first }
  private(set) var titles: [String] = []
  private var started: CheckedContinuation<Void, Never>?
  private var gate: CheckedContinuation<Void, Never>?
  private var firstStarted = false
  private let failFirst: Bool
  init(failFirst: Bool = false) { self.failFirst = failFirst }

  func saveRecoveryPages(_ state: RecoveryPageState) async throws {
    titles.append(state.pages.first?.title ?? "")
    if titles.count == 1 {
      firstStarted = true
      started?.resume()
      started = nil
      await withCheckedContinuation { gate = $0 }
      if failFirst { throw Failure.first }
    }
  }

  func waitForFirst() async {
    if firstStarted { return }
    await withCheckedContinuation { started = $0 }
  }

  func releaseFirst() { gate?.resume(); gate = nil }
}
