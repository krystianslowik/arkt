import Archive
import Foundation
import SidebarModel
import Synchronization

/// Archives and restores sidebar items (decision 11: the model first, then an outbox to the archive store).
///
/// `archive` removes the nodes from the sidebar synchronously, so the user action never waits on disk, and queues an
/// add of the entries; `restore` inserts into the model first, and the entry is removed once the sidebar is saved with
/// the item (`sidebarSaveSucceeded`, #1071): a crash in between leaves it in both places, never in neither. The outbox
/// is a FIFO of store operations drained by a single writer, one at a time, so a restore followed by a re-archive of the
/// same id always reaches the store as add, remove, add and the new entry survives. Consecutive adds go as one
/// `.replace` batch, right away (not debounced).
///
/// On failure the operation stays at the head of the outbox and the writer retries after `retryDelays` (the last one
/// repeats), so an archived item never vanishes because the store was unavailable. A failed remove is retried the
/// same way, except for ids a later queued add of the same id supersedes: that `.replace` add overwrites the entry
/// anyway, so those ids are dropped and the add goes next instead of waiting behind a retry. Outside a flush, a remove
/// that keeps failing therefore holds back every add queued behind it (FIFO) until it succeeds.
///
/// Restoring an entry whose add was never sent (queued behind a write in flight or a retrying remove) only drops it
/// from the outbox: no store call can have written it. When an add holding the id was sent (in flight, failed or
/// written) or a remove of the id failed, the entry may be in the store and is removed as usual.
/// `onPendingItemsChange` reports every change of `pendingItems`, so the Archive window can list them (#88).
///
/// `flush()` is for termination: it stops a retry wait, waits for a write in flight, then sends the outbox in order
/// until it is empty or an add fails, bounded by `flushTimeout`. A remove that fails during the flush is dropped (a
/// harmless duplicate in the archive), so it cannot hold back an add queued behind it at quit. `flushBlocking()` sends
/// the same outbox for a quit whose main thread never runs again (SIGTERM, #298).
///
/// Every store call runs off the main actor and starts only after the previous one returned, so the store sees the
/// operations in outbox order, also when `flushBlocking` sends while a write is in flight.
///
/// Crash and quit durability (#213): `archive` and `removeSpace` enqueue their entries into the outbox before
/// `source.onDidChange` fires, and `flushPendingAdds()` gates `SidebarAutosaver.beforeSave` so the on-disk sidebar
/// never gets ahead of the archive store. If the process dies before the archive write lands, the items remain in
/// `SidebarStore`; if it dies after the archive write and before `SidebarStore.save`, `ArchiveStore` holds the entries
/// and `SidebarStore.load()` replays the pending removals idempotently on launch.
@MainActor
public final class ArchiveCoordinator {
  public enum RestoreError: Error, Equatable, Sendable {
    /// The sidebar has no Space to put the item in.
    case noSpaceForRestore
  }

  /// Injected time: `Task.sleep(for:)` in the app, a manual sleeper in tests.
  public typealias Sleep = @Sendable (Duration) async throws -> Void

  nonisolated public static let retryDelays: [Duration] = [
    .seconds(1), .seconds(2), .seconds(5), .seconds(15), .seconds(30),
  ]
  nonisolated public static let defaultFlushTimeout: Duration = .seconds(1)

  /// One store call waiting in the outbox.
  private enum Operation {
    case add([ArchivedItem])
    case remove([NodeID])
  }

  /// Archived entries not yet written to the store, oldest first.
  public var pendingItems: [ArchivedItem] {
    outbox.flatMap { operation -> [ArchivedItem] in
      if case .add(let items) = operation { items } else { [] }
    }
  }

  /// Called on the main actor after `pendingItems` changed: an archive, a restore that dropped a pending entry, or a
  /// write that landed. One observer: the Archive window's list model sets it.
  public var onPendingItemsChange: (@MainActor () -> Void)?

  /// True while an add or remove is unsent or a write is still running. Termination must check this (or always
  /// flush).
  public var hasPendingWrites: Bool { !outbox.isEmpty || writer != nil }

