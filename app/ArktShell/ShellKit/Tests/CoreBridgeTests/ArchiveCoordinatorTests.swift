import Archive
import CoreBridge
import Foundation
import ShellUI
import SidebarModel
import Synchronization
import Testing

@MainActor
struct ArchiveCoordinatorTests {
  private static let now = Date(timeIntervalSinceReferenceDate: 900_000_000)
  private static let url = URL(string: "https://a.example")!
  /// Distinct from the first backoff (1 s), so the tests can tell the two sleeps apart.
  private static let flushTimeout: Duration = .milliseconds(700)

  /// A source with one Space ("Work") holding a pinned tab and Today tabs `today` (top first), a store, a sleeper
  /// and the coordinator over them, plus every change and `onDidChange` the source reports.
  @MainActor
  private final class Harness {
    let source: ModelSidebarSource
    let store = FakeArchiveStore()
    let sleeper = ManualSleeper()
    let clock: TestClock
    let coordinator: ArchiveCoordinator
    let space: UUID
    let pinned: UUID
    let today: [UUID]
    var changes: [SidebarChange] = []
    var didChangeCount = 0
    private var observation: SidebarObservation?

    init(
      todayTabs: Int = 2, withSpace: Bool = true, flushTimeout: Duration = ArchiveCoordinatorTests.flushTimeout,
      blockingFlushIsBounded: Bool = true
    ) throws {
      let source = ModelSidebarSource(now: { ArchiveCoordinatorTests.now })
      self.source = source
      let clock = TestClock(ArchiveCoordinatorTests.now)
      self.clock = clock
      if withSpace {
        let space = try source.addSpace(title: "Work")
        self.space = space
        pinned = try source.addTab(url: ArchiveCoordinatorTests.url, title: "P", in: .pinned(space))
        today = try (0..<todayTabs).map { index in
          try source.addTab(url: ArchiveCoordinatorTests.url, title: "T\(index)", in: .today(space))
        }
      } else {
        (space, pinned, today) = (UUID(), UUID(), [])
      }
      coordinator = ArchiveCoordinator(
        source: source, store: store, now: { clock.now },
        flushTimeout: flushTimeout, blockingFlushIsBounded: blockingFlushIsBounded, sleep: sleeper.sleep)
      observation = source.observe { [unowned self] in self.changes.append($0) }
      source.onDidChange = { [unowned self] _ in self.didChangeCount += 1 }
    }

    /// The number of the last sidebar save, as `SidebarAutosaver` counts them.
    private(set) var saves = 0

    /// Saves the sidebar as it is now, as the app's autosaver reports it; false when the store refuses it.
    @discardableResult
    func saveSidebar(succeeds: Bool = true) -> Bool {
      saves += 1
      coordinator.sidebarSaveStarted(saves)
      if succeeds { coordinator.sidebarSaveSucceeded(saves) }
      return succeeds
    }

    func drain() async {
      await eventually { !self.coordinator.hasPendingWrites }
    }
  }

  // MARK: - Archive

  @Test func archiveRemovesSynchronouslyAndWritesOneReplaceBatch() async throws {
    let harness = try Harness(todayTabs: 3)
    let ids = [harness.today[0], harness.today[2]]

    let items = harness.coordinator.archive(ids, reason: .manual)

    #expect(items.map(\.id) == ids)
    #expect(harness.source.children(of: .today(harness.space)) == [harness.today[1]])
    #expect(harness.changes == [.structure(.today(harness.space))])
    #expect(harness.didChangeCount == 1)
    #expect(harness.coordinator.pendingItems == items)
    #expect(harness.coordinator.hasPendingWrites)

    await harness.drain()
    #expect(await harness.store.addCalls == [.init(ids: ids, policy: .replace)])
    let written = try #require(await harness.store.addedItems.first)
    #expect(written.allSatisfy { $0.reason == .manual })
    #expect(written.allSatisfy { $0.section == .today })
    #expect(written.allSatisfy { $0.source == .space(harness.space) })
    let dates = written.map(\.archivedAt)
    #expect(dates[0] == Self.now)
    #expect(dates[1] > dates[0], "the entry archived last is the newest (#1085)")
    #expect(dates[1] < Self.now.addingTimeInterval(0.001))
    #expect(harness.coordinator.pendingItems.isEmpty)
  }

  @Test func removeSpaceQueuesItsPinnedAndTodayItems() async throws {
    let harness = try Harness(todayTabs: 2)
    let items = harness.coordinator.removeSpace(harness.space)
    #expect(items.map(\.id) == [harness.pinned] + harness.today)
    #expect(harness.source.spaceOrder.isEmpty)
    #expect(harness.changes == [.spaceRemoved(harness.space)])
    #expect(harness.coordinator.pendingItems == items)
    await harness.drain()
    #expect(await harness.store.addCalls == [.init(ids: items.map(\.id), policy: .replace)])
  }

  /// #213: `pendingItems` is populated before `source.onDidChange` fires, and `flushPendingAdds()` holds back a
  /// sidebar save while the archive write is failing or in flight, so a crash between the two writes never loses
  /// archived items (for both `archive` and `removeSpace`).
  @Test func crashBetweenArchiveWriteAndSidebarSaveLosesNoItems() async throws {
    let harness = try Harness(todayTabs: 2)
    var onDiskSidebar = harness.source.sidebar
    var pendingAtDidChange: [[ArchivedItem]] = []
    harness.source.onDidChange = { [unowned harness] _ in
      harness.didChangeCount += 1
      pendingAtDidChange.append(harness.coordinator.pendingItems)
    }

    // 1. Archive write fails when the sidebar save tries to run, then the app crashes before retry.
    await harness.store.setFailsAdds(true)
    let archivedTab = try #require(harness.coordinator.archive([harness.today[0]], reason: .manual).first)
    #expect(pendingAtDidChange.last == [archivedTab], "outbox holds the entry before onDidChange schedules a save")
    await eventually { harness.sleeper.parkedDurations == [.seconds(1)] }
    // Sidebar save gates on `flushPendingAdds()`: while the archive write fails, the sidebar save does not run.
    let canSaveSidebarWhileFailing = await harness.coordinator.flushPendingAdds()
    #expect(!canSaveSidebarWhileFailing)
    if canSaveSidebarWhileFailing { onDiskSidebar = harness.source.sidebar }
    // Simulate a crash here: `today[0]` is still in the on-disk sidebar, so nothing is lost.
    #expect(onDiskSidebar.nodes[harness.today[0]] != nil)

    // 2. Archive write succeeds (Write 1), then the app crashes before the sidebar save (Write 2) lands.
    await harness.store.setFailsAdds(false)
    #expect(await harness.coordinator.flushPendingAdds())
    // Simulate a crash here, between Write 1 (archive store) and Write 2 (sidebar save):
    #expect(await harness.store.stored[archivedTab.id] == archivedTab, "entry is already durable in the archive store")
    #expect(onDiskSidebar.nodes[archivedTab.id] != nil, "still in the on-disk sidebar until Write 2 lands")
    // Replaying the archive on the next launch is idempotent (`.replace`).
    let relaunchedSource = ModelSidebarSource(sidebar: onDiskSidebar, now: { Self.now })
    let relaunchedCoordinator = ArchiveCoordinator(source: relaunchedSource, store: harness.store, now: { Self.now })
    let rearchived = relaunchedCoordinator.archive([archivedTab.id], reason: .manual)
    await eventually { !relaunchedCoordinator.hasPendingWrites }
    #expect(rearchived == [archivedTab])
    #expect(await harness.store.stored[archivedTab.id] == archivedTab)

    // Now Write 2 lands for `archive`, and `removeSpace` follows the same rule.
    onDiskSidebar = harness.source.sidebar
    await harness.store.setFailsAdds(true)
    let spaceItems = harness.coordinator.removeSpace(harness.space)
    #expect(spaceItems.map(\.id) == [harness.pinned, harness.today[1]])
    #expect(pendingAtDidChange.last == [archivedTab] + spaceItems || pendingAtDidChange.last == spaceItems)
    await eventually { harness.sleeper.parkedDurations == [.seconds(1)] }
    #expect(await harness.coordinator.flushPendingAdds() == false)
    // Crash before the Space's archive write lands: the Space and its items are still in `onDiskSidebar`.
    #expect(onDiskSidebar.spaces[harness.space] != nil)
    #expect(onDiskSidebar.nodes[harness.pinned] != nil && onDiskSidebar.nodes[harness.today[1]] != nil)

    await harness.store.setFailsAdds(false)
    #expect(await harness.coordinator.flushPendingAdds())
    onDiskSidebar = harness.source.sidebar
    #expect(onDiskSidebar.spaces.isEmpty)
    for item in spaceItems {
      #expect(await harness.store.stored[item.id] == item)
    }
  }

  @Test func removingAnEmptySpaceQueuesNothing() async throws {
    let harness = try Harness(todayTabs: 0)
    let empty = try harness.source.addSpace(title: "Empty")
    #expect(harness.coordinator.removeSpace(empty).isEmpty)
    #expect(harness.source.spaceOrder == [harness.space])
    #expect(!harness.coordinator.hasPendingWrites)
  }

  @Test func unknownIdsAreSkipped() async throws {
    let harness = try Harness()
    #expect(harness.coordinator.archive([UUID()], reason: .manual).isEmpty)
    #expect(harness.didChangeCount == 0)
    #expect(!harness.coordinator.hasPendingWrites)
    #expect(await harness.store.addCalls.isEmpty)
  }

