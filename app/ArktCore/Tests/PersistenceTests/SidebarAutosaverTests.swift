import Archive
import Foundation
import GRDB
import Synchronization
import Testing
@testable import Persistence
import SidebarModel

@MainActor
struct SidebarAutosaverTests {
  let sleeper = ManualSleeper()
  let store = RecordingStore()

  func makeAutosaver() -> SidebarAutosaver {
    SidebarAutosaver(
      store: store, delay: .milliseconds(500), retryDelays: [.seconds(1), .seconds(2)],
      now: { Date(timeIntervalSinceReferenceDate: 0) }, sleep: sleeper.sleep)
  }

  /// `DefaultSleepTests` does the same from another file: the crash of #1121 may need two files that leave `sleep` out.
  @Test func flushesWithTheDefaultSleep() async {
    let saver = SidebarAutosaver(store: store, flushTimeout: .seconds(60))
    let sidebar = TestSidebars.make("a")
    saver.scheduleSave(sidebar)
    #expect(await saver.flush())
    #expect(store.saved == [sidebar])
  }

  @Test func coalescesChangesInsideTheWindow() async {
    let saver = makeAutosaver()
    let (a, b, c) = (TestSidebars.make("a"), TestSidebars.make("b"), TestSidebars.make("c"))
    saver.scheduleSave(a)
    saver.scheduleSave(b)
    saver.scheduleSave(c)
    await waitUntil { sleeper.parkedCount == 1 }
    #expect(sleeper.parkedDurations == [.milliseconds(500)])
    #expect(store.saved.isEmpty)
    sleeper.resumeNext()
    await waitUntil { store.saved.count == 1 }
    #expect(store.saved == [c])
    #expect(!saver.hasPendingChanges)
  }

  // MARK: Changes that can wait

  private func quietRound(_ change: (() -> Void)? = nil) async {
    await waitUntil { sleeper.parkedDurations == [.seconds(1)] }
    change?()
    sleeper.resumeNext()
  }

  @Test func aQuietChangeIsSavedAfterOneRoundWithoutAnother() async {
    let saver = makeAutosaver()
    let (a, b) = (TestSidebars.make("a"), TestSidebars.make("b"))
    saver.scheduleQuietSave { a }
    await quietRound { saver.scheduleQuietSave { b } }
    await waitUntil { sleeper.parkedCount == 1 }
    #expect(store.saved.isEmpty && saver.needsFlush)
    await quietRound()
    await waitUntil { store.saved.count == 1 }
    #expect(store.saved == [b])
    await waitUntil { !saver.needsFlush }
    #expect(sleeper.parkedCount == 0)
  }

  @Test func changesThatNeverStopAreSavedAfterFiveRounds() async {
    let saver = makeAutosaver()
    var newest = TestSidebars.make("0")
    saver.scheduleQuietSave { newest }
    for round in 1...SidebarAutosaver.quietRounds {
      #expect(store.started == 0)
      await quietRound {
        newest = TestSidebars.make("\(round)")
        saver.scheduleQuietSave { newest }
      }
    }
    await waitUntil { store.saved.count == 1 }
    #expect(store.saved == [newest])
  }

  @Test func aChangeThatCannotWaitTakesTheQuietOnesAlong() async {
    let saver = makeAutosaver()
    let (a, b, c) = (TestSidebars.make("a"), TestSidebars.make("b"), TestSidebars.make("c"))
    saver.scheduleQuietSave { a }
    await waitUntil { sleeper.parkedDurations == [.seconds(1)] }
    saver.scheduleSave(b)
    await waitUntil { sleeper.parkedDurations == [.milliseconds(500)] }
    saver.scheduleQuietSave { c }                       // does not put the save off
    #expect(sleeper.parkedDurations == [.milliseconds(500)])
    sleeper.resumeNext()
    await waitUntil { store.saved.count == 1 }
    #expect(store.saved == [c])
    await waitUntil { !saver.needsFlush }
    saver.scheduleQuietSave { a }                       // waits again
    await waitUntil { sleeper.parkedDurations == [.seconds(1)] }
  }

  @Test func saveNowAndBothFlushesWriteWhatWaits() async {
    let saver = makeAutosaver()
    saver.saveNow()                                     // nothing waits
    #expect(!saver.needsFlush)
    let (a, b, c) = (TestSidebars.make("a"), TestSidebars.make("b"), TestSidebars.make("c"))
    saver.scheduleQuietSave { a }
    await waitUntil { sleeper.parkedCount == 1 }
    saver.saveNow()
    await waitUntil { store.saved == [a] && !saver.needsFlush }
    #expect(sleeper.parkedCount == 0)
    saver.scheduleQuietSave { b }
    #expect(await saver.flush())
    saver.scheduleQuietSave { c }
    #expect(saver.flushBlocking())
    #expect(store.saved == [a, b, c])
  }

