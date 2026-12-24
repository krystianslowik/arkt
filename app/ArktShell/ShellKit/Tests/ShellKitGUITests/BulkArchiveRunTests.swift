import AppKit
import Archive
@testable import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// Closing many rows archives neighboring rows without an open page in one call (#1085). Everything else is as when each
/// row closes on its own: every test compares with a second window set that closes them one by one.
@MainActor
final class BulkArchiveRunTests: XCTestCase {
  private static let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

  private struct World {
    var sidebar = SidebarModel.Sidebar()
    var space: UUID
    var pinned: UUID
    var today: [UUID] = []

    init(today count: Int = 8) throws {
      space = sidebar.addSpace(title: "Work")
      pinned = try sidebar.addTab(url: Self.url("p"), title: "P", in: .pinned(space))
      today = try (0..<count).map { try sidebar.addTab(url: Self.url("t\($0)"), title: "T\($0)", in: .today(space)) }
    }

    static func url(_ path: String) -> URL { URL(string: "https://example.com/\(path)")! }
  }

  /// What a close left behind, without the ids that differ from run to run (parked copies, the batch).
  private struct Outcome: Equatable {
    var rows: [UUID]
    var closed: [[Closed]]
    var current: UUID?
    var otherCurrent: UUID?
    var toast: String?
  }

  private struct Closed: Equatable {
    var node: UUID
    var isArchived: Bool
    var location: SidebarLocation?
    var index: Int?
    var parked: Set<UUID>
  }

  @MainActor
  private final class Harness {
    let source: ModelSidebarSource
    let engine = InMemoryEngine()
    let set: ShellWindowSet
    let controller: ShellWindowController
    let space: UUID
    var other: ShellWindowController?
    var calls: [[UUID]] = []
    var structureChanges = 0
    private var archived: [UUID: ArchivedItem] = [:]
    private var observation: SidebarObservation?

    init(_ world: World) {
      let source = ModelSidebarSource(sidebar: world.sidebar, now: { BulkArchiveRunTests.now })
      self.source = source
      space = world.space
      set = ShellWindowSet(engine: engine, sidebar: source, hostLookup: { [engine] in engine.host(of: $0) })
      controller = set.openWindow(opensFirstTab: false)
      wire(controller)
      observation = source.observe { [unowned self] change in
        if case .structure = change { structureChanges += 1 }
      }
    }

    func openOther(showing node: UUID) {
      let window = set.openWindow(opensFirstTab: false)
      wire(window)
      window.activate(node: node)
      other = window
    }

    private func wire(_ controller: ShellWindowController) {
      controller.onArchive = { [unowned self] ids in
        calls.append(ids)
        for item in source.archive(ids, reason: .manual, at: BulkArchiveRunTests.now) { archived[item.id] = item }
      }
      controller.onReopenArchived = { [unowned self] id in
        archived.removeValue(forKey: id).flatMap { try? source.restore($0, fallbackSpace: space) }?.nodeID
      }
    }

    var rows: [UUID] { source.children(of: .today(space)) }

    /// Loads the pages of `nodes`; the last one is the current tab.
    func open(_ nodes: [UUID]) { nodes.forEach { controller.activate(node: $0) } }

    func hold(_ node: UUID) throws -> TabID {
      let tab = try XCTUnwrap(controller.tabsByNode[node])
      engine.holdClose(tab)
      return tab
    }

    /// What `closeAll` did before: every row on its own, the one with the current tab last.
    func closeOneByOne(_ nodes: [UUID]) {
      let current = controller.currentNode
      let ordered = nodes.filter { $0 != current } + nodes.filter { $0 == current }
      controller.archiveAsOneUndo {
        let archivedTabs = ordered.filter { if case .today? = source.section(containing: $0) { true } else { false } }
        ordered.forEach { controller.close(node: $0) }
        return archivedTabs.count
      }
    }

    var outcome: Outcome {
      let closed = controller.reopenStack.items.map { item -> [Closed] in
        switch item {
        case .node(let node): [Self.closed(node)]
        case .batch(let batch): batch.nodes.map(Self.closed)
        case .peek, .privatePage: []
        }
      }
      return Outcome(rows: rows, closed: closed, current: controller.currentNode, otherCurrent: other?.currentNode,
                     toast: controller.toasts.current?.text)
    }

