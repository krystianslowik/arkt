import EngineAPI
import Foundation
import ShellUI
import SidebarModel

/// Keeps the back and forward lists of the sidebar's tabs for the next launch (#612): in memory for every row, and
/// written in the background, only the rows that changed. A row that leaves the sidebar or comes under another profile
/// loses its list. A deleted address leaves every list of its profile (#101) and stays out, also while an open tab
/// still has it, until the history lists it again. What a tab shows does not count: a typed address that never loaded,
/// a reopened page and a duplicate report the deleted page anew without a visit to it.
@MainActor
public final class TabHistoryKeeper: TabHistoryKeeping {
  public static let defaultDelay: Duration = .milliseconds(500)
  static let retryDelay: Duration = .seconds(30)

  private let saving: any TabHistorySaving
  private let sidebar: @MainActor () -> Sidebar
  private let delay: Duration
  private let now: @MainActor () -> Date
  private let sleep: @Sendable (Duration) async throws -> Void

  private var lists: [NodeID: SavedTabHistory] = [:]
  /// The profile each list and each reported one belongs to.
  private var profiles: [NodeID: ProfileID] = [:]
  /// The profile whose history has the pages of another one: Default for all while the engine has no other
  /// (`EngineClient.dataProfile(of:)`). Every call here takes both.
  public var owner: @MainActor (ProfileID) -> ProfileID = { $0 }
  /// The addresses in the lists of a profile's open pages, of every window that is not private: a page without a row,
  /// such as a Peek, can get one later.
  public var openPages: @MainActor (ProfileID) -> Set<URL> = { _ in [] }
  /// What was deleted from the history of a profile, and that history.
  private struct Deleted {
    /// The addresses that open tabs may still have in their lists.
    var forgotten: Set<URL> = []
    var deletions = 0
    var history: (any EngineBrowsingHistory)?
    var observation: EngineObservation?
    var isAsking = false
    var asksAgain = false
  }
  private var deleted: [ProfileID: Deleted] = [:]
  /// The last list each open page reported, whole: what was left out is saved once the history lists it again.
  private var reported: [NodeID: TabHistoryList] = [:]

  private var unsaved: Set<NodeID> = []
  private var timer: Task<Void, Never>?
  /// The last write; the next one waits for it.
  private var lastWrite: Task<Bool, Never>?
  private var writing = 0
  /// Runs after a failed write; it is tried again.
  public var onFailure: (@MainActor () -> Void)?

  /// True while a change waits or is being written.
  public var needsFlush: Bool { !unsaved.isEmpty || writing > 0 }

  /// `lists`: the stored ones. Those without a row in the sidebar are deleted. `sleep`: nil waits in real time.
  public init(
    lists: [NodeID: SavedTabHistory], saving: any TabHistorySaving, sidebar: @escaping @MainActor () -> Sidebar,
    delay: Duration = TabHistoryKeeper.defaultDelay, now: @escaping @MainActor () -> Date = { Date() },
    sleep: (@Sendable (Duration) async throws -> Void)? = nil
  ) {
    self.saving = saving
    self.sidebar = sidebar
    self.delay = delay
    self.now = now
    self.sleep = sleep ?? { try await Task.sleep(for: $0) }
    self.lists = lists
    let current = sidebar()
    for node in lists.keys { profiles[node] = Self.profile(of: node, in: current) }
    sidebarChanged()
  }

  // MARK: TabHistoryKeeping

  public func savedList(of node: NodeID, openingAt url: URL) -> TabHistoryList? {
    guard let list = lists[node]?.opening(url) else { return nil }
    let entries = list.entries.map { HistoryEntry(url: $0.url, title: $0.title) }
    return TabHistoryList(entries: entries, current: list.current)
  }

  public func listChanged(_ list: TabHistoryList, of node: NodeID) {
    guard list.entries.indices.contains(list.current),
          let profile = Self.profile(of: node, in: sidebar()) else { return }
    reported[node] = list
    profiles[node] = profile
    let new = SavedTabHistory(entries: list.entries.map { .init(url: $0.url, title: $0.title) }, current: list.current,
                              changed: now(), leavingOut: deleted[owner(profile)]?.forgotten ?? [])
    guard let new else { return remove(node) }
    if let old = lists[node], old.entries == new.entries, old.current == new.current { return }
    lists[node] = new
    changed(node)
  }

  public func pageClosed(of node: NodeID) {
    drop(node)
  }

  // MARK: The sidebar

  /// Call after every sidebar change.
  public func sidebarChanged() {
    let current = sidebar()
    deleted = deleted.filter { profile, _ in current.profiles.contains { $0.id == profile } }
    for node in Set(lists.keys).union(reported.keys) {
      guard let profile = Self.profile(of: node, in: current), profile == profiles[node] else {
        drop(node)
        continue
      }
    }
  }

  private static func profile(of node: NodeID, in sidebar: Sidebar) -> ProfileID? {
    switch sidebar.section(of: node) {
    case .favorites(let profile)?: profile
    case .pinned(let space)?, .today(let space)?: sidebar.spaces[space]?.profile
    case .folder?, .split?, nil: nil
    }
  }