  @Test func storeFailureKeepsItemsPendingAndRetriesAfterTheFirstBackoff() async throws {
    let harness = try Harness()
    await harness.store.setFailsAdds(true)
    let items = harness.coordinator.archive([harness.today[0]], reason: .manual)

    await eventually { harness.sleeper.parkedDurations == [.seconds(1)] }
    #expect(harness.coordinator.pendingItems == items)
    #expect(harness.coordinator.hasPendingWrites)
    #expect(await harness.store.addCalls.count == 1)

    await harness.store.setFailsAdds(false)
    harness.sleeper.resume(.seconds(1))
    await harness.drain()
    #expect(await harness.store.addCalls.count == 2)
    #expect(await harness.store.stored[items[0].id] == items[0])
    #expect(harness.coordinator.pendingItems.isEmpty)
  }

  @Test func backoffFollowsTheRetryDelaysAndTheLastRepeats() async throws {
    let harness = try Harness()
    await harness.store.setFailsAdds(true)
    harness.coordinator.archive([harness.today[0]], reason: .manual)
    for delay in ArchiveCoordinator.retryDelays + [.seconds(30)] {
      await eventually { harness.sleeper.parkedDurations == [delay] }
      harness.sleeper.resume(delay)
    }
    await eventually { await harness.store.addCalls.count == 7 }
    #expect(harness.coordinator.pendingItems.count == 1)
  }

  @Test func archivesDuringAWriteAreWrittenNext() async throws {
    let harness = try Harness(todayTabs: 2)
    await harness.store.holdAdds()
    harness.coordinator.archive([harness.today[0]], reason: .manual)
    await eventually { await harness.store.addCalls.count == 1 }
    harness.coordinator.archive([harness.today[1]], reason: .auto)
    await harness.store.releaseAdds()
    await harness.drain()
    #expect(await harness.store.addCalls.map(\.ids) == [[harness.today[0]], [harness.today[1]]])
  }

  // MARK: - Flush

  @Test func flushWithNothingPendingReturnsTrue() async throws {
    let harness = try Harness()
    #expect(await harness.coordinator.flush())
  }

  @Test func flushWithAFailingStoreReturnsFalseAndKeepsTheItemPending() async throws {
    let harness = try Harness()
    await harness.store.setFailsAdds(true)
    let items = harness.coordinator.archive([harness.today[0]], reason: .manual)
    await eventually { harness.sleeper.parkedDurations == [.seconds(1)] }

    #expect(await harness.coordinator.flush() == false)
    #expect(harness.coordinator.pendingItems == items)
    #expect(harness.coordinator.hasPendingWrites)
    #expect(await harness.store.addCalls.count == 2)  // the writer's attempt, then exactly one flush attempt
  }

  @Test func flushDuringBackoffWritesAtOnce() async throws {
    let harness = try Harness()
    await harness.store.setFailsAdds(true)
    harness.coordinator.archive([harness.today[0]], reason: .manual)
    await eventually { harness.sleeper.parkedDurations == [.seconds(1)] }
    await harness.store.setFailsAdds(false)

    #expect(await harness.coordinator.flush())
    #expect(!harness.coordinator.hasPendingWrites)
  }

  @Test func flushReturnsFalseAtTheTimeoutWhileTheStoreHangs() async throws {
    let harness = try Harness()
    await harness.store.holdAdds()
    harness.coordinator.archive([harness.today[0]], reason: .manual)
    await eventually { await harness.store.addCalls.count == 1 }

    let flush = Task { await harness.coordinator.flush() }
    await eventually { harness.sleeper.parkedDurations.contains(Self.flushTimeout) }
    harness.sleeper.resume(Self.flushTimeout)
    #expect(await flush.value == false)
    #expect(harness.coordinator.hasPendingWrites)

    await harness.store.releaseAdds()  // the write finishes in the background
    await harness.drain()
    #expect(harness.coordinator.pendingItems.isEmpty)
  }

  @Test func flushDropsAFailingRemoveSoItCannotHoldBackAnAdd() async throws {
    let harness = try Harness()
    let item = try #require(harness.coordinator.archive([harness.today[0]], reason: .manual).first)
    await harness.drain()
    await harness.store.setFailsRemoves(true)
    _ = try harness.coordinator.restore(item, fallbackSpace: nil)
    harness.saveSidebar()
    await eventually { harness.sleeper.parkedDurations == [.seconds(1)] }
    let other = try #require(harness.coordinator.archive([harness.today[1]], reason: .manual).first)

    #expect(await harness.coordinator.flush())
    #expect(!harness.coordinator.hasPendingWrites)
    #expect(await harness.store.stored[other.id] == other)
    #expect(await harness.store.removeCalls == [[item.id], [item.id]])
  }

  /// A quit as the sidebar save before it fails to write an archived entry (#877): the quit's flush makes an attempt of
  /// its own. It once took the retry the failed flush leaves behind for a running write and sat out its backoff, up to
  /// its timeout; or it found the failed attempt finished but still in the writer's slot, and waited for it over and
  /// over, so the main thread never got free. Which one, if any, is up to the thread pool, hence the rounds.
  /// Watched from outside the main actor, as either fault stops the rounds for good. Slow rounds are fine: it fails
  /// only when not one more round ended in a whole minute.
  @Test nonisolated func aFlushThatStartsAsAnotherFailsMakesItsOwnAttempt() async {
    let ended = Mutex(0)
    let rounds = Task { @MainActor () -> Bool in
      for _ in 0..<100 {
        guard let written = try? await Self.quitDuringAFailingFlushIsWritten(), written else { return false }
        ended.withLock { $0 += 1 }
      }
      return true
    }
    var seen = -1
    while await !FlushRace.run(timeout: .seconds(60), sleep: { try await Task.sleep(for: $0) }, attempt: rounds) {
      let now = ended.withLock { $0 }
      guard now > seen else {
        Issue.record("the quit's flush did not write the entry, or never ended, in round \(now)")
        return
      }
      seen = now
    }
  }

  private static func quitDuringAFailingFlushIsWritten() async throws -> Bool {
    let harness = try Harness(todayTabs: 1)
    let coordinator = harness.coordinator
    await harness.store.setFailsAdds(true)
    let item = try #require(coordinator.archive([harness.today[0]], reason: .manual).first)
    await eventually { harness.sleeper.parkedDurations == [.seconds(1)] }
    await harness.store.setFailsAdds(false)
    await harness.store.failNextAdd()
    var quit: Task<Bool, Never>?
    // Runs while the second failure in a row is handled: the quit is queued behind it.
    coordinator.onFailingChange = { failing in
      if failing { quit = Task { await coordinator.flush() } }
    }
    defer { coordinator.onFailingChange = nil }
    _ = await coordinator.flushPendingAdds()
    // Never ends when the quit sits out the backoff: nothing resumes the sleeper here.
    let written = try await #require(quit).value
    let stored = await harness.store.stored[item.id]
    return written && stored == item
  }

  /// The task made while the flush's write is handled runs after the attempt has ended and before the flush wakes: its
  /// place on the main actor is taken first.
  @Test func anEntryArchivedAsAFlushEndsIsNotReportedAsWritten() async throws {
    let harness = try Harness()
    let coordinator = harness.coordinator
    await harness.store.failNextAdd()
    coordinator.archive([harness.today[0]], reason: .manual)
    await eventually { harness.sleeper.parkedDurations == [.seconds(1)] }
    await harness.store.holdAddsAfterNext()
    let late = harness.today[1]
    coordinator.onPendingItemsChange = {
      coordinator.onPendingItemsChange = nil
      Task { coordinator.archive([late], reason: .manual) }
    }

    #expect(await coordinator.flush() == false)
    #expect(coordinator.pendingItems.map(\.id) == [late])

    await harness.store.releaseAdds()
    await harness.drain()
    #expect(await harness.store.stored[late] != nil)
  }

  // MARK: - Blocking flush (#298: SIGTERM quit start, the main thread blocks right after)

  @Test func flushBlockingWritesTheOutboxWhileTheMainActorWaits() async throws {
    let harness = try Harness(todayTabs: 2, blockingFlushIsBounded: false)
    let items = harness.coordinator.archive([harness.today[0], harness.today[1]], reason: .manual)

    #expect(harness.coordinator.flushBlocking())  // synchronous: the writer task never got the main actor
    // The first await frees the main actor, so the writer may already have sent its (identical) add; the first call
    // is still the blocking flush's, since the writer could not start before it returned.
    let added = await harness.store.addCalls
    #expect(added.first == .init(ids: items.map(\.id), policy: .replace))
    #expect(added.allSatisfy { $0 == .init(ids: items.map(\.id), policy: .replace) })
    #expect(await harness.store.stored.count == 2)

    await harness.drain()  // the writer sends the same add again: a harmless `.replace`
    #expect(Set(await harness.store.stored.values) == Set(items))
  }

  @Test func unboundedFlushBlockingWaitsForTheWriteEvenWhenItOutlastsFlushTimeout() async throws {
    // A 1 ns flushTimeout would expire before any store call could land; the unbounded wait ignores it.
    let harness = try Harness(flushTimeout: .nanoseconds(1), blockingFlushIsBounded: false)
    let items = harness.coordinator.archive([harness.today[0]], reason: .manual)

    #expect(harness.coordinator.flushBlocking())
    #expect(await harness.store.stored[items[0].id] == items[0])
  }

  @Test func flushBlockingWithNothingPendingReturnsTrue() throws {
    let harness = try Harness()
    #expect(harness.coordinator.flushBlocking())
  }

  @Test func flushBlockingWithAFailingStoreReturnsFalseAndKeepsTheItemPending() async throws {
    let harness = try Harness()
    await harness.store.setFailsAdds(true)
    let items = harness.coordinator.archive([harness.today[0]], reason: .manual)

    #expect(harness.coordinator.flushBlocking() == false)
    #expect(harness.coordinator.pendingItems == items)
    #expect(harness.coordinator.hasPendingWrites)
  }

