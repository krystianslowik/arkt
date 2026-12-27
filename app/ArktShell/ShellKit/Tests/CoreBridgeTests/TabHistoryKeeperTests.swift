import CoreTestSupport
import EngineAPI
import EngineAPITestSupport
import Foundation
import SidebarModel
import Synchronization
import Testing

@testable import CoreBridge
@testable import ShellUI

/// The lists `TabHistoryKeeper` keeps, forgets and writes (#612). No wall-clock waits: the delay is a `ManualSleeper`.
@MainActor
@Suite struct TabHistoryKeeperTests {
  /// Applies each batch as the store does.
  private final class Store: TabHistorySaving {
    struct Failed: Error {}
    struct State { var lists: [NodeID: SavedTabHistory] = [:]; var batches: [Set<NodeID>] = []; var fails = false }
    let state = Mutex(State())
    func save(_ changes: [NodeID: SavedTabHistory?]) async throws {
      try state.withLock { state in
        if state.fails { throw Failed() }
        state.batches.append(Set(changes.keys))
        for (node, list) in changes { state.lists[node] = list }
      }
    }
    var lists: [NodeID: SavedTabHistory] { state.withLock { $0.lists } }
    var batches: [Set<NodeID>] { state.withLock { $0.batches } }
  }

  @MainActor private final class World {
    var sidebar = Sidebar()
    let work: SpaceID
    let store = Store()
    let sleeper = ManualSleeper()
    var now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    init() { work = sidebar.addSpace(title: "Work") }

    func tab(_ name: String) throws -> NodeID {
      try sidebar.addTab(url: TabHistoryKeeperTests.page(name), title: name, in: .today(work))
    }
    func keeper(_ lists: [NodeID: SavedTabHistory] = [:]) -> TabHistoryKeeper {
      TabHistoryKeeper(lists: lists, saving: store, sidebar: { self.sidebar }, now: { self.now }, sleep: sleeper.sleep)
    }
  }

  private nonisolated static func page(_ name: String) -> URL { URL(string: "https://\(name).example/")! }

  private func list(_ names: [String], at current: Int) -> TabHistoryList {
    TabHistoryList(entries: names.map { HistoryEntry(url: Self.page($0), title: $0) }, current: current)
  }

  private func names(_ list: SavedTabHistory?) -> [String]? { list?.entries.map(\.title) }

  @Test func changesAreWrittenOnceAfterTheDelayAndOnlyTheirRows() async throws {
    let world = World()
    let (first, second) = (try world.tab("a"), try world.tab("x"))
    let keeper = world.keeper()
    keeper.listChanged(list(["a", "b"], at: 1), of: first)
    keeper.listChanged(list(["a", "b", "c"], at: 2), of: first)
    #expect(keeper.needsFlush && world.store.batches.isEmpty)
    await eventually { world.sleeper.parkedDurations == [TabHistoryKeeper.defaultDelay] }
    world.sleeper.resumeNext()
    await eventually { !keeper.needsFlush }
    #expect(world.store.batches == [[first]])
    #expect(names(world.store.lists[first]) == ["a", "b", "c"])

    keeper.listChanged(list(["a", "b", "c"], at: 2), of: first)          // the same list again
    #expect(!keeper.needsFlush)
    keeper.listChanged(list(["x", "y"], at: 0), of: second)
    #expect(keeper.flushBlocking(atMost: nil))
    #expect(world.store.batches.last == [second])
  }

  @Test func aRestoredListOpensAtTheRowsAddress() throws {
    let world = World()
    let node = try world.tab("a")
    let keeper = world.keeper([node: try saved(["a", "b", "c"], at: 2)])
    #expect(keeper.savedList(of: node, openingAt: Self.page("a")) == list(["a", "b", "c"], at: 0))
    #expect(keeper.savedList(of: UUID(), openingAt: Self.page("a")) == nil)
    #expect(!keeper.needsFlush, "reading writes nothing")
  }

