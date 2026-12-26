@testable import CoreBridge
import CoreTestSupport
import Foundation
import ShellUI
import Testing

@MainActor
struct OnboardingRecordStoreTests {
  /// #1098: which launches show the first run, with a Space (made by a link, or from before) and without.
  @Test func welcomeInProgressShowsTheFirstRunAgainDespiteASpace() {
    var record = OnboardingRecord()
    #expect(record.showsAutomatically(profileHasSpaces: false))
    #expect(!record.showsAutomatically(profileHasSpaces: true), "a profile from before the first run")

    record.progress = .init(step: "welcome", imported: false, importSkipped: 0)
    #expect(record.showsAutomatically(profileHasSpaces: true))

    let store = OnboardingRecordStore(record: record) { _ in }
    store.markCompleted()
    #expect(!store.record.showsAutomatically(profileHasSpaces: true))
    #expect(!store.record.showsAutomatically(profileHasSpaces: false))
  }

  /// #1103: a record saved before the Space's id was kept still loads; a new one keeps the id.
  @Test func progressWithoutASpaceStillLoads() throws {
    let saved = #"{"onboardingCompletedVersion":0,"progress":{"step":"default","imported":true,"importSkipped":2}}"#
    var record = try JSONDecoder().decode(OnboardingRecord.self, from: Data(saved.utf8))
    #expect(record.progress == .init(step: "default", imported: true, importSkipped: 2))
    #expect(record.progress?.isSpaceImported == nil, "an older version's (#1140)")
    #expect(record.showsAutomatically(profileHasSpaces: true))

    record.progress?.space = SpaceID()
    record.progress?.isSpaceImported = true
    #expect(try JSONDecoder().decode(OnboardingRecord.self, from: JSONEncoder().encode(record)) == record)
  }

  /// #1140: a version that kept the Space's id did not say whether it was imported.
  @Test func progressWithoutTheSpacesOriginStillLoads() throws {
    let id = "A0000000-0000-4000-8000-0000000000A1"
    let saved = #"{"onboardingCompletedVersion":0,"progress":{"step":"default","imported":true,"importSkipped":0,"#
      + #""space":"\#(id)"}}"#
    let progress = try #require(try JSONDecoder().decode(OnboardingRecord.self, from: Data(saved.utf8)).progress)
    #expect(progress.space == SpaceID(uuidString: id))
    #expect(progress.isSpaceImported == nil)
    #expect(progress.isExtensionsDone == nil, "nor what the Extensions step ended with (#1050)")
  }

  /// #1050: the record on disk keeps whether the Extensions step ended with Continue.
  @Test func theExtensionsChoiceIsStored() async throws {
    let storage = Storage()
    let store = OnboardingRecordStore(record: OnboardingRecord()) { try await storage.store($0) }
    var progress = OnboardingFlow.Snapshot(step: "tour-1", imported: false, importSkipped: 0)
    progress.isExtensionsDone = true
    store.saveProgress(progress)
    await turns { !store.needsFlush }
    let written = try #require(await storage.written.last)
    let loaded = try JSONDecoder().decode(OnboardingRecord.self, from: JSONEncoder().encode(written))
    #expect(loaded.progress?.isExtensionsDone == true)
  }

  /// #1098: the save at Welcome can fail (a full disk). The run goes on, and its later saves are still written.
  @Test func aFailedSaveKeepsTheRunGoingAndLaterSavesAreWritten() async {
    let storage = Storage(failures: 1)
    let sleeper = ManualSleeper()
    let store = OnboardingRecordStore(record: OnboardingRecord(), sleep: sleeper.sleep) { try await storage.store($0) }
    let theme = OnboardingFlow.Snapshot(step: "theme", imported: false, importSkipped: 0)

    store.saveProgress(.init(step: "welcome", imported: false, importSkipped: 0))
    await turns { sleeper.parkedDurations == [.seconds(1)] }
    #expect(await storage.written.isEmpty)
    #expect(store.record.progress?.step == "welcome", "the running session still knows it")

    store.saveProgress(theme)
    await turns { !store.needsFlush }
    #expect(await storage.written.map(\.progress) == [theme])
    #expect(!store.needsFlush)
    #expect(sleeper.parkedCount == 0, "the retry of the older value is off")
  }