  @Test func flushBlockingGivesUpAtItsTimeoutWhileTheStoreHangs() async throws {
    let harness = try Harness()
    await harness.store.holdAdds()
    let items = harness.coordinator.archive([harness.today[0]], reason: .manual)

    let start = ContinuousClock.now
    #expect(harness.coordinator.flushBlocking() == false)
    #expect(ContinuousClock.now - start < .seconds(3))  // flushTimeout (700 ms), not the store's hang
    #expect(harness.coordinator.pendingItems == items)

    await harness.store.releaseAdds()
    await harness.drain()
    #expect(await harness.store.stored[items[0].id] == items[0])
  }

  @Test func flushBlockingSendsAfterTheAddInFlight() async throws {
    let harness = try Harness(todayTabs: 2, blockingFlushIsBounded: false)
    await harness.store.holdAdds()
    let first = harness.coordinator.archive([harness.today[0]], reason: .manual)
    await eventually { await harness.store.addCalls.count == 1 }  // in flight, held by the store
    let second = harness.coordinator.archive([harness.today[1]], reason: .auto)
    let store = harness.store
    Task.detached {
      try? await Task.sleep(for: .milliseconds(100))
      await store.releaseAdds()
    }

    #expect(harness.coordinator.flushBlocking())
    // Once the main actor runs again, the writer may send `second` once more after these two.
    #expect(Array(await harness.store.calls.prefix(2)) == [.add(first.map(\.id)), .add((first + second).map(\.id))])
    #expect(Set(await harness.store.stored.values) == Set(first + second))

    await harness.drain()
    #expect(Set(await harness.store.stored.values) == Set(first + second))
  }

  @Test func flushBlockingDropsAFailingRemoveSoItCannotHoldBackAnAdd() async throws {
    let harness = try Harness(blockingFlushIsBounded: false)
    let item = try #require(harness.coordinator.archive([harness.today[0]], reason: .manual).first)
    await harness.drain()
    await harness.store.setFailsRemoves(true)
    _ = try harness.coordinator.restore(item, fallbackSpace: nil)
    harness.saveSidebar()
    await eventually { harness.sleeper.parkedDurations == [.seconds(1)] }
    let other = try #require(harness.coordinator.archive([harness.today[1]], reason: .manual).first)

    #expect(harness.coordinator.flushBlocking())
    #expect(await harness.store.stored[other.id] == other)
  }

  // MARK: - Entries without a row and the sidebar save (#1138)

  private func archiveLittleArkt(_ harness: Harness) -> ArchivedItem {
    harness.coordinator.archiveLittleArkt(url: Self.url, title: "Sign in", reason: .manual)
  }

  /// A Little Arkt page has no row, so no saved sidebar can lack it: its write may be slow, in flight or failing.
  @Test func aLittleArktEntryDoesNotHoldBackTheSidebarWhileTheStoreHangs() async throws {
    let harness = try Harness()
    await harness.store.holdAdds()
    let item = archiveLittleArkt(harness)
    #expect(!harness.coordinator.holdsBackSidebar, "not sent yet")

    #expect(!harness.coordinator.flushBlocking(), "fixture: timed out")
    #expect(harness.coordinator.pendingItems == [item])
    #expect(!harness.coordinator.holdsBackSidebar, "timed out")
    await eventually { await harness.store.addCalls.count == 1 }
    var canSave: Bool?
    Task { canSave = await harness.coordinator.flushPendingAdds() }
    await eventually { canSave != nil }
    #expect(canSave == true, "in flight, and no wait for it")
    #expect(harness.sleeper.parkedCount == 0, "no flush timeout was started")

    await harness.store.releaseAdds()
    await harness.drain()
    #expect(await harness.store.stored[item.id] == item)
  }

  /// The same entry fails: the sidebar can be saved, the quit still asks, and the save notice still comes.
  @Test func aFailingLittleArktEntryIsReportedWhileTheSidebarIsSaved() async throws {
    let harness = try Harness()
    var reported: [Bool] = []
    harness.coordinator.onFailingChange = { reported.append($0) }
    await harness.store.setFailsAdds(true)
    let item = archiveLittleArkt(harness)
    await eventually { harness.sleeper.parkedDurations == [.seconds(1)] }

    #expect(await harness.coordinator.flushPendingAdds())
    #expect(await harness.store.addCalls.count == 1, "a sidebar save does not try the entry again")
    #expect(harness.coordinator.hasFailedSave, "what the question before a quit reads")
    #expect(reported.isEmpty)

    harness.sleeper.resumeNext()                             // the writer's own retry
    await eventually { harness.coordinator.isFailing }
    #expect(reported == [true], "the save notice")
    #expect(await harness.coordinator.flushPendingAdds())

    #expect(await harness.coordinator.flush() == false)
    #expect(harness.coordinator.hasFailedSave)
    #expect(!harness.coordinator.holdsBackSidebar)
    #expect(harness.coordinator.pendingItems == [item])
  }

  /// #213 holds: a row that left the sidebar waits for its entry, also behind or in front of a Little Arkt entry.
  @Test(arguments: [true, false])
  func aRowsEntryHoldsBackTheSidebarNextToALittleArktEntry(rowFirst: Bool) async throws {
    let harness = try Harness()
    await harness.store.holdAdds()
    if !rowFirst { _ = archiveLittleArkt(harness) }
    harness.coordinator.archive([harness.today[0]], reason: .manual)
    if rowFirst { _ = archiveLittleArkt(harness) }

    #expect(harness.coordinator.holdsBackSidebar)
    #expect(!harness.coordinator.flushBlocking(), "fixture: timed out")
    #expect(harness.coordinator.holdsBackSidebar, "timed out")
    await eventually { await harness.store.addCalls.count >= 1 }
    #expect(harness.coordinator.holdsBackSidebar, "in flight")

    await harness.store.setFailsAdds(true)
    await harness.store.releaseAdds()
    #expect(await harness.coordinator.flushPendingAdds() == false, "failed")
    #expect(harness.coordinator.holdsBackSidebar)

    await harness.store.setFailsAdds(false)
    #expect(await harness.coordinator.flushPendingAdds())
    #expect(!harness.coordinator.holdsBackSidebar)
    #expect(await harness.store.stored[harness.today[0]] != nil)
  }

  /// Every row's entry landed, and only the removal of a restored entry hangs: its row is in the sidebar, so the save
  /// goes on. The worst case is a duplicate in the Archive.
  @Test func aHangingRemoveDoesNotHoldBackTheSidebarOnceTheAddsLanded() async throws {
    let harness = try Harness()
    let restored = try #require(harness.coordinator.archive([harness.today[0]], reason: .manual).first)
    await harness.drain()
    _ = try harness.coordinator.restore(restored, fallbackSpace: nil)
    await harness.store.holdAdds()
    await harness.store.holdRemoves()
    harness.coordinator.sidebarSaveStarted(1)
    harness.coordinator.archive([harness.today[1]], reason: .manual)       // while that save runs
    harness.coordinator.sidebarSaveSucceeded(1)                            // releases the remove, behind the add

    var canSave: Bool?
    Task { canSave = await harness.coordinator.flushPendingAdds() }
    await eventually { harness.sleeper.parkedDurations == [Self.flushTimeout] }
    await harness.store.releaseAdds()
    await eventually { await harness.store.removeCalls == [[restored.id]] }
    harness.sleeper.resume(Self.flushTimeout)
    await eventually { canSave != nil }

    #expect(canSave == true)
    #expect(await harness.store.stored[harness.today[1]] != nil)
    await harness.store.releaseRemoves()
    await harness.drain()
  }

  /// A Little Arkt page restored from the Archive is a row; archived again, it waits like any other.
  @Test func aRestoredLittleArktPageHoldsBackTheSidebarWhenItIsArchivedAgain() async throws {
    let harness = try Harness()
    let item = archiveLittleArkt(harness)
    await harness.drain()
    let row = try #require(try harness.coordinator.restore(item, fallbackSpace: nil)).nodeID
    harness.saveSidebar()
    await harness.drain()
    await harness.store.setFailsAdds(true)

    harness.coordinator.archive([row], reason: .manual)

    #expect(harness.coordinator.holdsBackSidebar)
    #expect(await harness.coordinator.flushPendingAdds() == false)
  }

  // MARK: - Restore

  @Test func restorePutsATabAtTheTopOfTodayThenRemovesItFromTheStore() async throws {
    let harness = try Harness(todayTabs: 2)
    let item = try #require(harness.coordinator.archive([harness.today[1]], reason: .manual).first)
    await harness.drain()

    let restored = try #require(try harness.coordinator.restore(item, fallbackSpace: nil))
    harness.saveSidebar()

    #expect(restored.nodeID == item.id)
    #expect(restored.space == harness.space)
    #expect(harness.source.children(of: .today(harness.space)) == [item.id, harness.today[0]])
    await eventually { await harness.store.removeCalls == [[item.id]] }
    #expect(await harness.store.stored[item.id] == nil)
  }

  /// Reopen Closed Tab (#110, BH-074): a row archived a moment ago comes back by its id, without a store read, and
  /// only once.
  @Test func aRecentArchiveIsRestoredByIDOnce() async throws {
    let harness = try Harness(todayTabs: 2)
    harness.coordinator.archive([harness.today[1]], reason: .manual)
    let restored = try #require(harness.coordinator.restoreRecent(harness.today[1], fallbackSpace: nil))
    #expect(restored.nodeID == harness.today[1])
    #expect(harness.source.children(of: .today(harness.space)) == [harness.today[1], harness.today[0]])
    #expect(harness.coordinator.restoreRecent(harness.today[1], fallbackSpace: nil) == nil)
    #expect(harness.coordinator.restoreRecent(UUID(), fallbackSpace: nil) == nil)
    await harness.drain()
  }

