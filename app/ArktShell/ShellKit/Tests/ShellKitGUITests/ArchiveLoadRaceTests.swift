import AppKit
import Archive
import CoreBridge
import SidebarModel
import XCTest
@testable import ShellUI

/// #886: overlapping loads of the Archive window (a load-more, a refresh, a search or filter, a reopening), over the
/// app's list model and a store whose reads the test releases one by one. Nothing here waits on the clock.
@MainActor
final class ArchiveLoadRaceTests: XCTestCase {
  private var windows: [NSWindow] = []

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  override func tearDown() async throws {
    for window in windows {
      // A window closed with its sheet still attached stays alive, and so does the sheet.
      for sheet in window.sheets { window.endSheet(sheet) }
      window.close()
    }
    windows = []
  }

  /// 250 closed tabs, then 3 auto-archived ones: unfiltered and "Closed" take two pages, "Auto Archived" one.
  @MainActor
  private struct Harness {
    let store: GatedArchiveStore
    let model: ArchiveListModel
    let controller: ArchiveWindowController
  }

  private func made() throws -> Harness {
    let now = Date(timeIntervalSinceReferenceDate: 900_000_000)
    func tab(_ title: String, _ reason: ArchiveReason, ago: TimeInterval) -> ArchivedItem {
      ArchivedItem(reason: reason, archivedAt: now.addingTimeInterval(-ago), source: .unknown, section: .today,
                   snapshot: NodeSnapshot(kind: .tab(TabItem(url: URL(string: "https://a.example")!, title: title)),
                                          createdAt: now))
    }
    let store = GatedArchiveStore(items: (0..<250).map { tab("Closed \($0)", .manual, ago: Double($0 + 1)) }
      + (0..<3).map { tab("Auto \($0)", .auto, ago: Double($0 + 1000)) })
    let source = ModelSidebarSource(now: { now })
    _ = try source.addSpace(title: "Work")           // a restore needs a Space to land in
    let model = ArchiveListModel(
      source: source, store: store, coordinator: ArchiveCoordinator(source: source, store: store, now: { now }),
      banner: store, now: { now })
    let controller = ArchiveWindowController(dataSource: model)
    if let window = controller.window { windows.append(window) }
    return Harness(store: store, model: model, controller: controller)
  }

  private func shown() async throws -> Harness {
    let harness = try made()
    harness.controller.show()
    await harness.controller.pendingLoad?.value
    XCTAssertEqual(harness.controller.rows.count, 200, "the first page")
    XCTAssertFalse(harness.controller.isLoadingMore, "the end of the list is not in view")
    return harness
  }

  /// Selects the last item, which starts a load-more, and returns that load.
  private func startLoadMore(_ harness: Harness) throws -> Task<Void, Never> {
    harness.controller.tableView.selectRowIndexes([harness.controller.rows.count - 1], byExtendingSelection: false)
    XCTAssertTrue(harness.controller.isLoadingMore)
    return try XCTUnwrap(harness.controller.pendingLoad)
  }

  private func until(_ label: String, _ condition: @MainActor () -> Bool) async throws {
    for _ in 0..<10_000 {
      if condition() { return }
      await Task.yield()
    }
    XCTFail("\(label) did not happen in 10000 main-actor turns")
    throw CancellationError()
  }

  /// Lets every load already scheduled on the main actor reach the store.
  private func settleTurns() async {
    for _ in 0..<50 { await Task.yield() }
  }

  /// The rows on screen, short enough for a failure message.
  private func summary(_ harness: Harness) -> String {
    "\(harness.controller.rows.count) from \(harness.controller.rows.first?.title ?? "none")"
  }

  private let autoRows = "3 from Auto 0"

