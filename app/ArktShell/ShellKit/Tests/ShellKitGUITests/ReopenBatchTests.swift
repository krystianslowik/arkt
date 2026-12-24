import AppKit
import Archive
import CoreBridge
import CoreTestSupport
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// One undo brings a whole batch back in one sidebar change (#1105), with the same result as row by row.
@MainActor
final class ReopenBatchTests: XCTestCase {
  private static let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
  nonisolated private static func url(_ path: String) -> URL { URL(string: "https://example.com/\(path)")! }

  /// Two Spaces; "Work" has a pinned tab, Today tabs, a folder with a folder in it, and two splits.
  private struct World {
    let sidebar: SidebarModel.Sidebar
    let names: [UUID: String]
    let work: UUID, home: UUID, folder: UUID, inner: UUID, splits: [UUID]

    init() throws {
      var sidebar = SidebarModel.Sidebar()
      let work = sidebar.addSpace(title: "Work")
      let home = sidebar.addSpace(title: "Home")
      func addTabs(_ names: String..., to location: SidebarModel.Location) throws {
        for name in names { _ = try sidebar.addTab(url: ReopenBatchTests.url(name), title: name, in: location) }
      }
      try addTabs("p", to: .pinned(work))
      try addTabs("t0", "t1", "t2", "t3", to: .today(work))
      let folder = try sidebar.addFolder(title: "F", in: .today(work))
      try addTabs("f0", "f1", "f2", to: .folder(folder))
      let inner = try sidebar.addFolder(title: "G", in: .folder(folder))
      try addTabs("g0", "g1", to: .folder(inner))
      try addTabs("t4", to: .today(work))
      let three = try sidebar.addSplit(orientation: .horizontal, widthFactors: [0.5, 0.3, 0.2], in: .today(work))
      try addTabs("s0", "s1", "s2", to: .split(three))
      try addTabs("t5", to: .today(work))
      let two = try sidebar.addSplit(orientation: .vertical, widthFactors: [0.6, 0.4], in: .today(work))
      try addTabs("r0", "r1", to: .split(two))
      try addTabs("t6", "t7", "t8", to: .today(work))
      try addTabs("h0", "h1", to: .today(home))
      names = sidebar.nodes.mapValues { node in
        switch node.kind {
        case .tab(let tab): tab.title
        case .folder(let folder): folder.title
        case .split: node.id == three ? "S" : "R"
        }
      }
      (self.sidebar, self.work, self.home, self.folder, self.inner) = (sidebar, work, home, folder, inner)
      splits = [three, two]
    }
  }

  @MainActor
  private final class Harness {
    let world: World
    let source: ModelSidebarSource
    let engine = InMemoryEngine()
    let store = FakeArchiveStore()
    let controller: ShellWindowController
    let coordinator: ArchiveCoordinator
    var archived: [ArchivedItem] = []
    var saves = 0

    init(_ world: World) {
      self.world = world
      source = ModelSidebarSource(sidebar: world.sidebar, now: { ReopenBatchTests.now })
      controller = ShellWindowController(engine: engine, sidebar: source)
      controller.window?.setFrame(NSRect(x: 0, y: 0, width: 1200, height: 800), display: false)
      coordinator = ArchiveCoordinator(source: source, store: store, now: { ReopenBatchTests.now })
      coordinator.heldForReopen = { [weak controller] in controller?.archivedRowsToReopen ?? [] }
      controller.onArchive = { [unowned self] in archived += coordinator.archive($0, reason: .manual) }
      reopenAsOneBatch()
    }

    /// Undoes row by row, as before #1105: each restore lands on top of Today, then the row moves to its place.
    func reopenRowByRow() {
      controller.onReopenArchived = { [unowned self] rows in
        var places = ReturnPlaces()
        var nodes: [UUID: UUID] = [:]
        for row in rows where source.node(row.node) == nil {
          let alone = ReturningRow(node: row.node)
          guard let node = coordinator.restoreRecent([alone], fallbackSpace: controller.currentSpace)[row.node]?.nodeID
          else { continue }
          nodes[row.node] = node
          move(node, to: row, places: &places)
        }
        return nodes
      }
    }

    private func move(_ node: UUID, to row: ReturningRow, places: inout ReturnPlaces) {
      guard let location = row.location else { return }
      let parent = source.parent(of: node)
      switch location {
      case .today: guard parent == location else { return }
      case .folder(let folder): guard case .folder? = source.node(folder) else { return }
      case .pinned, .favorites, .split: return
      }
      var others = source.children(of: location)
      let current = parent == location ? others.firstIndex(of: node) : nil
      if let current { others.remove(at: current) }
      guard let target = places.index(for: row.node, order: row.order, at: location, among: others),
            target != current else { return }
      try? source.moveNode(node, to: location, at: current.map { target > $0 } == true ? target + 1 : target)
    }