    private static func closed(_ node: ClosedNode) -> Closed {
      Closed(node: node.node, isArchived: node.isArchived, location: node.location, index: node.index,
             parked: Set(node.parked.keys))
    }

    func tearDown() { for controller in set.controllers { controller.close() } }
  }

  private var harnesses: [Harness] = []
  private var archiveWindows: [NSWindow] = []

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  override func tearDown() async throws {
    archiveWindows.forEach { $0.close() }
    archiveWindows = []
    harnesses.forEach { $0.tearDown() }
    harnesses = []
  }

  private func makeHarness(_ world: World) -> Harness {
    let harness = Harness(world)
    harnesses.append(harness)
    return harness
  }

  /// Closes `nodes` with `closeAll` in one harness and one by one in another, both prepared by `prepare`, and expects the
  /// same outcome after the close and after one undo, which puts the rows in their old places (`comeBackInPlace`).
  /// Returns the first harness.
  @discardableResult
  private func assertClosesAsOneByOne(
    _ world: World, _ nodes: [UUID], comeBackInPlace: Bool = true, after prepare: (Harness) throws -> Void,
    line: UInt = #line
  ) throws -> Harness {
    let (runs, single) = (makeHarness(world), makeHarness(world))
    try prepare(runs)
    try prepare(single)
    let before = runs.rows
    XCTAssertEqual(before, single.rows, "fixture", line: line)

    runs.controller.closeAll(nodes)
    single.closeOneByOne(nodes)
    XCTAssertEqual(runs.outcome, single.outcome, line: line)
    XCTAssertEqual(runs.controller.reopenStack.items.count, 1, "one undo unit", line: line)
    XCTAssertLessThanOrEqual(runs.calls.count, single.calls.count, line: line)

    XCTAssertTrue(runs.controller.reopenClosed(), line: line)
    XCTAssertTrue(single.controller.reopenClosed(), line: line)
    XCTAssertEqual(runs.outcome, single.outcome, "after the undo", line: line)
    if comeBackInPlace { XCTAssertEqual(runs.rows, before, "every row at its place", line: line) }
    return runs
  }

  // MARK: - Runs

  func testAClearOfRowsWithoutPagesIsOneArchiveCall() throws {
    let world = try World()
    let harness = makeHarness(world)
    harness.open([world.today[2]])
    let left = world.today.filter { $0 != world.today[2] }
    harness.structureChanges = 0

    harness.controller.archiveToday(harness.controller.todayRows(of: world.space, scope: .all))

    XCTAssertEqual(harness.calls, [left])
    XCTAssertEqual(harness.structureChanges, 1, "the sidebar changes once")
    XCTAssertEqual(harness.rows, [world.today[2]])
    XCTAssertEqual(harness.controller.toasts.current?.text, "Archived 7 tabs")
    XCTAssertTrue(harness.controller.reopenClosed())
    XCTAssertEqual(harness.rows, world.today)
    XCTAssertFalse(harness.controller.reopenClosed(), "one undo unit")
  }

  /// A row with an open page closes on its own, in its turn, so the order of the closes is the one it was.
  func testRowsWithOpenPagesSplitTheRuns() throws {
    let world = try World()
    let today = world.today
    let harness = try assertClosesAsOneByOne(world, Array(today[1...])) { $0.open([today[3], today[5], today[0]]) }
    XCTAssertEqual(harness.calls, [[today[1], today[2]], [today[3]], [today[4]], [today[5]], [today[6], today[7]]])
  }

  /// Undo shows the row that closed last when its page was open: that stays the same row.
  func testUndoShowsTheSameRow() throws {
    let world = try World()
    let today = world.today
    for open in [[today[7], today[0]], [today[2], today[0]], [today[2], today[7], today[0]]] {
      try assertClosesAsOneByOne(world, Array(today[1...])) { $0.open(open) }
    }
  }

  func testTheRowWithTheCurrentTabStillClosesLast() throws {
    let world = try World()
    let today = world.today
    let harness = try assertClosesAsOneByOne(world, Array(today[1...5])) { $0.open([today[3]]) }
    XCTAssertEqual(harness.calls, [[today[1], today[2], today[4], today[5]], [today[3]]])
  }

