import AppKit
import EngineAPI
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// Pictures of the Library window on its History (#631), light and dark at 2x, in the states of design/library-history.
/// Skipped unless `ARKT_HISTORY_SHOTS_DIR` names a folder. Captured as on screen, with the corners and the dimming that
/// macOS gives a sheet, and with an open menu; only the test's own window, with synthetic pages.
@MainActor
final class HistoryScreenshotTests: XCTestCase {
  private var folder: URL!
  private var library: LibraryWindowController?

  override func setUp() async throws {
    guard let path = ProcessInfo.processInfo.environment["ARKT_HISTORY_SHOTS_DIR"], !path.isEmpty else {
      throw XCTSkip("set ARKT_HISTORY_SHOTS_DIR to write the pictures of the History")
    }
    folder = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  override func tearDown() async throws {
    library?.window?.close()
    library = nil
  }

  func testShots() async throws {
    for flavor in [ThemeFlavor.light, .dark] {
      try await shot("default", flavor) { $0.tableView.selectRowIndexes([2], byExtendingSelection: false) }
      try await shot("search", flavor) {
        $0.setSearchText("lichen")
        await $0.pendingLoad?.value
        $0.tableView.selectRowIndexes([1], byExtendingSelection: false)
      }
      try await shot("delete-day", flavor) { ($0.tableView as? ArchiveTableView)?.hover(0) }
      try await shot("delete-day-sheet", flavor) {
        ($0.tableView as? ArchiveTableView)?.hover(0)
        guard case .day(let day)? = $0.entries.first else { return XCTFail("no day") }
        $0.askToDelete(day)
        await $0.pendingCount?.value
        XCTAssertNotNil($0.window?.attachedSheet)
      }
      // Clear browsing data (#637), for the profile whose history shows.
      try await shot("clear", flavor, profile: "Work") { section in
        let engine = InMemoryEngine(), work = InMemoryDataClearing([.init(.cache, at: .now, bytes: 38_000_000)]
          + (0..<14).map { _ in .init(.history, at: .now) })
        engine.dataClearing = InMemoryDataClearing()
        engine.dataClearingOfProfiles[EngineProfileID("shown")] = work
        section.clearBrowsingData(with: BrowsingDataClearers(engine: engine))
        section.clearLink.performClick(nil)
        let sheet = section.window?.attachedSheet?.windowController as? ClearBrowsingDataSheet
        XCTAssertNotNil(sheet)
        await browserDataImportUntil("the count") { sheet?.model.state.estimate != nil }
      }
      try await shot("filter", flavor, opensMenu: true)
      try await shot("several", flavor) { $0.tableView.selectRowIndexes([1, 2, 3], byExtendingSelection: false) }
      try await shot("empty", flavor, pages: 0)
      try await shot("no-results", flavor) {
        $0.setSearchText("glacier")
        await $0.pendingLoad?.value
      }
      try await shot("failed", flavor, fails: true)
      try await shot("worst", flavor, pages: 12_000) { $0.tableView.selectRowIndexes([1], byExtendingSelection: false) }
      try await shot("profile", flavor, profile: "Work")
      try await shot("profile-menu", flavor, opensMenu: true, profile: "Work")
      try await shot("profile-long", flavor, profile: "The old client with a very long name")
      try await shot("profile-small", flavor, size: NSSize(width: 640, height: 420), profile: "Work")
      try await shot("small", flavor, size: NSSize(width: 640, height: 420), pages: 40) {
        $0.tableView.selectRowIndexes([1], byExtendingSelection: false)
      }
    }
  }

  private static let titles: [(title: String, host: String)] = [
    ("Field guide to lichens: crustose, foliose and fruticose forms", "fieldguide.example"),
    ("Pull request 4821: rework the sidebar outline diffing for very large Spaces and folders", "code.example"),
    ("Search results for lichen identification key", "search.example"),
    ("Release checklist", "docs.example"), ("", "localhost:5173"),
    ("Weekend recipes: sourdough, starter ratios and a long autolyse", "kitchen.example"),
    ("Trail map, north ridge", "maps.example"), ("Quarterly report, final draft (shared)", "docs.example"),
  ]

  private func shot(_ name: String, _ flavor: ThemeFlavor, size: NSSize = NSSize(width: 800, height: 540),
                    pages: Int = 14, fails: Bool = false, opensMenu: Bool = false, profile: String? = nil,
                    _ change: (HistorySectionController) async -> Void = { _ in }) async throws {
    let memory = MemoryBrowsingHistory()
    memory.calendar = .sample
    let now = ArchiveRow.sampleNow
    let step = pages > 1_000 ? 40.0 : 6_600
    let long = "Pneumonoultramicroscopicsilicovolcanoconiosis".repeated(4)
    memory.record((0..<pages).compactMap { index -> ImportedVisitRecord? in
      let page = Self.titles[index % Self.titles.count]
      let isWorst = pages > 1_000 && index % 3 == 1
      let host = isWorst ? "xn--80ak6aa92e.example" : page.host
      let scheme = host.hasPrefix("localhost") ? "http" : "https"
      return ImportedVisitRecord(url: "\(scheme)://\(host)/\(index)", title: isWorst ? long : page.title,
                                 time: now.addingTimeInterval(-Double(index) * step), transition: 0)
    })
    memory.isUnavailable = fails
    let settings = AppSettings.ephemeral()
    settings.libraryLastSection = .history
    let section = HistorySectionController(history: memory)
    section.now = { now }
    section.calendar = { .sample }
    section.searchDebounce = .zero
    section.reduceMotion = { true }
    section.toastView.reduceMotion = { true }
    section.announce = { _, _ in }
    section.clearBrowsingData = { _ in { _ in } }
    if let profile {
      let shown = HistoryProfile(id: EngineProfileID("shown"), name: profile)
      let all = [HistoryProfile(id: .default, name: "Default"), shown,
                 HistoryProfile(id: EngineProfileID("old"), name: "Old client")]
      section.profiles = HistoryProfiles(all: { all }, front: { shown.id },
                                         history: { _ in memory }, observe: { _ in SidebarObservation {} })
    }
    let library = LibraryWindowController(
      model: DownloadsModel(engine: InMemoryEngine(), settings: settings), settings: settings,
      archive: ArchiveSectionController(dataSource: ArchiveRowsStub(count: 0)),
      spaces: SpacesSectionController(source: StubSidebar(), mover: SpacesMover(source: StubSidebar()) { [] }),
      history: section)
    self.library?.window?.close()
    self.library = library
    let window = try XCTUnwrap(library.window), content = try XCTUnwrap(window.contentView)
    window.appearance = NSAppearance(named: flavor == .dark ? .darkAqua : .aqua)
    window.setContentSize(size)
    library.show(section: .history)
    await section.pendingLoad?.value
    content.layoutSubtreeIfNeeded()
    await change(section)
    content.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    CATransaction.flush()

    settle()
    let file = folder.appendingPathComponent("library-history-\(name)-\(flavor == .dark ? "dark" : "light").png")
    try? FileManager.default.removeItem(at: file)
    let popUp = profile == nil ? section.sourcePopUp : section.profilePopUp
    if opensMenu { captureWithMenu(of: popUp, to: file) } else { capture(window, to: file) }
    XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "no picture of \(name)")
    if let sheet = window.attachedSheet { window.endSheet(sheet) }
  }