  @Test func aRowThatLeavesTheSidebarLosesItsList() throws {
    let world = World()
    let (kept, gone) = (try world.tab("a"), try world.tab("b"))
    let stray = UUID()
    let lists = try [kept: saved(["a", "1"], at: 0), gone: saved(["b", "2"], at: 0), stray: saved(["c", "3"], at: 0)]
    world.store.state.withLock { $0.lists = lists }
    let keeper = world.keeper(lists)
    world.sidebar.removePane(gone)
    keeper.sidebarChanged()
    #expect(keeper.flushBlocking(atMost: nil))
    #expect(Set(world.store.lists.keys) == [kept])
  }

  /// Another profile has other logins and another history: a tab that moves there starts with an empty list.
  @Test func aTabThatComesUnderAnotherProfileLosesItsList() throws {
    let world = World()
    let node = try world.tab("a")
    let keeper = world.keeper([node: try saved(["a", "b"], at: 0)])
    let other = try world.sidebar.addProfile(name: "Other")
    keeper.sidebarChanged()
    #expect(keeper.savedList(of: node, openingAt: Self.page("a")) != nil)
    try world.sidebar.setProfile(world.work, to: other)
    keeper.sidebarChanged()
    #expect(keeper.savedList(of: node, openingAt: Self.page("a")) == nil)
  }

  @Test func aClosedPageLosesItsList() throws {
    let world = World()
    let node = try world.tab("a")
    let keeper = world.keeper([node: try saved(["a", "b"], at: 0)])
    keeper.pageClosed(of: node)
    #expect(keeper.flushBlocking(atMost: nil))
    #expect(world.store.batches == [[node]] && world.store.lists.isEmpty)
  }

  /// The engine of an open tab still has a deleted address and reports it again. Only a visit in the history counts: an
  /// address that was typed and never loaded, then stopped, shows the deleted page anew.
  @Test func aDeletedAddressStaysOutUntilTheHistoryListsItAgain() async throws {
    let world = World()
    let node = try world.tab("a")
    let keeper = world.keeper()
    let engineHistory = MemoryBrowsingHistory()
    keeper.follow(engineHistory)
    keeper.listChanged(list(["a", "b"], at: 1), of: node)
    keeper.forget([Self.page("b")])
    #expect(keeper.flushBlocking(atMost: nil))
    #expect(names(world.store.lists[node]) == ["a"], "it opens on its row's page, with Back")

    keeper.listChanged(list(["a", "b"], at: 1), of: node)
    keeper.listChanged(list(["a", "b", "typed"], at: 2), of: node)       // typed, not loaded
    keeper.listChanged(list(["a", "b"], at: 1), of: node)                // Stop
    #expect(keeper.flushBlocking(atMost: nil))
    #expect(names(world.store.lists[node]) == ["a"])

    engineHistory.record(Self.page("c"))                                 // another page was visited
    keeper.listChanged(list(["a", "b", "c"], at: 2), of: node)
    for _ in 0..<100 { await Task.yield() }
    #expect(keeper.flushBlocking(atMost: nil))
    #expect(names(world.store.lists[node]) == ["a", "c"])

    engineHistory.record(Self.page("b"), isListed: false)                // a redirect is no visit
    for _ in 0..<100 { await Task.yield() }
    #expect(keeper.flushBlocking(atMost: nil))
    #expect(names(world.store.lists[node]) == ["a", "c"])

    keeper.listChanged(list(["a", "b", "c"], at: 1), of: node)           // Back
    engineHistory.record(Self.page("b"))
    await eventually { keeper.savedList(of: node, openingAt: Self.page("b"))?.entries.count == 3 }
    #expect(keeper.flushBlocking(atMost: nil))
    #expect(names(world.store.lists[node]) == ["a", "b", "c"])
  }