  /// The sequence #886 suspects: a load-more is reading, a filter reloads and lands, then the load-more returns.
  func testALoadMoreReturningAfterAReloadIsDropped() async throws {
    let harness = try await shown()
    harness.store.holdsReads = true
    let more = try startLoadMore(harness)
    try await until("the load-more read") { harness.store.heldReads == 1 }

    harness.controller.setCloseTypeFilter(.autoArchived)
    let reload = try XCTUnwrap(harness.controller.pendingLoad)
    try await until("the reload's read") { harness.store.heldReads == 2 }
    harness.store.releaseNewestRead()
    await reload.value
    XCTAssertEqual(summary(harness), autoRows)

    harness.store.releaseReads()
    await more.value
    XCTAssertEqual(summary(harness), autoRows)
    XCTAssertFalse(harness.controller.isLoadingMore)
  }

  /// A change reported between choosing a filter and its load: the refresh scheduled for it runs after the reload
  /// started. It must not overtake the reload and then be dropped, which left the old rows under the new filter.
  func testARefreshScheduledBeforeAReloadDoesNotOvertakeIt() async throws {
    let harness = try await shown()
    harness.store.holdsReads = true
    harness.controller.setCloseTypeFilter(.autoArchived)
    let reload = try XCTUnwrap(harness.controller.pendingLoad)
    harness.model.onChange?()
    let refresh = try XCTUnwrap(harness.controller.pendingLoad)
    try await until("the reload's read") { harness.store.heldReads >= 1 }
    await settleTurns()

    harness.store.releaseOldestRead()
    await reload.value
    harness.store.releaseReads()
    await refresh.value

    XCTAssertEqual(harness.controller.query.closeType, .autoArchived)
    XCTAssertEqual(summary(harness), autoRows)
    XCTAssertEqual(harness.store.limits, [200, 200], "the first page, then the filter's")
  }

  /// A load-more scheduled for the old list but not started when a reload begins never asks the store.
  func testALoadMoreScheduledBeforeAReloadDoesNotStart() async throws {
    let harness = try await shown()
    harness.store.holdsReads = true
    harness.controller.setCloseTypeFilter(.autoArchived)
    let reload = try XCTUnwrap(harness.controller.pendingLoad)
    let more = try startLoadMore(harness)
    try await until("the reload's read") { harness.store.heldReads >= 1 }
    await settleTurns()

    harness.store.releaseOldestRead()
    await reload.value
    XCTAssertEqual(summary(harness), autoRows, "the filter's page, not the old rows")

    harness.store.releaseReads()
    await more.value
    XCTAssertEqual(summary(harness), autoRows)
    XCTAssertEqual(harness.store.limits, [200, 200], "the first page, then the filter's")
  }

  /// Scrolling near the end while a reload is reading starts no load-more and adds no second loading row.
  func testScrollingDuringAReloadStartsNoLoadMore() async throws {
    let harness = try await shown()
    harness.store.holdsReads = true
    let more = try startLoadMore(harness)
    try await until("the load-more read") { harness.store.heldReads == 1 }
    harness.controller.setCloseTypeFilter(.autoArchived)
    let reload = try XCTUnwrap(harness.controller.pendingLoad)
    try await until("the reload's read") { harness.store.heldReads == 2 }

    harness.controller.checkAutoLoad()
    await settleTurns()

    XCTAssertEqual(harness.controller.entries.filter { $0 == .loading }.count, 1)
    XCTAssertEqual(harness.controller.load.phase, .firstPage(changed: false))
    XCTAssertEqual(harness.controller.tableView.numberOfRows, harness.controller.entries.count)
    XCTAssertEqual(harness.store.limits, [200, 400, 200])
    let last = harness.controller.pendingLoad
    harness.store.releaseReads()
    await more.value
    await reload.value
    await last?.value
    XCTAssertEqual(summary(harness), autoRows)
  }