  /// Undo never moves tabs into another profile: with no Space of their own left, they stay archived (#1271).
  @Test func aReopenAfterItsSpaceWasDeletedKeepsTheProfile() async throws {
    let harness = try Harness(todayTabs: 1)
    let profile = try harness.source.mutate { try $0.addProfile(name: "Client") }
    let client = try harness.source.addSpace(title: "Client")
    #expect(harness.source.setProfile(client, to: profile))
    let tab = try harness.source.addTab(url: Self.url, title: "C", in: .today(client))
    harness.coordinator.archive([tab], reason: .manual)
    harness.coordinator.removeSpace(client)
    #expect(harness.coordinator.restoreRecent(tab, fallbackSpace: harness.space) == nil)
    let other = try harness.source.addSpace(title: "Client two")
    #expect(harness.source.setProfile(other, to: profile))
    #expect(harness.coordinator.restoreRecent(tab, fallbackSpace: harness.space) != nil)
    #expect(harness.source.children(of: .today(other)) == [tab])
    await harness.drain()
  }

  /// An item restored from the Archive window, or one the user cleared, is not brought back by a reopen.
  @Test func aRecentArchiveIsForgottenWhenRestoredElsewhereOrCleared() async throws {
    let harness = try Harness(todayTabs: 2)
    let items = harness.coordinator.archive(harness.today, reason: .manual)
    _ = try harness.coordinator.restore(items[0], fallbackSpace: nil)
    harness.coordinator.archive([harness.today[0]], reason: .manual)
    #expect(await harness.coordinator.clear())
    #expect(harness.coordinator.restoreRecent(harness.today[0], fallbackSpace: nil) == nil)
    #expect(harness.coordinator.restoreRecent(harness.today[1], fallbackSpace: nil) == nil)
    await harness.drain()
  }

  @Test func onlyTheLatestArchivesAreKeptForReopen() async throws {
    let harness = try Harness(todayTabs: 1)
    harness.coordinator.archive([harness.today[0]], reason: .manual)
    for index in 0..<ArchiveCoordinator.recentLimit {
      let id = try harness.source.addTab(url: Self.url, title: "N\(index)", in: .today(harness.space))
      harness.coordinator.archive([id], reason: .manual)
    }
    #expect(harness.coordinator.restoreRecent(harness.today[0], fallbackSpace: nil) == nil)
    await harness.drain()
  }

  /// #1072: an auto-archive pass is one call; its undo needs all of it, also before a window holds the rows.
  @Test func anArchiveOfManyRowsIsKeptWhole() async throws {
    let count = ArchiveCoordinator.recentLimit + 20
    let harness = try Harness(todayTabs: count)
    harness.coordinator.archive(harness.today, reason: .auto)
    for id in harness.today.reversed() {
      #expect(harness.coordinator.restoreRecent(id, fallbackSpace: nil) != nil)
    }
    #expect(Set(harness.source.children(of: .today(harness.space))) == Set(harness.today))
    await harness.drain()
  }

  /// #1072: rows archived one by one stay for as long as a window can bring them back, and no longer.
  @Test func rowsAWindowCanBringBackAreKeptBeyondTheLimit() async throws {
    let count = ArchiveCoordinator.recentLimit + 20
    let harness = try Harness(todayTabs: count + 1)
    let held = Set(harness.today.prefix(count))
    harness.coordinator.heldForReopen = { held }
    for id in harness.today.prefix(count) { harness.coordinator.archive([id], reason: .manual) }
    #expect(harness.coordinator.restoreRecent(harness.today[0], fallbackSpace: nil) != nil)

    harness.coordinator.heldForReopen = { [] }           // the window let them go
    #expect(harness.coordinator.archive([harness.today[count]], reason: .manual).count == 1)
    for index in 0..<count {
      let id = try harness.source.addTab(url: Self.url, title: "N\(index)", in: .today(harness.space))
      harness.coordinator.archive([id], reason: .manual)
    }
    #expect(harness.coordinator.restoreRecent(harness.today[1], fallbackSpace: nil) == nil, "bounded again")
    await harness.drain()
  }

  @Test func theLimitAppliesAgainAfterALargeUndo() async throws {
    let harness = try Harness(todayTabs: ArchiveCoordinator.recentLimit * 2)
    harness.coordinator.archive(harness.today, reason: .auto)
    for id in harness.today { _ = harness.coordinator.restoreRecent(id, fallbackSpace: nil) }
    for id in harness.today.prefix(ArchiveCoordinator.recentLimit + 1) {
      harness.coordinator.archive([id], reason: .manual)
    }
    #expect(harness.coordinator.restoreRecent(harness.today[0], fallbackSpace: nil) == nil)
    #expect(harness.coordinator.restoreRecent(harness.today[1], fallbackSpace: nil) != nil)
    await harness.drain()
  }

  /// The held rows are asked for now and then, not for every row of a large Clear.
  @Test func aLargeClearAsksForTheHeldRowsOnlyAFewTimes() async throws {
    let harness = try Harness(todayTabs: 500)
    var asked = 0
    harness.coordinator.heldForReopen = { asked += 1; return Set(harness.today) }
    for id in harness.today { harness.coordinator.archive([id], reason: .manual) }
    #expect(asked <= 5)
    #expect(harness.coordinator.restoreRecent(harness.today[0], fallbackSpace: nil) != nil)
    await harness.drain()
  }

  @Test func restoreWithoutASectionPutsAFolderAtTheEndOfPinned() async throws {  // BH-090
    let harness = try Harness()
    var other = SidebarModel.Sidebar()
    let otherSpace = other.addSpace(title: "Elsewhere")
    let folder = try other.addFolder(title: "F", in: .pinned(otherSpace))
    try other.addTab(url: Self.url, title: "Inside", in: .folder(folder))
    let snapshot = try #require(other.snapshot(of: folder))
    let item = ArchivedItem(reason: .manual, archivedAt: Self.now, source: .space(harness.space), snapshot: snapshot)

    let restored = try #require(try harness.coordinator.restore(item, fallbackSpace: nil))

    #expect(restored.location == .pinned(harness.space))
    #expect(harness.source.children(of: .pinned(harness.space)) == [harness.pinned, folder])
    #expect(harness.source.children(of: .folder(folder)).count == 1)
  }

  @Test func restoreWithAGoneSourceSpaceUsesTheFallback() throws {
    let harness = try Harness(todayTabs: 1)
    let item = try #require(harness.coordinator.archive([harness.today[0]], reason: .manual).first)
    var moved = item
    moved.source = .space(UUID())
    let second = try harness.source.addSpace(title: "Second")

    let restored = try #require(try harness.coordinator.restore(moved, fallbackSpace: second))

    #expect(restored.space == second)
    #expect(harness.source.children(of: .today(second)) == [item.id])
  }

  @Test func aFailingRemoveKeepsTheRestoreAndIsRetriedAfterABackoff() async throws {
    let harness = try Harness()
    let item = try #require(harness.coordinator.archive([harness.today[0]], reason: .manual).first)
    await harness.drain()
    await harness.store.setFailsRemoves(true)

    _ = try harness.coordinator.restore(item, fallbackSpace: nil)
    harness.saveSidebar()

    await eventually { harness.sleeper.parkedDurations == [.seconds(1)] }
    #expect(await harness.store.removeCalls.count == 1)
    #expect(harness.source.node(item.id) != nil)
    #expect(harness.coordinator.hasPendingWrites)

    await harness.store.setFailsRemoves(false)
    harness.sleeper.resume(.seconds(1))
    await harness.drain()
    #expect(await harness.store.removeCalls == [[item.id], [item.id]])
    #expect(await harness.store.stored[item.id] == nil)
  }

  /// Archived again while its remove is on its way and fails: the `.replace` add makes a retry pointless.
  @Test func aFailedRemoveSupersededByALaterArchiveIsDropped() async throws {
    let harness = try Harness()
    let item = try #require(harness.coordinator.archive([harness.today[0]], reason: .manual).first)
    await harness.drain()
    await harness.store.holdRemoves()
    await harness.store.setFailsRemoves(true)
    _ = try harness.coordinator.restore(item, fallbackSpace: nil)
    harness.saveSidebar()
    await eventually { await harness.store.removeCalls.count == 1 }
    harness.clock.now += 60
    let again = try #require(harness.coordinator.archive([item.id], reason: .manual).first)

    await harness.store.releaseRemoves()
    await harness.drain()

    #expect(await harness.store.calls.suffix(2) == [.remove([item.id]), .add([item.id])])
    #expect(harness.sleeper.parkedCount == 0)
    #expect(await harness.store.stored[item.id] == again)
  }

  @Test func restoreThenArchiveAgainKeepsTheNewEntry() async throws {
    let harness = try Harness()
    await harness.store.holdAdds()
    let first = try #require(harness.coordinator.archive([harness.today[0]], reason: .manual).first)
    await eventually { await harness.store.addCalls.count == 1 }

    _ = try harness.coordinator.restore(first, fallbackSpace: nil)
    harness.saveSidebar()
    harness.clock.now += 60
    let second = try #require(harness.coordinator.archive([first.id], reason: .manual).first)
    #expect(second != first)
    await harness.store.releaseAdds()
    await harness.drain()

    #expect(await harness.store.calls == [.add([first.id]), .add([first.id])], "the new add replaces the entry")
    #expect(await harness.store.stored[first.id] == second)
  }