  /// Cmd-W and Reopen Closed Tab, and Duplicate: a first report of a page that was open all along.
  @Test func aReopenedAndADuplicatedPageAreNoVisit() throws {
    let world = World()
    let node = try world.tab("a")
    let keeper = world.keeper()
    keeper.follow(MemoryBrowsingHistory())
    keeper.listChanged(list(["a", "b"], at: 1), of: node)
    keeper.forget([Self.page("b")])
    keeper.pageClosed(of: node)
    keeper.listChanged(list(["a", "b"], at: 1), of: node)
    let copy = try world.tab("copy")
    keeper.listChanged(list(["a", "b"], at: 1), of: copy)
    #expect(keeper.flushBlocking(atMost: nil))
    #expect(names(world.store.lists[node]) == ["a"])
    #expect(names(world.store.lists[copy]) == ["a"])
  }

  /// A Peek or a Little Arkt page has no row yet; its page can be deleted all the same.
  @Test func aPageDeletedBeforeItGotARowStaysOut() async throws {
    let world = World()
    let keeper = world.keeper()
    let (engineHistory, days) = history()
    keeper.follow(engineHistory)
    keeper.openPages = { _ in [Self.page("a"), Self.page("today")] }
    let library = ListForgettingHistory(engineHistory, keeper: keeper)
    let day = try #require(engineHistory.calendar.dateInterval(of: .day, for: days[1]))
    try await library.delete(matching: BrowsingHistoryQuery(interval: day), listedAt: nil)
    let node = try world.tab("a")
    keeper.listChanged(list(["a", "today", "c"], at: 2), of: node)
    #expect(keeper.flushBlocking(atMost: nil))
    #expect(names(world.store.lists[node]) == ["a", "c"])
  }

  /// The deletion spares visits made after the user saw the list, so their pages stay in the saved lists too.
  @Test func aPageVisitedAfterTheListWasReadStays() async throws {
    let world = World()
    let node = try world.tab("c")
    let keeper = world.keeper()
    let memory = MemoryBrowsingHistory()
    let listedAt = Date()
    for name in ["a", "b"] { memory.record(Self.page(name), at: listedAt.addingTimeInterval(-60)) }
    keeper.listChanged(list(["a", "b", "c"], at: 2), of: node)
    memory.record(Self.page("a"), at: listedAt.addingTimeInterval(60))
    let library = ListForgettingHistory(memory, keeper: keeper)
    try await library.delete(matching: BrowsingHistoryQuery(), listedAt: listedAt)
    #expect(keeper.flushBlocking(atMost: nil))
    #expect(names(world.store.lists[node]) == ["a", "c"])
  }

  @Test func clearingByTimeTakesTheListsThatChangedSince() throws {
    let world = World()
    let (old, new) = (try world.tab("a"), try world.tab("x"))
    let keeper = world.keeper()
    keeper.listChanged(list(["a", "b"], at: 1), of: old)
    world.now += 3_600
    let hour = world.now
    keeper.listChanged(list(["x", "y"], at: 1), of: new)
    keeper.forgetLists(changedSince: hour)
    #expect(keeper.flushBlocking(atMost: nil))
    #expect(Set(world.store.lists.keys) == [old])
    keeper.listChanged(list(["x", "y", "z"], at: 2), of: new)            // the open tab still has them
    #expect(keeper.flushBlocking(atMost: nil))
    #expect(world.store.lists[new] == nil)

    keeper.forgetLists(changedSince: nil)
    #expect(keeper.flushBlocking(atMost: nil))
    #expect(world.store.lists.isEmpty)
  }

  /// What the history still lists after the clearing comes back from the open tab, though that reports nothing new.
  @Test func clearingKeepsWhatTheHistoryStillLists() async throws {
    let world = World()
    let (open, closed) = (try world.tab("a"), try world.tab("x"))
    let keeper = world.keeper([closed: try saved(["x", "both"], at: 0)])
    let (engineHistory, days) = history()
    engineHistory.record(Self.page("a"), at: days[0])
    keeper.follow(engineHistory)
    keeper.listChanged(list(["both", "today", "a"], at: 2), of: open)
    let day = try #require(engineHistory.calendar.dateInterval(of: .day, for: days[1]))
    try await engineHistory.delete(matching: BrowsingHistoryQuery(interval: day), listedAt: nil)
    keeper.forgetLists(changedSince: nil)
    await eventually { keeper.savedList(of: open, openingAt: Self.page("a"))?.entries.count == 2 }
    #expect(keeper.flushBlocking(atMost: nil))
    #expect(names(world.store.lists[open]) == ["both", "a"])
    #expect(world.store.lists[closed] == nil)
  }