  /// Saves the sidebar now (the app's autosaver flush), for `saveRestoredItems()`.
  public var saveSidebar: (@MainActor () async -> Bool)?

  /// The rows a window can still bring back with Reopen Closed Tab or an undo: `restoreRecent` keeps their entries,
  /// however many they are (#1072).
  public var heldForReopen: (@MainActor () -> Set<NodeID>)?

  private let source: ModelSidebarSource
  private let store: any ArchiveStoring
  private let now: @MainActor () -> Date
  private let flushTimeout: Duration
  /// False only in tests: `flushBlocking` then waits for the write instead of racing `flushTimeout`.
  private let blockingFlushIsBounded: Bool
  private let sleep: Sleep

  /// Store operations in the order they must reach the store; only the writer sends them.
  private var outbox: [Operation] = []
  /// Ids restored and not archived again since; restoring one of them again is a no-op.
  private var restoredIDs: Set<NodeID> = []
  /// Restored entries still in the store until a sidebar save that has the item is on disk (#1071), each with the number
  /// of the first save that started after the restore.
  private var awaitingSave: [(id: NodeID, save: Int?)] = []
  /// The latest archived entries, oldest first, for Reopen Closed Tab (#110, BH-074): a reopen puts a row back from
  /// here without reading the store.
  private var recent: [ArchivedItem] = []
  /// Little Arkt entries this run archived and has not taken out of the archive since (#355): Reopen Closed Tab on a
  /// Little Arkt window takes its entry back by id, however many other items were archived meanwhile.
  private var littleArktIDs: Set<NodeID> = []
  /// How many archived entries `restoreRecent` keeps besides the latest call's and those in `heldForReopen`. [I]
  nonisolated public static let recentLimit = 50
  /// Ids this coordinator may have left in the store: sent in an add, or named by a remove that failed. A
  /// successful remove takes them out. Restoring a pending entry whose id is not here needs no store remove.
  private var mayBeStored: Set<NodeID> = []
  /// The last store call submitted; the next one waits for it.
  private var storeCall: Task<Bool, Never>?
  /// The one write loop (or flush attempt) in progress.
  private var writer: Task<Void, Never>?
  private var consecutiveFailures = 0
  /// True while the write loop sleeps between retries; only then may `flush` cancel it.
  private var isBackingOff = false
  /// Set by `flush`: the write loop stops after its current attempt instead of backing off.
  private var stopRequested = false

  public init(
    source: ModelSidebarSource,
    store: any ArchiveStoring,
    now: @escaping @MainActor () -> Date = { Date() },
    flushTimeout: Duration = ArchiveCoordinator.defaultFlushTimeout,
    blockingFlushIsBounded: Bool = true,
    sleep: @escaping Sleep = { try await Task.sleep(for: $0) }
  ) {
    self.source = source
    self.store = store
    self.now = now
    self.flushTimeout = flushTimeout
    self.blockingFlushIsBounded = blockingFlushIsBounded
    self.sleep = sleep
  }

  // MARK: - Archive and restore

  /// Removes `ids` (unknown ones are skipped) from the sidebar in one mutation and queues their entries for the
  /// store before `source.onDidChange` runs (#213). Returns the entries. Whether a node may be archived at all
  /// (pinned, Favorites) is the caller's decision.
  @discardableResult
  public func archive(_ ids: [UUID], reason: ArchiveReason) -> [ArchivedItem] {
    source.archive(ids, reason: reason, at: now(), beforeDidChange: enqueue)
  }

  /// Queues an add of freshly archived `items`; nothing for an empty list.
  private func enqueue(_ items: [ArchivedItem]) {
    guard !items.isEmpty else { return }
    let ids = Set(items.map(\.id))
    restoredIDs.subtract(ids)
    // Archived again before the save: the new entry replaces the old one, which is in the store until then.
    mayBeStored.formUnion(awaitingSave.map(\.id).filter(ids.contains))
    awaitingSave.removeAll { ids.contains($0.id) }
    recent.removeAll { item in items.contains { $0.id == item.id } }
    recent.append(contentsOf: items)
    trimRecent(keeping: ids)
    outbox.append(.add(items))
    startWriter(delayFirst: false)
    onPendingItemsChange?()
  }