    func reopenAsOneBatch() {
      controller.onReopenArchived = { [unowned self] in
        coordinator.restoreRecent($0, fallbackSpace: controller.currentSpace).mapValues(\.nodeID)
      }
    }

    func name(_ id: UUID) -> String {
      if let name = world.names[id] { return name }
      return switch source.sidebar.nodes[id]?.kind {
      case .tab(let tab)?: tab.title
      case .folder(let folder)?: folder.title
      case .split?: "split"
      case nil: "gone"
      }
    }

    private func tree(_ location: SidebarModel.Location) -> String {
      source.sidebar.children(of: location).map { id in
        switch source.sidebar.nodes[id]?.kind {
        case .folder?: return "\(name(id))[\(tree(.folder(id)))]"
        case .split(let split)?:
          let shares = split.widthFactors.map { String(format: "%.3f", $0) }.joined(separator: ",")
          return "\(name(id)){\(tree(.split(id)))|\(shares)}"
        default: return name(id)
        }
      }.joined(separator: " ")
    }

    private func list(_ ids: some Sequence<UUID>) -> String { ids.map(name).sorted().joined(separator: " ") }

    /// The rows the sidebar shows, so open folders and tabs that peek out of closed ones count too.
    private var rows: String {
      guard let outline = controller.sidebarController.currentPage?.outlineController.outlineView else { return "" }
      return (0..<outline.numberOfRows).compactMap { (outline.item(atRow: $0) as? OutlineItem)?.nodeID }
        .map(name).joined(separator: " ")
    }

    /// Everything an undo may change, by name.
    var state: String {
      let spaces = source.spaceOrder.map { "pinned(\(tree(.pinned($0)))) today(\(tree(.today($0))))" }
      return spaces.joined(separator: " / ")
        + " ; current \(controller.currentNode.map(name) ?? "none") ; shown \(list(controller.visibleNodes))"
        + " ; loaded \(list(controller.tabsByNode.keys)) ; parked \(controller.parkedTabs.count)"
        + " ; rows \(rows)"
        + " ; selected \(list(controller.sidebarController.selectedNodes))"
        + " ; pending \(coordinator.pendingItems.map { name($0.id) }.joined(separator: " "))"
        + " ; saved with \(list(coordinator.restoredInStore)) ; held \(list(controller.archivedRowsToReopen))"
    }

    func settle() async {
      while controller.splitState.resyncPending { await Task.yield() }
    }

    func drain() async {
      while coordinator.hasPendingWrites { await Task.yield() }
    }

    func save() {
      saves += 1
      coordinator.sidebarSaveStarted(saves)
      coordinator.sidebarSaveSucceeded(saves)
    }
  }

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  /// Opens pages, closes batches of any rows, changes the sidebar in between, then undoes everything. Returns the state
  /// after each undo and, after a save, what the Archive holds.
  private func run(seed: Int, on harness: Harness) async throws -> [String] {
    var random = SeededGenerator(state: UInt64(seed))
    let (controller, source, world) = (harness.controller, harness.source, harness.world)
    let named = world.names.sorted { $0.value < $1.value }.map(\.key)
    func isIn(_ id: UUID) -> Bool { source.node(id) != nil }
    func isToday(_ id: UUID) -> Bool {
      if case .today? = source.section(containing: id) { true } else { false }
    }
    for id in named.shuffled(using: &random).prefix(Int.random(in: 0...5, using: &random)) {
      if case .tab? = source.node(id) { controller.activate(node: id) }
      await harness.settle()
    }
    let closed = [world.folder, world.inner].filter { _ in Bool.random(using: &random) }
    for folder in closed {
      controller.sidebarController.currentPage?.outlineController.toggleFolder(folder, animated: false)
    }
    for _ in 0..<Int.random(in: 1...3, using: &random) {
      let share = Int.random(in: 2...5, using: &random)
      var chosen = named.filter { isToday($0) && Int.random(in: 0..<share, using: &random) == 0 }
      if Bool.random(using: &random) { chosen.shuffle(using: &random) }
      switch Int.random(in: 0..<4, using: &random) {
      case 0:
        controller.closeAll(chosen)
      case 1:
        let items = harness.coordinator.archive(chosen, reason: .auto)
        harness.archived += items
        controller.rememberAutoArchived(items.map(\.id), toast: nil)
      default:                                                    // panes and rows inside folders too
        controller.archiveAsOneUndo {
          for id in chosen where isIn(id) { controller.close(node: id) }
          return chosen.count
        }
      }
      await harness.settle()
      if Bool.random(using: &random) { await harness.drain() }
      switch Int.random(in: 0..<9, using: &random) {
      case 0: source.removeNode(world.folder)
      case 1: source.removeNode(world.inner)
      // Not with a closed folder (#1149): the sidebar then no longer shows every tab that comes into it, undo or not.
      case 2 where closed.isEmpty: try? source.moveNode(world.folder, to: .pinned(world.work), at: 0)
      case 3: try? source.moveNode(world.folder, to: .today(world.home), at: 1)
      case 4: _ = try? source.separateSplit(world.splits[0])
      case 5:
        if let item = harness.archived.randomElement(using: &random) {
          _ = try? harness.coordinator.restore(item, fallbackSpace: world.work)
        }
      case 6: _ = try source.addTab(url: Self.url("new"), title: "new\(harness.saves)", in: .today(world.work), at: 0)
      case 7: harness.save()
      default: break
      }
      await harness.settle()
    }
    if Int.random(in: 0..<8, using: &random) == 0 { harness.archived += harness.coordinator.removeSpace(world.work) }
    if Bool.random(using: &random) { await harness.drain() }
    await harness.settle()
    var states = [harness.state]
    while controller.reopenClosed() {
      await harness.settle()
      states.append(harness.state)
    }
    harness.save()
    await harness.drain()
    states.append("archive " + (await harness.store.stored.keys.map(harness.name).sorted().joined(separator: " ")))
    states.append(harness.state)
    return states
  }