  /// Closed with a load-more reading, then opened again (unfiltered): the old filter's page returns while the banner
  /// check runs, before the new first page is asked for. It is not shown under the new query.
  func testALoadMoreFromBeforeReopeningIsDropped() async throws {
    let harness = try await shown()
    harness.controller.setCloseTypeFilter(.closed)
    await harness.controller.pendingLoad?.value
    harness.store.holdsReads = true
    let more = try startLoadMore(harness)
    try await until("the load-more read") { harness.store.heldReads == 1 }
    harness.controller.window?.close()

    harness.store.holdsBanner = true
    harness.controller.show()
    let reopened = try XCTUnwrap(harness.controller.pendingLoad)
    try await until("the banner check") { harness.store.isBannerHeld }
    harness.store.releaseReads()
    await more.value
    XCTAssertEqual(harness.controller.query, ArchiveQuery())
    XCTAssertEqual(harness.controller.load.phase, .firstPage(changed: false),
                   "waiting for the banner check, then the first page")
    XCTAssertEqual(harness.controller.rows.count, 200, "the old filter's second page is dropped")
    XCTAssertFalse(harness.controller.isLoadingMore)

    harness.store.releaseBanner()
    await reopened.value
    XCTAssertEqual(harness.controller.rows.count, 200)
    XCTAssertEqual(harness.controller.footerLabel.stringValue, "253 items")
  }

  /// A refresh reading when the window is closed and opened again returns during the banner check: dropped too.
  func testARefreshFromBeforeReopeningIsDropped() async throws {
    let harness = try await shown()
    harness.controller.setCloseTypeFilter(.autoArchived)
    await harness.controller.pendingLoad?.value
    harness.store.holdsReads = true
    harness.store.addCopyOfLast()
    harness.model.onChange?()
    let refresh = try XCTUnwrap(harness.controller.pendingLoad)
    try await until("the refresh's read") { harness.store.heldReads == 1 }
    harness.controller.window?.close()

    harness.store.holdsBanner = true
    harness.controller.show()
    let reopened = try XCTUnwrap(harness.controller.pendingLoad)
    try await until("the banner check") { harness.store.isBannerHeld }
    harness.store.releaseReads()
    await refresh.value
    XCTAssertEqual(summary(harness), autoRows, "the old filter's four rows are dropped")

    harness.store.releaseBanner()
    await reopened.value
    XCTAssertEqual(harness.controller.footerLabel.stringValue, "254 items")
  }

  // MARK: - A change during the first page

  /// A change reported while the first page is read must not overtake it. Its own read fails here, so whatever the
  /// first page left on screen stays: the archive, not "No Archived Tabs".
  func testAChangeDuringTheFirstOpeningKeepsTheFirstPage() async throws {
    let harness = try made()
    harness.store.holdsReads = true
    harness.store.failingReads = [2]
    harness.controller.show()
    let opening = try XCTUnwrap(harness.controller.pendingLoad)
    try await until("the first read") { harness.store.heldReads == 1 }
    harness.model.onChange?()
    await settleTurns()

    harness.store.releaseReads()
    await opening.value
    await harness.controller.pendingLoad?.value

    XCTAssertEqual(summary(harness), "200 from Closed 0")
    XCTAssertTrue(harness.controller.emptyState.isHidden)
    XCTAssertEqual(harness.controller.footerLabel.stringValue, "The Archive could not be read.")
    XCTAssertEqual(harness.store.limits, [200, 200], "the first page, then the change")
  }

  /// The same while a filter's first page is read: its rows show, not the old list's.
  func testAChangeDuringAFilterLoadKeepsTheFilteredPage() async throws {
    let harness = try await shown()
    harness.store.holdsReads = true
    harness.store.failingReads = [3]
    harness.controller.setCloseTypeFilter(.autoArchived)
    let reload = try XCTUnwrap(harness.controller.pendingLoad)
    try await until("the reload's read") { harness.store.heldReads == 1 }
    harness.model.onChange?()
    await settleTurns()

    harness.store.releaseReads()
    await reload.value
    await harness.controller.pendingLoad?.value

    XCTAssertEqual(summary(harness), autoRows)
    XCTAssertEqual(harness.store.limits, [200, 200, 200], "the first page, the filter's, then the change")
  }