  /// Lets the oldest entries beyond `recentLimit` go, except `latest` (just archived: a window hears of an auto-archive
  /// pass only afterwards) and those a window can still bring back (#1072).
  private func trimRecent(keeping latest: Set<NodeID>) {
    var excess = recent.count - Self.recentLimit
    guard excess > 0 else { return }
    let kept = latest.union(heldForReopen?() ?? [])
    recent.removeAll { item in
      guard excess > 0, !kept.contains(item.id) else { return false }
      excess -= 1
      return true
    }
  }

  /// Removes Space `id` from the sidebar (decision on #86: its pinned and Today items are archived, reason `.manual`)
  /// and queues the entries for the store before `source.onDidChange` runs (#213). Returns the entries; an unknown id
  /// changes nothing.
  @discardableResult
  public func removeSpace(_ id: UUID) -> [ArchivedItem] {
    source.removeSpace(id, at: now(), beforeDidChange: enqueue)
  }

  /// One auto-archive pass (BH-080, BH-084, BH-054, BH-048, BH-083): archives, with reason `.auto`, the Today tabs
  /// `AutoArchivePolicy` picks for `settings`' per-profile thresholds, idle time clamped to `startedAt`, minus
  /// `exempt` (visible tabs; media-playing ones once the engine reports them, BH-076). Returns what was archived;
  /// the caller shows the BH-085 toast when it is not empty.
  @discardableResult
  public func runAutoArchive(startedAt: Date, settings: ArchiveSettings, exempt: Set<UUID>) -> [ArchivedItem] {
    let input = AutoArchiveInput(
      now: now(), startedAt: startedAt, exempt: exempt, threshold: { settings.tabThreshold(forProfile: $0) })
    let ids = AutoArchivePolicy.itemsToArchive(in: source.sidebar, input)
    guard !ids.isEmpty else { return [] }
    return archive(ids, reason: .auto)
  }

  /// Puts `item` back into the sidebar (`Archiver.restore` rules: top of Today in its source Space, folders at the
  /// end of Pinned, fresh ids when an id is taken); its entry leaves the store after the next sidebar save, unless it
  /// was pending and never sent (see the type comment). `fallbackSpace` is used when the source Space is gone; when it
  /// is nil or gone too, the first Space is used. Returns nil and changes nothing when `item.id` was already restored
  /// and not archived again since (a repeated click). Throws `.noSpaceForRestore` when the sidebar has no Space, and the
  /// model's `SidebarError`s; nothing changes on throw.
  /// True when `id` was restored and not archived again since: the store may still hold it until the queued remove
  /// lands, so searches leave it out.
  public func isRestored(_ id: NodeID) -> Bool { restoredIDs.contains(id) }

  @discardableResult
  public func restore(_ item: ArchivedItem, fallbackSpace: UUID?) throws -> RestoredItem? {
    guard !restoredIDs.contains(item.id) else { return nil }
    let sidebar = source.sidebar
    let fallback = fallbackSpace.flatMap { sidebar.spaces[$0] == nil ? nil : $0 } ?? sidebar.spaceOrder.first
    guard let fallback else { throw RestoreError.noSpaceForRestore }
    let restored = try source.restore(item, fallbackSpace: fallback)
    withdraw(item.id, afterSave: true)
    return restored
  }

  /// Takes entry `id` out of the archive (the store side of a restore): marks it restored, forgets it for a reopen,
  /// and has it removed from the store, unless it was pending and never sent (see the type comment). `afterSave`: only
  /// once a sidebar save has the item (#1071).
  private func withdraw(_ id: NodeID, afterSave: Bool) {
    restoredIDs.insert(id)
    littleArktIDs.remove(id)                                // a restored Little Arkt page is a row now
    recent.removeAll { $0.id == id }
    let wasPending = dropUnsentAdds(of: id)
    // Queued whenever a store call may have written the entry: a failed add may still have landed, and an extra
    // remove is harmless.
    if !wasPending || mayBeStored.contains(id) {
      if afterSave {
        awaitingSave.append((id, nil))
      } else {
        outbox.append(.remove([id]))
        startWriter(delayFirst: false)
      }
    }
    if wasPending { onPendingItemsChange?() }
  }

