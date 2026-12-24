import CoreBridge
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
    #expect(record.showsAutomatically(profileHasSpaces: true))

    record.progress?.space = SpaceID()
    #expect(try JSONDecoder().decode(OnboardingRecord.self, from: JSONEncoder().encode(record)) == record)
  }

  /// #1098: the save at Welcome can fail (a full disk). The run goes on, and its later saves are still written.
  @Test func aFailedSaveKeepsTheRunGoingAndLaterSavesAreWritten() async {
    let storage = Storage(failures: 1)
    let store = OnboardingRecordStore(record: OnboardingRecord()) { await storage.store($0) }
    let theme = OnboardingFlow.Snapshot(step: "theme", imported: false, importSkipped: 0)

    store.saveProgress(.init(step: "welcome", imported: false, importSkipped: 0))
    #expect(await store.flush(atMost: .seconds(1), sleep: ManualSleeper().sleep))
    #expect(await storage.record == nil)
    #expect(store.record.progress?.step == "welcome", "the running session still knows it")

    store.saveProgress(theme)
    #expect(await store.flush(atMost: .seconds(1), sleep: ManualSleeper().sleep))
    #expect(await storage.record?.progress == theme)
    #expect(!store.needsFlush)
  }

  /// #344: a quit immediately after a step change waits for the queued record write, including earlier queued saves.
  @Test func terminationFlushPersistsTheLatestProgress() async {
    let gate = Gate()
    let storage = Storage()
    let (starts, started) = AsyncStream.makeStream(of: Void.self)
    let store = OnboardingRecordStore(record: OnboardingRecord()) { record in
      started.yield()
      await gate.wait()
      await storage.store(record)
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
      await storage.store(record)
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
      await storage.store(record)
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
  private(set) var record: OnboardingRecord?
  /// The writes that fail before one succeeds.
  private var failures: Int

  init(failures: Int = 0) { self.failures = failures }

  func store(_ record: OnboardingRecord) {
    guard failures == 0 else { return failures -= 1 }
    self.record = record
  }
}