  @Test func aChangeThatCannotWaitDoesNotWaitAfterAFailedFlushEither() async {
    let saver = makeAutosaver()
    store.failNext(1)
    saver.scheduleSave(TestSidebars.make("a"))
    #expect(await !saver.flush())
    await waitUntil { sleeper.parkedCount > 0 }
    #expect(sleeper.parkedDurations.contains(.milliseconds(500)))
    #expect(!sleeper.parkedDurations.contains(.seconds(1)))
  }

  // MARK: The store

  @Test func scheduleSaveNeverWaitsForTheStore() async {
    let saver = makeAutosaver()
    store.block()
    let (a, b) = (TestSidebars.make("a"), TestSidebars.make("b"))
    saver.scheduleSave(a)
    await waitUntil { sleeper.parkedCount == 1 }
    sleeper.resumeNext()
    await waitUntil { store.started == 1 }  // the write is now stuck inside the store
    saver.scheduleSave(b)  // synchronous: returning at all proves the main actor is free
    #expect(saver.hasPendingChanges)
    #expect(store.saved.isEmpty)
    store.unblock()
    await waitUntil { store.saved == [a] }
    await waitUntil { sleeper.parkedCount == 1 }  // b gets its own window after the write
    sleeper.resumeNext()
    await waitUntil { store.saved == [a, b] }
    #expect(store.maxInFlight == 1)
  }

  @Test func changeAfterAWriteOpensANewWindow() async {
    let saver = makeAutosaver()
    saver.scheduleSave(TestSidebars.make("a"))
    await waitUntil { sleeper.parkedCount == 1 }
    sleeper.resumeNext()
    await waitUntil { store.saved.count == 1 }
    saver.scheduleSave(TestSidebars.make("b"))
    await waitUntil { sleeper.parkedCount == 1 }
    #expect(store.saved.count == 1)
    sleeper.resumeNext()
    await waitUntil { store.saved.count == 2 }
  }

  @Test func flushWritesPendingImmediatelyAndCancelsTheTimer() async {
    let saver = makeAutosaver()
    let a = TestSidebars.make("a")
    saver.scheduleSave(a)
    await waitUntil { sleeper.parkedCount == 1 }
    #expect(await saver.flush())
    #expect(store.saved == [a])
    await waitUntil { sleeper.parkedCount == 0 }
    for _ in 0..<100 { await Task.yield() }
    #expect(store.saved == [a])
  }

  @Test func flushWithNothingPendingWritesNothing() async {
    let saver = makeAutosaver()
    #expect(await saver.flush())
    #expect(store.started == 0)
  }

  @Test func failedWriteRetriesTheNewestValueAfterBackoff() async {
    let saver = makeAutosaver()
    store.failNext(1)
    saver.scheduleSave(TestSidebars.make("a"))
    await waitUntil { sleeper.parkedCount == 1 }
    sleeper.resumeNext()
    await waitUntil { sleeper.parkedCount == 1 && store.started == 1 }
    #expect(sleeper.parkedDurations == [.seconds(1)])
    #expect(saver.lastError != nil)
    let b = TestSidebars.make("b")
    saver.scheduleSave(b)  // during backoff: no second timer
    #expect(sleeper.parkedCount == 1)
    sleeper.resumeNext()
    await waitUntil { store.saved == [b] }
    await waitUntil { saver.lastError == nil }  // cleared once the save returns to the main actor
  }

  @Test func backoffGrowsThenRepeatsTheLastDelay() async {
    let saver = makeAutosaver()
    store.failNext(3)
    saver.scheduleSave(TestSidebars.make("a"))
    await waitUntil { sleeper.parkedCount == 1 }
    sleeper.resumeNext()
    var seen: [Duration] = []
    for attempt in 1...3 {
      await waitUntil { sleeper.parkedCount == 1 && store.started == attempt }
      seen += sleeper.parkedDurations
      sleeper.resumeNext()
    }
    #expect(seen == [.seconds(1), .seconds(2), .seconds(2)])
    await waitUntil { store.saved.count == 1 }
  }

  // MARK: Repeated failure (#1069)