  // MARK: - Restored items and the sidebar save (#1071)

  /// Sidebar save `number` takes the sidebar as it is now, so it has every item restored so far
  /// (`SidebarAutosaver.onSaveStarted`).
  public func sidebarSaveStarted(_ number: Int) {
    for index in awaitingSave.indices where awaitingSave[index].save == nil { awaitingSave[index].save = number }
  }

  /// Save `number` is on disk (`SidebarAutosaver.onSaveSucceeded`): the entries of the items it has leave the store. A
  /// later save has the items of an earlier one that failed.
  public func sidebarSaveSucceeded(_ number: Int) {
    let saved = awaitingSave.filter { $0.save.map { $0 <= number } ?? false }.map(\.id)
    guard !saved.isEmpty else { return }
    awaitingSave.removeAll { saved.contains($0.id) }
    outbox.append(.remove(saved))
    startWriter(delayFirst: false)
  }

  /// Before the whole archive is emptied (Clear Archive): saves the sidebar when a restored item still waits for that.
  /// False when it could not be saved; the entry is then the only copy on disk.
  public func saveRestoredItems() async -> Bool {
    guard !awaitingSave.isEmpty else { return true }
    _ = await saveSidebar?()
    return awaitingSave.isEmpty
  }

  // MARK: - Little Arkt (#355)

  /// A Little Arkt page closed by the user (BH-138, KB-080) or by the idle timer (BH-137): one tab entry under the
  /// Little Arkt source, with no section, queued for the store like any other archive. The page has no sidebar row,
  /// so the sidebar does not change. A restore from the Archive puts it at the top of Today (`Archiver.restore`).
  @discardableResult
  public func archiveLittleArkt(url: URL, title: String, reason: ArchiveReason) -> ArchivedItem {
    let date = now()
    let item = ArchivedItem(reason: reason, archivedAt: date, source: .littleArc,
                            snapshot: NodeSnapshot(kind: .tab(TabItem(url: url, title: title)), createdAt: date))
    littleArktIDs.insert(item.id)
    enqueue([item])
    return item
  }

  /// Reopen Closed Tab on a Little Arkt window: the page comes back in a window, not as a row, so its entry leaves
  /// the archive without a sidebar insert. False when `id` is not a Little Arkt entry this run archived, or it was
  /// restored from the Archive (the page is a Today row now) or taken back since: the caller then does not reopen it.
  @discardableResult
  public func takeBackLittleArkt(_ id: NodeID) -> Bool {
    guard littleArktIDs.remove(id) != nil, !restoredIDs.contains(id) else { return false }
    withdraw(id, afterSave: false)              // no row, so no sidebar save has the page
    return true
  }

  /// Reopen Closed Tab (#110, BH-074): restores the entry archived as `id` a moment ago, as `restore` does. Nil when it
  /// is not kept any more (`recentLimit`, `heldForReopen`), or was restored or forgotten since.
  @discardableResult
  public func restoreRecent(_ id: NodeID, fallbackSpace: UUID?) throws -> RestoredItem? {
    guard let item = recent.last(where: { $0.id == id }) else { return nil }
    return try restore(item, fallbackSpace: fallbackSpace)
  }

  /// The archive was cleared: nothing archived before comes back through a reopen.
  public func forgetRecentlyArchived() { recent.removeAll() }

  // MARK: - Flush

  /// Ensures every queued archive add has been written to the store before a sidebar snapshot that dropped those
  /// items is saved (#213). Returns true immediately when no add is pending, and false when an add could not be
  /// written within `flushTimeout` (the sidebar save then backs off and retries so the on-disk sidebar never gets
  /// ahead of the archive store).
  public func flushPendingAdds() async -> Bool {
    guard !pendingItems.isEmpty else { return true }
    return await flush() && pendingItems.isEmpty
  }

