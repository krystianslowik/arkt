import AppKit
import Archive
import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// An undo puts closed rows back between their old neighbors, whatever came, left or closed in between (#1095, #1109,
/// #1117).
@MainActor
final class ReopenPlacesTests: XCTestCase {
  private static let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
  private static func url(_ path: String) -> URL { URL(string: "https://example.com/\(path)")! }

  /// A pinned tab, which is shown, and eight Today tabs without open pages.
  @MainActor
  private final class Harness {
    let source: ModelSidebarSource
    let engine = InMemoryEngine()
    let controller: ShellWindowController
    let space: UUID
    let otherSpace: UUID
    let pinned: UUID
    let today: [UUID]
    private var archived: [UUID: ArchivedItem] = [:]

    init() throws {
      var sidebar = SidebarModel.Sidebar()
      let space = sidebar.addSpace(title: "Work")
      self.space = space
      otherSpace = sidebar.addSpace(title: "Home")
      pinned = try sidebar.addTab(url: ReopenPlacesTests.url("p"), title: "P", in: .pinned(space))
      today = try (0..<8).map {
        try sidebar.addTab(url: ReopenPlacesTests.url("t\($0)"), title: "T\($0)", in: .today(space))
      }
      let source = ModelSidebarSource(sidebar: sidebar, now: { ReopenPlacesTests.now })
      self.source = source
      controller = ShellWindowController(engine: engine, sidebar: source)
      controller.onArchive = { [unowned self] ids in
        for item in source.archive(ids, reason: .manual, at: ReopenPlacesTests.now) { archived[item.id] = item }
      }
      controller.onReopenArchived = { [unowned self] rows in
        let back = source.restore(rows, from: archived, fallbackSpace: space)
        back.keys.forEach { archived[$0] = nil }
        return back.mapValues(\.nodeID)
      }
      controller.activate(node: pinned)
    }

    var rows: [UUID] { source.children(of: .today(space)) }

    @discardableResult
    func addTab(_ title: String = "New") throws -> UUID {
      try source.addTab(url: ReopenPlacesTests.url(title), title: title, in: .today(space), at: 0)
    }

    /// Opens the page of `node`, which then asks before it closes. The pinned tab stays the shown one.
    func hold(_ node: UUID) throws -> TabID {
      controller.activate(node: node)
      let tab = try XCTUnwrap(controller.tabsByNode[node])
      controller.activate(node: pinned)
      engine.holdClose(tab)
      return tab
    }
  }

  private var harnesses: [Harness] = []

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  override func tearDown() async throws {
    harnesses.forEach { $0.controller.close() }
    harnesses = []
  }

  private func makeHarness() throws -> Harness {
    let harness = try Harness()
    harnesses.append(harness)
    return harness
  }

  // MARK: - New rows (#1117)

  func testATabComesBackBetweenItsNeighborsBelowANewTab() throws {
    let harness = try makeHarness()
    harness.controller.close(node: harness.today[1])
    let new = try harness.addTab()
    XCTAssertTrue(harness.controller.reopenClosed())
    XCTAssertEqual(harness.rows, [new] + harness.today)
  }

  func testAClearComesBackBelowNewTabs() throws {
    let harness = try makeHarness()
    harness.controller.closeAll(Array(harness.today[1...6]))
    let first = try harness.addTab("First")
    let second = try harness.addTab("Second")
    XCTAssertTrue(harness.controller.reopenClosed())
    XCTAssertEqual(harness.rows, [second, first] + harness.today)
  }

  // MARK: - Leave-site prompts (#1095)

  func testTwoRowsThatAskedComeBackInPlaceWhateverIsAnsweredFirst() throws {
    for answers in [[0, 1], [1, 0]] {
      for leaves in [[true, true], [true, false], [false, true], [false, false]] {
        let harness = try makeHarness()
        let today = harness.today
        let held = [try harness.hold(today[2]), try harness.hold(today[5])]
        harness.controller.closeAll(Array(today[1...]))
        XCTAssertEqual(harness.rows, [today[0], today[2], today[5]], "fixture: both wait")

        for index in answers { XCTAssertTrue(harness.engine.answerDialog(held[index], accept: leaves[index])) }
        XCTAssertTrue(harness.controller.reopenClosed())
        XCTAssertEqual(harness.rows, today, "answers \(answers), leaves \(leaves)")
      }
    }
  }

