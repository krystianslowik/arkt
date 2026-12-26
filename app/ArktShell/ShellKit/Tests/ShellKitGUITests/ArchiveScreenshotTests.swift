import AppKit
import EngineAPI
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// The Library window at true size in each state of its Archive (#1199, design/look-2027, group 8), light and dark.
/// Skipped unless `ARKT_ARCHIVE_SHOTS_DIR` names a folder; writes `archive-<state>-<light|dark>.png` there. Invented
/// data only.
@MainActor
final class ArchiveScreenshotTests: XCTestCase {
  private var folder: URL?

  override func setUp() async throws {
    guard let path = ProcessInfo.processInfo.environment["ARKT_ARCHIVE_SHOTS_DIR"], !path.isEmpty else {
      throw XCTSkip("set ARKT_ARCHIVE_SHOTS_DIR to write the Archive screenshots")
    }
    folder = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: URL(fileURLWithPath: path), withIntermediateDirectories: true)
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  private func settle() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5)) }

  /// The window as on screen, without its shadow; a sheet over it is taken with it.
  private func save(_ window: NSWindow, _ name: String, dark: Bool) throws {
    window.contentView?.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    settle()
    let file = try XCTUnwrap(folder).appendingPathComponent("archive-\(name)-\(dark ? "dark" : "light").png")
    let capture = Process()
    capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    capture.arguments = ["-x", "-o", "-l", String(window.windowNumber), file.path]
    try capture.run()
    capture.waitUntilExit()
    XCTAssertEqual(capture.terminationStatus, 0)
  }

  private func shown(_ source: ShotSource, dark: Bool) async throws -> (ArchiveSectionController, NSWindow) {
    let engine = InMemoryEngine()
    for name in ["Field guide.pdf", "Release notes.zip"] {
      engine.addScriptedDownload(DownloadItem(url: try XCTUnwrap(URL(string: "https://files.example/item")),
                                              filename: name, state: .complete))
    }
    let archive = openArchive(source, engine: engine)
    archive.searchDebounce = .zero
    let window = try XCTUnwrap(archive.window)
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    archive.onOpenSettings = {}
    archive.show()
    await archive.pendingLoad?.value
    return (archive, window)
  }

  func testEveryState() async throws {
    for dark in [false, true] {
      let source = ShotSource()
      let (archive, window) = try await shown(source, dark: dark)
      try save(window, "list", dark: dark)

      archive.select(1)
      (archive.tableView as? ArchiveTableView)?.hover(archive.row(ofItem: 3))
      try save(window, "selected", dark: dark)
      (archive.tableView as? ArchiveTableView)?.hover(-1)

      archive.select(1, 2, 4)
      try save(window, "several", dark: dark)
      archive.select()

      archive.setSpaceFilter(.space(source.work))
      await archive.pendingLoad?.value
      archive.setCloseTypeFilter(.closed)
      await archive.pendingLoad?.value
      try save(window, "filters", dark: dark)
      archive.setSpaceFilter(nil)
      archive.setCloseTypeFilter(nil)

      archive.setSearchText("report")
      await archive.pendingLoad?.value
      try save(window, "search", dark: dark)
      archive.setSearchText("zebra")
      await archive.pendingLoad?.value
      try save(window, "no-results", dark: dark)
      archive.setSearchText("")
      await archive.pendingLoad?.value

      let table = archive.tableView
      window.makeFirstResponder(table)
      window.setFrame(NSRect(origin: window.frame.origin, size: window.minSize), display: true)
      (table as? ArchiveTableView)?.moveSelection(by: 1)
      try save(window, "smallest-keyboard", dark: dark)

      archive.confirmClearArchive()
      settle()
      let sheet = try XCTUnwrap(archive.clearSheet?.window)
      try save(sheet, "clear-sheet", dark: dark)
      window.endSheet(sheet)
      window.close()

      let new = ShotSource()
      new.banner = ArchiveBanner(headline: "Arkt archives Today tabs after 12 hours.",
                                 detail: "They wait here until you restore them. Change when in Settings.")
      let (_, second) = try await shown(new, dark: dark)
      try save(second, "banner", dark: dark)
      second.close()

      let empty = ShotSource()
      empty.rows = []
      let (_, third) = try await shown(empty, dark: dark)
      try save(third, "empty", dark: dark)
      third.close()
    }
  }

  /// Clear Archive with a kept copy from before an update (#1087): with items, with several copies, and with an empty
  /// Archive.
  func testClearWithKeptCopies() async throws {
    let date = Date(timeIntervalSinceReferenceDate: 819_900_000)
    for dark in [false, true] {
      for (name, isEmpty, copies) in [("one", false, 1), ("several", false, 3), ("empty", true, 1)] {
        let source = ShotSource()
        if isEmpty { source.rows = [] }
        source.keptCopies = (0..<copies).map { ArchiveKeptCopy(id: "\($0)", date: date) }
        let (archive, window) = try await shown(source, dark: dark)
        archive.confirmClearArchive()
        settle()
        XCTAssertNotNil(archive.clearSheet)
        try save(window, "clear-kept-\(name)", dark: dark)
        for sheet in window.sheets { window.endSheet(sheet) }
        window.close()
      }
    }
  }
}