  /// Sends everything pending now: stops a retry wait, waits for a write in flight, then sends the outbox in order
  /// until it is empty or an add fails (a failing remove is dropped). Returns true when nothing is left unsent; false
  /// when an add failed, an operation arrived meanwhile, or `flushTimeout` passed first (the write then finishes in the background).
  /// Unsent operations stay queued and the writer keeps retrying.
  @discardableResult
  public func flush() async -> Bool {
    await FlushRace.run(timeout: flushTimeout, sleep: sleep, attempt: Task { await self.flushNow() })
  }

  private func flushNow() async -> Bool {
    while let running = writer {
      stopRequested = true
      if isBackingOff { running.cancel() }
      await running.value
    }
    stopRequested = false
    guard !outbox.isEmpty else { return true }
    let attempt = Task { () -> Bool in
      while !self.outbox.isEmpty {
        guard await self.sendNext(droppingFailedRemove: true) else { return false }
      }
      return true
    }
    writer = Task { _ = await attempt.value }
    let written = await attempt.value
    writer = nil
    startWriter(delayFirst: !written)  // keeps retrying what is still queued, after a backoff when this failed
    return written && outbox.isEmpty
  }

  /// `flush()` for a quit whose main thread never runs a main-actor job again (#298: Chromium's SIGTERM path blocks the
  /// main thread right after the quit-start seam, then exits). Sends a snapshot of the whole outbox in order (leading
  /// adds as one batch; a failed remove is dropped, a failed add stops) after the store call in flight, and blocks the
  /// calling thread until it is done or `flushTimeout` passes. Returns true when every add was written.
  ///
  /// The outbox is cleared only when no writer exists; otherwise the writer sends the same operations again once the
  /// main actor runs (a quit that was cancelled), which leaves the store as it is: each id ends as its last operation.
  @discardableResult
  public func flushBlocking() -> Bool {
    guard !outbox.isEmpty else { return true }
    let operations = outbox
    for operation in operations {
      switch operation {
      case .add(let items): mayBeStored.formUnion(items.map(\.id))
      case .remove(let ids): mayBeStored.formUnion(ids)  // it may fail: a later restore then removes again
      }
    }
    let call = submit { store in await Self.send(operations, to: store) }
    let sent = BlockingFlush.run(timeout: blockingFlushIsBounded ? flushTimeout : nil) { await call.value } ?? false
    if sent, writer == nil {
      outbox.removeAll()
      onPendingItemsChange?()
    }
    return sent
  }

  /// Sends `operations` in order for `flushBlocking`. Returns false at the first add that fails.
  nonisolated private static func send(_ operations: [Operation], to store: any ArchiveStoring) async -> Bool {
    var index = operations.startIndex
    while index < operations.endIndex {
      if case .remove(let ids) = operations[index] {
        try? await store.remove(ids)  // dropped on failure, as in `flush`
        index += 1
        continue
      }
      var batch: [ArchivedItem] = []
      while index < operations.endIndex, case .add(let items) = operations[index] {
        batch += items
        index += 1
      }
      guard !batch.isEmpty else { continue }
      do {
        _ = try await store.add(batch, onConflict: .replace)
      } catch {
        return false
      }
    }
    return true
  }

  // MARK: - Writer

  private func startWriter(delayFirst: Bool) {
    guard writer == nil, !outbox.isEmpty else { return }
    writer = Task { [weak self] in await self?.writeLoop(delayFirst: delayFirst) }
  }

  private func writeLoop(delayFirst: Bool) async {
    var backOff = delayFirst
    while !outbox.isEmpty {
      if backOff {
        let delay = Self.retryDelays[min(max(consecutiveFailures, 1) - 1, Self.retryDelays.count - 1)]
        isBackingOff = true
        do { try await sleep(delay) } catch {
          isBackingOff = false
          break  // cancelled by flush
        }
        isBackingOff = false
        if Task.isCancelled || stopRequested { break }  // flush makes the attempt
      }
      if await sendNext(droppingFailedRemove: false) {
        backOff = false
        continue  // operations queued during the write go next
      }
      if stopRequested { break }
      backOff = true
    }
    // Unconditional: this loop is the writer. Only `flushNow` installs another one, and it waits for this loop to
    // finish first, so this never clears a newer writer.
    writer = nil
  }