  /// A pinned row keeps its row and only closes its page; splits go whole.
  func testPinnedRowsAndSplitsCloseAsBefore() throws {
    var world = try World()
    let split = try world.sidebar.addSplit(orientation: .horizontal, widthFactors: [0.5, 0.5], in: .today(world.space))
    for pane in ["l", "r"] { try world.sidebar.addTab(url: World.url(pane), title: pane, in: .split(split)) }
    let nodes = [world.pinned] + world.today[1...3] + [split]
    let harness = makeHarness(world)
    harness.open([world.pinned, world.today[0]])
    let before = harness.rows

    harness.controller.closeAll(nodes)

    XCTAssertEqual(harness.calls, [Array(nodes[1...])])
    XCTAssertNotNil(harness.source.node(world.pinned))
    XCTAssertNil(harness.controller.tabsByNode[world.pinned], "its page closed")
    XCTAssertEqual(harness.controller.toasts.current?.text, "Archived 5 tabs")
    XCTAssertTrue(harness.controller.reopenClosed())
    XCTAssertEqual(harness.rows, before)
  }

  /// A selected pane stands for its whole split: the split goes in the run once, and an undo gives it back with its
  /// panes and widths.
  func testASelectedPaneTakesItsWholeSplit() throws {
    var world = try World()
    let split = try world.sidebar.addSplit(orientation: .horizontal, widthFactors: [0.7, 0.3], in: .today(world.space))
    let panes = try ["l", "r"].map { try world.sidebar.addTab(url: World.url($0), title: $0, in: .split(split)) }
    let today = world.today
    for selected in [[panes[1]], panes] {
      let harness = makeHarness(world)
      harness.open([today[0]])
      let (rows, layout) = (harness.rows, harness.source.node(split))

      harness.controller.closeAll([today[1]] + selected + [today[2]])

      XCTAssertEqual(harness.calls, [[today[1], split, today[2]]])
      XCTAssertNil(harness.source.node(split))
      XCTAssertTrue(harness.controller.reopenClosed())
      XCTAssertEqual(harness.rows, rows)
      XCTAssertEqual(harness.source.children(of: .split(split)), panes)
      XCTAssertEqual(harness.source.node(split), layout, "the widths")
    }
  }

  /// A pinned row without an open page has nothing to close and never goes to the Archive with its neighbors.
  func testAPinnedRowWithoutAPageStays() throws {
    let world = try World()
    let harness = try assertClosesAsOneByOne(world, [world.pinned] + world.today[1...3]) { $0.open([world.today[0]]) }
    XCTAssertEqual(harness.calls, [Array(world.today[1...3])])
    XCTAssertNotNil(harness.source.node(world.pinned))
  }

  /// A row that already waits for its page is left alone, also when the page went to another window meanwhile.
  func testARowThatAlreadyWaitsIsLeftAlone() throws {
    let world = try World()
    let harness = makeHarness(world)
    harness.open([world.today[0]])
    harness.controller.pendingArchives[world.today[2]] = .init(tabs: [], heldCurrent: false, space: world.space)

    harness.controller.closeAll(Array(world.today[1...3]))

    XCTAssertEqual(harness.calls, [[world.today[1]], [world.today[3]]])
    XCTAssertNotNil(harness.source.node(world.today[2]))
  }

  /// Every page open: each closes on its own, with no more archive calls than before.
  func testRowsThatAllHaveOpenPagesCloseOneByOne() throws {
    let world = try World()
    let today = world.today
    let harness = try assertClosesAsOneByOne(world, Array(today[1...])) { $0.open(today.reversed()) }
    XCTAssertEqual(harness.calls, today[1...].map { [$0] })
  }

  // MARK: - Leave-site prompts

