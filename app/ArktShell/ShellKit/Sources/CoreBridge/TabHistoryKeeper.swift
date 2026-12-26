import EngineAPI
import Foundation
import ShellUI
import SidebarModel

/// Keeps the back and forward lists of the sidebar's tabs for the next launch (#612): in memory for every row, and
/// written in the background, only the rows that changed. A row that leaves the sidebar or comes under another profile
/// loses its list. So does a deleted address: it leaves every list and stays out until the user visits it again, also
/// while an open tab still has it.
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
  /// The profile each list belongs to.
  private var profiles: [NodeID: ProfileID] = [:]
  /// The address each open page shows, as it would be stored.
  private var shown: [NodeID: URL] = [:]
  /// Deleted addresses that open tabs may still have in their lists.
  private var forgotten: Set<URL> = []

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
    let address = SavedTabHistory.storable(list.entries[list.current].url)
    if let address, shown[node] != address { forgotten.remove(address) }       // a new visit
    shown[node] = address
    let new = SavedTabHistory(entries: list.entries.map { .init(url: $0.url, title: $0.title) }, current: list.current,
                              changed: now(), leavingOut: forgotten)
    guard let new else { return drop(node) }
    if let old = lists[node], old.entries == new.entries, old.current == new.current { return }
    lists[node] = new
    profiles[node] = profile
    changed(node)
  }

  public func pageClosed(of node: NodeID) {
    shown[node] = nil
    drop(node)
  }

  // MARK: The sidebar

  /// Call after every sidebar change.
  public func sidebarChanged() {
    let current = sidebar()
    for node in Array(lists.keys) {
      guard let profile = Self.profile(of: node, in: current), profile == profiles[node] else {
        drop(node)
        continue
      }
    }
    for node in Array(shown.keys) where current.nodes[node] == nil { shown[node] = nil }
  }

  private static func profile(of node: NodeID, in sidebar: Sidebar) -> ProfileID? {
    switch sidebar.section(of: node) {
    case .favorites(let profile)?: profile
    case .pinned(let space)?, .today(let space)?: sidebar.spaces[space]?.profile
    case .folder?, .split?, nil: nil
    }
  }

  // MARK: Deleting

  /// The addresses in the lists and on open pages, as they are stored.
  public var addresses: Set<URL> { Set(shown.values).union(lists.values.lazy.flatMap(\.entries).map(\.url)) }

  /// `pages` were deleted from the history: they leave every list, on disk at once.
  public func forget(_ pages: Set<URL>) {
    let gone = Set(pages.compactMap(SavedTabHistory.storable))
    guard !gone.isEmpty else { return }
    forgotten.formUnion(gone)
    for (node, list) in lists where list.entries.contains(where: { gone.contains($0.url) }) {
      lists[node] = list.removing(gone)
      if lists[node] == nil { profiles[node] = nil }
      unsaved.insert(node)
    }
    write()
  }

  /// Clear browsing data with History chosen: every list that changed since `date` goes, on disk at once; nil: all.
  /// That can be more than was visited since then, and leaves nothing of it.
  public func forgetLists(changedSince date: Date?) {
    forgotten.formUnion(shown.values)
    for (node, list) in lists where date.map({ list.changed >= $0 }) ?? true {
      forgotten.formUnion(list.entries.map(\.url))
      lists[node] = nil
      profiles[node] = nil
      unsaved.insert(node)
    }
    write()
  }

  private func drop(_ node: NodeID) {
    profiles[node] = nil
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
    guard needsFlush, let call = write() else { return true }
    return BlockingFlush.run(timeout: timeout) { await call.value } ?? false
  }
}

/// The history the Library deletes from (#612): what is deleted there leaves the saved back and forward lists too, once
/// no list shows it any more. Everything else is the engine's.
@MainActor
public final class ListForgettingHistory: EngineBrowsingHistory {
  private let history: any EngineBrowsingHistory
  private let keeper: TabHistoryKeeper
  static let pageSize = 500

  public init(_ history: any EngineBrowsingHistory, keeper: TabHistoryKeeper) {
    self.history = history
    self.keeper = keeper
  }

  public func delete(_ visits: [BrowsingVisit], source: BrowsingHistorySource) async throws {
    try await history.delete(visits, source: source)
    await forget(Self.pages(visits, in: keeper.addresses))
  }

  /// The pages are read before they are deleted: afterwards nothing tells which they were.
  public func delete(matching query: BrowsingHistoryQuery) async throws {
    let held = keeper.addresses
    var pages: Set<URL> = []
    var last: BrowsingVisit?
    repeat {
      let page = try await history.visits(matching: query, after: last, limit: Self.pageSize)
      pages.formUnion(Self.pages(page.visits, in: held))
      last = page.hasMore ? page.visits.last : nil
    } while last != nil
    try await history.delete(matching: query)
    await forget(pages)
  }

  /// When the engine cannot tell which pages are still listed, all of them go: they were just deleted.
  private func forget(_ pages: Set<URL>) async {
    guard !pages.isEmpty else { return }
    let left = (try? await history.visited(among: Array(pages))) ?? []
    keeper.forget(pages.subtracting(left))
  }

  private static func pages(_ visits: [BrowsingVisit], in held: Set<URL>) -> Set<URL> {
    Set(visits.map(\.url)).filter { page in SavedTabHistory.storable(page).map(held.contains) ?? false }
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