  // MARK: Clear browsing data (#637)

  /// An engine whose clearing takes the history it keeps, once `end` is called.
  @MainActor private final class Clearing {
    let engine = InMemoryEngine()
    let data = InMemoryDataClearing([.init(.history, at: .now), .init(.cookies, at: .now)])
    let clearers: BrowsingDataClearers
    private var held: CheckedContinuation<Void, Never>?
    var isWaiting: Bool { held != nil }

    init(note: RunningClearingNote = .ephemeral(), of profile: EngineProfileID = .default) {
      if profile == .default { engine.dataClearing = data } else {
        engine.dataClearing = InMemoryDataClearing()
        engine.dataClearingOfProfiles[profile] = data
      }
      clearers = BrowsingDataClearers(engine: engine, note: note)
      data.beforeAnswer = { [unowned self] call in
        await withCheckedContinuation { held = $0 }
        guard case .clear(let kinds, _) = call, kinds.subtracting(data.failing).contains(.history) else { return }
        try? await engine.pageHistory.delete(matching: BrowsingHistoryQuery(), listedAt: nil)
      }
    }

    func start(_ kinds: Set<ClearableData>, since: Date? = nil,
               of profile: EngineProfileID = .default) {
      let request = BrowsingDataClearer.Request(kinds: kinds, range: since == nil ? .allTime : .lastHour, since: since)
      clearers.clearer(of: profile)?.clear(request) { _ in }
    }
    func end() { held?.resume(); held = nil }
  }

  /// The history first: asked before the engine is done, it would still list what is about to go, and the open tab's
  /// list would be saved again.
  @Test func everythingClearedLeavesNoSavedList() async throws {
    let world = World(), clearing = Clearing()
    let (open, closed) = (try world.tab("a"), try world.tab("x"))
    let stored = [closed: try saved(["x", "y"], at: 0)]
    world.store.state.withLock { $0.lists = stored }
    let keeper = world.keeper(stored)
    for name in ["a", "b", "x", "y"] { clearing.engine.pageHistory.record(Self.page(name), at: world.now) }
    keeper.follow(clearing.engine.pageHistory)
    keeper.follow(clearing.clearers, atMost: nil)
    keeper.listChanged(list(["a", "b"], at: 1), of: open)
    #expect(keeper.flushBlocking(atMost: nil))
    clearing.start([.history, .cookies, .cache, .downloads])
    await eventually { clearing.isWaiting }
    #expect(world.store.lists.count == 2, "nothing goes before the engine is done")
    clearing.end()
    await eventually { clearing.clearers.clearer()?.isClearing == false }
    #expect(keeper.flushBlocking(atMost: nil))
    #expect(world.store.lists.isEmpty)
    for _ in 0..<100 { await Task.yield() }
    #expect(keeper.addresses().isEmpty, "and none comes back from the open tab")
  }

  @Test(arguments: [true, false])
  func theListsStayWhenTheHistoryDoes(_ isAsked: Bool) async throws {
    let world = World(), clearing = Clearing()
    let node = try world.tab("a")
    let keeper = world.keeper([node: try saved(["a", "b"], at: 0)])
    keeper.follow(clearing.clearers, atMost: nil)
    if isAsked { clearing.data.failing = [.history] }
    clearing.start(isAsked ? [.history, .cookies] : [.cookies])
    await eventually { clearing.isWaiting }
    clearing.end()
    await eventually { clearing.clearers.clearer()?.isClearing == false }
    #expect(keeper.addresses() == [Self.page("a"), Self.page("b")])
    #expect(!keeper.needsFlush)
  }