  /// Sends the pending sidebar and runs `retries` retries, each one failing or not as the store was told.
  private func runAttempts(_ saver: SidebarAutosaver, retries: Int) async {
    for attempt in 1...(retries + 1) {
      await waitUntil { sleeper.parkedCount == 1 }
      sleeper.resumeNext()
      await waitUntil { store.started == attempt }
    }
  }

  @Test func oneFailureTheRetryFixesReportsNothing() async {
    let saver = makeAutosaver()
    var reports: [Bool] = []
    saver.onFailingChange = { reports.append($0) }
    store.failNext(1)
    saver.scheduleSave(TestSidebars.make("a"))
    await runAttempts(saver, retries: 1)
    await waitUntil { !saver.needsFlush }
    #expect(store.saved.count == 1)
    #expect(reports.isEmpty)
    #expect(!saver.hasFailedSave)
  }

  @Test func repeatedFailureIsReportedOnceAndSoIsTheRecovery() async {
    let saver = makeAutosaver()
    var reports: [Bool] = []
    saver.onFailingChange = { reports.append($0) }
    store.failNext(3)
    saver.scheduleSave(TestSidebars.make("a"))
    await runAttempts(saver, retries: 2)
    await waitUntil { saver.consecutiveFailures == 3 }
    #expect(reports == [true])
    #expect(saver.isFailing)
    #expect(saver.hasFailedSave)
    await waitUntil { sleeper.parkedCount == 1 }
    sleeper.resumeNext()
    await waitUntil { !saver.needsFlush }
    #expect(reports == [true, false])
    #expect(!saver.hasFailedSave)
  }

  @Test func anArchiveThatCannotBeWrittenCountsAsAFailureToo() async {
    let saver = makeAutosaver()
    var reports: [Bool] = []
    var archiveWorks = false
    saver.onFailingChange = { reports.append($0) }
    saver.beforeSave = { archiveWorks }
    saver.scheduleSave(TestSidebars.make("a"))
    #expect(await saver.flush() == false)
    #expect(await saver.flush() == false)
    #expect(reports == [true])
    archiveWorks = true
    #expect(await saver.flush())
    #expect(reports == [true, false])
  }

  @Test func theBlockingFlushReportsToo() {
    let saver = makeBlockingAutosaver()
    var reports: [Bool] = []
    saver.onFailingChange = { reports.append($0) }
    store.failNext(2)
    saver.scheduleSave(TestSidebars.make("a"))
    #expect(!saver.flushBlocking())
    #expect(!saver.flushBlocking())
    #expect(saver.flushBlocking())
    #expect(reports == [true, false])
  }

  @Test func flushDuringBackoffMakesOneAttemptAndReturns() async {
    let saver = makeAutosaver()
    store.failNext(1)
    let a = TestSidebars.make("a")
    saver.scheduleSave(a)
    await waitUntil { sleeper.parkedCount == 1 }
    sleeper.resumeNext()
    await waitUntil { sleeper.parkedCount == 1 && store.started == 1 }
    #expect(await saver.flush())
    #expect(store.saved == [a])
    await waitUntil { sleeper.parkedCount == 0 }
  }

  @Test func flushReportsAFailedAttempt() async {
    let saver = makeAutosaver()
    store.failNext(5)
    saver.scheduleSave(TestSidebars.make("a"))
    #expect(await saver.flush() == false)
    #expect(saver.hasPendingChanges)
    #expect(saver.lastError != nil)
  }

  @Test func flushWaitsForTheInFlightWriteThenWritesTheNewest() async {
    let saver = makeAutosaver()
    store.block()
    let (a, b) = (TestSidebars.make("a"), TestSidebars.make("b"))
    saver.scheduleSave(a)
    await waitUntil { sleeper.parkedCount == 1 }
    sleeper.resumeNext()
    await waitUntil { store.started == 1 }
    saver.scheduleSave(b)
    let flush = Task { await saver.flush() }
    for _ in 0..<100 { await Task.yield() }
    #expect(store.started == 1)  // no second write overlaps the one in flight
    store.unblock()
    #expect(await flush.value)
    #expect(store.saved == [a, b])  // the older in-flight value never lands after the newer one
    #expect(store.maxInFlight == 1)
    await waitUntil { sleeper.parkedCount == 0 }
  }