  /// Window > Clear Archive awaits only the load `show()` started, then asks with its count: a change during that
  /// load is in it.
  func testTheOpeningLoadCountsAChangeForClearArchive() async throws {
    let harness = try made()
    harness.store.holdsReads = true
    harness.controller.show()
    let opening = try XCTUnwrap(harness.controller.pendingLoad)
    try await until("the first read") { harness.store.heldReads == 1 }
    harness.model.onChange?()
    await settleTurns()
    // Another change while the first one is read again; the first page is on screen by then.
    var rowsDuringSecondRead: Int?
    harness.store.changesDuringRead = [2: { [store = harness.store, model = harness.model,
                                            table = harness.controller.tableView] in
      rowsDuringSecondRead = table.numberOfRows
      store.addCopyOfLast()
      model.onChange?()
    }]

    harness.store.releaseReads()
    await opening.value
    XCTAssertEqual(rowsDuringSecondRead, 200, "the first page shows while the change is read")
    XCTAssertEqual(harness.store.limits, [200, 200, 200], "the second change is read too")
    harness.controller.confirmClearArchive()

    let sheet = try XCTUnwrap(harness.controller.clearSheet)
    XCTAssertTrue(sheet.bodyField.stringValue.contains("254"), sheet.bodyField.stringValue)
    XCTAssertEqual(harness.controller.load.phase, .idle)
  }

  // MARK: - Overtaken and failed loads

  /// Two filters in a row: the first one's page returns while the second is read. It neither ends the second load nor
  /// takes over a change recorded for it.
  func testAReloadOvertakenByANewerOneLeavesItLoading() async throws {
    let harness = try await shown()
    harness.store.holdsReads = true
    harness.controller.setCloseTypeFilter(.closed)
    let older = try XCTUnwrap(harness.controller.pendingLoad)
    try await until("the older read") { harness.store.heldReads == 1 }
    harness.controller.setCloseTypeFilter(.autoArchived)
    let newer = try XCTUnwrap(harness.controller.pendingLoad)
    try await until("the newer read") { harness.store.heldReads == 2 }
    harness.model.onChange?()
    await settleTurns()

    harness.store.releaseOldestRead()
    // A wrongly started read would be held, so the older load would never end: watch for it first.
    await settleTurns()
    XCTAssertEqual(harness.store.limits, [200, 200, 200], "the older load asks for nothing more")
    XCTAssertEqual(harness.controller.load.phase, .firstPage(changed: true),
                   "the newer load is still reading, and the change is its own")
    let next = Task { await harness.controller.loadMore() }
    await settleTurns()
    XCTAssertEqual(harness.store.limits, [200, 200, 200], "no next page while a first page loads")

    harness.store.releaseReads()
    await older.value
    await next.value
    await newer.value
    await harness.controller.pendingLoad?.value
    XCTAssertEqual(summary(harness), autoRows)
    XCTAssertEqual(harness.store.limits, [200, 200, 200, 200], "then the change is read")
    XCTAssertEqual(harness.controller.load.phase, .idle)
  }

  /// A first page that fails ends its load: the footer says so, and the next change and the next page load again.
  func testAFailedFirstPageEndsItsLoad() async throws {
    let harness = try made()
    harness.store.failingReads = [1, 2]
    harness.controller.show()
    await harness.controller.pendingLoad?.value
    XCTAssertEqual(harness.controller.footerLabel.stringValue, "The Archive could not be read.")
    XCTAssertEqual(harness.controller.load.phase, .failed)
    await harness.controller.loadMore()
    XCTAssertEqual(harness.store.limits.count, 2, "asked for outright, the next page is tried")

    harness.model.onChange?()
    await harness.controller.pendingLoad?.value
    XCTAssertEqual(summary(harness), "200 from Closed 0")
    await (try startLoadMore(harness)).value
    XCTAssertEqual(summary(harness), "253 from Closed 0")
  }

  // MARK: - Errors (#1008)

  /// Typing on while a search is read does not cancel that read, which showed as "The Archive could not be read."
  func testTypingDuringASearchShowsNoFailure() async throws {
    let harness = try await shown()
    harness.controller.searchDebounce = .zero
    harness.store.holdsReads = true
    harness.controller.setSearchText("Auto")
    let first = try XCTUnwrap(harness.controller.pendingLoad)
    try await until("the search's read") { harness.store.heldReads == 1 }

    harness.controller.searchDebounce = .seconds(3600)     // never over: the next search does not start here
    harness.controller.setSearchText("Auto 1")
    harness.store.releaseReads()
    await first.value
    XCTAssertEqual(harness.controller.footerLabel.stringValue, "3 results")
    XCTAssertEqual(summary(harness), autoRows)
    XCTAssertEqual(harness.controller.load.phase, .idle)

    harness.controller.searchDebounce = .zero
    harness.controller.setSearchText("Auto 1")
    await harness.controller.pendingLoad?.value
    XCTAssertEqual(harness.controller.footerLabel.stringValue, "1 result")
  }