  /// The app quits while the engine clears the last hour; the next launch has the lists on disk and no engine to ask.
  @Test func aClearingCutOffByAQuitTakesItsListsAtTheNextLaunch() async throws {
    let world = World(), note = RunningClearingNote.ephemeral(), clearing = Clearing(note: note)
    let (old, new) = (try world.tab("a"), try world.tab("x"))
    let keeper = world.keeper()
    keeper.follow(clearing.clearers, atMost: nil)
    keeper.listChanged(list(["a", "b"], at: 1), of: old)
    world.now += 3_600
    let hour = world.now
    keeper.listChanged(list(["x", "y"], at: 1), of: new)
    clearing.start([.history], since: hour)
    await eventually { clearing.isWaiting }
    #expect(keeper.flushBlocking(atMost: nil))
    #expect(Set(world.store.lists.keys) == [old, new], "the quit saved both")

    world.store.state.withLock { $0.fails = true }
    let refused = world.keeper(world.store.lists)
    refused.follow(BrowsingDataClearers(engine: InMemoryEngine(), note: note), atMost: nil)
    world.store.state.withLock { $0.fails = false }
    #expect(Set(world.store.lists.keys) == [old, new], "the disk refused")

    let next = world.keeper(world.store.lists)
    next.follow(BrowsingDataClearers(engine: InMemoryEngine(), note: note), atMost: nil)
    #expect(Set(world.store.lists.keys) == [old], "on disk before a tab is restored")
    #expect(next.savedList(of: new, openingAt: Self.page("y")) == nil)

    next.listChanged(list(["x", "z"], at: 1), of: new)
    let batches = world.store.batches.count
    world.keeper(world.store.lists).follow(BrowsingDataClearers(engine: InMemoryEngine(), note: note), atMost: nil)
    #expect(world.store.batches.count == batches, "only once")
    clearing.end()
    await eventually { clearing.clearers.clearer()?.isClearing == false }
  }

  /// With an engine that offers profiles each has its own lists; without, as today, all their pages are in Default.
  @Test(arguments: [("work", true, ["default"]), ("default", true, ["work"]), ("default", false, [])]
        as [(String, Bool, Set<String>)])
  func onlyTheListsOfTheClearedProfileGo(_ profile: String, offersProfiles: Bool, left: Set<String>) async throws {
    let world = World(), id = EngineProfileID(profile)
    var nodes: [String: NodeID] = [:]
    for name in ["default", "work"] {
      let space = world.sidebar.addSpace(title: name, profile: name)
      nodes[name] = try world.sidebar.addTab(url: Self.page(name), title: name, in: .today(space))
    }
    var lists: [NodeID: SavedTabHistory] = [:]
    for (name, node) in nodes { lists[node] = try saved([name, "\(name)-2"], at: 0) }
    let stored = lists
    world.store.state.withLock { $0.lists = stored }
    let clearing = Clearing(of: id), engine = clearing.engine
    engine.offersProfiles = offersProfiles
    let keeper = world.keeper(stored)
    keeper.owner = { engine.dataProfile(of: EngineProfileID($0)).rawValue }
    keeper.follow(clearing.clearers, atMost: nil)
    clearing.start([.history], of: id)
    await eventually { clearing.isWaiting }
    clearing.end()
    await eventually { clearing.clearers.clearer(of: id)?.isClearing == false }
    #expect(keeper.flushBlocking(atMost: nil))
    #expect(Set(nodes.filter { world.store.lists[$0.value] != nil }.keys) == left)
  }

  /// The history answers from before a deletion, and the answer comes after it: it names the page that is gone.
  @Test func anAnswerFromBeforeADeletionBringsNothingBack() async throws {
    let world = World()
    let node = try world.tab("a")
    let keeper = world.keeper()
    let memory = MemoryBrowsingHistory()
    let late = LateAnswers(memory)
    keeper.follow(late)
    keeper.listChanged(list(["a", "b", "c"], at: 0), of: node)
    keeper.forget([Self.page("b")])
    late.isHolding = true
    memory.record(Self.page("b"))                                        // visited again, and asked for
    await eventually { late.held.count == 1 }
    try await memory.delete(matching: BrowsingHistoryQuery(), listedAt: nil)        // and deleted again
    keeper.forget([Self.page("b")])
    late.isHolding = false
    late.release()
    await eventually { late.answers == 2 }
    for _ in 0..<100 { await Task.yield() }
    #expect(keeper.flushBlocking(atMost: nil))
    #expect(names(world.store.lists[node]) == ["a", "c"])
  }