  @Test func changeDuringAFlushWriteIsNotWrittenConcurrently() async {
    let saver = makeAutosaver()
    store.block()
    let (a, b) = (TestSidebars.make("a"), TestSidebars.make("b"))
    saver.scheduleSave(a)
    let flush = Task { await saver.flush() }
    await waitUntil { store.started == 1 }
    saver.scheduleSave(b)
    for _ in 0..<100 { await Task.yield() }
    await waitUntil { sleeper.parkedDurations == [SidebarAutosaver.defaultFlushTimeout] }  // no debounce timer armed
    store.unblock()
    #expect(await flush.value == false)  // b arrived after the flush started and is still unsaved
    await waitUntil { sleeper.parkedDurations == [.milliseconds(500)] }
    sleeper.resumeNext()
    await waitUntil { store.saved == [a, b] }
    #expect(store.maxInFlight == 1)
  }

  @Test func flushGivesUpAfterItsTimeoutWithoutCancellingTheWrite() async {
    let saver = makeAutosaver()
    store.block()
    let a = TestSidebars.make("a")
    saver.scheduleSave(a)
    let flush = Task { await saver.flush() }
    await waitUntil { store.started == 1 && sleeper.parkedCount == 1 }
    #expect(sleeper.parkedDurations == [.seconds(1)])
    sleeper.resume(.seconds(1))
    #expect(await flush.value == false)  // bounded: termination is not held hostage by a stuck disk
    store.unblock()
    await waitUntil { store.saved == [a] }  // the write itself still completes
  }

  @Test func writesThroughTheRealStoreOffTheMainThread() async throws {
    let database = try ArktDatabase.inMemory()
    let realStore = SidebarStore(database: database)
    let saver = SidebarAutosaver(store: realStore, sleep: sleeper.sleep)
    let sidebar = TestSidebars.make("real")
    saver.scheduleSave(sidebar)
    #expect(await saver.flush())  // SidebarStore.save traps if it runs on the main thread
    #expect(try await realStore.load() == sidebar)
  }

  @Test func needsFlushCoversPendingAndInFlightWrites() async {
    let saver = makeAutosaver()
    #expect(!saver.needsFlush)
    store.block()
    let a = TestSidebars.make("a")
    saver.scheduleSave(a)
    #expect(saver.needsFlush)
    await waitUntil { sleeper.parkedCount == 1 }
    sleeper.resumeNext()
    await waitUntil { store.started == 1 }
    #expect(!saver.hasPendingChanges)
    #expect(saver.needsFlush)  // the write is still in flight
    store.unblock()
    await waitUntil { store.saved == [a] && !saver.needsFlush }
  }

  @Test func backoffThatEndsAsFlushCancelsItMakesNoExtraAttempt() async {
    let retry = UncancellableSleeper()
    let manual = sleeper
    let saver = SidebarAutosaver(
      store: store, delay: .milliseconds(500), retryDelays: [.seconds(1)], flushTimeout: .seconds(60),
      now: { Date(timeIntervalSinceReferenceDate: 0) },
      sleep: { duration in
        if duration == .seconds(1) { await retry.park() } else { try await manual.sleep(duration) }
      })
    store.failNext(2)
    saver.scheduleSave(TestSidebars.make("a"))
    await waitUntil { sleeper.parkedCount == 1 }
    sleeper.resumeNext()
    await waitUntil { store.started == 1 && retry.parkedCount == 1 }
    let flush = Task { await saver.flush() }
    await waitUntil { retry.cancelledCount == 1 }
    retry.resumeAll()  // the sleep returns normally although its task was cancelled
    #expect(await flush.value == false)  // flush's own single attempt hit the second failure
    #expect(store.started == 2)  // the cancelled loop did not attempt again
  }

  // MARK: - Blocking flush (#298: SIGTERM quit start, the main thread blocks right after)

  func makeBlockingAutosaver(flushTimeout: Duration = .seconds(60)) -> SidebarAutosaver {
    SidebarAutosaver(
      store: store, delay: .milliseconds(500), retryDelays: [.seconds(1), .seconds(2)], flushTimeout: flushTimeout,
      now: { Date(timeIntervalSinceReferenceDate: 0) }, sleep: sleeper.sleep)
  }

  @Test func flushBlockingWritesThePendingSidebarWhileTheMainActorWaits() async {
    let saver = makeBlockingAutosaver()
    let a = TestSidebars.make("a")
    saver.scheduleSave(a)
    await waitUntil { sleeper.parkedCount == 1 }
    #expect(saver.flushBlocking())  // synchronous: the store ran without the main actor
    #expect(store.saved == [a])
    #expect(!saver.needsFlush)
    await waitUntil { sleeper.parkedCount == 0 }  // the debounce timer is cancelled
    for _ in 0..<100 { await Task.yield() }
    #expect(store.saved == [a])
  }