  private func settle() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5)) }

  private var menuFile: URL?

  /// The window with the pop-up's menu open for a moment.
  private func captureWithMenu(of popUp: NSPopUpButton, to file: URL) {
    guard let menu = popUp.menu else { return XCTFail("no menu") }
    menuFile = file
    // A run loop timer: this test is itself a job on the main queue, so no other one runs while the menu is open.
    let timer = Timer(timeInterval: 0.3, target: self, selector: #selector(captureOpenMenu(_:)), userInfo: popUp,
                      repeats: false)
    RunLoop.main.add(timer, forMode: .common)
    RunLoop.main.add(timer, forMode: .eventTracking)
    menu.popUp(positioning: menu.item(at: 0), at: NSPoint(x: 0, y: popUp.bounds.height), in: popUp)
    timer.invalidate()
  }

  @objc private func captureOpenMenu(_ timer: Timer) {
    guard let popUp = timer.userInfo as? NSPopUpButton else { return }
    if let window = popUp.window, let menuFile { capture(window, to: menuFile) }
    popUp.menu?.cancelTracking()
  }

  /// A window as on screen, without its shadow; a sheet or a menu open over it is taken with it.
  private func capture(_ window: NSWindow, to file: URL) {
    let capture = Process(), done = DispatchSemaphore(value: 0)
    capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    capture.arguments = ["-x", "-o", "-l", String(window.windowNumber), file.path]
    capture.terminationHandler = { _ in done.signal() }
    do { try capture.run() } catch { return XCTFail("\(error)") }
    done.wait()                                                     // `waitUntilExit` runs the run loop of an open menu
    XCTAssertEqual(capture.terminationStatus, 0)
  }
}

private extension String {
  func repeated(_ count: Int) -> String { String(repeating: self, count: count) }
}