  @Test func aFailedWriteIsTriedAgainWithTheNewestLists() async throws {
    let world = World()
    let node = try world.tab("a")
    let keeper = world.keeper()
    var failures = 0
    keeper.onFailure = { failures += 1 }
    world.store.state.withLock { $0.fails = true }
    keeper.listChanged(list(["a", "b"], at: 1), of: node)
    #expect(!keeper.flushBlocking(atMost: nil))
    await eventually { failures == 1 }
    #expect(keeper.needsFlush)
    world.store.state.withLock { $0.fails = false }
    keeper.listChanged(list(["a", "b", "c"], at: 2), of: node)
    await eventually { world.sleeper.parkedDurations.contains(TabHistoryKeeper.retryDelay) }
    world.sleeper.resume(TabHistoryKeeper.retryDelay)
    await eventually { !keeper.needsFlush }
    #expect(names(world.store.lists[node]) == ["a", "b", "c"])
  }

  // MARK: Deleting in the Library

  /// Two days of visits: "both" on both days, "today" on the second.
  private func history() -> (history: MemoryBrowsingHistory, days: [Date]) {
    let history = MemoryBrowsingHistory()
    history.calendar = Calendar(identifier: .gregorian)
    history.calendar.timeZone = .gmt
    let days = [Date(timeIntervalSince1970: 1_800_000_000), Date(timeIntervalSince1970: 1_800_086_400)]
    history.record(Self.page("both"), at: days[0])
    history.record(Self.page("both"), at: days[1])
    history.record(Self.page("today"), at: days[1])
    return (history, days)
  }

  @Test func aPageDeletedInTheLibraryLeavesTheListsWithItsLastVisit() async throws {
    let world = World()
    let node = try world.tab("a")
    let keeper = world.keeper([node: try saved(["a", "both", "today"], at: 0)])
    let (engineHistory, days) = history()
    let library = ListForgettingHistory(engineHistory, keeper: keeper)
    func visit(_ day: Int) -> BrowsingVisit { BrowsingVisit(url: Self.page("both"), title: "", visited: days[day]) }

    try await library.delete([visit(1)], source: .all)
    #expect(keeper.addresses().contains(Self.page("both")), "the visit of the other day is left")
    try await library.delete([visit(0)], source: .all)
    #expect(keeper.addresses() == [Self.page("a"), Self.page("today")])
  }

  /// The sidebar can have profiles the engine does not: their pages are in Default's history, so what is deleted there
  /// leaves their lists too (#101).
  @Test func aDeletionReachesTheProfilesTheEngineKeepsInDefault() async throws {
    let world = World()
    let space = world.sidebar.addSpace(title: "Office", profile: "office")
    let node = try world.sidebar.addTab(url: Self.page("a"), title: "a", in: .today(space))
    let keeper = world.keeper()
    keeper.owner = { _ in Profile.defaultID }               // `EngineClient.dataProfile(of:)` with one profile
    let memory = MemoryBrowsingHistory()
    for name in ["a", "b", "c"] { memory.record(Self.page(name)) }
    keeper.follow(memory)
    keeper.listChanged(list(["a", "b", "c"], at: 0), of: node)
    try await ListForgettingHistory(memory, keeper: keeper)
      .delete(matching: BrowsingHistoryQuery(text: "b"), listedAt: nil)
    #expect(keeper.addresses() == [Self.page("a"), Self.page("c")])
    keeper.listChanged(list(["a", "b", "c"], at: 2), of: node)
    #expect(keeper.addresses() == [Self.page("a"), Self.page("c")], "an open tab does not bring it back")
    memory.record(Self.page("b"))
    await eventually { keeper.addresses().contains(Self.page("b")) }
    keeper.forgetLists(changedSince: nil)
    #expect(keeper.savedList(of: node, openingAt: Self.page("a")) == nil)
  }