  // MARK: Deleting

  /// The addresses in the lists of `profile` and in those of its open pages: as they are stored, the open ones also as
  /// they are.
  public func addresses(of profile: ProfileID = Profile.defaultID) -> Set<URL> {
    let open = openPages(owner(profile))
    return open.union(open.compactMap(SavedTabHistory.storable))
      .union(lists.filter { belongs($0.key, to: profile) }.flatMap(\.value.entries).map(\.url))
  }

  private func belongs(_ node: NodeID, to profile: ProfileID) -> Bool {
    profiles[node].map(owner) == owner(profile)
  }

  /// Follows the history the deletions of `profile` are made in: a deleted address may be saved again once that lists
  /// it.
  public func follow(_ history: any EngineBrowsingHistory, of profile: ProfileID = Profile.defaultID) {
    let profile = owner(profile)
    deleted[profile, default: Deleted()].history = history
    deleted[profile]?.observation = history.observe { [weak self] in self?.askForNewVisits(of: profile) }
  }

  private func askForNewVisits(of profile: ProfileID) {
    guard let state = deleted[profile], let history = state.history, !state.forgotten.isEmpty else { return }
    guard !state.isAsking else {
      deleted[profile]?.asksAgain = true
      return
    }
    deleted[profile]?.isAsking = true
    deleted[profile]?.asksAgain = false
    let (pages, asked) = (Array(state.forgotten), state.deletions)
    Task { [weak self] in
      let visited = (try? await history.visited(among: pages)) ?? []
      self?.answered(visited, of: profile, asked: asked)
    }
  }

  /// An answer from before the last deletion can name what that one took, so it is asked for again.
  private func answered(_ visited: Set<URL>, of profile: ProfileID, asked: Int) {
    guard let state = deleted[profile] else { return }
    deleted[profile]?.isAsking = false
    if asked == state.deletions { allow(visited, of: profile) } else { deleted[profile]?.asksAgain = true }
    if deleted[profile]?.asksAgain == true { askForNewVisits(of: profile) }
  }

  private func allow(_ visited: Set<URL>, of profile: ProfileID) {
    let back = deleted[profile]?.forgotten.intersection(visited) ?? []
    guard !back.isEmpty else { return }
    deleted[profile]?.forgotten.subtract(back)
    for (node, list) in reported where belongs(node, to: profile)
      && list.entries.contains(where: { SavedTabHistory.storable($0.url).map(back.contains) ?? false }) {
      listChanged(list, of: node)
    }
  }

  /// `pages` were deleted from the history of `profile`: they leave every list of it, on disk at once.
  public func forget(_ pages: Set<URL>, of profile: ProfileID = Profile.defaultID) {
    let gone = Set(pages.compactMap(SavedTabHistory.storable))
    guard !gone.isEmpty else { return }
    let profile = owner(profile)
    deleted[profile, default: Deleted()].deletions += 1
    deleted[profile]?.forgotten.formUnion(gone)
    for (node, list) in lists
    where belongs(node, to: profile) && list.entries.contains(where: { gone.contains($0.url) }) {
      lists[node] = list.removing(gone)
      unsaved.insert(node)
    }
    write()
  }

  /// Follows Clear browsing data (#637), so no saved list names a page that was cleared: after each clearing, and now,
  /// for one that a quit cut off. Call it before any tab is restored. `timeout`: how long the launch waits for that.
  public func follow(_ clearers: BrowsingDataClearers, atMost timeout: Duration?) {
    let forget = { @MainActor [weak self] (cleared: BrowsingDataClearers.Cleared) in
      guard cleared.kinds.contains(.history) else { return }
      self?.forgetLists(of: cleared.profile.rawValue, changedSince: cleared.since)
    }
    clearers.onCleared = forget
    clearers.finishCutOff { cleared in
      forget(cleared)
      return flushBlocking(atMost: timeout)
    }
  }

  /// Clear browsing data with History chosen: every list of `profile` that changed since `date` goes, on disk at once;
  /// nil: all. That can be more than was visited since then, and leaves nothing of it; what the history still lists is
  /// saved again from the tabs that are open. Call it only after the engine has cleared the history: until then that
  /// still lists what is about to go.
  public func forgetLists(of profile: ProfileID = Profile.defaultID, changedSince date: Date?) {
    let profile = owner(profile)
    var gone = Set(openPages(profile).compactMap(SavedTabHistory.storable))
    for (node, list) in lists where belongs(node, to: profile) && date.map({ list.changed >= $0 }) ?? true {
      gone.formUnion(list.entries.map(\.url))
      lists[node] = nil
      unsaved.insert(node)
    }
    deleted[profile, default: Deleted()].deletions += 1
    deleted[profile]?.forgotten.formUnion(gone)
    write()
    askForNewVisits(of: profile)
  }

  private func drop(_ node: NodeID) {
    profiles[node] = nil
    reported[node] = nil
    remove(node)
  }

  private func remove(_ node: NodeID) {
    guard lists.removeValue(forKey: node) != nil else { return }
    changed(node)
  }