  /// #1136: the disk is full at Start browsing and has room again later. Nothing else changes the record.
  @Test func aFinishedRunIsStoredOnceTheStoreRecovers() async {
    var record = OnboardingRecord()
    record.progress = .init(step: "done", imported: false, importSkipped: 0)
    let storage = Storage(record: record, failures: 4)
    let sleeper = ManualSleeper()
    let store = OnboardingRecordStore(record: record, sleep: sleeper.sleep) { try await storage.store($0) }

    store.markCompleted()
    for delay in [Duration.seconds(1), .seconds(5), .seconds(30), .seconds(30)] {
      await turns { sleeper.parkedDurations == [delay] }
      #expect(sleeper.parkedDurations == [delay])
      #expect(store.needsFlush, "unsaved after a failed write")
      sleeper.resumeNext()
    }
    await turns { !store.needsFlush }

    #expect(!store.needsFlush)
    #expect(await storage.record?.isCompleted == true)
    #expect(await storage.record?.showsAutomatically(profileHasSpaces: true) == false, "not at the next launch")
    #expect(await storage.written.count == 1)
    #expect(sleeper.parkedCount == 0)
  }

  /// #1136: a change made while an older write runs and then fails: only the newest value is stored.
  @Test func aRetryNeverWritesAnOlderValueOverANewerOne() async {
    let gate = Gate()
    let storage = Storage(failures: 2)
    let sleeper = ManualSleeper()
    let (starts, started) = AsyncStream.makeStream(of: Void.self)
    let store = OnboardingRecordStore(record: OnboardingRecord(), sleep: sleeper.sleep) { record in
      started.yield()
      await gate.wait()
      try await storage.store(record)
    }
    var writeStarts = starts.makeAsyncIterator()

    store.saveProgress(.init(step: "theme", imported: false, importSkipped: 0))
    _ = await writeStarts.next()
    store.markCompleted()
    await gate.open()                                    // both fail
    await turns { sleeper.parkedCount > 0 && store.failedAttempts == 2 }
    #expect(sleeper.parkedCount == 1, "one retry for both")
    sleeper.resumeNext()
    await turns { !store.needsFlush }

    #expect(await storage.written.map(\.isCompleted) == [true])
    #expect(!store.needsFlush)
  }

  /// #1136: a quit tries once more at once; a store that keeps failing answers false without waiting for a retry.
  @Test func terminationFlushTriesAnUnsavedRecordAgain() async {
    let storage = Storage(failures: 2)
    let sleeper = ManualSleeper()
    let store = OnboardingRecordStore(record: OnboardingRecord(), sleep: sleeper.sleep) { try await storage.store($0) }

    store.markCompleted()
    await turns { sleeper.parkedCount == 1 }
    #expect(await store.flush(atMost: .seconds(1), sleep: ManualSleeper().sleep) == false)
    #expect(store.needsFlush)
    #expect(await store.flush(atMost: .seconds(1), sleep: ManualSleeper().sleep))
    #expect(!store.needsFlush)
    #expect(await storage.record?.isCompleted == true)
  }

  // MARK: - The quit whose main thread never runs again (#1136)

  @Test func flushBlockingWritesTheUnsavedRecordWhileTheMainActorWaits() async {
    let storage = Storage(failures: 1)
    let sleeper = ManualSleeper()
    let store = OnboardingRecordStore(record: OnboardingRecord(), sleep: sleeper.sleep) { try await storage.store($0) }
    store.markCompleted()
    await turns { sleeper.parkedCount == 1 }

    #expect(blockingFlush(store, atMost: nil))
    #expect(!store.needsFlush)
    #expect(await storage.record?.isCompleted == true)

    sleeper.resumeNext()                                 // the quit was cancelled: the retry has nothing left to do
    for _ in 0..<1000 { await Task.yield() }
    #expect(await storage.written.count == 1)
  }