  /// Two profiles visited the same page: deleted in one, it stays in the other's lists (#101).
  @Test func aDeletionTakesOnlyTheListsOfItsProfile() async throws {
    let world = World()
    let office = try world.sidebar.addProfile(name: "Office")
    let space = world.sidebar.addSpace(title: "Office", profile: office)
    let mine = try world.tab("a")
    let theirs = try world.sidebar.addTab(url: Self.page("a"), title: "a", in: .today(space))
    let keeper = world.keeper()
    let (own, other) = (MemoryBrowsingHistory(), MemoryBrowsingHistory())
    for history in [own, other] { for name in ["a", "b", "c"] { history.record(Self.page(name)) } }
    keeper.follow(own)
    for node in [mine, theirs] { keeper.listChanged(list(["a", "b", "c"], at: 0), of: node) }
    let library = ListForgettingHistory(other, keeper: keeper, profile: office)
    try await library.delete(matching: BrowsingHistoryQuery(text: "b"), listedAt: nil)
    #expect(keeper.addresses(of: office) == [Self.page("a"), Self.page("c")])
    #expect(keeper.addresses() == [Self.page("a"), Self.page("b"), Self.page("c")])

    keeper.listChanged(list(["a", "b", "c"], at: 1), of: mine)
    keeper.listChanged(list(["a", "b", "c"], at: 0), of: theirs)
    #expect(keeper.addresses(of: office) == [Self.page("a"), Self.page("c")], "an open tab does not bring it back")
    other.record(Self.page("b"))
    await eventually { keeper.addresses(of: office).contains(Self.page("b")) }

    keeper.forgetLists(of: office, changedSince: nil)
    #expect(keeper.savedList(of: mine, openingAt: Self.page("b")) != nil)
    #expect(keeper.flushBlocking(atMost: nil))
    #expect(names(world.store.lists[mine]) == ["a", "b", "c"])
  }

  /// "today" was also a redirect the day before, which the Library does not show, and "hop" was never anything else.
  @Test func aRedirectKeepsNoDeletedPageAndNoOtherPageGoes() async throws {
    let world = World()
    let node = try world.tab("a")
    let keeper = world.keeper([node: try saved(["a", "hop", "today"], at: 0)])
    let (engineHistory, days) = history()
    for name in ["hop", "today"] { engineHistory.record(Self.page(name), at: days[0], isListed: false) }
    let library = ListForgettingHistory(engineHistory, keeper: keeper)
    let visit = BrowsingVisit(url: Self.page("today"), title: "", visited: days[1])
    try await library.delete([visit], source: .all)
    #expect(keeper.addresses() == [Self.page("a"), Self.page("hop")])
  }

  @Test func aDayDeletedInTheLibraryTakesItsPagesFromTheLists() async throws {
    let world = World()
    let node = try world.tab("a")
    let keeper = world.keeper([node: try saved(["a", "both", "today"], at: 0)])
    let (engineHistory, days) = history()
    let library = ListForgettingHistory(engineHistory, keeper: keeper)
    let day = try #require(engineHistory.calendar.dateInterval(of: .day, for: days[1]))
    try await library.delete(matching: BrowsingHistoryQuery(interval: day), listedAt: nil)
    #expect(keeper.addresses() == [Self.page("a"), Self.page("both")])
  }

  @Test func aDeletionThatFailsLeavesTheLists() async throws {
    let world = World()
    let node = try world.tab("a")
    let keeper = world.keeper([node: try saved(["a", "today"], at: 0)])
    let (engineHistory, days) = history()
    engineHistory.isUnavailable = true
    let library = ListForgettingHistory(engineHistory, keeper: keeper)
    let visit = BrowsingVisit(url: Self.page("today"), title: "", visited: days[1])
    await #expect(throws: BrowsingHistoryError.unavailable) { try await library.delete([visit], source: .all) }
    #expect(keeper.addresses().contains(Self.page("today")))
    #expect(!keeper.needsFlush)
  }

