import AppKit
import EngineAPI
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// How long the History takes with 10,000 pages loaded (#631): to scroll from top to end under a pointer that stands
/// still, to read the list again after a visit elsewhere, and to delete a page. It measures and prints, so it runs only
/// when asked: `ARKT_HISTORY_SCALE=1`.
@MainActor
final class HistoryScaleTests: XCTestCase {
  func testTenThousandPages() async throws {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["ARKT_HISTORY_SCALE"] != nil, "set ARKT_HISTORY_SCALE=1")
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    let memory = MemoryBrowsingHistory()
    memory.calendar = .sample
    memory.now = { ArchiveRow.sampleNow }
    memory.record((0..<10_000).map { index in
      ImportedVisitRecord(url: "https://site\(index % 300).example/\(index)", title: "Page \(index)",
                          time: ArchiveRow.sampleNow.addingTimeInterval(-Double(index) * 200), transition: 0)
    })
    let settings = AppSettings.ephemeral()
    settings.libraryLastSection = .history
    let section = HistorySectionController(history: memory)
    section.now = { ArchiveRow.sampleNow }
    section.calendar = { .sample }
    section.announce = { _, _ in }
    let library = LibraryWindowController(model: DownloadsModel(engine: InMemoryEngine(), settings: settings),
                                          settings: settings, history: section)
    defer { library.window?.close() }
    let clock = ContinuousClock()
    func measure(_ name: String, steps: Int = 1, _ body: () async -> Void) async {
      let start = clock.now
      await body()
      let time = start.duration(to: clock.now) / .milliseconds(1) / Double(steps)
      print("HISTORY-SCALE \(name): \(time) ms")
    }
    func draw() {
      library.window?.contentView?.layoutSubtreeIfNeeded()
      library.window?.displayIfNeeded()
    }

    let visits = try await memory.visits(matching: .init(), after: nil, limit: HistorySuggestions.readVisits).visits
    XCTAssertEqual(visits.count, 2_000)
    await measure("rank 2,000 visits for the command bar, off the main actor", steps: 20) {
      for _ in 0..<20 { _ = HistorySuggestions.ranked(visits, now: ArchiveRow.sampleNow) }
    }
    await measure("open") {
      library.show(section: .history)
      await section.pendingLoad?.value
      draw()
    }
    let table = try XCTUnwrap(section.tableView as? ArchiveTableView)
    await measure("load 100 more, a page", steps: 99) {
      for _ in 0..<99 {
        table.scrollRowToVisible(table.numberOfRows - 1)
        section.checkAutoLoad()
        await section.pendingLoad?.value
        draw()
      }
    }
    XCTAssertEqual(section.visits.count, 10_000)

    table.pointer = { NSPoint(x: table.visibleRect.midX, y: table.visibleRect.midY) }
    let steps = 400
    await measure("scroll under the pointer, a step", steps: steps) {
      for step in 0..<steps {
        table.scrollRowToVisible(step * (table.numberOfRows - 1) / (steps - 1))
        draw()
      }
    }
    await measure("read again after a visit") {
      memory.record(URL(string: "https://new.example/")!, title: "New")
      await section.pendingLoad?.value
      draw()
    }
    await section.pendingLoad?.value
    XCTAssertEqual(section.visits.count, 10_001, "the end of the list is on screen, so the last page is read on")
    // The list alone, without the store of the test: the days are worked out again.
    await measure("list again") {
      NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)
      draw()
    }
    table.selectRowIndexes([5_000], byExtendingSelection: false)
    await measure("delete a page, until it leaves") {
      section.deleteSelected()
      draw()
    }
  }
}