  func testALeaveAfterAnotherCloseStillEndsInPlace() throws {
    let harness = try makeHarness()
    let today = harness.today
    let held = try harness.hold(today[3])
    harness.controller.closeAll(Array(today[1...5]))
    harness.controller.close(node: today[6])
    XCTAssertTrue(harness.engine.answerDialog(held, accept: true))
    XCTAssertEqual(harness.rows, [today[0], today[7]])

    XCTAssertTrue(harness.controller.reopenClosed())
    XCTAssertEqual(harness.rows, [today[0], today[6], today[7]])
    XCTAssertTrue(harness.controller.reopenClosed())
    XCTAssertEqual(harness.rows, today)
  }

  // MARK: - Folders (#1109)

  private func addFolder(to harness: Harness) throws -> (folder: UUID, tabs: [UUID]) {
    let folder = try harness.source.addFolder(title: "F", in: .today(harness.space), at: 3)
    let tabs = try ["a", "b", "c"].map {
      try harness.source.addTab(url: Self.url($0), title: $0, in: .folder(folder), at: nil)
    }
    return (folder, tabs)
  }

  func testATabComesBackIntoItsFolderBetweenItsNeighbors() throws {
    let harness = try makeHarness()
    let (folder, tabs) = try addFolder(to: harness)
    let before = harness.rows
    harness.controller.closeAll([harness.today[1], tabs[1], harness.today[4]])
    let new = try harness.source.addTab(url: Self.url("n"), title: "N", in: .folder(folder), at: 0)

    XCTAssertTrue(harness.controller.reopenClosed())
    XCTAssertEqual(harness.rows, before)
    XCTAssertEqual(harness.source.children(of: .folder(folder)), [new] + tabs)
  }

  func testWithoutItsFolderATabComesBackOnTopAndTheOthersInPlace() throws {
    let harness = try makeHarness()
    let (folder, tabs) = try addFolder(to: harness)
    harness.controller.closeAll([harness.today[1], tabs[1], harness.today[4]])
    harness.source.removeNode(folder)

    XCTAssertTrue(harness.controller.reopenClosed())
    XCTAssertEqual(harness.rows, [tabs[1]] + harness.today)
  }

  /// The tab follows its folder to Pinned or to another Space.
  func testATabComesBackIntoItsFolderWhereverThatIsNow() throws {
    for toPinned in [true, false] {
      let harness = try makeHarness()
      let (folder, tabs) = try addFolder(to: harness)
      harness.controller.close(node: tabs[1])
      let place: SidebarLocation = toPinned ? .pinned(harness.space) : .today(harness.otherSpace)
      try harness.source.moveNode(folder, to: place, at: 0)

      XCTAssertTrue(harness.controller.reopenClosed())
      XCTAssertEqual(harness.source.parent(of: folder), place)
      XCTAssertEqual(harness.source.children(of: .folder(folder)), tabs)
      XCTAssertEqual(harness.rows, harness.today)
    }
  }

  // MARK: - Missing neighbors

  /// A neighbor that is pinned now does not count: the next one does.
  func testANeighborInAnotherSectionDoesNotCount() throws {
    let harness = try makeHarness()
    let today = harness.today
    harness.controller.close(node: today[3])
    try harness.source.moveNode(today[2], to: .pinned(harness.space), at: 0)
    let new = try harness.addTab()

    XCTAssertTrue(harness.controller.reopenClosed())
    XCTAssertEqual(harness.rows, [new, today[0], today[1], today[3]] + today[4...])
  }

