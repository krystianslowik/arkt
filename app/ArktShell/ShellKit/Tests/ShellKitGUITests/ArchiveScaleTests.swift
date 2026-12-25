import AppKit
import XCTest
@testable import ShellUI

/// How long the Archive takes with 10,000 items loaded: to put them on screen, to open again, and to scroll from top to
/// end, also under a pointer that stands still over the list, where Restore moves from row to row. It measures and
/// prints, so it runs only when asked: `ARKT_ARCHIVE_SCALE=1`.
@MainActor
final class ArchiveScaleTests: XCTestCase {
  func testTenThousandItems() async throws {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["ARKT_ARCHIVE_SCALE"] != nil, "set ARKT_ARCHIVE_SCALE=1")
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    let clock = ContinuousClock()
    var results: [String: [Double]] = [:]
    for round in 0..<6 {
      let controller = openArchive(ArchiveRowsStub(count: 10_000))
      let window = try XCTUnwrap(controller.window)
      window.setFrame(NSRect(x: 80, y: 80, width: 800, height: 568), display: false)
      func measure(_ name: String, steps: Int = 1, _ body: () async -> Void) async {
        let start = clock.now
        await body()
        let time = start.duration(to: clock.now)
        // The first round also loads fonts and symbols.
        if round > 0 { results[name, default: []].append(time / .milliseconds(1) / Double(steps)) }
      }
      await measure("open") {
        controller.show()
        await controller.pendingLoad?.value
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
      }
      XCTAssertGreaterThanOrEqual(controller.tableView.numberOfRows, 10_000)
      await measure("reload") {
        await controller.reload()
        window.displayIfNeeded()
      }
      let table = try XCTUnwrap(controller.tableView as? ArchiveTableView)
      let steps = 400
      for (name, isOverList) in [("scroll, a step", false), ("scroll under the pointer, a step", true)] {
        table.scrollRowToVisible(0)
        table.pointer = { isOverList ? NSPoint(x: table.visibleRect.midX, y: table.visibleRect.midY) : nil }
        var hovered: Set<Int> = []
        await measure(name, steps: steps) {
          for step in 0..<steps {
            table.scrollRowToVisible(step * (table.numberOfRows - 1) / (steps - 1))
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            hovered.insert(table.hoveredRow)
          }
        }
        if isOverList { XCTAssertGreaterThan(hovered.count, steps / 2, "Restore moved along") }
      }
      window.close()
    }
    for (name, times) in results.sorted(by: { $0.key < $1.key }) {
      let sorted = times.sorted()
      print("ARCHIVE-SCALE \(name): median \(sorted[sorted.count / 2]) ms, worst \(sorted[sorted.count - 1]) ms")
    }
  }
}