  /// Sends the operation at the head of the outbox (the leading adds as one batch). Returns false when it failed and
  /// is still queued; with `droppingFailedRemove` (flush) a failed remove is dropped instead.
  private func sendNext(droppingFailedRemove: Bool) async -> Bool {
    guard let head = outbox.first else { return true }
    switch head {
    case .add:
      return await sendLeadingAdds()
    case .remove(let ids):
      return await sendRemove(ids, droppingOnFailure: droppingFailedRemove)
    }
  }

  /// Sends a snapshot of the leading adds; on success drops exactly those entries from them (an entry restored
  /// meanwhile is already gone, and a re-archived one sits behind its remove).
  private func sendLeadingAdds() async -> Bool {
    let leading = outbox.prefix { if case .add = $0 { true } else { false } }.count
    let batch = pendingItems(inFirst: leading)
    mayBeStored.formUnion(batch.map(\.id))
    let written = await submit { store in
      do {
        _ = try await store.add(batch, onConflict: .replace)
        return true
      } catch {
        return false
      }
    }.value
    guard written else { return recordFailure() }
    // Only the adds still leading the outbox: during the write a restore can put a remove in front of a newer add
    // (even one equal to a written entry), so the count taken before the write is stale.
    let done = Set(batch)
    for index in outbox.indices {
      guard case .add(let items) = outbox[index] else { break }
      outbox[index] = .add(items.filter { !done.contains($0) })
    }
    dropEmptyAdds()
    consecutiveFailures = 0
    if !batch.isEmpty { onPendingItemsChange?() }
    return true
  }

  /// Sends the head remove. On failure, ids that a later queued add of the same id supersedes are dropped (that
  /// `.replace` add overwrites the entry); the rest stay at the head for a retry after a backoff, or are dropped too
  /// when `droppingOnFailure`.
  private func sendRemove(_ ids: [NodeID], droppingOnFailure: Bool) async -> Bool {
    let removed = await submit { store in
      do {
        try await store.remove(ids)
        return true
      } catch {
        return false
      }
    }.value
    if removed {
      outbox.removeFirst()
      mayBeStored.subtract(ids)
      consecutiveFailures = 0
      return true
    }
    mayBeStored.formUnion(ids)
    let superseded = Set(pendingItems.map(\.id))
    let remaining = ids.filter { !superseded.contains($0) }
    guard remaining.isEmpty || droppingOnFailure else {
      outbox[0] = .remove(remaining)
      return recordFailure()
    }
    outbox.removeFirst()
    return true
  }

  /// Starts a store call off the main actor, after the previous one returned. Detached: it must run while the main
  /// thread is blocked in `flushBlocking`.
  private func submit(_ operation: @escaping @Sendable (any ArchiveStoring) async -> Bool) -> Task<Bool, Never> {
    let (store, previous) = (self.store, storeCall)
    let call = Task.detached { () -> Bool in
      _ = await previous?.value
      return await operation(store)
    }
    storeCall = call
    return call
  }

  private func recordFailure() -> Bool {
    consecutiveFailures += 1
    return false
  }

  private func pendingItems(inFirst count: Int) -> [ArchivedItem] {
    outbox.prefix(count).flatMap { operation -> [ArchivedItem] in
      if case .add(let items) = operation { items } else { [] }
    }
  }

  /// Removes `id` from every add not yet sent; an add in flight is a snapshot and is not affected. True when an add
  /// held it.
  private func dropUnsentAdds(of id: NodeID) -> Bool {
    var dropped = false
    for index in outbox.indices {
      guard case .add(let items) = outbox[index] else { continue }
      let kept = items.filter { $0.id != id }
      dropped = dropped || kept.count != items.count
      outbox[index] = .add(kept)
    }
    dropEmptyAdds()
    return dropped
  }

  private func dropEmptyAdds() {
    outbox.removeAll { operation in
      if case .add(let items) = operation { items.isEmpty } else { false }
    }
  }
}