  @Test func flushBlockingWithNothingPendingWritesNothing() {
    let saver = makeBlockingAutosaver()
    #expect(saver.flushBlocking())
    #expect(store.started == 0)
  }

  @Test func flushBlockingReportsAFailedAttemptAndKeepsTheSidebarPending() {
    let saver = makeBlockingAutosaver()
    store.failNext(1)
    saver.scheduleSave(TestSidebars.make("a"))
    #expect(saver.flushBlocking() == false)
    #expect(saver.hasPendingChanges)
    #expect(saver.lastError != nil)
  }

  @Test func flushBlockingGivesUpAtItsTimeoutAndTheWriteLandsLater() async {
    let saver = makeBlockingAutosaver(flushTimeout: .milliseconds(100))
    store.block()
    let a = TestSidebars.make("a")
    saver.scheduleSave(a)
    let start = ContinuousClock.now
    #expect(saver.flushBlocking() == false)
    #expect(ContinuousClock.now - start < .seconds(2))  // bounded: never holds the quit on a stuck disk
    #expect(saver.hasPendingChanges)
    store.unblock()
    await waitUntil { store.saved == [a] }
  }

  @Test func flushBlockingWritesAfterTheInFlightWriteSoTheNewestLandsLast() async {
    let saver = makeBlockingAutosaver()
    store.block()
    let (a, b) = (TestSidebars.make("a"), TestSidebars.make("b"))
    saver.scheduleSave(a)
    await waitUntil { sleeper.parkedCount == 1 }
    sleeper.resumeNext()
    await waitUntil { store.started == 1 }  // a is stuck inside the store
    saver.scheduleSave(b)
    let held = store
    Task.detached {
      try? await Task.sleep(for: .milliseconds(100))
      held.unblock()
    }
    #expect(saver.flushBlocking())
    #expect(store.saved == [a, b])
    #expect(store.maxInFlight == 1)
    await waitUntil { !saver.needsFlush }  // the in-flight write's loop finishes once the main actor runs again
    for _ in 0..<100 { await Task.yield() }
    #expect(store.saved == [a, b])
  }

  @Test func anOlderWriteThatFailsDuringTheBlockingFlushNeverComesBack() async {
    let saver = makeBlockingAutosaver()
    store.block()
    let (a, b) = (TestSidebars.make("a"), TestSidebars.make("b"))
    saver.scheduleSave(a)
    await waitUntil { sleeper.parkedCount == 1 }
    sleeper.resumeNext()
    await waitUntil { store.started == 1 }
    saver.scheduleSave(b)
    let held = store
    Task.detached {
      try? await Task.sleep(for: .milliseconds(100))
      held.unblockFailing()  // a fails; b, submitted after it, succeeds
    }
    #expect(saver.flushBlocking())
    #expect(store.saved == [b])
    await waitUntil { !saver.needsFlush }
    #expect(!saver.hasPendingChanges)  // the failed older value was not put back over the newer one
    for _ in 0..<100 { await Task.yield() }
    #expect(sleeper.parkedCount == 0)
    #expect(store.saved == [b])
  }

  // MARK: - Reporting saves (#1071)

  /// Records what a saver reports: "start 1", "saved 1".
  @MainActor
  private final class SaveLog {
    var entries: [String] = []
    init(_ saver: SidebarAutosaver) {
      saver.onSaveStarted = { [unowned self] in entries.append("start \($0)") }
      saver.onSaveSucceeded = { [unowned self] in entries.append("saved \($0)") }
    }
  }

  @Test func aFailedSaveIsNotReportedAndItsRetryHasANewNumber() async {
    let saver = makeAutosaver()
    let log = SaveLog(saver)
    store.failNext(1)
    saver.scheduleSave(TestSidebars.make("a"))
    await waitUntil { sleeper.parkedCount == 1 }
    sleeper.resumeNext()
    await waitUntil { sleeper.parkedDurations == [.seconds(1)] }
    #expect(log.entries == ["start 1"])

    #expect(await saver.flush())
    #expect(log.entries == ["start 1", "start 2", "saved 2"])
  }