@MainActor
private final class ShotSource: ArchiveListDataSource {
  var canRestore = true
  var onChange: (@MainActor () -> Void)?
  let work = UUID()
  var banner: ArchiveBanner?
  var rows: [ArchiveRow]
  var keptCopies: [ArchiveKeptCopy]? = []
  private var query = ArchiveQuery()

  init() {
    func tab(_ title: String, _ host: String, _ space: String, _ hours: Double, auto: Bool = false) -> ArchiveRow {
      .sample(title, origin: "\(host), from \(space)", auto: auto, ago: hours * 3600,
              kind: .tab(URL(string: "https://\(host)")))
    }
    rows = [
      tab("Field guide to lichens", "fieldguide.example", "Work", 0.4),
      tab("Release checklist", "tracker.example", "Work", 1.3),
      .sample("Research", origin: "4 tabs, from Work", ago: 4.1 * 3600, kind: .folder(tabCount: 4)),
      tab("Sourdough hydration table", "bread.example", "Home", 6.6, auto: true),
      tab("Quarterly report", "docs.example", "Work", 21.5),
      .sample("Trip planning", origin: "2 tabs, from Home", ago: 23.7 * 3600, kind: .split),
      tab("Train times", "rail.example", "Little Arkt", 26),
      tab("A very long title about the history of the printing press and everything that came after it",
          "encyclopedia.example", "Home", 50, auto: true),
      tab("Expense report", "money.example", "Work", 53),
      tab("Weekend recipes", "bread.example", "Home", 24 * 12),
    ]
  }

  var spaceOptions: [ArchiveSpaceOption] {
    [ArchiveSpaceOption(id: work, title: "Work", color: .srgb(hex: 0x3B82F6)),
     ArchiveSpaceOption(id: UUID(), title: "Home", color: .srgb(hex: 0xE0763A))]
  }

  private var page: ArchiveListPage {
    var found = rows
    if query.space != nil { found.removeAll { !$0.origin.hasSuffix("Work") } }
    if query.closeType == .closed { found.removeAll(where: \.isAutoArchived) }
    if query.text == "report" {
      var folder = rows[2]
      folder.matchedChildren = [ArchiveChildRow(id: UUID(), title: "Q3 report outline",
                                                url: URL(string: "https://docs.example/q3"))]
      found = [folder] + rows.filter { $0.title.contains("report") }
    } else if !query.text.isEmpty {
      found = []
    }
    return ArchiveListPage(rows: found, unreadable: 0, mayHaveMore: false, total: rows.count, matching: found.count,
                           keptCopies: keptCopies)
  }
  func loadPage() async -> ArchiveListPage { page }
  func loadMore() async -> ArchiveListPage { page }
  func refresh() async -> ArchiveListPage { page }
  func restore(_ id: UUID) -> Bool { false }
  func setQuery(_ query: ArchiveQuery) { self.query = query }
  func educationBanner() async -> ArchiveBanner? { banner }
}