  /// The post-write cleanup stops at the first non-add: an add queued behind a remove while the batch was in flight
  /// is not mistaken for a written one, even when it equals a written entry (same id, same clock).
  @Test func anEqualAddQueuedBehindARemoveDuringTheWriteIsStillSent() async throws {
    let harness = try Harness(todayTabs: 3)
    await harness.store.holdAdds()
    let first = try #require(harness.coordinator.archive([harness.today[0]], reason: .manual).first)
    let middle = try #require(harness.coordinator.archive([harness.today[1]], reason: .manual).first)
    harness.coordinator.archive([harness.today[2]], reason: .manual)
    await eventually { await harness.store.addCalls.count == 1 }
    #expect(await harness.store.addCalls.first?.ids == harness.today)

    _ = try harness.coordinator.restore(first, fallbackSpace: nil)
    harness.saveSidebar()
    let second = try #require(harness.coordinator.archive([first.id], reason: .manual).first)
    #expect(second == first)
    _ = try harness.coordinator.restore(middle, fallbackSpace: nil)
    harness.saveSidebar()
    await harness.store.releaseAdds()
    await harness.drain()

    #expect(await harness.store.calls == [
      .add(harness.today), .add([first.id]), .remove([middle.id]),
    ])
    #expect(await harness.store.stored[first.id] == second)
  }

  @Test func restoringTheSameItemTwiceIsANoOp() async throws {
    let harness = try Harness()
    let item = try #require(harness.coordinator.archive([harness.today[0]], reason: .manual).first)
    await harness.drain()
    _ = try harness.coordinator.restore(item, fallbackSpace: nil)
    harness.saveSidebar()
    let before = harness.source.sidebar

    #expect(try harness.coordinator.restore(item, fallbackSpace: nil) == nil)
    #expect(harness.source.sidebar == before)
    await harness.drain()
    #expect(await harness.store.removeCalls == [[item.id]])
  }

  @Test func restoringAnIdAlreadyInTheSidebarUsesFreshIds() async throws {
    let harness = try Harness()
    let item = try #require(harness.coordinator.archive([harness.today[0]], reason: .manual).first)
    await harness.drain()
    try harness.source.mutate { try $0.insert(item.snapshot, in: .today(harness.space)) }

    let restored = try #require(try harness.coordinator.restore(item, fallbackSpace: nil))

    harness.saveSidebar()
    #expect(restored.nodeID != item.id)
    #expect(harness.source.node(item.id) != nil)
    #expect(harness.source.node(restored.nodeID) != nil)
    await eventually { await harness.store.removeCalls == [[item.id]] }
  }

  @Test func restoreWithoutAnySpaceThrows() throws {
    let harness = try Harness(withSpace: false)
    var other = SidebarModel.Sidebar()
    let space = other.addSpace(title: "Gone")
    let tab = try other.addTab(url: Self.url, title: "T", in: .today(space))
    let snapshot = try #require(other.snapshot(of: tab))
    let item = ArchivedItem(reason: .auto, archivedAt: Self.now, source: .space(space), snapshot: snapshot)

    #expect(throws: ArchiveCoordinator.RestoreError.noSpaceForRestore) {
      try harness.coordinator.restore(item, fallbackSpace: nil)
    }
    #expect(harness.didChangeCount == 0)
  }

  @Test func restoringAPendingItemDropsItFromTheOutbox() async throws {
    let harness = try Harness()
    await harness.store.setFailsAdds(true)
    let item = try #require(harness.coordinator.archive([harness.today[0]], reason: .manual).first)
    await eventually { harness.sleeper.parkedDurations == [.seconds(1)] }

    _ = try harness.coordinator.restore(item, fallbackSpace: nil)
    harness.saveSidebar()

    #expect(harness.coordinator.pendingItems.isEmpty)
    await harness.store.setFailsAdds(false)
    harness.sleeper.resume(.seconds(1))
    await harness.drain()
    #expect(await harness.store.addCalls.count == 1)  // the unwritten entry is not sent any more
    #expect(await harness.store.removeCalls == [[item.id]])
  }

  /// #88: an entry whose add was never sent (queued behind a write in flight) cannot be in the store, so restoring it
  /// only drops it from the outbox.
  @Test func restoringAnUnsentPendingItemSendsNoRemove() async throws {
    let harness = try Harness(todayTabs: 2)
    await harness.store.holdAdds()
    let first = try #require(harness.coordinator.archive([harness.today[0]], reason: .manual).first)
    await eventually { await harness.store.addCalls.count == 1 }
    let second = try #require(harness.coordinator.archive([harness.today[1]], reason: .manual).first)
    #expect(harness.coordinator.pendingItems == [first, second])

    _ = try harness.coordinator.restore(second, fallbackSpace: nil)

    #expect(harness.coordinator.pendingItems == [first])
    #expect(harness.source.node(second.id) != nil)
    await harness.store.releaseAdds()
    await harness.drain()
    #expect(await harness.store.calls == [.add([first.id])])
    #expect(await harness.store.stored[second.id] == nil)
  }

  /// A remove dropped at a flush leaves the entry (here one from an earlier launch) in the store; a later unsent add
  /// of the same id that is restored still sends a remove, so that entry does not linger.
  @Test func restoreAfterADroppedRemoveStillRemoves() async throws {
    let harness = try Harness(todayTabs: 1)
    var other = SidebarModel.Sidebar()
    let otherSpace = other.addSpace(title: "Earlier")
    let tab = try other.addTab(url: Self.url, title: "Earlier", in: .today(otherSpace))
    let item = ArchivedItem(
      reason: .manual, archivedAt: Self.now.addingTimeInterval(-3600), source: .space(harness.space),
      section: .today, snapshot: try #require(other.snapshot(of: tab)))
    _ = try await harness.store.add([item], onConflict: .replace)
    await harness.store.setFailsRemoves(true)
    _ = try harness.coordinator.restore(item, fallbackSpace: nil)
    harness.saveSidebar()
    await eventually { harness.sleeper.parkedDurations == [.seconds(1)] }
    #expect(await harness.coordinator.flush())
    #expect(await harness.store.stored[item.id] != nil)
    await harness.store.setFailsRemoves(false)

    await harness.store.holdAdds()
    harness.coordinator.archive([harness.today[0]], reason: .manual)
    await eventually { await harness.store.addCalls.count == 2 }
    let again = try #require(harness.coordinator.archive([item.id], reason: .manual).first)
    _ = try harness.coordinator.restore(again, fallbackSpace: nil)
    harness.saveSidebar()
    await harness.store.releaseAdds()
    await harness.drain()

    #expect(await harness.store.calls.suffix(2) == [.add([harness.today[0]]), .remove([item.id])])
    #expect(await harness.store.stored[item.id] == nil)
  }

  /// #88, #1071: the Archive window refreshes on this: an archive, a restore, a landed write, a landed removal.
  @Test func pendingItemsChangeIsReported() async throws {
    let harness = try Harness(todayTabs: 2)
    var reports = 0
    harness.coordinator.onPendingItemsChange = { reports += 1 }
    await harness.store.holdAdds()

    let first = try #require(harness.coordinator.archive([harness.today[0]], reason: .manual).first)
    #expect(reports == 1)
    await eventually { await harness.store.addCalls.count == 1 }
    let second = try #require(harness.coordinator.archive([harness.today[1]], reason: .manual).first)
    #expect(reports == 2)
    _ = try harness.coordinator.restore(second, fallbackSpace: nil)
    #expect(reports == 3)

    await harness.store.releaseAdds()
    await harness.drain()
    #expect(reports == 4)
    #expect(harness.coordinator.pendingItems.isEmpty)

    _ = try harness.coordinator.restore(first, fallbackSpace: nil)  // in the store until the sidebar is saved
    #expect(reports == 5)
    harness.saveSidebar()
    await harness.drain()
    #expect(reports == 6)
  }

  @Test func restoreWaitsForTheWriteInFlightBeforeRemoving() async throws {
    let harness = try Harness()
    await harness.store.holdAdds()
    let item = try #require(harness.coordinator.archive([harness.today[0]], reason: .manual).first)
    await eventually { await harness.store.addCalls.count == 1 }

    _ = try harness.coordinator.restore(item, fallbackSpace: nil)
    harness.saveSidebar()
    for _ in 0..<100 { await Task.yield() }
    #expect(await harness.store.removeCalls.isEmpty)

    await harness.store.releaseAdds()
    await eventually { await harness.store.removeCalls == [[item.id]] }
    #expect(await harness.store.stored[item.id] == nil)  // no stale entry left behind
  }

  // MARK: - A restored item leaves the store after the sidebar save (#1071)

  /// A crash at any point before the save finds the entry in the store: the sidebar on disk does not have the item yet.
  @Test func aRestoredItemStaysInTheStoreUntilTheSidebarIsSaved() async throws {
    let harness = try Harness()
    let item = try #require(harness.coordinator.archive([harness.today[0]], reason: .manual).first)
    await harness.drain()
    harness.saveSidebar()

    _ = try harness.coordinator.restore(item, fallbackSpace: nil)
    for _ in 0..<100 { await Task.yield() }
    #expect(await harness.store.stored[item.id] == item, "nothing on disk has the item but the store")
    #expect(harness.coordinator.isRestored(item.id), "the Archive window leaves it out")
    #expect(!harness.coordinator.hasPendingWrites, "the autosaver holds the quit open, not the outbox")

    harness.saveSidebar()
    await harness.drain()
    #expect(await harness.store.stored[item.id] == nil)
    #expect(await harness.store.removeCalls == [[item.id]])
    #expect(harness.coordinator.isRestored(item.id))
  }

  /// #1079: every save names the restored item until its remove has landed.
  @Test func aRestoredItemIsNamedUntilItsRemoveLands() async throws {
    let harness = try Harness()
    let id = harness.today[0]
    let item = try #require(harness.coordinator.archive([id], reason: .manual).first)
    await harness.drain()
    #expect(harness.coordinator.restoredInStore.isEmpty)
    _ = try harness.coordinator.restore(item, fallbackSpace: nil)
    #expect(harness.coordinator.restoredInStore == [id])
    harness.saveSidebar(succeeds: false)
    #expect(harness.coordinator.restoredInStore == [id])
    harness.saveSidebar()
    #expect(harness.coordinator.restoredInStore == [id], "the remove is only queued")
    await harness.drain()
    #expect(harness.coordinator.restoredInStore.isEmpty)
  }

  /// An item archived again is never named as restored, also when the save had it and its remove still waits.
  @Test(arguments: [false, true])
  func anItemArchivedAgainIsNotNamedAsRestored(savedBefore: Bool) async throws {
    let harness = try Harness()
    let id = harness.today[0]
    let item = try #require(harness.coordinator.archive([id], reason: .manual).first)
    await harness.drain()
    _ = try harness.coordinator.restore(item, fallbackSpace: nil)
    if savedBefore { harness.saveSidebar() }
    #expect(harness.coordinator.restoredInStore == [id])
    harness.coordinator.archive([id], reason: .manual)
    #expect(harness.coordinator.restoredInStore.isEmpty)
    await harness.drain()
    #expect(harness.coordinator.restoredInStore.isEmpty)
  }

  @Test func aFailingSidebarSaveKeepsTheRestoredItemInTheStore() async throws {
    let harness = try Harness()
    let item = try #require(harness.coordinator.archive([harness.today[0]], reason: .manual).first)
    await harness.drain()
    _ = try harness.coordinator.restore(item, fallbackSpace: nil)

    for _ in 0..<3 { harness.saveSidebar(succeeds: false) }
    #expect(await harness.coordinator.flush(), "the quit flush does not wait for it")
    #expect(await harness.store.stored[item.id] == item)

    harness.saveSidebar()                                  // a later save has the item too
    await harness.drain()
    #expect(await harness.store.removeCalls == [[item.id]])
  }

  /// A save that was already on its way does not have the item.
  @Test func aSaveThatStartedBeforeTheRestoreDoesNotCount() async throws {
    let harness = try Harness()
    let item = try #require(harness.coordinator.archive([harness.today[0]], reason: .manual).first)
    await harness.drain()
    harness.coordinator.sidebarSaveStarted(1)
    _ = try harness.coordinator.restore(item, fallbackSpace: nil)
    harness.coordinator.sidebarSaveSucceeded(1)
    #expect(await harness.coordinator.flush())
    #expect(await harness.store.stored[item.id] == item)

    harness.coordinator.sidebarSaveStarted(2)
    harness.coordinator.sidebarSaveSucceeded(2)
    await harness.drain()
    #expect(await harness.store.stored[item.id] == nil)
  }

  /// Restored, archived again and restored once more, with no save in between and the entry from an earlier launch.
  @Test func quickRestoresAndArchivesEndRight() async throws {
    let harness = try Harness(todayTabs: 1)
    let first = try #require(harness.coordinator.archive([harness.today[0]], reason: .manual).first)
    await harness.drain()
    let relaunched = ArchiveCoordinator(source: harness.source, store: harness.store, now: { harness.clock.now })
    _ = try relaunched.restore(first, fallbackSpace: nil)
    harness.clock.now += 60
    let second = try #require(relaunched.archive([first.id], reason: .manual).first)
    relaunched.sidebarSaveStarted(1)
    relaunched.sidebarSaveSucceeded(1)
    await eventually { !relaunched.hasPendingWrites }
    #expect(await harness.store.stored[first.id] == second, "the new entry is not removed for the first restore")

    // Again, with the last archive still unsent when it is restored: the entry before it is in the store.
    _ = try relaunched.restore(second, fallbackSpace: nil)
    let third = try #require(relaunched.archive([first.id], reason: .manual).first)
    _ = try relaunched.restore(third, fallbackSpace: nil)
    for _ in 0..<100 { await Task.yield() }
    #expect(await harness.store.stored[first.id] != nil, "not before the save")
    relaunched.sidebarSaveStarted(2)
    relaunched.sidebarSaveSucceeded(2)
    await eventually { !relaunched.hasPendingWrites }
    #expect(harness.source.node(first.id) != nil)
    #expect(await harness.store.stored[first.id] == nil, "one place only")
  }

  /// The same within one turn, so the second archive is never sent: the entry from the earlier launch still goes.
  @Test func anEntryFromAnEarlierLaunchGoesAfterAQuickSecondRestore() async throws {
    let harness = try Harness(todayTabs: 1)
    let stored = try #require(harness.coordinator.archive([harness.today[0]], reason: .manual).first)
    await harness.drain()
    let relaunched = ArchiveCoordinator(source: harness.source, store: harness.store, now: { harness.clock.now })

    _ = try relaunched.restore(stored, fallbackSpace: nil)
    let again = try #require(relaunched.archive([stored.id], reason: .manual).first)
    _ = try relaunched.restore(again, fallbackSpace: nil)
    relaunched.sidebarSaveStarted(1)
    relaunched.sidebarSaveSucceeded(1)
    await eventually { !relaunched.hasPendingWrites }

    #expect(harness.source.node(stored.id) != nil)
    #expect(await harness.store.stored[stored.id] == nil)
  }

  /// Archived again while the removal of both waits, and restored once more while the other one's is on its way: that
  /// removal left the entry from the earlier launch out, so it needs one of its own.
  @Test func anEntryARemovalLeftOutGoesAfterItsNextRestore() async throws {
    let harness = try Harness(todayTabs: 3)
    let stored = harness.coordinator.archive([harness.today[0], harness.today[1]], reason: .manual)
    await harness.drain()
    let relaunched = ArchiveCoordinator(source: harness.source, store: harness.store, now: { harness.clock.now })
    await harness.store.holdAdds()
    relaunched.archive([harness.today[2]], reason: .manual)
    await eventually { await harness.store.addCalls.count == 2 }
    for item in stored { _ = try relaunched.restore(item, fallbackSpace: nil) }
    relaunched.sidebarSaveStarted(1)
    relaunched.sidebarSaveSucceeded(1)
    let again = try #require(relaunched.archive([stored[0].id], reason: .manual).first)
    await harness.store.holdRemoves()
    await harness.store.releaseAdds()
    await eventually { await harness.store.removeCalls == [[stored[1].id]] }

    _ = try relaunched.restore(again, fallbackSpace: nil)
    relaunched.sidebarSaveStarted(2)
    relaunched.sidebarSaveSucceeded(2)
    await harness.store.releaseRemoves()
    await eventually { !relaunched.hasPendingWrites }

    #expect(harness.source.node(stored[0].id) != nil)
    #expect(Array(await harness.store.stored.keys) == [harness.today[2]])
  }

  /// The quit without a main actor (SIGTERM): archive, sidebar, then what the sidebar save released.
  @Test func theBlockingQuitFlushRemovesARestoredItemAfterTheSave() async throws {
    let harness = try Harness(blockingFlushIsBounded: false)
    let item = try #require(harness.coordinator.archive([harness.today[0]], reason: .manual).first)
    await harness.drain()
    _ = try harness.coordinator.restore(item, fallbackSpace: nil)

    #expect(harness.coordinator.flushBlocking())
    #expect(await harness.store.stored[item.id] == item)
    harness.saveSidebar()
    #expect(harness.coordinator.flushRemovalsBlocking())
    #expect(await harness.store.stored[item.id] == nil)
  }

  /// Restored, saved, then archived again while the removal is still on its way: the quit saves a sidebar without the
  /// item, so nothing may take the entry out of the store after that, not even for a moment.
  @Test func theBlockingQuitNeverRemovesAnEntryArchivedAgain() async throws {
    let harness = try Harness(blockingFlushIsBounded: false)
    let item = try #require(harness.coordinator.archive([harness.today[0]], reason: .manual).first)
    await harness.drain()
    _ = try harness.coordinator.restore(item, fallbackSpace: nil)
    harness.saveSidebar()                                  // queues the removal; the writer has not run yet
    let again = try #require(harness.coordinator.archive([item.id], reason: .manual).first)

    #expect(harness.coordinator.flushBlocking())
    harness.saveSidebar()
    #expect(harness.coordinator.flushRemovalsBlocking())

    #expect(await harness.store.removeCalls == [])
    await harness.drain()                                  // a cancelled quit: the writer goes on
    #expect(await harness.store.removeCalls == [])
    #expect(await harness.store.stored[item.id] == again)
  }

  /// The last step of that quit sends removals only: the adds are in the store already.
  @Test func theLastStepOfTheBlockingQuitSendsNoAdds() async throws {
    let harness = try Harness(blockingFlushIsBounded: false)
    let item = try #require(harness.coordinator.archive([harness.today[0]], reason: .manual).first)
    await harness.drain()
    _ = try harness.coordinator.restore(item, fallbackSpace: nil)
    harness.saveSidebar()
    let other = try #require(harness.coordinator.archive([harness.today[1]], reason: .manual).first)

    #expect(harness.coordinator.flushRemovalsBlocking())
    await harness.drain()                                  // the writer sends its own: the removal again, then the add
    #expect(await harness.store.calls.dropFirst() == [.remove([item.id]), .remove([item.id]), .add([other.id])])
    #expect(await harness.store.stored[other.id] == other, "still queued, not dropped")
  }

  // MARK: - Clear Archive

  /// Restored while the clear waits for a write: that sidebar save comes first too.
  @Test func aClearWaitsForAnItemRestoredMeanwhile() async throws {
    let harness = try Harness()
    let item = try #require(harness.coordinator.archive([harness.today[0]], reason: .manual).first)
    await harness.drain()
    var saves = 0
    harness.coordinator.saveSidebar = { [unowned harness] in saves += 1; return harness.saveSidebar() }
    await harness.store.holdAdds()
    harness.coordinator.archive([harness.today[1]], reason: .manual)
    await eventually { await harness.store.addCalls.count == 2 }
    let clearing = Task { await harness.coordinator.clear() }
    await eventually { harness.sleeper.parkedCount == 1 }  // its flush waits for the add
    _ = try harness.coordinator.restore(item, fallbackSpace: nil)
    await harness.store.releaseAdds()

    #expect(await clearing.value)
    #expect(saves == 1, "the sidebar has the item before the store lets go of it")
    #expect(await harness.store.stored.isEmpty)
  }

  /// Restored while the clear's sidebar save runs: that save does not have the item, so the clear saves once more.
  @Test func aClearSavesAgainForAnItemRestoredDuringItsSave() async throws {
    let harness = try Harness()
    let items = harness.coordinator.archive(harness.today, reason: .manual)
    await harness.drain()
    _ = try harness.coordinator.restore(items[0], fallbackSpace: nil)
    var saves = 0
    harness.coordinator.saveSidebar = { [unowned harness] in
      saves += 1
      harness.coordinator.sidebarSaveStarted(saves)
      if saves == 1 { _ = try? harness.coordinator.restore(items[1], fallbackSpace: nil) }
      harness.coordinator.sidebarSaveSucceeded(saves)
      return true
    }

    #expect(await harness.coordinator.clear())
    #expect(saves == 2)
    #expect(await harness.store.stored.isEmpty)
  }

  /// A restored entry whose remove failed and was dropped is off the counts while the store has it; a clear empties the
  /// store, so nothing is off them after that.
  @Test func theCountsAreRightAfterAClear() async throws {
    let harness = try Harness()
    let model = ArchiveListModel(source: harness.source, store: harness.store, coordinator: harness.coordinator)
    let item = try #require(harness.coordinator.archive([harness.today[0]], reason: .manual).first)
    await harness.drain()
    await harness.store.setFailsRemoves(true)
    _ = try harness.coordinator.restore(item, fallbackSpace: nil)
    harness.saveSidebar()
    #expect(await harness.coordinator.flush())
    #expect(await harness.store.stored[item.id] != nil, "fixture: the remove was dropped")
    #expect(await model.loadPage().total == 0)

    await harness.store.setFailsRemoves(false)
    #expect(await model.clearArchive())
    harness.coordinator.archive([harness.today[1]], reason: .manual)
    await harness.drain()

    let page = await model.loadPage()
    #expect(page.rows.map(\.id) == [harness.today[1]])
    #expect(page.total == 1)
    #expect(page.matching == 1)
  }

  /// Archived while the store is being emptied: that entry lands after the clear and stays.
  @Test func anItemArchivedDuringAClearStays() async throws {
    let harness = try Harness()
    harness.coordinator.archive([harness.today[0]], reason: .manual)
    await harness.drain()
    await harness.store.holdRemoves()
    let clearing = Task { await harness.coordinator.clear() }
    await eventually { await harness.store.calls.last == .removeAll }
    let late = try #require(harness.coordinator.archive([harness.today[1]], reason: .manual).first)
    for _ in 0..<100 { await Task.yield() }
    #expect(await harness.store.addCalls.count == 1, "it waits for the clear")
    await harness.store.releaseRemoves()

    #expect(await clearing.value)
    await harness.drain()
    #expect(Array(await harness.store.stored.keys) == [late.id])
    #expect(harness.coordinator.restoreRecent(harness.today[0], fallbackSpace: nil) == nil)
    #expect(harness.coordinator.restoreRecent(late.id, fallbackSpace: nil) != nil)
    harness.saveSidebar()
    await harness.drain()
  }

  /// A page closed in a Little Arkt window before a Clear does not come back through a reopen; one closed during the
  /// Clear is still in the archive and does.
  @Test func aClearedLittleArktPageDoesNotComeBack() async throws {
    let harness = try Harness(todayTabs: 0)
    let cleared = harness.coordinator.archiveLittleArkt(url: Self.url, title: "Cleared", reason: .manual)
    await harness.drain()
    await harness.store.holdRemoves()
    let clearing = Task { await harness.coordinator.clear() }
    await eventually { await harness.store.calls.last == .removeAll }
    let late = harness.coordinator.archiveLittleArkt(url: Self.url, title: "Late", reason: .manual)
    await harness.store.releaseRemoves()

    #expect(await clearing.value)
    await harness.drain()
    #expect(!harness.coordinator.takeBackLittleArkt(cleared.id))
    #expect(harness.coordinator.takeBackLittleArkt(late.id))
    await harness.drain()
  }

  // MARK: - Auto-archive (E5d)

  /// Ids of an auto-archive sidebar: Today tabs, pinned tabs, a Favorite and a foldered tab, all in Space "Work"
  /// of `profile` unless noted.
  private struct AutoArchiveIDs {
    var space: UUID
    var today: [UUID]
    var pinned: [UUID]
    var favorite: UUID
    var foldered: UUID
  }

  /// One Space with Today tabs idle `idleHours` (top first), pinned tabs idle `pinnedIdleHours`, a Favorite and a
  /// Today folder holding one tab, both idle 400 h. Idle means `lastActiveAt = now - hours`.
  private static func sidebarWithTodayTabs(
    idleHours: [Double], pinnedIdleHours: [Double] = [], profile: String = "default", now: Date
  ) throws -> (ModelSidebarSource, AutoArchiveIDs) {
    let source = ModelSidebarSource(now: { now })
    let ago = { (hours: Double) in now.addingTimeInterval(-hours * 3600) }
    let ids = try source.mutate { sidebar -> AutoArchiveIDs in
      let space = sidebar.addSpace(title: "Work", profile: profile)
      let old = ago(400)
      let today = try idleHours.map {
        try sidebar.addTab(url: url, title: "T", lastActiveAt: ago($0), in: .today(space), createdAt: old)
      }
      let pinned = try pinnedIdleHours.map {
        try sidebar.addTab(url: url, title: "P", lastActiveAt: ago($0), in: .pinned(space), createdAt: old)
      }
      let favorite = try sidebar.addTab(
        url: url, title: "F", lastActiveAt: old, in: .favorites(profile: profile), createdAt: old)
      let folder = try sidebar.addFolder(title: "Folder", in: .today(space), createdAt: old)
      let foldered = try sidebar.addTab(url: url, title: "In", lastActiveAt: old, in: .folder(folder), createdAt: old)
      return AutoArchiveIDs(space: space, today: today, pinned: pinned, favorite: favorite, foldered: foldered)
    }
    return (source, ids)
  }

  @Test func autoArchiveUsesPolicyClampAndExemptions() async throws {  // BH-080, BH-084, BH-054, BH-048
    let now = Self.now
    let (source, ids) = try Self.sidebarWithTodayTabs(idleHours: [13, 2, 40], pinnedIdleHours: [400], now: now)
    let store = FakeArchiveStore()
    let coordinator = ArchiveCoordinator(source: source, store: store, now: { now })

    let archived = coordinator.runAutoArchive(
      startedAt: now.addingTimeInterval(-100 * 3600), settings: ArchiveSettings(), exempt: [ids.today[2]])

    #expect(archived.map(\.id) == [ids.today[0]])  // 13 h idle; 2 h too fresh; 40 h exempt; pinned never
    #expect(archived.allSatisfy { $0.reason == .auto })
    #expect(archived.allSatisfy { $0.archivedAt == now })
    let sidebar = source.sidebar
    #expect(sidebar.children(of: .today(ids.space)).prefix(2) == [ids.today[1], ids.today[2]])
    for kept in ids.pinned + [ids.favorite, ids.foldered] { #expect(sidebar.nodes[kept] != nil) }
    let drained = coordinator
    await eventually { !drained.hasPendingWrites }
    #expect(await store.addCalls == [.init(ids: [ids.today[0]], policy: .replace)])
  }

  @Test func startedAtClampProtectsFreshImports() throws {  // plan decision 7
    let now = Self.now
    let (source, ids) = try Self.sidebarWithTodayTabs(idleHours: [400, 400], now: now)
    let coordinator = ArchiveCoordinator(source: source, store: FakeArchiveStore(), now: { now })

    let archived = coordinator.runAutoArchive(
      startedAt: now.addingTimeInterval(-3600), settings: ArchiveSettings(), exempt: [])

    #expect(archived.isEmpty)
    #expect(source.sidebar.children(of: .today(ids.space)).prefix(2) == ids.today[...])
    #expect(!coordinator.hasPendingWrites)
  }

  @Test func perProfileThreshold() throws {  // BH-083, BH-179
    let now = Self.now
    let (source, defaultIDs) = try Self.sidebarWithTodayTabs(idleHours: [2], now: now)
    let workTab = try source.mutate { sidebar -> UUID in
      let work = sidebar.addSpace(title: "Other", profile: "work")
      return try sidebar.addTab(
        url: Self.url, title: "W", lastActiveAt: now.addingTimeInterval(-2 * 3600), in: .today(work),
        createdAt: now.addingTimeInterval(-2 * 3600))
    }
    var settings = ArchiveSettings()
    settings.setTabThreshold(.oneHour, forProfile: "work", scope: .thisProfile, knownProfiles: [])
    let coordinator = ArchiveCoordinator(source: source, store: FakeArchiveStore(), now: { now })

    let archived = coordinator.runAutoArchive(startedAt: .distantPast, settings: settings, exempt: [])

    #expect(archived.map(\.id) == [workTab])  // the default profile keeps 12 h
    #expect(source.sidebar.nodes[defaultIDs.today[0]] != nil)
  }

  @Test func neverThresholdArchivesNothing() throws {  // BH-081
    let now = Self.now
    let (source, _) = try Self.sidebarWithTodayTabs(idleHours: [400], now: now)
    var settings = ArchiveSettings()
    settings.setTabThreshold(.never, forProfile: "default", scope: .thisProfile, knownProfiles: [])
    let coordinator = ArchiveCoordinator(source: source, store: FakeArchiveStore(), now: { now })

    #expect(coordinator.runAutoArchive(startedAt: .distantPast, settings: settings, exempt: []).isEmpty)
  }

  // MARK: - Little Arkt (#355)

  @Test func aLittleArktPageIsArchivedUnderTheLittleArktSourceWithoutTouchingTheSidebar() async throws {  // BH-138
    let harness = try Harness(todayTabs: 1)
    let page = URL(string: "https://little.example/page")!

    let item = harness.coordinator.archiveLittleArkt(url: page, title: "Little", reason: .manual)

    #expect(item.source == .littleArc)
    #expect(item.section == nil)
    #expect(item.reason == .manual)
    #expect(item.url == page)
    #expect(item.title == "Little")
    #expect(item.archivedAt == Self.now)
    #expect(harness.source.sidebar.nodes[item.id] == nil, "a Little Arkt page has no row")
    #expect(harness.source.children(of: .today(harness.space)) == harness.today)
    #expect(harness.changes.isEmpty)
    #expect(harness.coordinator.pendingItems == [item])
    await harness.drain()
    #expect(await harness.store.addCalls == [.init(ids: [item.id], policy: .replace)])
  }

  /// #1070: a quit writes the entry while the main thread waits, then the user stays. A writer sends the add once more
  /// first; the entry leaves the store all the same.
  @Test func anEntryTakenBackAfterABlockingFlushLeavesTheStore() async throws {
    let harness = try Harness(todayTabs: 1, blockingFlushIsBounded: false)
    let item = harness.coordinator.archiveLittleArkt(url: Self.url, title: "Little", reason: .manual)
    #expect(harness.coordinator.flushBlocking())
    #expect(await harness.store.stored[item.id] != nil)

    #expect(harness.coordinator.takeBackLittleArkt(item.id))
    await harness.drain()

    #expect(await harness.store.stored[item.id] == nil)
    #expect(!harness.coordinator.hasPendingWrites)
  }

  /// #1070 with #1069: the quit's entries could not be written and the user stays. Once the last one is taken back,
  /// neither the notice nor the question before the next quit is left over, also when a write still fails after that.
  @Test func aCancelledQuitLeavesNoFailedSaveBehind() async throws {
    let harness = try Harness(todayTabs: 0)
    var reports: [Bool] = []
    harness.coordinator.onFailingChange = { reports.append($0) }
    await harness.store.setFailsAdds(true)
    let items = ["A", "B"].map {
      harness.coordinator.archiveLittleArkt(url: Self.url, title: $0, reason: .manual)
    }
    #expect(!harness.coordinator.flushBlocking())
    #expect(await harness.coordinator.flush() == false)
    #expect(await harness.coordinator.flush() == false)
    #expect(reports == [true])

    #expect(harness.coordinator.takeBackLittleArkt(items[0].id))
    #expect(harness.coordinator.hasFailedSave, "the other entry still waits")
    #expect(harness.coordinator.takeBackLittleArkt(items[1].id))
    #expect(reports == [true, false])
    #expect(!harness.coordinator.hasFailedSave)
    #expect(harness.coordinator.pendingItems.isEmpty)

    await harness.store.setFailsRemoves(true)
    _ = await harness.coordinator.flush()
    #expect(!harness.coordinator.hasFailedSave)
    #expect(reports == [true, false])
    #expect(await harness.store.stored.isEmpty)
  }

  /// A closed Little Arkt page has no row, so only its entry can tell that it is not saved (#1069).
  @Test func aLittleArktEntryThatCannotBeWrittenIsReportedUntilTheStoreRecovers() async throws {
    let harness = try Harness(todayTabs: 0)
    var reports: [Bool] = []
    harness.coordinator.onFailingChange = { reports.append($0) }
    await harness.store.setFailsAdds(true)
    let item = harness.coordinator.archiveLittleArkt(url: Self.url, title: "Little", reason: .manual)
    await eventually { harness.sleeper.parkedCount == 1 }
    #expect(harness.coordinator.hasFailedSave)
    #expect(reports.isEmpty, "one failure says nothing")

    harness.sleeper.resumeNext()
    await eventually { harness.coordinator.isFailing }
    #expect(reports == [true])
    #expect(await harness.coordinator.flush() == false)
    #expect(harness.coordinator.hasFailedSave)

    await harness.store.setFailsAdds(false)
    #expect(await harness.coordinator.flush())
    #expect(reports == [true, false])
    #expect(!harness.coordinator.hasFailedSave)
    #expect(await harness.store.stored[item.id] == item)
  }

  /// The store answered in between, so the entry's one failure is the first in a row.
  @Test func aRemoveThatLandsStartsTheCountAgain() async throws {
    let harness = try Harness(todayTabs: 0)
    var reports: [Bool] = []
    harness.coordinator.onFailingChange = { reports.append($0) }
    let first = harness.coordinator.archiveLittleArkt(url: Self.url, title: "A", reason: .manual)
    await harness.drain()
    await harness.store.setFailsRemoves(true)
    await harness.store.holdRemoves()
    #expect(harness.coordinator.takeBackLittleArkt(first.id))
    await eventually { await harness.store.removeCalls.count == 1 }
    harness.coordinator.archiveLittleArkt(url: Self.url, title: "B", reason: .manual)   // behind the remove
    await harness.store.releaseRemoves()
    await eventually { harness.sleeper.parkedCount == 1 }
    #expect(harness.coordinator.hasFailedSave)

    await harness.store.setFailsRemoves(false)
    await harness.store.setFailsAdds(true)
    harness.sleeper.resumeNext()
    await eventually { await harness.store.addCalls.count == 2 }
    await eventually { harness.sleeper.parkedCount == 1 }
    #expect(harness.coordinator.hasFailedSave)
    #expect(reports.isEmpty)
  }

  /// Reopened instead: nothing is left to save, though the store still fails.
  @Test func takingBackAnEntryThatCannotBeWrittenEndsTheReport() async throws {
    let harness = try Harness(todayTabs: 0)
    var reports: [Bool] = []
    harness.coordinator.onFailingChange = { reports.append($0) }
    await harness.store.setFailsAdds(true)
    await harness.store.setFailsRemoves(true)
    let item = harness.coordinator.archiveLittleArkt(url: Self.url, title: "Little", reason: .manual)
    #expect(await harness.coordinator.flush() == false)
    #expect(await harness.coordinator.flush() == false)
    #expect(reports == [true])

    #expect(harness.coordinator.takeBackLittleArkt(item.id))
    #expect(reports == [true, false])
    _ = await harness.coordinator.flush()
    #expect(reports == [true, false], "a remove that fails loses nothing")
  }

  @Test func takingBackALittleArktEntryRemovesItFromTheStoreAndInsertsNoRow() async throws {
    let harness = try Harness(todayTabs: 1)
    let item = harness.coordinator.archiveLittleArkt(url: Self.url, title: "Little", reason: .auto)
    await harness.drain()

    #expect(harness.coordinator.takeBackLittleArkt(item.id))

    #expect(harness.source.sidebar.nodes[item.id] == nil)
    #expect(harness.source.children(of: .today(harness.space)) == harness.today)
    await harness.drain()
    #expect(await harness.store.removeCalls == [[item.id]])
    #expect(await harness.store.stored[item.id] == nil)
    #expect(!harness.coordinator.takeBackLittleArkt(item.id), "a second take-back does nothing")
    #expect(!harness.coordinator.takeBackLittleArkt(UUID()))
  }

  @Test func aLittleArktEntryIsTakenBackAfterManyOtherArchives() async throws {
    let harness = try Harness(todayTabs: ArchiveCoordinator.recentLimit + 5)
    let item = harness.coordinator.archiveLittleArkt(url: Self.url, title: "Little", reason: .manual)
    for id in harness.today { harness.coordinator.archive([id], reason: .manual) }   // past the reopen limit
    await harness.drain()

    #expect(harness.coordinator.takeBackLittleArkt(item.id))

    await harness.drain()
    #expect(await harness.store.removeCalls == [[item.id]])
    #expect(harness.source.sidebar.nodes[item.id] == nil)
  }

  @Test func aLittleArktEntryRestoredFromTheArchiveIsNotTakenBack() async throws {
    let harness = try Harness(todayTabs: 0)
    let item = harness.coordinator.archiveLittleArkt(url: Self.url, title: "Little", reason: .manual)
    await harness.drain()
    _ = try #require(try harness.coordinator.restore(item, fallbackSpace: harness.space))
    harness.saveSidebar()
    #expect(harness.source.children(of: .today(harness.space)) == [item.id], "the page is a Today row now")
    await harness.drain()
    #expect(await harness.store.removeCalls == [[item.id]])

    #expect(!harness.coordinator.takeBackLittleArkt(item.id), "no reopen of a page that is already a row")

    harness.coordinator.archive([item.id], reason: .manual)          // the row closed again: a Today entry
    #expect(!harness.coordinator.takeBackLittleArkt(item.id), "a Today entry is never taken back as a window")
    await harness.drain()
    #expect(await harness.store.removeCalls == [[item.id]])
  }

  @Test func takingBackAnUnsentLittleArktEntryOnlyDropsItFromTheOutbox() async throws {
    let harness = try Harness(todayTabs: 0)
    await harness.store.holdAdds()
    let first = harness.coordinator.archiveLittleArkt(url: Self.url, title: "A", reason: .manual)
    await eventually { await harness.store.addCalls.count == 1 }          // in flight
    let second = harness.coordinator.archiveLittleArkt(url: Self.url, title: "B", reason: .manual)  // queued

    #expect(harness.coordinator.takeBackLittleArkt(second.id))

    #expect(harness.coordinator.pendingItems == [first])
    await harness.store.releaseAdds()
    await harness.drain()
    #expect(await harness.store.removeCalls.isEmpty)
    #expect(await harness.store.addCalls.map(\.ids) == [[first.id]])
  }
}

// MARK: - Helpers

/// Yields until `condition` holds; records an issue if it never does.
@MainActor
private func eventually(
  _ condition: @MainActor () async -> Bool, sourceLocation: SourceLocation = #_sourceLocation
) async {
  for _ in 0..<20_000 {
    if await condition() { return }
    await Task.yield()
  }
  Issue.record("condition never became true", sourceLocation: sourceLocation)
}