  @Test func theBlockingFlushReportsItsSaveAndOneInFlight() async {
    let saver = makeBlockingAutosaver()
    let log = SaveLog(saver)
    saver.scheduleSave(TestSidebars.make("a"))
    #expect(saver.flushBlocking())
    #expect(log.entries == ["start 1", "saved 1"])

    store.block()
    saver.scheduleSave(TestSidebars.make("b"))
    await waitUntil { sleeper.parkedCount == 1 }
    sleeper.resumeNext()
    await waitUntil { store.started == 2 }                 // b is on its way, nothing is pending
    let held = store
    Task.detached {
      try? await Task.sleep(for: .milliseconds(100))
      held.unblock()
    }
    #expect(saver.flushBlocking())
    #expect(log.entries == ["start 1", "saved 1", "start 2", "saved 2"])
    await waitUntil { !saver.needsFlush }                  // its own loop reports it once more
    #expect(Set(log.entries) == ["start 1", "saved 1", "start 2", "saved 2"])
  }

  /// What a launch finds after a stop between the sidebar save with a restored item and the removal of its entry
  /// (#1071): the item twice, and nothing lost.
  @Test func aStopBeforeARestoredItemsRemovalLosesNothing() async throws {
    let database = try ArktDatabase.inMemory()
    let (sidebars, archive) = (SidebarStore(database: database), ArchiveStore(database: database))
    let date = Date(timeIntervalSinceReferenceDate: 10)
    var sidebar = Sidebar()
    let space = sidebar.addSpace(title: "Work")
    let tab = try sidebar.addTab(url: URL(string: "https://t.example")!, title: "T", in: .today(space))
    _ = try await sidebars.save(sidebar, at: date)
    let before = sidebar
    let item = try Archiver.archive(tab, from: &sidebar, reason: .manual, at: date)
    _ = try await archive.add([item], onConflict: .replace)

    // Archived and restored before any save: the archive's note to take the row out on launch is still there.
    _ = try await sidebars.save(before, at: date)
    #expect(try #require(try await sidebars.load()).nodes[tab] == nil, "the launch takes the row out again")
    #expect(try await archive.items().items == [item], "and the archive has it")

    // Archived, saved, restored later: both have it, and restoring the entry adds a copy with a new id.
    _ = try await sidebars.save(sidebar, at: date)
    _ = try Archiver.restore(item, into: &sidebar, fallbackSpace: space)
    _ = try await sidebars.save(sidebar, at: date)
    var launched = try #require(try await sidebars.load())
    #expect(launched.nodes[tab] != nil)
    #expect(try await archive.items().items == [item])
    #expect(try Archiver.restore(item, into: &launched, fallbackSpace: space).nodeID != tab)
    #expect(launched.children(of: .today(space)).count == 2)
  }

  @Test func flushBlockingWritesThroughTheRealStoreOffTheMainThread() async throws {
    let database = try ArktDatabase.inMemory()
    let realStore = SidebarStore(database: database)
    // A wall-clock bound: far above how long a busy test run can keep the global executor from starting the save.
    let saver = SidebarAutosaver(store: realStore, flushTimeout: .seconds(60), sleep: sleeper.sleep)
    let sidebar = TestSidebars.make("real")
    saver.scheduleSave(sidebar)
    #expect(saver.flushBlocking())  // SidebarStore.save traps if it runs on the main thread
    #expect(try await realStore.load() == sidebar)
  }

  // MARK: - A restored item and the pending removals (#1079)

  /// The ids belong to the sidebar that goes to the store, not to the one that opened the window.
  @Test func aSaveTakesTheRestoredIDsOfTheMomentItStarts() async {
    let saver = makeAutosaver()
    let id = NodeID()
    saver.restoredIDs = { [] }
    saver.scheduleSave(TestSidebars.make("a"))
    await waitUntil { sleeper.parkedCount == 1 }
    saver.restoredIDs = { [id] }
    sleeper.resumeNext()
    await waitUntil { !saver.needsFlush }
    #expect(store.restored == [[id]])
  }

  /// The tab was added after the undo, so the archive does not have it: taking the folder out again would lose it.
  @Test func aRestoredFolderStaysWhenTheAppStopsBeforeItsRemoval() async throws {
    let database = try ArktDatabase.inMemory()
    let (sidebarStore, archiveStore) = (SidebarStore(database: database), ArchiveStore(database: database))
    var sidebar = Sidebar()
    let space = sidebar.addSpace(title: "Work")
    let folder = try sidebar.addFolder(title: "Folder", in: .pinned(space))
    _ = try await sidebarStore.save(sidebar, at: Self.at(1))

    let item = try Archiver.archive(folder, from: &sidebar, reason: .manual, at: Self.at(2))
    _ = try await archiveStore.add([item], onConflict: .replace)
    _ = try Archiver.restore(item, into: &sidebar, fallbackSpace: space)
    let url = try #require(URL(string: "https://new.example"))
    let added = try sidebar.addTab(url: url, title: "New", in: .folder(folder))
    let saver = SidebarAutosaver(store: sidebarStore, sleep: sleeper.sleep)
    saver.restoredIDs = { [folder] }
    saver.scheduleSave(sidebar)
    #expect(await saver.flush())

    // The app stops here: the archive still has the folder.
    #expect(try await archiveStore.items().items == [item])
    let loaded = try #require(try await sidebarStore.load())
    #expect(loaded.nodes[added] != nil)
    #expect(loaded == sidebar)
  }