  // MARK: Writing

  private func changed(_ node: NodeID) {
    unsaved.insert(node)
    if timer == nil { arm(delay) }
  }

  private func arm(_ wait: Duration) {
    timer = Task { [weak self, sleep] in
      do { try await sleep(wait) } catch { return }
      guard !Task.isCancelled else { return }
      self?.write()
    }
  }

  /// Writes what changed, after the write before it. Detached: it must run while the main thread waits in
  /// `flushBlocking`.
  @discardableResult
  private func write() -> Task<Bool, Never>? {
    timer?.cancel()
    timer = nil
    guard !unsaved.isEmpty else { return lastWrite }
    let nodes = unsaved
    var changes: [NodeID: SavedTabHistory?] = [:]
    for node in nodes { changes.updateValue(lists[node], forKey: node) }
    unsaved = []
    writing += 1
    let (saving, previous, batch) = (saving, lastWrite, changes)
    let call = Task.detached { () -> Bool in
      _ = await previous?.value
      do { try await saving.save(batch); return true } catch { return false }
    }
    lastWrite = call
    Task { [weak self] in
      let isSaved = await call.value
      self?.wrote(nodes, isSaved)
    }
    return call
  }

  private func wrote(_ nodes: Set<NodeID>, _ isSaved: Bool) {
    writing -= 1
    guard !isSaved else { return }
    unsaved.formUnion(nodes)                 // as the lists are by then
    if timer == nil { arm(Self.retryDelay) }
    onFailure?()
  }

  /// Writes what is pending; false when it failed or `timeout` passed first.
  public func flush(atMost timeout: Duration) async -> Bool {
    guard needsFlush, let call = write() else { return true }
    return await FlushRace.run(timeout: timeout, sleep: sleep, attempt: call)
  }

  /// `flush` for a quit whose main thread never runs again (#298).
  public func flushBlocking(atMost timeout: Duration?) -> Bool {
    guard let call = startFlush() else { return true }
    return BlockingFlush.run(timeout: timeout) { await call.value } ?? false
  }

  /// Starts the write of `flushBlocking` and does not wait; nil when nothing is unsaved.
  func startFlush() -> Task<Bool, Never>? { needsFlush ? write() : nil }
}

/// The history the Library deletes from (#612): what is deleted there leaves the saved back and forward lists too, once
/// no list shows it any more. Everything else is the engine's.
@MainActor
public final class ListForgettingHistory: EngineBrowsingHistory {
  private let history: any EngineBrowsingHistory
  private let keeper: TabHistoryKeeper
  private let profile: ProfileID

  /// `history`: the one of `profile`, which `keeper` follows from now on.
  public init(_ history: any EngineBrowsingHistory, keeper: TabHistoryKeeper, profile: ProfileID = Profile.defaultID) {
    self.history = history
    self.keeper = keeper
    self.profile = profile
    if profile != Profile.defaultID { keeper.follow(history, of: profile) }
  }

  public func delete(_ visits: [BrowsingVisit], source: BrowsingHistorySource) async throws {
    let held = keeper.addresses(of: profile)
    let pages = Set(visits.map(\.url)).filter { SavedTabHistory.storable($0).map(held.contains) ?? false }
    try await forgetting(pages) { try await history.delete(visits, source: source) }
  }

  /// Which of the lists' pages the history has is asked before and after: a page that is gone was just deleted, one it
  /// never listed stays. Without an answer nothing is deleted.
  public func delete(matching query: BrowsingHistoryQuery, listedAt: Date?) async throws {
    let held = keeper.addresses(of: profile)
    var pages: Set<URL> = []
    if !held.isEmpty { pages = try await history.visited(among: Array(held)) }
    try await forgetting(pages) { try await history.delete(matching: query, listedAt: listedAt) }
  }

  /// `pages` leave the lists unless the history still lists them. When it cannot tell, all of them go; but after a
  /// deletion that failed, which may have taken some, only those known to be gone.
  private func forgetting(_ pages: Set<URL>, _ delete: () async throws -> Void) async throws {
    var failure: (any Error)?
    do { try await delete() } catch { failure = error }
    if !pages.isEmpty {
      let left = try? await history.visited(among: Array(pages))
      keeper.forget(pages.subtracting(left ?? (failure == nil ? [] : pages)), of: profile)
    }
    if let failure { throw failure }
  }

  public func visits(matching query: BrowsingHistoryQuery, after: BrowsingVisit?, limit: Int) async throws
    -> BrowsingHistoryPage {
    try await history.visits(matching: query, after: after, limit: limit)
  }
  public func count(matching query: BrowsingHistoryQuery) async throws -> Int {
    try await history.count(matching: query)
  }
  public func visited(among pages: [URL]) async throws -> Set<URL> { try await history.visited(among: pages) }
  public func favicons(of pages: [URL]) async -> [URL: Data] { await history.favicons(of: pages) }
  public func observe(_ handler: @escaping @MainActor () -> Void) -> EngineObservation { history.observe(handler) }
}