  /// A step still being written holds back the finished run after it, so the newest one lands last.
  @Test func flushBlockingWritesAfterTheOneInFlight() async {
    let gate = Gate()
    let storage = Storage()
    let (starts, started) = AsyncStream.makeStream(of: Void.self)
    let store = OnboardingRecordStore(record: OnboardingRecord()) { record in
      if !record.isCompleted {
        started.yield()
        await gate.wait()
      }
      try await storage.store(record)
    }
    var writeStarts = starts.makeAsyncIterator()
    store.saveProgress(.init(step: "done", imported: false, importSkipped: 0))
    _ = await writeStarts.next()
    store.markCompleted()

    #expect(blockingFlush(store, atMost: .milliseconds(50)) == false, "the older write is not passed")
    #expect(await storage.written.isEmpty)
    await gate.open()
    #expect(blockingFlush(store, atMost: nil))
    #expect(await storage.written.first?.isCompleted == false)
    #expect(await storage.record?.isCompleted == true)
    #expect(!store.needsFlush)
  }

  @Test func flushBlockingWithNothingUnsavedWritesNothing() async {
    let storage = Storage()
    let store = OnboardingRecordStore(record: OnboardingRecord()) { try await storage.store($0) }
    #expect(blockingFlush(store, atMost: .zero))
    #expect(await storage.written.isEmpty)
  }

  @Test func flushBlockingWithAFailingStoreKeepsTheRecordUnsaved() async {
    let storage = Storage(failures: .max)
    let store = OnboardingRecordStore(record: OnboardingRecord(), sleep: ManualSleeper().sleep) {
      try await storage.store($0)
    }
    store.markCompleted()
    #expect(blockingFlush(store, atMost: nil) == false)
    #expect(store.needsFlush)
  }

  /// A write that hangs holds the quit up to the timeout only, and still lands when it can.
  @Test func flushBlockingGivesUpAtItsTimeoutAndTheWriteLandsLater() async {
    let gate = Gate()
    let storage = Storage()
    let store = OnboardingRecordStore(record: OnboardingRecord()) { record in
      await gate.wait()
      try await storage.store(record)
    }
    store.markCompleted()
    #expect(blockingFlush(store, atMost: .milliseconds(50)) == false)
    #expect(store.needsFlush)

    await gate.open()
    #expect(blockingFlush(store, atMost: nil))
    #expect(!store.needsFlush)
    #expect(await storage.written.map(\.isCompleted) == [true], "one write, not one for each flush")
  }

  /// Synchronous, as `flushBlocking` is called on a quit.
  private func blockingFlush(_ store: OnboardingRecordStore, atMost timeout: Duration?) -> Bool {
    store.flushBlocking(atMost: timeout)
  }

  /// Lets other work run until `condition` holds, for a bounded number of turns; the caller's `#expect` reports.
  private func turns(_ condition: () -> Bool) async {
    for _ in 0..<200_000 where !condition() { await Task.yield() }
  }

  /// #344: a quit immediately after a step change waits for the queued record write, including earlier queued saves.
  @Test func terminationFlushPersistsTheLatestProgress() async {
    let gate = Gate()
    let storage = Storage()
    let (starts, started) = AsyncStream.makeStream(of: Void.self)
    let store = OnboardingRecordStore(record: OnboardingRecord()) { record in
      started.yield()
      await gate.wait()
      try await storage.store(record)
    }
    var writeStarts = starts.makeAsyncIterator()
    let first = OnboardingFlow.Snapshot(step: "theme", imported: false, importSkipped: 0)
    let last = OnboardingFlow.Snapshot(step: "default", imported: false, importSkipped: 0)

    store.saveProgress(first)
    store.saveProgress(last)
    // The deadline only fires when the test resumes it: a saturated main actor (the whole suite runs in one process
    // on CI) can take longer than the product's real second to run the write chain.
    let deadline = ManualSleeper()
    let terminationFlush = Task { await store.flush(atMost: .seconds(1), sleep: deadline.sleep) }
    _ = await writeStarts.next()
    #expect(store.needsFlush)

    await gate.open()
    #expect(await terminationFlush.value)
    #expect(await storage.record?.progress == last)
    #expect(!store.needsFlush)
  }