  func testABatchComesBackAsItDoesRowByRow() async throws {
    for seed in 1...60 {
      let world = try World()
      let (batch, single) = (Harness(world), Harness(world))
      single.reopenRowByRow()
      let actual = try await run(seed: seed, on: batch)
      let expected = try await run(seed: seed, on: single)
      XCTAssertEqual(actual, expected, "seed \(seed)")
      batch.controller.close()
      single.controller.close()
    }
  }

  /// Each row gets its own page back, and a pane goes into its split, wherever the panes are in the batch.
  func testRowsAndPanesOfOneBatchGetTheirPagesAndPlacesBack() async throws {
    for names in [["t1", "s1", "t5"], ["s1", "t1", "t5"], ["t1", "s0", "f1", "t5"], ["t1", "f1", "t5", "s1"]] {
      let harness = Harness(try World())
      let (controller, world) = (harness.controller, harness.world)
      let nodes = try names.map { name in try XCTUnwrap(world.names.first { $0.value == name }?.key) }
      for node in nodes {
        controller.activate(node: node)
        await harness.settle()
      }
      let before = harness.source.sidebar
      controller.archiveAsOneUndo {
        for node in nodes { controller.close(node: node) }
        return nodes.count
      }
      await harness.settle()
      XCTAssertTrue(nodes.allSatisfy { harness.source.node($0) == nil }, "fixture: all closed")
      let open = Set(controller.tabsByNode.keys)                  // also the tab that became current

      XCTAssertTrue(controller.reopenClosed())
      await harness.settle()
      XCTAssertEqual(harness.source.sidebar, before, "\(names)")
      XCTAssertEqual(Set(controller.tabsByNode.keys), open.union(nodes), "\(names): no page is lost, none loads")
      XCTAssertEqual(controller.currentNode, nodes.last, "\(names)")
      XCTAssertTrue(controller.parkedTabs.isEmpty, "\(names)")
      controller.close()
    }
  }

  // MARK: - One sidebar change

  /// How often the sidebar changed while `body` ran.
  private func changes(of harness: Harness, _ body: () -> Void) -> Int {
    var count = 0
    harness.source.onDidChange = { _ in count += 1 }
    body()
    harness.source.onDidChange = nil
    return count
  }

  func testAnUndoOfAClearIsOneSidebarChange() throws {
    let harness = Harness(try World())
    defer { harness.controller.close() }
    let before = harness.source.sidebar
    harness.controller.clearToday(harness.world.work)
    XCTAssertNotEqual(harness.source.sidebar, before)

    XCTAssertEqual(changes(of: harness) { XCTAssertTrue(harness.controller.reopenClosed()) }, 1)
    XCTAssertEqual(harness.source.sidebar, before)
  }

  func testAnUndoOfAnAutoArchivePassIsOneSidebarChange() throws {
    let harness = Harness(try World())
    defer { harness.controller.close() }
    let today = harness.source.children(of: .today(harness.world.work))
    let archived = harness.coordinator.archive([today[1], today[3]], reason: .auto)
    harness.controller.rememberAutoArchived(archived.map(\.id), toast: nil)

    XCTAssertEqual(changes(of: harness) { XCTAssertTrue(harness.controller.reopenClosed()) }, 1)
    XCTAssertEqual(harness.source.children(of: .today(harness.world.work)),
                   [today[1], today[3], today[0], today[2]] + today[4...], "on top of Today, in the order they had")
  }
}

/// SplitMix64: the same numbers in every run.
private struct SeededGenerator: RandomNumberGenerator {
  var state: UInt64

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var value = state
    value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
    value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
    return value ^ (value >> 31)
  }
}