  func testAHeldRowStaysUntilItsPromptIsAnswered() throws {
    let world = try World()
    let today = world.today
    for leaves in [true, false] {
      let (runs, single) = (makeHarness(world), makeHarness(world))
      var held: [TabID] = []
      for harness in [runs, single] {
        harness.open([today[3], today[0]])
        held.append(try harness.hold(today[3]))
      }
      runs.controller.closeAll(Array(today[1...]))
      single.closeOneByOne(Array(today[1...]))
      XCTAssertEqual(runs.rows, [today[0], today[3]], "the row waits for the answer")
      XCTAssertEqual(runs.calls, [[today[1], today[2]], Array(today[4...])])
      XCTAssertEqual(runs.outcome, single.outcome)

      XCTAssertTrue(runs.engine.answerDialog(held[0], accept: leaves))
      XCTAssertTrue(single.engine.answerDialog(held[1], accept: leaves))
      XCTAssertEqual(runs.rows, leaves ? [today[0]] : [today[0], today[3]])
      XCTAssertEqual(runs.outcome, single.outcome)

      XCTAssertTrue(runs.controller.reopenClosed())
      XCTAssertTrue(single.controller.reopenClosed())
      XCTAssertEqual(runs.outcome, single.outcome, "after the undo")
      XCTAssertEqual(Set(runs.rows), Set(today))
      if !leaves { XCTAssertEqual(runs.rows, today) }     // a row that left after its prompt comes back lower, as before
    }
  }

  // MARK: - Other windows

  /// A row that another window shows, in the middle of a run: its page there closes with it, as before.
  func testARunWithARowAnotherWindowShows() throws {
    let world = try World()
    let today = world.today
    let harness = try assertClosesAsOneByOne(world, Array(today[1...])) {
      $0.open([today[0]])
      $0.openOther(showing: today[4])
    }
    XCTAssertEqual(harness.calls, [Array(today[1...])])
  }

  // MARK: - The Archive

  /// The Archive lists a Clear as when each row closed on its own: the row closed last on top. Here in an open window
  /// while the entries wait for the store, and again once they are stored.
  func testAnOpenArchiveListsTheRowClosedLastOnTop() async throws {
    let scene = try makeArchiveScene()
    scene.archive.show()
    await scene.archive.pendingLoad?.value
    XCTAssertEqual(scene.archive.rows, [])
    await scene.store.holdAdds()

    let closed = scene.clear()
    XCTAssertEqual(closed.count, 21, "all but the current tab, with the folders")
    await scene.archive.pendingLoad?.value

    XCTAssertTrue(scene.coordinator.hasPendingWrites, "fixture: the store has nothing yet")
    XCTAssertEqual(scene.archive.rows.map(\.id), closed.reversed())

    await scene.store.releaseAdds()
    let written = await scene.coordinator.flush()
    XCTAssertTrue(written)
    await scene.archive.reload()
    XCTAssertEqual(scene.archive.rows.map(\.id), closed.reversed(), "the same once stored")
  }

  /// The same in a window that loads only after the entries are stored.
  func testTheStoredArchiveListsTheRowClosedLastOnTop() async throws {
    let scene = try makeArchiveScene()
    let closed = scene.clear()
    let written = await scene.coordinator.flush()
    XCTAssertTrue(written)
    XCTAssertFalse(scene.coordinator.hasPendingWrites)

    await scene.archive.reload()

    XCTAssertEqual(scene.archive.rows.map(\.id), closed.reversed())
  }

  /// A window with 20 Today rows and two folders, three of the rows with open pages, and an Archive over a store. One
  /// long run, as few equal dates would come out in order by chance.
  private func makeArchiveScene() throws -> ArchiveScene {
    var world = try World(today: 20)
    for name in ["F0", "F1"] {
      let folder = try world.sidebar.addFolder(title: name, in: .today(world.space))
      try world.sidebar.addTab(url: World.url(name), title: name, in: .folder(folder))
    }
    let harness = makeHarness(world)
    let scene = ArchiveScene(harness)
    if let window = scene.archive.window { archiveWindows.append(window) }
    harness.open([world.today[3], world.today[5], world.today[0]])
    return scene
  }

  @MainActor
  private final class ArchiveScene {
    let harness: Harness
    let store = SortedArchiveStore()
    let coordinator: ArchiveCoordinator
    let archive: ArchiveWindowController

    init(_ harness: Harness) {
      self.harness = harness
      let clock = StepClock(BulkArchiveRunTests.now)
      let coordinator = ArchiveCoordinator(source: harness.source, store: store, now: { clock.next() })
      self.coordinator = coordinator
      archive = ArchiveWindowController(dataSource: ArchiveListModel(
        source: harness.source, store: store, coordinator: coordinator, now: { clock.now }))
      harness.controller.onArchive = { [unowned harness] ids in
        harness.calls.append(ids)
        coordinator.archive(ids, reason: .manual)
      }
    }