  /// #344: the quit reply has a real deadline; a stuck database write continues in the background instead.
  @Test func terminationFlushTimesOutWithoutWaitingForTheWrite() async {
    let gate = Gate()
    let storage = Storage()
    let sleeper = ManualSleeper()
    let (starts, started) = AsyncStream.makeStream(of: Void.self)
    let store = OnboardingRecordStore(record: OnboardingRecord()) { record in
      started.yield()
      await gate.wait()
      try await storage.store(record)
    }
    var writeStarts = starts.makeAsyncIterator()
    let timeout = Duration.milliseconds(250)

    store.markCompleted()
    let terminationFlush = Task { await store.flush(atMost: timeout, sleep: sleeper.sleep) }
    _ = await writeStarts.next()
    for _ in 0..<20_000 where sleeper.parkedDurations != [timeout] { await Task.yield() }
    #expect(sleeper.parkedDurations == [timeout])
    sleeper.resume(timeout)
    #expect(await terminationFlush.value == false)
    #expect(await storage.record == nil)

    await gate.open()
    #expect(await store.flush(atMost: .seconds(1), sleep: ManualSleeper().sleep))
    #expect(await storage.record?.isCompleted == true)
  }

  /// #344: Start browsing and confirmed Skip setup cannot lose their completed record to an immediate quit.
  @Test func terminationFlushPersistsCompletion() async {
    let gate = Gate()
    let storage = Storage()
    let (starts, started) = AsyncStream.makeStream(of: Void.self)
    let store = OnboardingRecordStore(record: OnboardingRecord()) { record in
      started.yield()
      await gate.wait()
      try await storage.store(record)
    }
    var writeStarts = starts.makeAsyncIterator()

    store.markCompleted()
    // The deadline only fires when the test resumes it: a saturated main actor (the whole suite runs in one process
    // on CI) can take longer than the product's real second to run the write chain.
    let deadline = ManualSleeper()
    let terminationFlush = Task { await store.flush(atMost: .seconds(1), sleep: deadline.sleep) }
    _ = await writeStarts.next()
    #expect(store.needsFlush)

    await gate.open()
    #expect(await terminationFlush.value)
    let stored = await storage.record
    #expect(stored?.onboardingCompletedVersion == OnboardingRecord.currentVersion)
    #expect(stored?.progress == nil)
    #expect(!store.needsFlush)
  }
}

/// Holds the test write until the quit path is already waiting for it.
private actor Gate {
  private var isOpen = false
  private var waiting: [CheckedContinuation<Void, Never>] = []

  func wait() async {
    guard !isOpen else { return }
    await withCheckedContinuation { waiting.append($0) }
  }

  func open() {
    isOpen = true
    waiting.forEach { $0.resume() }
    waiting = []
  }
}

private actor Storage {
  struct Full: Error {}

  private(set) var record: OnboardingRecord?
  /// Every record that was stored, in order.
  private(set) var written: [OnboardingRecord] = []
  /// The writes that fail before one succeeds.
  private var failures: Int

  init(record: OnboardingRecord? = nil, failures: Int = 0) {
    self.record = record
    self.failures = failures
  }

  func store(_ record: OnboardingRecord) throws {
    guard failures == 0 else {
      failures -= 1
      throw Full()
    }
    self.record = record
    written.append(record)
  }
}
