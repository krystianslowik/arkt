import Archive
import Foundation
import ShellUI
import SidebarModel
import Synchronization

/// Archives and restores sidebar items (decision 11: the model first, then an outbox to the archive store).
///
/// `archive` removes the nodes from the sidebar synchronously, so the user action never waits on disk, and queues an
/// add of the entries; `restore` inserts into the model first, and the entry is removed once the sidebar is saved with
/// the item (`sidebarSaveSucceeded`, #1071): a crash in between leaves it in both places, never in neither. The outbox
/// is a FIFO of store operations drained by a single writer, one at a time, so the last one for an id decides.
/// A remove never goes out while a later add of the same id waits: that add replaces the entry, and the sidebar on disk
/// may already lack the item (#1071). Consecutive adds go as one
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
/// `onPendingItemsChange` reports every change of `pendingItems` and every restore, so the Archive lists what
/// is archived now (#88, #1071).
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
/// and `SidebarStore.load()` replays the pending removals idempotently on launch. A Little Arkt entry has no row, so
/// the sidebar does not wait for it (#1138).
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

  /// Whether the engine keeps profiles apart (#610). Only then does a Little Arkt entry without a profile go to a Space
  /// of Default; before, a page goes to the Space in front.
  public var keepsProfilesApart: @MainActor () -> Bool = { false }

  /// Archived entries not yet written to the store, oldest first.
  public var pendingItems: [ArchivedItem] {
    outbox.flatMap { operation -> [ArchivedItem] in
      if case .add(let items) = operation { items } else { [] }
    }
  }

  /// An entry whose row left the sidebar is not in the store yet: waiting, in flight, failed or timed out. The sidebar
  /// must not be saved before it (#213). A Little Arkt entry has no row, so it holds nothing back (#1138), unless its
  /// page became a row again since (`littleArktIDs`).
  public var holdsBackSidebar: Bool { pendingItems.contains { !littleArktIDs.contains($0.id) } }

  /// Called on the main actor after what the Archive lists or counts changed: an archive, an entry restored or taken
  /// back, a write that landed, or the removal of a restored entry that landed. One observer: the Archive's list
  /// model sets it.
  public var onPendingItemsChange: (@MainActor () -> Void)?

  /// True while an add or remove is unsent or a write is still running. Termination must check this (or always
  /// flush).
  public var hasPendingWrites: Bool { !outbox.isEmpty || writer.phase != .idle }

  /// Attempts to send the outbox that failed in a row while an entry waited in it (#1069). A failed remove alone loses
  /// nothing and does not count.
  private var failuresWithEntries = 0 {
    didSet {
      if isFailing != (oldValue > 1) { onFailingChange?(isFailing) }
    }
  }
  /// Writing entries keeps failing: the attempt after a failed one failed too.
  public var isFailing: Bool { failuresWithEntries > 1 }
  /// Hears `isFailing` change, on the main actor.
  public var onFailingChange: (@MainActor (Bool) -> Void)?
  /// An entry is not in the store because the last attempt failed.
  public var hasFailedSave: Bool { failuresWithEntries > 0 && !pendingItems.isEmpty }

  /// Saves the sidebar now (the app's autosaver flush), for `clear()`.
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
  /// The profiles of the Spaces deleted in this run, for their rows that were archived without one.
  private var removedSpaceProfiles: [UUID: String] = [:]
  /// Restored entries still in the store until a sidebar save that has the item is on disk (#1071), each with the
  /// number of the first save that started after the restore.
  private var awaitingSave: [(id: NodeID, save: Int?)] = []
  /// Restored entries the store still has: waiting for that save, or their remove has not landed.
  private var leaving: [NodeID: ArchivedItem] = [:]
  /// The latest archived entries, oldest first, for Reopen Closed Tab (#110, BH-074): a reopen puts a row back from
  /// here without reading the store.
  private var recent: [ArchivedItem] = []
  /// Above how many `recent` entries the next trim runs: twice what the last one had to keep, so a Clear of many rows
  /// asks for the held rows a few times and not once per row (#1072).
  private var trimAbove = ArchiveCoordinator.recentLimit
  /// Little Arkt entries this run archived and has not taken out of the archive since (#355): Reopen Closed Tab on a
  /// Little Arkt window takes its entry back by id, however many other items were archived meanwhile. None has a row.
  private var littleArktIDs: Set<NodeID> = []
  /// How many archived entries `restoreRecent` keeps besides the latest call's and those in `heldForReopen`. [I]
  nonisolated public static let recentLimit = 50
  /// Ids this coordinator may have left in the store: sent in an add, named by a remove that failed, or left out of a
  /// remove because an add of them waits. A successful remove takes them out. Restoring a pending entry whose id is not
  /// here needs no store remove.
  private var mayBeStored: Set<NodeID> = []
  /// The last store call submitted; the next one waits for it.
  private var storeCall: Task<Bool, Never>?
  /// The one write loop (or flush attempt) in progress.
  private(set) var writer = OutboxWriter()
  private var consecutiveFailures = 0

  public init(
    source: ModelSidebarSource,
    store: any ArchiveStoring,
    now: @escaping @MainActor () -> Date = { Date() },
    flushTimeout: Duration = ArchiveCoordinator.defaultFlushTimeout,
    blockingFlushIsBounded: Bool = true,
    sleep: Sleep? = nil
  ) {
    self.source = source
    self.store = store
    self.now = now
    self.flushTimeout = flushTimeout
    self.blockingFlushIsBounded = blockingFlushIsBounded
    self.sleep = sleep ?? { try await Task.sleep(for: $0) }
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
    for id in ids { leaving[id] = nil }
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
    if recent.count <= Self.recentLimit { trimAbove = Self.recentLimit }
    guard recent.count > trimAbove else { return }
    var excess = recent.count - Self.recentLimit
    let kept = latest.union(heldForReopen?() ?? [])
    recent.removeAll { item in
      guard excess > 0, !kept.contains(item.id) else { return false }
      excess -= 1
      return true
    }
    trimAbove = recent.count > Self.recentLimit ? 2 * recent.count : Self.recentLimit
  }

  /// Removes Space `id` from the sidebar (decision on #86: its pinned and Today items are archived, reason `.manual`)
  /// and queues the entries for the store before `source.onDidChange` runs (#213). Returns the entries; an unknown id
  /// changes nothing.
  @discardableResult
  public func removeSpace(_ id: UUID) -> [ArchivedItem] {
    if let profile = source.sidebar.spaces[id]?.profile { removedSpaceProfiles[id] = profile }
    return source.removeSpace(id, at: now(), beforeDidChange: enqueue)
  }

  /// Deletes profile `id` from the sidebar (#611: its Favorites are archived, reason `.manual`) and queues the entries
  /// as `removeSpace` does. Returns them. Throws `ProfileError` for Default and for a profile that a Space uses.
  @discardableResult
  public func removeProfile(_ id: ProfileID) throws -> [ArchivedItem] {
    try source.removeProfile(id, at: now(), beforeDidChange: enqueue)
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

  /// True when `id` was restored and not archived again since: the store holds it until the sidebar is saved and the
  /// remove lands (#1071), so the Archive leaves it out.
  public func isRestored(_ id: NodeID) -> Bool { restoredIDs.contains(id) }

  /// The restored entries the store still counts.
  var restoredEntriesInStore: [ArchivedItem] { Array(leaving.values) }

  /// Puts `item` back into the sidebar (`Archiver.restore` rules: top of Today in its source Space, folders at the
  /// end of Pinned, fresh ids when an id is taken); its entry leaves the store after the next sidebar save, unless it
  /// was pending and never sent (see the type comment). `fallbackSpace` is used when the source Space is gone; when it
  /// is nil or gone too, the first Space is used. Returns nil and changes nothing when `item.id` was already restored
  /// and not archived again since (a repeated click). Throws `.noSpaceForRestore` when the sidebar has no Space, and
  /// the model's `SidebarError`s; nothing changes on throw.
  @discardableResult
  public func restore(_ item: ArchivedItem, fallbackSpace: UUID?) throws -> RestoredItem? {
    guard !restoredIDs.contains(item.id) else { return nil }
    guard let fallback = existingSpace(fallbackSpace) else { throw RestoreError.noSpaceForRestore }
    let restored = try source.restore(withProfile(item), fallbackSpace: fallback)
    withdraw([item.id], restored: [item.id: item])
    return restored
  }

  /// Restores `items` in one sidebar change, each to the list the restore above puts it in; the ones that share a list
  /// stand there in the order given. Rare: an item whose id the sidebar has again gets a fresh id in a change of its
  /// own, after the others, so in Today it stands above them. `gone`: the ids that left the archive, the ones restored
  /// before included; the others were refused.
  public func restore(_ items: [ArchivedItem], fallbackSpace: UUID?) -> (gone: Set<NodeID>, restored: [RestoredItem]) {
    var gone = Set(items.map(\.id)).intersection(restoredIDs)
    let wanted = items.filter { !gone.contains($0.id) }.map { withProfile($0) }
    guard !wanted.isEmpty, let fallback = existingSpace(fallbackSpace) else { return (gone, []) }
    let byID = Dictionary(wanted.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    // One that goes on top comes after the ones that stand below it.
    let sidebar = source.sidebar
    let onTop = Set(wanted.filter {
      Archiver.destination(of: $0, in: sidebar, fallbackSpace: fallback).index == 0
    }.map(\.id))
    let order = wanted.filter { !onTop.contains($0.id) } + wanted.filter { onTop.contains($0.id) }.reversed()
    var back = source.restore(order.map { ReturningRow(node: $0.id) }, from: byID, fallbackSpace: fallback)
    // Left out there: an id the sidebar has again, which a restore of its own gives a fresh one.
    for item in order where back[item.id] == nil { back[item.id] = try? source.restore(item, fallbackSpace: fallback) }
    let restored = wanted.filter { back[$0.id] != nil }
    guard !restored.isEmpty else { return (gone, []) }
    withdraw(restored.map(\.id), restored: Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }))
    gone.formUnion(restored.map(\.id))
    return (gone, restored.compactMap { back[$0.id] })
  }

  /// `item` with the profile its page goes back to, nil where that does not count: its Space is still there, or the
  /// engine keeps no profiles apart, when only an undo of a deleted Space's row looks at it (`isUndo`). A Little Arkt
  /// entry without one is Default's: it is from before profiles. A row of a Space without one is from before profiles
  /// too, and has the Space's as long as that was deleted in this run.
  private func withProfile(_ item: ArchivedItem, isUndo: Bool = false) -> ArchivedItem {
    var item = item
    switch item.source {
    case .littleArc: item.profile = keepsProfilesApart() ? item.profile ?? Profile.defaultID : nil
    case .space(let old):
      let counts = source.sidebar.spaces[old] == nil && (isUndo || keepsProfilesApart())
      item.profile = counts ? item.profile ?? removedSpaceProfiles[old] : nil
    case .unknown: break
    }
    return item
  }

  /// `space` when the sidebar has it, else the first Space.
  private func existingSpace(_ space: UUID?) -> UUID? {
    let sidebar = source.sidebar
    return space.flatMap { sidebar.spaces[$0] == nil ? nil : $0 } ?? sidebar.spaceOrder.first
  }

  /// Takes the entries `ids` out of the archive (the store side of a restore): marks them restored, forgets them for a
  /// reopen, and has them removed from the store, unless they were pending and never sent (see the type comment).
  /// `items`: the entries that are rows again; each is then removed only once a sidebar save has it (#1071).
  private func withdraw(_ ids: [NodeID], restored items: [NodeID: ArchivedItem]) {
    let gone = Set(ids)
    restoredIDs.formUnion(gone)
    littleArktIDs.subtract(gone)                            // a restored Little Arkt page is a row now
    recent.removeAll { gone.contains($0.id) }
    let dropped = dropUnsentAdds(of: gone)
    // Queued whenever a store call may have written the entry: a failed add may still have landed, and an extra
    // remove is harmless.
    for id in ids where !dropped.contains(id) || mayBeStored.contains(id) {
      if let item = items[id] {
        awaitingSave.append((id, nil))
        leaving[id] = item
      } else {
        outbox.append(.remove([id]))
        startWriter(delayFirst: false)
      }
    }
    onPendingItemsChange?()
  }

  // MARK: - Restored items and the sidebar save (#1071)

  /// The restored items the store may still have (`SidebarAutosaver.restoredIDs`): once a sidebar save has them, a
  /// launch after a crash no longer takes them out again (#1079). Every save names them until their remove has landed,
  /// or until they are archived again. Both lists: `clear()` empties `leaving` alone.
  public var restoredInStore: Set<NodeID> { Set(leaving.keys).union(awaitingSave.map(\.id)) }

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

  /// Saves the sidebar when a restored item still waits for that.
  /// False when it could not be saved; the entry is then the only copy on disk. An item restored during the save waits
  /// for the next one, which is no failure.
  private func saveRestoredItems() async -> Bool {
    let waiting = Set(awaitingSave.map(\.id))
    guard !waiting.isEmpty else { return true }
    _ = await saveSidebar?()
    return !awaitingSave.contains { waiting.contains($0.id) }
  }

  // MARK: - Little Arkt (#355)

  /// A Little Arkt page closed by the user (BH-138, KB-080) or by the idle timer (BH-137): one tab entry under the
  /// Little Arkt source, with no section, queued for the store like any other archive. The page has no sidebar row,
  /// so the sidebar does not change. A restore from the Archive puts it at the top of Today (`Archiver.restore`), in a
  /// Space of `profile` (#610).
  @discardableResult
  public func archiveLittleArkt(url: URL, title: String, reason: ArchiveReason,
                                profile: ProfileID = Profile.defaultID) -> ArchivedItem {
    let date = now()
    let item = ArchivedItem(reason: reason, archivedAt: date, source: .littleArc,
                            profile: profile == Profile.defaultID ? nil : profile,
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
    withdraw([id], restored: [:])               // no row, so no sidebar save has the page
    return true
  }

  /// Reopen Closed Tab and undo (#110, BH-074): puts rows archived a moment ago back at their old places, in one
  /// sidebar change however many they are (#1105). Their entries leave the store as in `restore`. Returns what came
  /// back, by the row's old id; without the rows whose entry is not kept any more (`recentLimit`, `heldForReopen`), was
  /// restored or forgotten since, or is refused by the model.
  @discardableResult
  public func restoreRecent(_ rows: [ReturningRow], fallbackSpace: UUID?) -> [NodeID: RestoredItem] {
    let wanted = Set(rows.map(\.node)).subtracting(restoredIDs)
    var items: [NodeID: ArchivedItem] = [:]
    for item in recent where wanted.contains(item.id) { items[item.id] = item }           // the latest one counts
    guard !items.isEmpty, let fallback = existingSpace(fallbackSpace) else { return [:] }
    // Never into another profile: the rows of a deleted Space go to one of its own profile, else stay archived.
    var groups: [UUID: [ReturningRow]] = [:]
    for row in rows {
      guard let item = items[row.node].map({ withProfile($0, isUndo: true) }) else { continue }
      let target = item.profile.map { Archiver.space(of: $0, in: source.sidebar, preferring: fallback) } ?? fallback
      if let target { groups[target, default: []].append(row) }
    }
    var restored: [NodeID: RestoredItem] = [:]
    for (target, group) in groups { restored.merge(source.restore(group, from: items, fallbackSpace: target)) { a, _ in a } }
    guard !restored.isEmpty else { return [:] }
    var ids: [NodeID] = []
    var seen: Set<NodeID> = []
    for row in rows where restored[row.node] != nil && seen.insert(row.node).inserted { ids.append(row.node) }
    withdraw(ids, restored: items)
    return restored
  }

  // MARK: - Clear Archive

  /// Empties the store (BH-087): first the sidebar is saved when it lacks a restored item (#1071), and what the outbox
  /// holds is sent, so neither is lost or comes back later. An item archived meanwhile lands after the clear and stays.
  /// Nothing archived before comes back through a reopen (#110). False, with the store as it is, when a step failed.
  public func clear() async -> Bool {
    repeat {
      guard await saveRestoredItems(), await flush() else { return false }
    } while !awaitingSave.isEmpty                             // restored during the save or the flush
    // No `await` before the call is submitted. An item restored while it runs is only in memory until the next sidebar
    // save, about half a second later, as a new tab is.
    let before = Set(recent), littleArktsBefore = littleArktIDs
    let cleared = await submit { store in
      do {
        try await store.removeAll()
        return true
      } catch {
        return false
      }
    }.value
    guard cleared else { return false }
    recent.removeAll { before.contains($0) }
    littleArktIDs.subtract(littleArktsBefore)
    leaving = [:]                                             // the store counts none of them any more
    return true
  }

  // MARK: - Flush

  /// Ensures every entry whose row left the sidebar has been written to the store before a sidebar snapshot without
  /// that row is saved (#213). Returns true immediately when no such entry is pending (`holdsBackSidebar`), and false
  /// when one could not be written within `flushTimeout` (the sidebar save then backs off and retries so the on-disk
  /// sidebar never gets ahead of the archive store).
  public func flushPendingAdds() async -> Bool {
    guard holdsBackSidebar else { return true }
    await flush()
    return !holdsBackSidebar
  }

  /// Sends everything pending now: stops a retry wait, waits for a write in flight, then sends the outbox in order
  /// until it is empty or an add fails (a failing remove is dropped). Returns true when nothing is left unsent; false
  /// when an add failed, an operation arrived meanwhile, or `flushTimeout` passed first (the write then finishes in the
  /// background). Unsent operations stay queued and the writer keeps retrying.
  @discardableResult
  public func flush() async -> Bool {
    await FlushRace.run(timeout: flushTimeout, sleep: sleep, attempt: Task { await self.flushNow() })
  }

  private func flushNow() async -> Bool {
    while let running = writer.task {
      writer.send(.stopRequested)
      await running.value
    }
    guard !outbox.isEmpty else { return true }
    let attempt = Task { await self.flushAttempt() }
    writer.send(.started(Task { _ = await attempt.value }, backingOff: false))
    let written = await attempt.value
    return written && outbox.isEmpty  // looked at now: an entry archived as the attempt ended is not written
  }

  /// Whether everything was sent. Leaves the writer's slot itself, as its last step: a flush that found a finished task
  /// there would wait for it without ever suspending, and the main actor would never get to clear the slot (#877).
  private func flushAttempt() async -> Bool {
    var written = true
    while written, !outbox.isEmpty { written = await sendNext(droppingFailedRemove: true) }
    writer.send(.ended)
    startWriter(delayFirst: !written)  // keeps retrying what is still queued, after a backoff when this failed
    return written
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
    let operations = operationsToSend()
    guard !operations.isEmpty else { return true }
    for operation in operations {
      switch operation {
      case .add(let items): mayBeStored.formUnion(items.map(\.id))
      case .remove(let ids): mayBeStored.formUnion(ids)  // it may fail: a later restore then removes again
      }
    }
    let call = submit { store in await Self.send(operations, to: store) }
    let sent = BlockingFlush.run(timeout: blockingFlushIsBounded ? flushTimeout : nil) { await call.value } ?? false
    if sent, writer.phase == .idle {
      outbox.removeAll()
      failuresWithEntries = 0
      onPendingItemsChange?()
    }
    return sent
  }

  /// The last step of that quit, after `flushBlocking()` and the sidebar save: the removes the save released (#1071),
  /// and no add: those of rows are in the store, and a Little Arkt entry that is not has had its try (#1138). The save
  /// has started a writer by then, so the outbox stays as it is; after a cancelled quit the writer sends the same
  /// removes once more.
  @discardableResult
  public func flushRemovalsBlocking() -> Bool {
    let removals = operationsToSend().filter { if case .remove = $0 { true } else { false } }
    guard !removals.isEmpty else { return true }
    let call = submit { store in await Self.send(removals, to: store) }
    return BlockingFlush.run(timeout: blockingFlushIsBounded ? flushTimeout : nil) { await call.value } ?? false
  }

  /// The outbox without the removes a later add of the same id replaces.
  private func operationsToSend() -> [Operation] {
    var addedLater: Set<NodeID> = []
    var operations: [Operation] = []
    for operation in outbox.reversed() {
      switch operation {
      case .add(let items):
        addedLater.formUnion(items.map(\.id))
        operations.append(operation)
      case .remove(let ids):
        let kept = ids.filter { !addedLater.contains($0) }
        if !kept.isEmpty { operations.append(.remove(kept)) }
      }
    }
    return operations.reversed()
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
    guard writer.phase == .idle, !outbox.isEmpty else { return }
    writer.send(.started(Task { [weak self] in await self?.writeLoop() }, backingOff: delayFirst))
  }

  private func writeLoop() async {
    while !outbox.isEmpty {
      if writer.phase == .backingOff {
        let delay = Self.retryDelays[min(max(consecutiveFailures, 1) - 1, Self.retryDelays.count - 1)]
        do { try await sleep(delay) } catch { break }
        writer.send(.backoffEnded)
      }
      if Task.isCancelled { break }  // a flush ended the backoff: it makes the attempt
      if await sendNext(droppingFailedRemove: false) { continue }  // operations queued during the write go next
      writer.send(.attemptFailed)
      if writer.phase == .stopping { break }
    }
    // Unconditional: this loop is the writer. Only `flushNow` installs another one, and it waits for this loop to
    // finish first, so this never clears a newer writer. Nothing is awaited after it, as in `flushAttempt()`.
    writer.send(.ended)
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
    failuresWithEntries = 0
    if !batch.isEmpty { onPendingItemsChange?() }
    return true
  }

  /// Sends the head remove, without the ids a later queued add replaces (see the type comment). On failure, ids added
  /// again meanwhile are dropped too; the rest stay at the head for a retry after a backoff, or are dropped too
  /// when `droppingOnFailure`.
  private func sendRemove(_ queued: [NodeID], droppingOnFailure: Bool) async -> Bool {
    let added = Set(pendingItems.map(\.id))
    let ids = queued.filter { !added.contains($0) }
    // The store may hold an older entry of those left out: a restore before their add goes out removes it (#1071).
    mayBeStored.formUnion(queued.filter(added.contains))
    guard !ids.isEmpty else {
      outbox.removeFirst()
      return true
    }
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
      let restored = ids.filter(restoredIDs.contains)
      for id in restored { leaving[id] = nil }
      consecutiveFailures = 0
      failuresWithEntries = 0
      if !restored.isEmpty { onPendingItemsChange?() }        // the store's count changed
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
    failuresWithEntries = pendingItems.isEmpty ? 0 : failuresWithEntries + 1
    return false
  }

  private func pendingItems(inFirst count: Int) -> [ArchivedItem] {
    outbox.prefix(count).flatMap { operation -> [ArchivedItem] in
      if case .add(let items) = operation { items } else { [] }
    }
  }

  /// Removes `ids` from every add not yet sent; an add in flight is a snapshot and is not affected. Returns those an
  /// add held.
  private func dropUnsentAdds(of ids: Set<NodeID>) -> Set<NodeID> {
    var dropped: Set<NodeID> = []
    for index in outbox.indices {
      guard case .add(let items) = outbox[index] else { continue }
      dropped.formUnion(items.lazy.map(\.id).filter(ids.contains))
      outbox[index] = .add(items.filter { !ids.contains($0.id) })
    }
    dropEmptyAdds()
    if pendingItems.isEmpty { failuresWithEntries = 0 }      // the entry that could not be written is not needed
    return dropped
  }

  private func dropEmptyAdds() {
    outbox.removeAll { operation in
      if case .add(let items) = operation { items.isEmpty } else { false }
    }
  }
}