    /// Clears Today and returns the rows in the order they closed: the folders, two runs, and two rows on their own.
    func clear() -> [UUID] {
      harness.controller.archiveToday(harness.controller.todayRows(of: harness.space, scope: .all))
      XCTAssertEqual(harness.calls.filter { $0.count > 1 }.count, 3, "the folders and two runs: \(harness.calls)")
      return harness.calls.flatMap { $0 }
    }
  }

  // MARK: - Folders

  /// A selected tab inside a Today folder goes in the run with its neighbors. Undo leaves the rows as when each closed
  /// on its own: the tab on top of Today and not back in its folder, so a row put back after it, at its old index,
  /// comes one place too high.
  func testATabInsideAFolderClosesAsBefore() throws {
    var world = try World()
    let folder = try world.sidebar.addFolder(title: "F", in: .today(world.space))
    let inside = try world.sidebar.addTab(url: World.url("in"), title: "In", in: .folder(folder))
    let today = world.today
    let harness = try assertClosesAsOneByOne(world, [today[1], inside, today[2]], comeBackInPlace: false) {
      $0.open([today[0]])
    }
    XCTAssertEqual(harness.calls, [[today[1], inside, today[2]]])
    XCTAssertEqual(harness.source.children(of: .folder(folder)), [])
    let others = world.sidebar.children(of: .today(world.space)).filter { $0 != today[0] && $0 != today[1] }
    XCTAssertEqual(harness.rows, [inside, today[1], today[0]] + others)
  }

  /// Today folders come back at their places when a row between them stays.
  func testFoldersComeBackAroundARowThatStays() throws {
    var world = try World(today: 0)
    var rows: [UUID] = []
    for name in ["F0", "T0", "F1", "T1", "F2"] {
      if name.hasPrefix("F") {
        let folder = try world.sidebar.addFolder(title: name, in: .today(world.space))
        try world.sidebar.addTab(url: World.url(name), title: name, in: .folder(folder))
        rows.append(folder)
      } else {
        rows.append(try world.sidebar.addTab(url: World.url(name), title: name, in: .today(world.space)))
      }
    }
    let harness = makeHarness(world)
    harness.open([rows[1]])

    harness.controller.archiveToday(harness.controller.todayRows(of: world.space, scope: .all))
    XCTAssertEqual(harness.rows, [rows[1]])
    XCTAssertTrue(harness.controller.reopenClosed())

    XCTAssertEqual(harness.rows, rows)
  }
}

/// Each close comes later than the one before.
@MainActor
private final class StepClock {
  private(set) var now: Date
  init(_ now: Date) { self.now = now }

  func next() -> Date {
    now += 0.01
    return now
  }
}

/// Sorts as `Persistence.ArchiveStore` does, which tests here cannot link: newest first, equal dates by id.
private actor SortedArchiveStore: ArchiveStoring {
  private var stored: [UUID: ArchivedItem] = [:]
  private var holdsAdds = false
  private var held: [CheckedContinuation<Void, Never>] = []

  func holdAdds() { holdsAdds = true }

  func releaseAdds() {
    holdsAdds = false
    held.forEach { $0.resume() }
    held = []
  }

  func add(_ items: [ArchivedItem], onConflict policy: ArchiveConflictPolicy) async throws -> Int {
    if holdsAdds { await withCheckedContinuation { held.append($0) } }
    for item in items { stored[item.id] = item }
    return items.count
  }

  func items(matching filter: ArchiveFilter, limit: Int?) async throws -> ArchivePage {
    let items = stored.values.filter(filter.matches).sorted {
      $0.archivedAt != $1.archivedAt ? $0.archivedAt > $1.archivedAt : $0.id.uuidString < $1.id.uuidString
    }
    return ArchivePage(items: Array(items.prefix(limit ?? items.count)), unreadable: 0)
  }

  func count(matching filter: ArchiveFilter) async throws -> Int { stored.values.filter(filter.matches).count }
  func remove(_ ids: [NodeID]) async throws { for id in ids { stored[id] = nil } }
  func removeAll() async throws { stored = [:] }
}