  /// #213: a save that started before the archive lands after the archive write. It has the archived item, but not as
  /// a restored one, so the next launch still takes it out.
  @Test func aLateOlderSaveDoesNotBringAnArchivedItemBack() async throws {
    let database = try ArktDatabase.inMemory()
    let (sidebarStore, archiveStore) = (SidebarStore(database: database), ArchiveStore(database: database))
    var older = Sidebar()
    let space = older.addSpace(title: "Work")
    let url = try #require(URL(string: "https://a.example"))
    let archived = try older.addTab(url: url, title: "Archived", in: .today(space))
    let restored = try older.addTab(url: url, title: "Restored", in: .today(space))
    var newer = older
    let items = try [archived, restored].map {
      try Archiver.archive($0, from: &newer, reason: .manual, at: Self.at(1))
    }
    _ = try await archiveStore.add(items, onConflict: .replace)
    _ = try await sidebarStore.save(older, at: Self.at(2), restored: [restored])

    let loaded = try #require(try await sidebarStore.load())
    #expect(loaded.nodes[archived] == nil)
    #expect(loaded.nodes[restored] != nil)
  }

  @Test func anUnchangedSaveWithNothingPendingChangesNoRow() async throws {
    let database = try ArktDatabase.inMemory()
    let sidebarStore = SidebarStore(database: database)
    let sidebar = TestSidebars.make("a")
    _ = try await sidebarStore.save(sidebar, at: Self.at(1))
    let before = try await database.writer.read { $0.totalChangesCount }
    let restored = Set(sidebar.nodes.keys)
    #expect(try await sidebarStore.save(sidebar, at: Self.at(2), restored: restored) == .unchanged)
    #expect(try await database.writer.read { $0.totalChangesCount } == before)
  }

  /// #1080: nothing changed, so only the failed backup leads to the save that repairs the stored sidebar.
  @Test func aBackupThatFindsDamageSavesTheSidebarAgain() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let database = try ArktDatabase.inMemory()
      let realStore = SidebarStore(database: database)
      let sidebar = TestSidebars.make("a")
      try await Self.saveAndDamage(sidebar, in: database)
      let saver = SidebarAutosaver(store: realStore, sleep: sleeper.sleep)