  /// A deletion that stops halfway: what it took leaves the lists, the rest stays.
  @Test func aDeletionThatFailsHalfwayTakesWhatIsGone() async throws {
    let world = World()
    let node = try world.tab("a")
    let keeper = world.keeper([node: try saved(["a", "both", "today"], at: 0)])
    let (engineHistory, _) = history()
    let library = ListForgettingHistory(HalfDeletion(engineHistory, deletes: Self.page("today")), keeper: keeper)
    await #expect(throws: BrowsingHistoryError.unavailable) {
      try await library.delete(matching: BrowsingHistoryQuery(), listedAt: nil)
    }
    #expect(keeper.addresses() == [Self.page("a"), Self.page("both")])
  }

  private func saved(_ names: [String], at current: Int) throws -> SavedTabHistory {
    try #require(SavedTabHistory(entries: names.map { .init(url: Self.page($0), title: $0) }, current: current,
                                 changed: Date(timeIntervalSinceReferenceDate: 800_000_000)))
  }

  private func eventually(_ condition: @MainActor () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
    for _ in 0..<20_000 {
      if condition() { return }
      await Task.yield()
    }
    Issue.record("condition never became true", sourceLocation: sourceLocation)
  }
}

/// Deletes one page of what was asked and then fails.
@MainActor
private final class HalfDeletion: EngineBrowsingHistory {
  private let history: MemoryBrowsingHistory
  private let page: URL
  init(_ history: MemoryBrowsingHistory, deletes page: URL) { self.history = history; self.page = page }

  func delete(matching query: BrowsingHistoryQuery, listedAt: Date?) async throws {
    let all = try await history.visits(matching: query, after: nil, limit: 100).visits
    try await history.delete(all.filter { $0.url == page }, source: .all)
    throw BrowsingHistoryError.unavailable
  }
  func delete(_ visits: [BrowsingVisit], source: BrowsingHistorySource) async throws {
    try await history.delete(visits, source: source)
  }
  func visits(matching query: BrowsingHistoryQuery, after: BrowsingVisit?, limit: Int) async throws
    -> BrowsingHistoryPage { try await history.visits(matching: query, after: after, limit: limit) }
  func count(matching query: BrowsingHistoryQuery) async throws -> Int { try await history.count(matching: query) }
  func visited(among pages: [URL]) async throws -> Set<URL> { try await history.visited(among: pages) }
  func favicons(of pages: [URL]) async -> [URL: Data] { await history.favicons(of: pages) }
  func observe(_ handler: @escaping @MainActor () -> Void) -> EngineObservation { history.observe(handler) }
}

/// Holds what `visited(among:)` found back until `release()`.
@MainActor
private final class LateAnswers: EngineBrowsingHistory {
  private let history: MemoryBrowsingHistory
  var isHolding = false
  private(set) var held: [CheckedContinuation<Void, Never>] = []
  private(set) var answers = 0
  init(_ history: MemoryBrowsingHistory) { self.history = history }

  func release() {
    let waiting = held
    held = []
    for asker in waiting { asker.resume() }
  }

  func visited(among pages: [URL]) async throws -> Set<URL> {
    let found = try await history.visited(among: pages)
    if isHolding { await withCheckedContinuation { held.append($0) } }
    answers += 1
    return found
  }
  func delete(matching query: BrowsingHistoryQuery, listedAt: Date?) async throws {
    try await history.delete(matching: query, listedAt: listedAt)
  }
  func delete(_ visits: [BrowsingVisit], source: BrowsingHistorySource) async throws {
    try await history.delete(visits, source: source)
  }
  func visits(matching query: BrowsingHistoryQuery, after: BrowsingVisit?, limit: Int) async throws
    -> BrowsingHistoryPage { try await history.visits(matching: query, after: after, limit: limit) }
  func count(matching query: BrowsingHistoryQuery) async throws -> Int { try await history.count(matching: query) }
  func favicons(of pages: [URL]) async -> [URL: Data] { await history.favicons(of: pages) }
  func observe(_ handler: @escaping @MainActor () -> Void) -> EngineObservation { history.observe(handler) }
}
