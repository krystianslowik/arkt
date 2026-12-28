import CoreTestSupport
import Foundation
import GRDB
import Testing
@testable import Persistence

struct RecoveryPageStateTests {
  /// #612: as for the sidebar's tabs.
  @Test func aUserNameAndPasswordAreNotRecorded() throws {
    let url = try #require(URL(string: "https://someone:secret@example.invalid/a"))
    let record = RecoveryPageRecord(title: "Peek", url: url, kind: .peek)
    #expect(record.url.absoluteString == "https://example.invalid/a")
  }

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

  /// #101: a list from before profiles has no profile and means Default, and Default is still written that way.
  @Test func aPageKeepsItsProfile() throws {
    let url = try #require(URL(string: "https://example.invalid/little"))
    let work = RecoveryPageRecord(title: "Work", url: url, kind: .littleArkt, profile: "work")
    #expect(try JSONDecoder().decode(RecoveryPageRecord.self, from: JSONEncoder().encode(work)) == work)
    let old = Data(#"{"title":"Old","url":"https://example.invalid/little","kind":"littleArkt"}"#.utf8)
    let plain = RecoveryPageRecord(title: "Old", url: url, kind: .littleArkt, profile: "default")
    #expect(try JSONDecoder().decode(RecoveryPageRecord.self, from: old) == plain)
    #expect(!String(decoding: try JSONEncoder().encode(plain), as: UTF8.self).contains("profile"))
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
    let writer = RecoveryPageWriter(store: store, initial: .defaultValue, timeout: .seconds(60),
                                    sleep: ManualSleeper().sleep)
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

  // MARK: - Retries (#1137)

  /// The disk is full when a page opens and has room again later. Nothing else changes the list.
  @Test func anUnchangedListIsStoredOnceTheStoreRecovers() async {
    let store = FailingRecoveryStore(failures: 4)
    let sleeper = ManualSleeper()
    let writer = makeWriter(store, sleeper)
    var failures = 0
    writer.onFailure = { failures += 1 }

    writer.schedule(state("open"))
    for delay in [Duration.seconds(1), .seconds(5), .seconds(30), .seconds(30)] {
      await waitUntil { sleeper.parkedDurations == [delay] }
      #expect(writer.needsFlush)
      sleeper.resumeNext()
    }
    await waitUntil { !writer.needsFlush }

    #expect(await store.written == ["open"])
    #expect(failures == 4)
    #expect(!writer.lastWriteFailed)
    #expect(sleeper.parkedCount == 0)
  }

  /// A write that lands starts the waits over.
  @Test func theWaitsStartOverAfterAWriteThatLanded() async {
    let store = FailingRecoveryStore(failures: 2)
    let sleeper = ManualSleeper()
    let writer = makeWriter(store, sleeper)
    writer.schedule(state("first"))
    await waitUntil { sleeper.parkedDurations == [.seconds(1)] }
    sleeper.resumeNext()
    await waitUntil { sleeper.parkedDurations == [.seconds(5)] }
    sleeper.resumeNext()
    await waitUntil { !writer.needsFlush }

    await store.fail(1)
    writer.schedule(state("second"))
    await waitUntil { sleeper.parkedCount == 1 }
    #expect(sleeper.parkedDurations == [.seconds(1)])
  }

  @Test func aNewListTakesThePlaceOfAWaitingRetry() async {
    let store = FailingRecoveryStore(failures: 1)
    let sleeper = ManualSleeper()
    let writer = makeWriter(store, sleeper)
    writer.schedule(state("old"))
    await waitUntil { sleeper.parkedCount == 1 }

    writer.schedule(state("new"))
    await waitUntil { !writer.needsFlush && sleeper.parkedCount == 0 }
    #expect(await store.written == ["new"])
  }

  /// The list changes while the write of an older one runs, and both fail: one retry, of the newest list.
  @Test func aRetryNeverWritesAnOlderListOverANewerOne() async {
    let store = FailingRecoveryStore(failures: 2, holdsFirst: true)
    let sleeper = ManualSleeper()
    let writer = makeWriter(store, sleeper)
    writer.schedule(state("old"))
    await store.waitForFirst()
    writer.schedule(state("new"))
    await store.releaseFirst()
    await waitUntil { sleeper.parkedCount > 0 }
    #expect(sleeper.parkedCount == 1)
    #expect(await store.tried == ["old", "new"])

    sleeper.resumeNext()
    await waitUntil { !writer.needsFlush }
    #expect(await store.written == ["new"])
  }

  /// A quit tries at once. When it fails and the quit is cancelled, the retries go on with the same list: the app
  /// schedules nothing while the quit is held, so that is the list from before it.
  @Test func aFailedFlushKeepsRetryingTheListFromBeforeTheQuit() async {
    let store = FailingRecoveryStore(failures: 2)
    let sleeper = ManualSleeper()
    let writer = makeWriter(store, sleeper)
    writer.schedule(state("before the quit"))
    await waitUntil { sleeper.parkedDurations == [.seconds(1)] }

    #expect(await writer.flush() == false)
    #expect(writer.needsFlush)
    await waitUntil { sleeper.parkedDurations == [.seconds(5)] }
    sleeper.resumeNext()
    await waitUntil { !writer.needsFlush }
    #expect(await store.written == ["before the quit"])
  }

  @Test func aFlushThatLandsEndsTheRetries() async {
    let store = FailingRecoveryStore(failures: 1)
    let sleeper = ManualSleeper()
    let writer = makeWriter(store, sleeper)
    writer.schedule(state("open"))
    await waitUntil { sleeper.parkedCount == 1 }

    #expect(await writer.flush())
    await waitUntil { sleeper.parkedCount == 0 }
    #expect(await store.tried == ["open", "open"])
  }

  @Test func flushBlockingWritesTheUnsavedListAndEndsTheRetries() async {
    let store = FailingRecoveryStore(failures: 1)
    let sleeper = ManualSleeper()
    let writer = makeWriter(store, sleeper)
    writer.schedule(state("open"))
    await waitUntil { sleeper.parkedCount == 1 }

    #expect(blockingFlush(writer))
    #expect(!writer.needsFlush)
    await waitUntil { sleeper.parkedCount == 0 }
    #expect(await store.written == ["open"])
  }

  @Test func aFailedFlushBlockingKeepsRetrying() async {
    let store = FailingRecoveryStore(failures: 2)
    let sleeper = ManualSleeper()
    let writer = makeWriter(store, sleeper)
    writer.schedule(state("open"))
    await waitUntil { sleeper.parkedCount == 1 }

    #expect(!blockingFlush(writer))
    await waitUntil { sleeper.parkedDurations == [.seconds(5)] }
    sleeper.resumeNext()
    await waitUntil { !writer.needsFlush }
    #expect(await store.written == ["open"])
  }

  /// The write outlives the deadline and lands afterwards: the retry sees that and writes nothing again.
  @Test func aWriteThatLandsAfterTheDeadlineIsNotRepeated() async {
    let store = FailingRecoveryStore(failures: 0, holdsFirst: true)
    let sleeper = ManualSleeper()
    let writer = RecoveryPageWriter(store: store, initial: .defaultValue, timeout: .milliseconds(20),
                                    sleep: sleeper.sleep)
    writer.schedule(state("open"))
    await store.waitForFirst()
    #expect(!blockingFlush(writer))
    await waitUntil { sleeper.parkedCount == 1 }

    await store.releaseFirst()
    sleeper.resumeNext()
    await waitUntil { !writer.needsFlush && !writer.lastWriteFailed }
    #expect(await store.tried == ["open"])
  }

  /// `flush()` gives up at its deadline, but the write goes on: only its real result counts, and it lands.
  @Test func aFlushThatTimesOutIsNotAFailedWrite() async {
    let store = FailingRecoveryStore(failures: 0, holdsFirst: true)
    let sleeper = ManualSleeper()
    let writer = RecoveryPageWriter(store: store, initial: .defaultValue, timeout: .milliseconds(20),
                                    sleep: sleeper.sleep)
    var failures = 0
    writer.onFailure = { failures += 1 }
    writer.schedule(state("open"))
    await store.waitForFirst()
    #expect(await writer.flush() == false)
    #expect(writer.needsFlush)
    #expect(!writer.lastWriteFailed)

    await store.releaseFirst()
    await waitUntil { !writer.needsFlush }
    #expect(sleeper.parkedCount == 0)
    #expect(failures == 0)
    #expect(await store.tried == ["open"])
  }

  /// The older list is still being written: the newer one waits for it, so the older one never lands last.
  @Test func aNewerListWaitsForTheWriteInFlight() async {
    let store = FailingRecoveryStore(failures: 0, holdsFirst: true)
    let writer = RecoveryPageWriter(store: store, initial: .defaultValue, timeout: .milliseconds(20),
                                    sleep: ManualSleeper().sleep)
    writer.schedule(state("old"))
    await store.waitForFirst()
    writer.schedule(state("new"))
    #expect(!blockingFlush(writer), "the older write is not passed")
    #expect(await store.tried == ["old"])

    await store.releaseFirst()
    await waitUntil { !writer.needsFlush }
    #expect(await store.written == ["old", "new"])
  }

  /// While "Restore pages?" is unanswered the app schedules nothing, so the stored list has to stay as it is.
  @Test func withNothingScheduledNothingIsWrittenOrRetried() async {
    let store = FailingRecoveryStore(failures: .max)
    let sleeper = ManualSleeper()
    let writer = RecoveryPageWriter(store: store, initial: state("offered"), timeout: .seconds(60),
                                    sleep: sleeper.sleep)
    writer.schedule(state("offered"))
    #expect(await writer.flush())
    #expect(blockingFlush(writer))
    for _ in 0..<1000 { await Task.yield() }
    #expect(await store.tried.isEmpty)
    #expect(sleeper.parkedCount == 0)
  }

  private func makeWriter(_ store: FailingRecoveryStore, _ sleeper: ManualSleeper) -> RecoveryPageWriter {
    RecoveryPageWriter(store: store, initial: .defaultValue, timeout: .seconds(60), sleep: sleeper.sleep)
  }

  /// Synchronous, as in the quit: the main actor runs nothing else meanwhile.
  private func blockingFlush(_ writer: RecoveryPageWriter) -> Bool { writer.flushBlocking() }
}

/// Fails its next `failures` writes; can hold the first one until released.
private actor FailingRecoveryStore: RecoveryPageSaving {
  struct Full: Error {}
  private(set) var tried: [String] = []
  private(set) var written: [String] = []
  private var failures: Int
  private var holdsFirst: Bool
  private var started: CheckedContinuation<Void, Never>?
  private var gate: CheckedContinuation<Void, Never>?

  init(failures: Int, holdsFirst: Bool = false) {
    self.failures = failures
    self.holdsFirst = holdsFirst
  }

  func fail(_ count: Int) { failures = count }

  func saveRecoveryPages(_ state: RecoveryPageState) async throws {
    let title = state.pages.first?.title ?? ""
    tried.append(title)
    if holdsFirst {
      holdsFirst = false
      await withCheckedContinuation {
        gate = $0
        started?.resume()
        started = nil
      }
    }
    if failures > 0 {
      failures -= 1
      throw Full()
    }
    written.append(title)
  }

  /// Returns once the first write is held.
  func waitForFirst() async {
    if gate != nil { return }
    await withCheckedContinuation { started = $0 }
  }

  func releaseFirst() {
    gate?.resume()
    gate = nil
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