      await #expect(throws: SidebarStoreError.checksumMismatch) {
        try await saver.makeBackup(of: database, in: location, now: Self.at(2)) { sidebar }
      }
      await waitUntil { sleeper.parkedCount == 1 }
      sleeper.resumeNext()
      await waitUntil { !saver.needsFlush }
      #expect(try await realStore.load() == sidebar)

      let made = try await saver.makeBackup(of: database, in: location, now: Self.at(3)) { sidebar }
      #expect(made != nil)
      #expect(!saver.needsFlush)
    }
  }

  /// The fake store repairs nothing, so every backup fails: each one leads to one save, and that save to nothing more.
  @Test func aRepairThatDoesNotHelpIsNotRepeatedBeforeTheNextBackup() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let database = try ArktDatabase.inMemory()
      let sidebar = TestSidebars.make("a")
      try await Self.saveAndDamage(sidebar, in: database)
      let saver = makeAutosaver()

      for round in 1...2 {
        await #expect(throws: SidebarStoreError.checksumMismatch) {
          try await saver.makeBackup(of: database, in: location, now: Self.at(2)) { sidebar }
        }
        await waitUntil { sleeper.parkedCount == 1 }
        sleeper.resumeNext()
        await waitUntil { !saver.needsFlush }
        for _ in 0..<100 { await Task.yield() }
        #expect(sleeper.parkedCount == 0)
        #expect(store.saved == Array(repeating: sidebar, count: round))
      }
    }
  }

  @Test func aBackupThatFailsForAnotherReasonSavesNothing() async throws {
    try await withTemporaryDirectory { directory in
      let location = DatabaseLocation(directory: directory)
      let database = try ArktDatabase.inMemory()
      let sidebar = TestSidebars.make("a")
      _ = try await SidebarStore(database: database).save(sidebar, at: Self.at(1))
      try Data().write(to: location.backupsDirectory)  // a file where the folder must go
      let saver = makeAutosaver()
      await #expect(throws: CocoaError.self) {
        try await saver.makeBackup(of: database, in: location, now: Self.at(2)) { sidebar }
      }
      #expect(!saver.needsFlush)
    }
  }

  private static func at(_ seconds: Double) -> Date { Date(timeIntervalSinceReferenceDate: seconds) }

  private static func saveAndDamage(_ sidebar: Sidebar, in database: ArktDatabase) async throws {
    _ = try await SidebarStore(database: database).save(sidebar, at: at(1))
    try await database.writer.write {
      try $0.execute(sql: "UPDATE sidebar_snapshot SET body = ?", arguments: [Data("garbage".utf8)])
    }
  }

  /// #213: a crash between the archive write and the sidebar save never loses archived items in either order:
  /// (1) when the archive write fails or has not finished yet, `beforeSave` prevents the post-archive sidebar from
  ///     being saved, so a crash leaves the items in `SidebarStore`;
  /// (2) when the archive write lands first and the process crashes before `SidebarStore.save`, `ArchiveStore` holds
  ///     the items and `SidebarStore.load()` replays the pending removals idempotently on launch.
  @Test func crashBetweenArchiveWriteAndSidebarSaveLosesNoItems() async throws {
    let database = try ArktDatabase.inMemory()
    let sidebarStore = SidebarStore(database: database)
    let archiveStore = ArchiveStore(database: database)

    var initial = Sidebar()
    let space = initial.addSpace(title: "Work")
    let pinned = try initial.addTab(url: URL(string: "https://p.example")!, title: "Pinned", in: .pinned(space))
    let today0 = try initial.addTab(url: URL(string: "https://t0.example")!, title: "T0", in: .today(space))
    let today1 = try initial.addTab(url: URL(string: "https://t1.example")!, title: "T1", in: .today(space))
    _ = try await sidebarStore.save(initial, at: Date(timeIntervalSinceReferenceDate: 10))

    // Case 1: Archive write fails when the sidebar autosaver tries to save, then the app crashes before retry.
    var afterArchive = initial
    let archivedT0 = try Archiver.archive(today0, from: &afterArchive, reason: .manual,
                                          at: Date(timeIntervalSinceReferenceDate: 20))
    let saver = SidebarAutosaver(
      store: sidebarStore, delay: .milliseconds(500), retryDelays: [.seconds(1)],
      now: { Date(timeIntervalSinceReferenceDate: 20) }, sleep: sleeper.sleep,
      beforeSave: { false })
    saver.scheduleSave(afterArchive)
    await waitUntil { sleeper.parkedCount == 1 }
    sleeper.resumeNext()
    await waitUntil { sleeper.parkedDurations == [.seconds(1)] }
    // Simulate a crash here (before the archive write succeeds): the on-disk sidebar still has `today0`.
    let recoveredBeforeArchiveWrite = try #require(try await sidebarStore.load())
    #expect(recoveredBeforeArchiveWrite.nodes[today0] != nil, "sidebar save waited for the archive write")

    // Case 2: The archive write lands first, and the app crashes before the sidebar save runs.
    _ = try await archiveStore.add([archivedT0], onConflict: .replace)
    // Simulate a crash here (between the archive write and the sidebar save) and reload on next launch:
    let archivedOnLaunch = try await archiveStore.items().items
    #expect(archivedOnLaunch == [archivedT0], "the archived item is durable in ArchiveStore")
    let sidebarOnLaunch = try #require(try await sidebarStore.load())
    #expect(sidebarOnLaunch.nodes[today0] == nil, "pending archive removal is replayed idempotently on launch")
    #expect(sidebarOnLaunch.nodes[pinned] != nil && sidebarOnLaunch.nodes[today1] != nil)
    // Replaying again (idempotent) or re-adding with `.replace` loses nothing.
    _ = try await archiveStore.add([archivedT0], onConflict: .replace)
    #expect(try await archiveStore.items().items == [archivedT0])
    #expect(try await sidebarStore.load() == afterArchive)

    // Once the sidebar save completes, the pending removal marker is cleared.
    saver.beforeSave = { true }
    sleeper.resumeNext()
    await waitUntil { !saver.hasPendingChanges }
    #expect(try await sidebarStore.load() == afterArchive)
  }
}