  /// A failed load-more is not tried again by itself, not even when the loading row's removal moves the list; the
  /// user's scroll tries again.
  func testAFailedLoadMoreWaitsForAScroll() async throws {
    let harness = try await shown()
    harness.store.failingReads = Set(2...40)
    let clip = try XCTUnwrap(harness.controller.tableView.enclosingScrollView?.contentView)
    harness.controller.tableView.scrollRowToVisible(199)
    await harness.controller.pendingLoad?.value
    harness.controller.window?.contentView?.layoutSubtreeIfNeeded()
    NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: clip)
    await settleTurns()
    XCTAssertEqual(harness.store.limits, [200, 400], "one try")
    XCTAssertEqual(harness.controller.footerLabel.stringValue, "The Archive could not be read.")
    XCTAssertEqual(harness.controller.load.phase, .failed)

    harness.store.failingReads = []
    NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification,
                                    object: harness.controller.tableView.enclosingScrollView)
    await harness.controller.pendingLoad?.value
    XCTAssertEqual(summary(harness), "253 from Closed 0")
    XCTAssertEqual(harness.controller.footerLabel.stringValue, "253 items")
  }

  /// The same from the keyboard: keeping the selection while the failure shows is not a retry, moving it is.
  func testAFailedLoadMoreWaitsForASelectionChange() async throws {
    let harness = try await shown()
    harness.store.failingReads = Set(2...40)
    await (try startLoadMore(harness)).value
    await settleTurns()
    XCTAssertEqual(harness.store.limits, [200, 400], "one try")
    XCTAssertEqual(harness.controller.tableView.selectedRow, 199)

    harness.store.failingReads = []
    harness.controller.tableView.selectRowIndexes([198], byExtendingSelection: false)
    await harness.controller.pendingLoad?.value
    XCTAssertEqual(summary(harness), "253 from Closed 0")
  }

  /// Keys that ask to go further retry too, though they post no live scroll and here change no selection: Page Down,
  /// End, and Down on the last item.
  func testAFailedLoadMoreIsRetriedByNavigationKeys() async throws {
    let keys: [(name: String, code: UInt16, characters: String)] = [
      ("Page Down", 121, "\u{F72D}"), ("End", 119, "\u{F72B}"), ("Down", 125, "\u{F701}"),
    ]
    for key in keys {
      let harness = try await shown()
      let window = try XCTUnwrap(harness.controller.window)
      harness.store.failingReads = Set(2...40)
      await (try startLoadMore(harness)).value
      await settleTurns()
      XCTAssertEqual(harness.store.limits, [200, 400], key.name)

      harness.store.failingReads = []
      XCTAssertTrue(window.firstResponder === harness.controller.tableView)
      window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .function, timestamp: 0, windowNumber: window.windowNumber,
        context: nil, characters: key.characters, charactersIgnoringModifiers: key.characters, isARepeat: false,
        keyCode: key.code)))
      XCTAssertTrue(harness.controller.isLoadingMore, key.name)
      await harness.controller.pendingLoad?.value
      XCTAssertEqual(summary(harness), "253 from Closed 0", key.name)
    }
  }

  /// A change that is read successfully after a failure ends the pause.
  func testARefreshAfterAFailedLoadMoreLoadsOn() async throws {
    let harness = try await shown()
    harness.store.failingReads = Set(2...40)
    await (try startLoadMore(harness)).value
    await settleTurns()
    harness.store.failingReads = []
    harness.model.onChange?()
    await harness.controller.pendingLoad?.value            // the refresh, which starts the next page
    await harness.controller.pendingLoad?.value
    XCTAssertEqual(summary(harness), "253 from Closed 0")
    XCTAssertEqual(harness.store.limits, [200, 400, 200, 400])
  }

  /// Restoring while a reload has replaced a load-more: the loading row is still in the table, so it stays in the
  /// entries until the reload lands.
  func testRestoringDuringAReloadKeepsTheTableAndItsEntriesInStep() async throws {
    let harness = try await shown()
    let controller = harness.controller
    harness.store.holdsReads = true
    let more = try startLoadMore(harness)
    try await until("the load-more read") { harness.store.heldReads == 1 }
    controller.setCloseTypeFilter(.closed)
    let reload = try XCTUnwrap(controller.pendingLoad)
    try await until("the reload's read") { harness.store.heldReads == 2 }

    controller.tableView.selectRowIndexes([0], byExtendingSelection: false)
    controller.restoreSelected(nil)
    XCTAssertEqual(summary(harness), "199 from Closed 1")
    XCTAssertEqual(controller.entries.count, 200, "199 items and the loading row")
    XCTAssertEqual(controller.tableView.numberOfRows, controller.entries.count)

    harness.store.releaseReads()
    await more.value
    await reload.value
    XCTAssertEqual(summary(harness), "200 from Closed 1", "a full page: the restored row takes no place (#1088)")
    XCTAssertEqual(controller.tableView.numberOfRows, controller.entries.count)
  }
}