  /// With every old neighbor gone the row takes its old number, or the end when there are fewer rows.
  func testWithoutAnyNeighborTheRowTakesItsOldNumber() throws {
    for count in [1, 4] {
      let harness = try makeHarness()
      let today = harness.today
      harness.controller.close(node: today[2])
      for row in today where row != today[2] { harness.source.removeNode(row) }
      var new = try (0..<count).map { try harness.addTab("N\($0)") }
      new.reverse()

      XCTAssertTrue(harness.controller.reopenClosed())
      XCTAssertEqual(harness.rows, Array(new.prefix(2)) + [today[2]] + new.dropFirst(2))
    }
  }

  // MARK: - An older close undone first (#1119)

  /// The Undo of an older batch while a newer one is still closed, then the newer one: every row is back in order.
  func testAnOlderBatchUndoneFirstLeavesTheOrderAsItWas() throws {
    let harness = try makeHarness()
    let today = harness.today
    harness.controller.closeAll([today[2], today[3]])
    guard case .batch(let older)? = harness.controller.reopenStack.items.last else { return XCTFail("no batch") }
    harness.controller.closeAll([today[1], today[4]])
    XCTAssertEqual(harness.rows, [today[0]] + today[5...], "fixture: both closed")

    XCTAssertTrue(harness.controller.undo(batch: older.id))
    XCTAssertEqual(harness.rows, [today[0], today[2], today[3]] + today[5...])
    XCTAssertTrue(harness.controller.reopenClosed())
    XCTAssertEqual(harness.rows, today)
  }

  /// Three batches, with new tabs between them, undone in every order.
  func testBatchesUndoneInAnyOrderLeaveTheOrderAsItWas() throws {
    for undone in [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]] {
      for seed in 1...10 {
        var random = SeededGenerator(state: UInt64(seed))
        let harness = try makeHarness()
        let shuffled = harness.today.shuffled(using: &random)
        var batches: [UUID] = []
        for closed in [shuffled[0..<2], shuffled[2..<4], shuffled[4..<6]] {
          harness.controller.closeAll(Array(closed))
          guard case .batch(let batch)? = harness.controller.reopenStack.items.last else { return XCTFail("no batch") }
          batches.append(batch.id)
          if Bool.random(using: &random) { try harness.addTab() }
        }
        for index in undone { XCTAssertTrue(harness.controller.undo(batch: batches[index])) }
        XCTAssertEqual(harness.rows.filter(harness.today.contains), harness.today, "undone \(undone), seed \(seed)")
        harnesses.removeLast().controller.close()
      }
    }
  }

  // MARK: - Any mix

  /// Closes, prompts, answers and new tabs in random order; then every undo, the last close first.
  func testAnyMixOfClosesComesBackInPlace() throws {
    for seed in 1...60 {
      var random = SeededGenerator(state: UInt64(seed))
      let harness = try makeHarness()
      var held: [UUID: TabID] = [:]
      for _ in 0..<3 {
        let free = harness.rows.filter { harness.today.contains($0) && held[$0] == nil }
        var chosen = free.filter { _ in Bool.random(using: &random) }
        if Bool.random(using: &random) { chosen.shuffle(using: &random) }
        for row in chosen where Int.random(in: 0..<4, using: &random) == 0 { held[row] = try harness.hold(row) }
        harness.controller.closeAll(chosen)
        if let row = harness.today.first(where: { held[$0] != nil }), Bool.random(using: &random) {
          answer(row, held: &held, in: harness, leaves: Bool.random(using: &random))
        }
        if Bool.random(using: &random) { try harness.addTab() }
      }
      for row in harness.today where held[row] != nil { answer(row, held: &held, in: harness, leaves: true) }

      while harness.controller.reopenClosed() {}
      XCTAssertEqual(harness.rows.filter(harness.today.contains), harness.today, "seed \(seed)")
      harnesses.removeLast().controller.close()
    }
  }

  private func answer(_ row: UUID, held: inout [UUID: TabID], in harness: Harness, leaves: Bool) {
    guard let tab = held.removeValue(forKey: row) else { return }
    XCTAssertTrue(harness.engine.answerDialog(tab, accept: leaves))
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
