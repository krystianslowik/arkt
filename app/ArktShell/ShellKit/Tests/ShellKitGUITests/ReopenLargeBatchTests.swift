import AppKit
import Archive
import CoreBridge
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// One undo brings back everything one action archived, however many rows that is (#1072), with the app's
/// `ArchiveCoordinator` behind the window.
@MainActor
final class ReopenLargeBatchTests: XCTestCase {
  private static let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
  private static let count = ArchiveCoordinator.recentLimit + 20

  @MainActor
  private final class Harness {
    let source: ModelSidebarSource
    let controller: ShellWindowController
    let coordinator: ArchiveCoordinator
    let space: UUID
    let today: [UUID]

    init() throws {
      var sidebar = SidebarModel.Sidebar()
      let space = sidebar.addSpace(title: "Work")
      today = try (0..<ReopenLargeBatchTests.count).map {
        try sidebar.addTab(url: URL(string: "https://example.com/t\($0)")!, title: "T\($0)",
                           lastActiveAt: ReopenLargeBatchTests.now.addingTimeInterval(-400 * 3600), in: .today(space))
      }
      self.space = space
      let source = ModelSidebarSource(sidebar: sidebar, now: { ReopenLargeBatchTests.now })
      self.source = source
      controller = ShellWindowController(engine: InMemoryEngine(), sidebar: source)
      controller.window?.setFrame(NSRect(x: 0, y: 0, width: 1200, height: 800), display: false)
      coordinator = ArchiveCoordinator(
        source: source, store: DiscardingArchiveStore(), now: { ReopenLargeBatchTests.now })
      coordinator.heldForReopen = { [weak controller] in controller?.archivedRowsToReopen ?? [] }
      controller.onArchive = { [unowned self] in coordinator.archive($0, reason: .manual) }
      controller.onReopenArchived = { [unowned self] in
        coordinator.restoreRecent($0, fallbackSpace: space).mapValues(\.nodeID)
      }
    }

    var rows: [UUID] { source.children(of: .today(space)) }
  }

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  func testUndoOfALargeClearBringsEveryRowBackInOrder() throws {
    let harness = try Harness()
    defer { harness.controller.close() }
    harness.controller.clearToday(harness.space)
    XCTAssertLessThanOrEqual(harness.rows.count, 1, "a Clear leaves only the row the window shows")

    XCTAssertTrue(harness.controller.reopenClosed())
    XCTAssertEqual(harness.rows.count, Self.count)
    XCTAssertEqual(harness.rows, harness.today)
  }

  func testUndoOfALargeAutoArchivePassBringsEveryRowBack() throws {
    let harness = try Harness()
    defer { harness.controller.close() }
    let archived = harness.coordinator.archive(harness.today, reason: .auto)
    harness.controller.rememberAutoArchived(archived.map(\.id), toast: nil)
    XCTAssertEqual(harness.rows, [])

    XCTAssertTrue(harness.controller.reopenClosed())
    XCTAssertEqual(harness.rows, harness.today, "at the top of Today, in the order they had")
  }
}