/// A filtering archive store whose reads (and banner check) wait until the test releases them. Main actor, so a load
/// reaches it in a bounded number of main-actor turns.
@MainActor
private final class GatedArchiveStore: ArchiveStoring, ArchiveBannerStoring {
  private struct ReadFailure: Error {}

  private var stored: [ArchivedItem]
  /// The reads that throw, and what happens during a read, by its number (the first is 1).
  var failingReads: Set<Int> = []
  var changesDuringRead: [Int: @MainActor () -> Void] = [:]
  var holdsReads = false
  var holdsBanner = false
  /// The limit of every read, in the order asked.
  private(set) var limits: [Int?] = []
  private var reads: [CheckedContinuation<Void, Never>] = []
  private var banner: CheckedContinuation<Void, Never>?

  init(items: [ArchivedItem]) { stored = items }

  var heldReads: Int { reads.count }
  var isBannerHeld: Bool { banner != nil }

  /// One more archived item, like the last one.
  func addCopyOfLast() {
    guard let last = stored.last else { return }
    stored.append(ArchivedItem(reason: last.reason, archivedAt: last.archivedAt, source: last.source,
                               section: last.section,
                               snapshot: NodeSnapshot(kind: last.snapshot.kind, createdAt: last.archivedAt)))
  }

  func releaseOldestRead() { if !reads.isEmpty { reads.removeFirst().resume() } }
  func releaseNewestRead() { reads.popLast()?.resume() }

  /// Releases every held read; later ones do not wait.
  func releaseReads() {
    holdsReads = false
    let held = reads
    reads = []
    held.forEach { $0.resume() }
  }

  func releaseBanner() {
    holdsBanner = false
    banner?.resume()
    banner = nil
  }

  func items(matching filter: ArchiveFilter, limit: Int?) async throws -> ArchivePage {
    limits.append(limit)
    let number = limits.count
    if holdsReads { await withCheckedContinuation { reads.append($0) } }
    try Task.checkCancellation()                     // as the database does
    if failingReads.contains(number) { throw ReadFailure() }
    let items = Array(stored.filter(filter.matches).prefix(limit ?? stored.count))
    changesDuringRead[number]?()
    return ArchivePage(items: items, unreadable: 0)
  }

  func count(matching filter: ArchiveFilter) async throws -> Int { stored.filter(filter.matches).count }
  func add(_ items: [ArchivedItem], onConflict policy: ArchiveConflictPolicy) async throws -> Int { items.count }
  func remove(_ ids: [NodeID]) async throws {}
  func removeAll() async throws {}

  func isEducationBannerDismissed() async throws -> Bool {
    if holdsBanner { await withCheckedContinuation { banner = $0 } }
    return true
  }

  func dismissEducationBanner(at date: Date) async throws {}
}
