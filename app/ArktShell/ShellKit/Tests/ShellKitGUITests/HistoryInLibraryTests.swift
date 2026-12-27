import AppKit
import EngineAPI
import EngineAPITestSupport
import FakeEngineKit
import Motion
import XCTest
@testable import ShellUI

/// A history whose reads wait until the test lets them go, to put changes and searches between them.
@MainActor
final class GatedHistory: EngineBrowsingHistory {
  let memory: MemoryBrowsingHistory
  var holdsReads = false
  var holdsDeletions = false
  var holdsCounts = false
  private(set) var iconRequests: [URL] = []
  var failsDeletions = false
  private(set) var held: [CheckedContinuation<Void, Never>] = []
  private(set) var limits: [Int] = []

  init(_ memory: MemoryBrowsingHistory) { self.memory = memory }

  func release() {
    let waiting = held
    held = []
    for reader in waiting { reader.resume() }
  }

  func releaseFirst() {
    if !held.isEmpty { held.removeFirst().resume() }
  }

  private func hold() async { await withCheckedContinuation { held.append($0) } }

  func visits(matching query: BrowsingHistoryQuery, after: BrowsingVisit?, limit: Int) async throws
    -> BrowsingHistoryPage {
    limits.append(limit)
    let page = try await memory.visits(matching: query, after: after, limit: limit)
    if holdsReads { await hold() }                 // what was read is of before anything that happens meanwhile
    return page
  }
  func count(matching query: BrowsingHistoryQuery) async throws -> Int {
    if holdsCounts { await hold() }
    return try await memory.count(matching: query)
  }
  func delete(_ visits: [BrowsingVisit], source: BrowsingHistorySource) async throws {
    if holdsDeletions { await hold() }
    if failsDeletions { throw BrowsingHistoryError.unavailable }
    try await memory.delete(visits, source: source)
  }
  func delete(matching query: BrowsingHistoryQuery, listedAt: Date?) async throws {
    if holdsDeletions { await hold() }
    if failsDeletions { throw BrowsingHistoryError.unavailable }
    try await memory.delete(matching: query, listedAt: listedAt)
  }
  func visited(among pages: [URL]) async throws -> Set<URL> { try await memory.visited(among: pages) }
  func favicons(of pages: [URL]) async -> [URL: Data] {
    iconRequests += pages
    return await memory.favicons(of: pages)
  }
  func observe(_ handler: @escaping @MainActor () -> Void) -> EngineObservation { memory.observe(handler) }
}

/// The History section of the Library (#631, design/library-history).
@MainActor
final class HistoryInLibraryTests: XCTestCase {
  private let settings = AppSettings.ephemeral()
  private let memory = MemoryBrowsingHistory()
  private lazy var history = GatedHistory(memory)
  private var library: LibraryWindowController!
  private var section: HistorySectionController!
  private var opened: [(page: String, inBackground: Bool)] = []
  private var said: [String] = []

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    memory.calendar = .sample
    memory.now = { ArchiveRow.sampleNow }
  }

  override func tearDown() async throws {
    history.release()
    if let window = library?.window {
      for sheet in window.sheets { window.endSheet(sheet) }
      window.close()
    }
    library = nil
    section = nil
  }

  // MARK: Set up

  private func url(_ name: String) -> URL { URL(string: "https://\(name).example/")! }

  private func visit(_ name: String, hoursAgo: Double = 0, title: String? = nil) {
    memory.record(url(name), title: title ?? name, at: ArchiveRow.sampleNow.addingTimeInterval(-hoursAgo * 3_600))
  }

  /// Two pages today, two yesterday, one the day before.
  private func visitThreeDays() {
    visit("a", hoursAgo: 1)
    visit("b", hoursAgo: 2)
    visit("c", hoursAgo: 17)
    visit("d", hoursAgo: 18)
    visit("e", hoursAgo: 41)
  }

  /// The Library on its History, with the first page read and counted.
  private func open(reduceMotion: Bool = false) async {
    settings.libraryLastSection = .history
    section = HistorySectionController(history: history)
    section.now = { ArchiveRow.sampleNow }
    section.calendar = { .sample }
    section.searchDebounce = .zero
    section.reduceMotion = { reduceMotion }
    section.removalMotion = {
      var motion = HistoryMotion.removal(reduceMotion: $0)
      motion.duration = 0
      return motion
    }
    section.announce = { [weak self] text, _ in self?.said.append(text) }
    section.onOpen = { [weak self] visit, inBackground in self?.opened.append((visit.title, inBackground)) }
    library = LibraryWindowController(model: DownloadsModel(engine: InMemoryEngine(), settings: settings),
                                      settings: settings, history: section)
    library.show(section: .history)
    if !history.holdsReads { await section.pendingLoad?.value }
    library.window?.contentView?.layoutSubtreeIfNeeded()
  }

  /// The table's lines as words: a day's title, a page's, or "...".
  private var lines: [String] {
    section.entries.map {
      switch $0 {
      case .day(let day): day.heading.title
      case .visit(let index): section.visits[index].title
      case .loading: "..."
      }
    }
  }

  private func row(_ title: String) throws -> Int { try XCTUnwrap(lines.firstIndex(of: title), title) }

  private func select(_ titles: String...) throws {
    section.tableView.selectRowIndexes(IndexSet(try titles.map(row)), byExtendingSelection: false)
  }

  private var selected: [String] { section.tableView.selectedRowIndexes.map { lines[$0] } }

  private func press(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], isRepeat: Bool = false) throws {
    let event = try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
      characters: "", charactersIgnoringModifiers: "", isARepeat: isRepeat, keyCode: code))
    section.tableView.keyDown(with: event)
  }

  private func settle() async {
    await suspendUntil("the deletion settled") { section.isSettled }
    await section.pendingLoad?.value
  }

  private func dayCell(_ title: String) throws -> HistoryDayCellView {
    let view = section.tableView.view(atColumn: 0, row: try row(title), makeIfNecessary: true)
    return try XCTUnwrap(view as? HistoryDayCellView)
  }

  // MARK: The section

  func testPagesAreListedByDayWithTheirCount() async throws {
    visitThreeDays()
    await open()
    XCTAssertEqual(lines, ["Today", "a", "b", "Yesterday", "c", "d", "Saturday", "e"])
    XCTAssertEqual(section.footerLabel.stringValue, "5 visits")
    XCTAssertEqual(section.resultsLabel.stringValue, "")
    XCTAssertTrue(section.emptyState.isHidden)
    XCTAssertTrue(library.searchField.isHidden, "the section's own field stands there")
    XCTAssertTrue(library.window?.firstResponder === section.tableView)
    XCTAssertEqual(section.view.frame.maxX, library.window?.contentView?.bounds.width)
    let cell = try XCTUnwrap(section.tableView.view(atColumn: 0, row: 1, makeIfNecessary: true) as? HistoryRowCellView)
    XCTAssertEqual(cell.hostView.text, "a.example")
    XCTAssertEqual(cell.timeField.stringValue, ArchiveClock(calendar: .sample).time(section.visits[0].visited))
  }

  func testWithoutAHistoryTheLibraryKeepsItsPlaceholder() throws {
    library = LibraryWindowController(model: DownloadsModel(engine: InMemoryEngine(), settings: settings),
                                      settings: settings)
    library.show(section: .history)
    XCTAssertEqual(library.empty, .history)
    XCTAssertFalse(library.searchField.isHidden)
    XCTAssertFalse(library.searchField.isEnabled)
  }

  func testAnEmptyHistorySaysSo() async throws {
    await open()
    XCTAssertFalse(section.emptyState.isHidden)
    XCTAssertEqual(section.emptyState.titleField.stringValue, "No history yet")
    XCTAssertEqual(section.footerLabel.stringValue, "")
    XCTAssertTrue(section.tryAgainPill.isHidden)
    // A first visit takes its place.
    visit("a")
    await section.pendingLoad?.value
    XCTAssertTrue(section.emptyState.isHidden)
    XCTAssertEqual(lines, ["Today", "a"])
  }

  func testAFailedReadOffersToTryAgain() async throws {
    visit("a")
    memory.isUnavailable = true
    await open()
    XCTAssertEqual(section.emptyState.titleField.stringValue, "History could not be read")
    XCTAssertFalse(section.tryAgainPill.isHidden)
    memory.isUnavailable = false
    section.tryAgainPill.performClick(nil)
    await section.pendingLoad?.value
    XCTAssertEqual(lines, ["Today", "a"])
    XCTAssertTrue(section.tryAgainPill.isHidden && section.emptyState.isHidden)
  }

  func testAVisitElsewhereKeepsTheSelection() async throws {
    visitThreeDays()
    await open()
    try select("b", "d")
    visit("new")
    await section.pendingLoad?.value
    XCTAssertEqual(lines.prefix(3), ["Today", "new", "a"])
    XCTAssertEqual(selected, ["b", "d"])
    XCTAssertEqual(section.footerLabel.stringValue, "2 of 6 selected")
  }

  /// A visit that comes while the first page is read is in the list when the load ends.
  func testAChangeDuringTheFirstPageIsRead() async throws {
    visit("a", hoursAgo: 1)
    history.holdsReads = true
    await open()
    await suspendUntil("the read is on its way") { !history.held.isEmpty }
    visit("b")
    history.holdsReads = false
    history.release()
    await section.pendingLoad?.value
    XCTAssertEqual(lines, ["Today", "b", "a"])
  }

  /// During an import the history changes about ten times a second. A first page or a search that waited for a read
  /// without a change would stay empty.
  func testTheFirstPageShowsAlthoughTheHistoryKeepsChanging() async throws {
    visit("a", hoursAgo: 1)
    history.holdsReads = true
    await open()
    await suspendUntil("the first page is read") { history.held.count == 1 }
    visit("b")
    visit("c")
    history.release()
    await suspendUntil("what changed is read") { history.held.count == 1 }
    XCTAssertEqual(lines, ["Today", "a"], "the first page shows after one read")
    XCTAssertEqual(history.limits.count, 2)
    history.holdsReads = false
    history.release()
    await section.pendingLoad?.value
    XCTAssertEqual(Set(lines), ["Today", "a", "b", "c"])
    XCTAssertEqual(history.limits.count, 2, "several changes, one more read")
  }

  /// A slow engine is asked for one list at a time.
  func testChangesDuringARefreshAreReadOnceAfterIt() async throws {
    visit("a", hoursAgo: 1)
    await open()
    let reads = history.limits.count
    history.holdsReads = true
    visit("b")
    await suspendUntil("the list is read again") { history.held.count == 1 }
    let refresh = section.pendingLoad
    for name in ["c", "d", "e"] {
      visit(name)
      for _ in 0..<50 { await Task.yield() }
    }
    XCTAssertEqual(history.held.count, 1, "no read beside it")
    history.release()
    await suspendUntil("the changes are read") { history.held.count == 1 }
    history.holdsReads = false
    history.release()
    await refresh?.value
    XCTAssertEqual(Set(lines), ["Today", "a", "b", "c", "d", "e"])
    XCTAssertEqual(history.limits.count, reads + 2)
  }

  /// Counting belongs to the refresh: a change meanwhile starts no second one beside it.
  func testAChangeWhileTheHistoryIsCountedWaits() async throws {
    visit("a", hoursAgo: 1)
    await open()
    let reads = history.limits.count
    history.holdsCounts = true
    visit("b")
    await suspendUntil("the history is counted") { history.held.count == 1 }
    let refresh = section.pendingLoad
    visit("c")
    for _ in 0..<50 { await Task.yield() }
    XCTAssertEqual(history.held.count, 1)
    XCTAssertEqual(history.limits.count, reads + 1)
    history.holdsCounts = false
    history.release()
    await refresh?.value
    XCTAssertEqual(history.limits.count, reads + 2)
    XCTAssertEqual(section.total, 3)
  }

  /// The counts of the first page belong to its load, also when nothing changed before them.
  func testChangesWhileTheFirstPageIsCountedAreReadOnceAfterIt() async throws {
    visit("a", hoursAgo: 1)
    history.holdsReads = true
    await open()
    await suspendUntil("the first page is read") { history.held.count == 1 }
    history.holdsReads = false
    history.holdsCounts = true
    let load = section.pendingLoad
    history.release()
    await suspendUntil("the history is counted") { history.held.count == 1 && lines == ["Today", "a"] }
    visit("b")
    for _ in 0..<50 { await Task.yield() }
    XCTAssertEqual(history.limits.count, 1, "no read beside the counts")
    history.holdsReads = true
    history.holdsCounts = false
    history.release()
    await suspendUntil("the change is read") { history.limits.count == 2 && history.held.count == 1 }
    visit("c")
    for _ in 0..<50 { await Task.yield() }
    XCTAssertEqual(history.held.count, 1, "one read at a time")
    history.holdsReads = false
    history.release()
    await load?.value
    XCTAssertEqual(Set(lines), ["Today", "a", "b", "c"])
    XCTAssertEqual(history.limits.count, 3)
    XCTAssertEqual(section.total, 3)
  }

  /// One refresh at a time is meant for one list: a search does not wait for the counts of the list before it.
  func testASearchDoesNotWaitForTheRefreshBeforeIt() async throws {
    visitThreeDays()
    await open()
    history.holdsCounts = true
    visit("new")
    await suspendUntil("the history is counted") { history.held.count == 1 }
    let refresh = section.pendingLoad
    visit("newer")
    section.setSearchText("d.example")
    await suspendUntil("the search shows") { lines == ["Yesterday", "d"] }
    XCTAssertEqual(history.held.count, 2, "both counts are still on their way")
    history.holdsCounts = false
    history.release()
    await refresh?.value
    await section.pendingLoad?.value
    XCTAssertEqual(lines, ["Yesterday", "d"])
    XCTAssertEqual(section.resultsLabel.stringValue, "1 result")
  }

  /// The search is read before the engine has deleted, and answers after it.
  func testAPageReadBeforeADeletionEndedDoesNotBringItsRowsBack() async throws {
    visitThreeDays()
    await open()
    history.holdsReads = true
    for isSearch in [true, false] {
      if isSearch { section.setSearchText("example") } else { visit("new") }
      await suspendUntil("the list is read") { history.held.count == 1 }
      let load = section.pendingLoad
      let name = isSearch ? "a" : "b"
      try select(name)
      section.deleteSelected()
      await suspendUntil("it is deleted") { section.pendingDeletions.isEmpty }
      history.release()
      await suspendUntil("the list is read again") { history.held.count == 1 }
      XCTAssertFalse(lines.contains(name), "search: \(isSearch)")
      history.holdsReads = false
      history.release()
      await load?.value
      await settle()
      XCTAssertFalse(lines.contains(name))
      history.holdsReads = true
    }
  }

  func testLeavingAndComingBackStartsOver() async throws {
    visitThreeDays()
    await open()
    section.setSearchText("a")
    await section.pendingLoad?.value
    section.setSource(.local)
    library.select(.downloads)
    XCTAssertTrue(section.view.isHidden && section.searchField.isHidden)
    library.select(.history)
    await section.pendingLoad?.value
    XCTAssertEqual(section.query, BrowsingHistoryQuery())
    XCTAssertEqual(section.searchField.stringValue, "")
    XCTAssertEqual(section.sourcePopUp.titleOfSelectedItem, "All history")
    XCTAssertEqual(section.visits.count, 5)
  }

  func testTheRowsOfTheLastSearchAreGoneWhenTheSectionOpensAgain() async throws {
    visitThreeDays()
    await open()
    section.setSearchText("d.example")
    await section.pendingLoad?.value
    library.select(.downloads)
    history.holdsReads = true
    library.select(.history)
    XCTAssertEqual(lines, [])
    XCTAssertEqual(section.resultsLabel.stringValue, "", "of the last search")
    XCTAssertTrue(section.emptyState.isHidden, "no word before the answer")
    await suspendUntil("the list is read") { !history.held.isEmpty }
    history.holdsReads = false
    history.release()
    await section.pendingLoad?.value
    XCTAssertEqual(section.visits.count, 5)
  }

  /// The search was cleared, but the section was left before the whole list was read.
  func testRowsOfAClearedSearchAreGoneWhenTheSectionOpensAgain() async throws {
    visitThreeDays()
    await open()
    section.setSearchText("d.example")
    await section.pendingLoad?.value
    history.holdsReads = true
    section.setSearchText("")
    await suspendUntil("the whole list is read") { history.held.count == 1 }
    library.select(.downloads)
    library.select(.history)
    XCTAssertEqual(lines, [])
    await suspendUntil("it is read again") { history.held.count == 2 }
    history.holdsReads = false
    history.release()
    await section.pendingLoad?.value
    XCTAssertEqual(section.visits.count, 5)
  }

  // MARK: Search and filter

  /// The last list's count is no count of the new results.
  func testANewSearchShowsNoCountUntilItIsCounted() async throws {
    visitThreeDays()
    await open()
    history.holdsCounts = true
    section.setSearchText("d.example")
    await suspendUntil("the results show") { lines == ["Yesterday", "d"] }
    XCTAssertEqual(section.resultsLabel.stringValue, "")
    history.holdsCounts = false
    await suspendUntil("they are counted") { !history.held.isEmpty }
    history.release()
    await section.pendingLoad?.value
    XCTAssertEqual(section.resultsLabel.stringValue, "1 result")
  }

  func testDownWithoutResultsKeepsTheFocusInTheSearchField() async throws {
    visitThreeDays()
    await open()
    section.setSearchText("nothing")
    await section.pendingLoad?.value
    library.window?.makeFirstResponder(section.searchField)
    let before = library.window?.firstResponder
    XCTAssertTrue(section.control(section.searchField, textView: NSTextView(),
                                  doCommandBy: #selector(NSResponder.moveDown(_:))))
    XCTAssertTrue(library.window?.firstResponder === before)
  }

  func testASearchKeepsTheDaysMarksTheMatchAndCounts() async throws {
    visit("flora", hoursAgo: 1, title: "Field guide")
    visit("maps", hoursAgo: 2, title: "Trail map")
    visit("notes", hoursAgo: 41, title: "Flora of the north")
    await open()
    said = []
    section.setSearchText("flora")
    await section.pendingLoad?.value
    XCTAssertEqual(lines, ["Today", "Field guide", "Saturday", "Flora of the north"])
    XCTAssertEqual(section.resultsLabel.stringValue, "2 results")
    XCTAssertEqual(said, ["2 results"])
    XCTAssertEqual(section.footerLabel.stringValue, "3 visits")
    let cell = try XCTUnwrap(section.tableView.view(atColumn: 0, row: 1, makeIfNecessary: true) as? HistoryRowCellView)
    XCTAssertEqual(cell.titleView.highlights.count, 0)
    XCTAssertEqual(cell.hostView.highlights.count, 1, "found by its address")

    section.setSearchText("nothing")
    await section.pendingLoad?.value
    XCTAssertEqual(section.emptyState.titleField.stringValue, "No results")
    XCTAssertEqual(section.resultsLabel.stringValue, "No results")
    library.cancelOperation(nil)
    await section.pendingLoad?.value
    XCTAssertEqual(section.visits.count, 3)
    XCTAssertEqual(library.window?.isVisible, true, "Escape clears the search first")
  }

  /// The answer to an earlier search comes after the later one's: it is dropped.
  func testALateAnswerDoesNotReplaceTheNewerSearch() async throws {
    visitThreeDays()
    await open()
    history.holdsReads = true
    section.setSearchText("a")
    await suspendUntil("the first search is read") { history.held.count == 1 }
    let first = section.pendingLoad
    history.holdsReads = false
    section.setSearchText("d.example")
    await section.pendingLoad?.value
    XCTAssertEqual(lines, ["Yesterday", "d"])
    history.release()
    await first?.value
    XCTAssertEqual(lines, ["Yesterday", "d"])
    XCTAssertEqual(section.resultsLabel.stringValue, "1 result")
  }

  func testTheListFadesToSearchResultsButNotUnderReduceMotion() async throws {
    for reduceMotion in [false, true] {
      visitThreeDays()
      await open(reduceMotion: reduceMotion)
      XCTAssertFalse(section.isCrossfading)
      section.setSearchText("d.example")
      await suspendUntil("the results show") { lines == ["Yesterday", "d"] }
      XCTAssertEqual(section.isCrossfading, !reduceMotion)
      library.window?.close()
    }
  }

  func testTheShowPopUpFiltersBySource() async throws {
    visit("here", hoursAgo: 1)
    memory.record([ImportedVisitRecord(url: "https://there.example/", title: "there",
                                       time: ArchiveRow.sampleNow.addingTimeInterval(-7_200), transition: 0)])
    await open()
    let popUp = section.sourcePopUp
    XCTAssertEqual(popUp.itemTitles, ["All history", "This Mac", "Imported"])
    XCTAssertEqual(popUp.itemArray.map { $0.badge?.stringValue }, [nil, nil, "1"])
    XCTAssertEqual(popUp.cell?.accessibilityLabel(), "Show")
    XCTAssertEqual(popUp.cell?.accessibilityValue() as? String, "All history")
    let width = popUp.frame.width
    popUp.selectItem(at: 2)
    popUp.sendAction(popUp.action, to: popUp.target)
    await section.pendingLoad?.value
    library.window?.contentView?.layoutSubtreeIfNeeded()
    XCTAssertEqual(lines, ["Today", "there"])
    XCTAssertEqual(section.resultsLabel.stringValue, "1 result")
    XCTAssertEqual(popUp.cell?.accessibilityLabel(), "Show")
    XCTAssertEqual(popUp.cell?.accessibilityValue() as? String, "Imported")
    XCTAssertNotEqual(popUp.frame.width, width, "as wide as its choice")
    section.setSource(.local)
    await section.pendingLoad?.value
    XCTAssertEqual(lines, ["Today", "here"])
  }

  // MARK: Open

  func testOpenIsOnTheOneSelectedRow() async throws {
    visitThreeDays()
    await open()
    XCTAssertNil(section.openPill.superview)
    try select("b")
    let rowView = section.tableView.rowView(atRow: try row("b"), makeIfNecessary: false)
    XCTAssertTrue(section.openPill.superview === rowView)
    section.openPill.performClick(nil)
    try press(36)
    section.openSelected(inBackground: true)
    XCTAssertEqual(opened.map(\.page), ["b", "b", "b"])
    XCTAssertEqual(opened.map(\.inBackground), [false, false, true])
    try select("a", "b")
    XCTAssertNil(section.openPill.superview)
    try press(36)
    XCTAssertEqual(opened.count, 3, "Return opens one page, never several")
  }

  // MARK: Delete

  func testDeleteRemovesWhatIsSelectedAndGoesOn() async throws {
    visitThreeDays()
    await open()
    try select("b")
    try press(51)
    XCTAssertEqual(lines, ["Today", "a", "Yesterday", "c", "d", "Saturday", "e"], "at once")
    XCTAssertEqual(selected, ["c"], "the page after it")
    try press(117)
    XCTAssertEqual(selected, ["d"])
    await settle()
    XCTAssertEqual(lines, ["Today", "a", "Yesterday", "d", "Saturday", "e"])
    XCTAssertEqual(section.tableView.numberOfRows, 6)
    XCTAssertEqual(section.footerLabel.stringValue, "3 visits")
    let left = try await memory.count(matching: .init())
    XCTAssertEqual(left, 3)
    XCTAssertTrue(said.contains("1 page deleted"))
  }

  func testTheLastPagesOfADayTakeItsHeading() async throws {
    visitThreeDays()
    await open()
    try select("c", "d")
    section.deleteSelected()
    XCTAssertEqual(lines, ["Today", "a", "b", "Saturday", "e"])
    await settle()
    library.window?.makeFirstResponder(section.tableView)
    section.tableView.selectAll(nil)
    section.deleteSelected()
    await settle()
    XCTAssertEqual(lines, [])
    let editor = try XCTUnwrap(section.searchField.currentEditor(), "the empty list gives the keyboard to the search")
    XCTAssertTrue(library.window?.firstResponder === editor)
    XCTAssertEqual(section.emptyState.titleField.stringValue, "No history yet")
    XCTAssertFalse(section.emptyState.isHidden)
  }

  /// The engine has not deleted them yet when the list is read again: they do not come back for a moment.
  func testDeletedPagesStayAwayWhileTheEngineDeletes() async throws {
    visitThreeDays()
    await open()
    history.holdsDeletions = true
    try select("a")
    section.deleteSelected()
    await suspendUntil("the engine deletes") { history.held.count == 1 }
    section.setSearchText("example")
    await section.pendingLoad?.value
    XCTAssertFalse(lines.contains("a"))
    visit("new")
    history.holdsDeletions = false
    history.release()
    await settle()
    XCTAssertEqual(lines.prefix(3), ["Today", "new", "b"])
  }

  func testAFailedDeletionBringsThePagesBack() async throws {
    visitThreeDays()
    await open()
    history.failsDeletions = true
    try select("a")
    section.deleteSelected()
    XCTAssertFalse(lines.contains("a"))
    await settle()
    XCTAssertEqual(lines.prefix(2), ["Today", "a"])
    XCTAssertEqual(section.toasts.current?.text, "History could not be deleted.")
    XCTAssertFalse(said.contains("1 page deleted"), "nothing was")
  }

  /// A held key does not clear the history row by row: there is no undo.
  func testAHeldDeleteKeyDeletesOnce() async throws {
    visitThreeDays()
    await open()
    try select("a")
    try press(51)
    for code: UInt16 in [51, 51, 117] { try press(code, isRepeat: true) }
    await settle()
    XCTAssertEqual(section.visits.map(\.title), ["b", "c", "d", "e"])
  }

  /// Everything loaded is deleted and more follows: the list waits for the engine, it does not ask on and on for pages
  /// that are about to go.
  func testNothingIsReadOnWhileTheEngineDeletes() async throws {
    for index in 0..<250 { visit("p\(index)", hoursAgo: Double(index) / 100) }
    await open()
    history.holdsDeletions = true
    section.tableView.selectAll(nil)
    section.deleteSelected()
    await suspendUntil("the engine deletes") { history.held.count == 1 && section.tableView.numberOfRows == 0 }
    let reads = history.limits.count
    for _ in 0..<500 { await Task.yield() }
    section.checkAutoLoad()
    for _ in 0..<500 { await Task.yield() }
    XCTAssertEqual(history.limits.count, reads)
    history.holdsDeletions = false
    history.release()
    await settle()
    XCTAssertEqual(section.visits.first?.title, "p100")
  }

  func testUnderReduceMotionRowsFadeBeforeTheGapCloses() async throws {
    visitThreeDays()
    await open(reduceMotion: true)
    try select("b")
    let gone = section.tableView.rowView(atRow: try row("b"), makeIfNecessary: false)
    section.deleteSelected()
    XCTAssertEqual(lines.count, 8, "the row keeps its place while it fades")
    await suspendUntil("the gap closed") { lines.count == 7 }
    XCTAssertEqual(gone?.alphaValue, 1, "ready to be another row")
    await settle()
    XCTAssertEqual(lines, ["Today", "a", "Yesterday", "c", "d", "Saturday", "e"])
  }

  // MARK: Delete Day

  func testDeleteDayShowsUnderThePointerAndAsksFirst() async throws {
    visitThreeDays()
    await open()
    let cell = try dayCell("Yesterday")
    XCTAssertEqual(cell.deleteLink.layer?.opacity, 0)
    cell.layoutSubtreeIfNeeded()
    let middle = NSPoint(x: cell.deleteLink.frame.midX, y: cell.deleteLink.frame.midY)
    XCTAssertFalse(cell.hitTest(cell.convert(middle, to: cell.superview)) === cell.deleteLink, "unseen, no click")
    (section.tableView as? ArchiveTableView)?.hover(try row("Yesterday"))
    XCTAssertEqual(cell.deleteLink.layer?.opacity, 1)
    XCTAssertEqual(try dayCell("Today").deleteLink.layer?.opacity, 0)
    XCTAssertTrue(cell.hitTest(cell.convert(middle, to: cell.superview)) === cell.deleteLink)

    cell.deleteLink.performClick(nil)
    await section.pendingCount?.value
    let sheet = try XCTUnwrap(section.deleteDaySheet)
    XCTAssertEqual(sheet.sheet.view.titleField.stringValue, "Delete Yesterday\u{2019}s history?")
    XCTAssertTrue(sheet.sheet.view.paragraphFields[0].stringValue.hasPrefix("2 pages visited on Sunday, July 8 are"))
    XCTAssertEqual(sheet.sheet.view.paragraphFields.count, 1)
    sheet.sheet.view.cancelButton?.performClick(nil)
    await suspendUntil("the sheet closed") { section.deleteDaySheet == nil }
    XCTAssertEqual(section.visits.count, 5)
  }

  /// The menu of a heading asks the same. During a search only the pages it shows go (#1231).
  func testDeleteDayLeavesWhatASearchHides() async throws {
    visitThreeDays()
    await open()
    section.setSearchText("c.example")
    await section.pendingLoad?.value
    let table = try XCTUnwrap(section.tableView as? ArchiveTableView)
    XCTAssertNil(table.menuForRow?(try row("c")) ?? nil)
    let menu = try XCTUnwrap(table.menuForRow?(try row("Yesterday")) ?? nil)
    XCTAssertEqual(menu.items.map(\.title), ["Delete Day..."])
    XCTAssertEqual(try dayCell("Yesterday").deleteLink.cell?.accessibilityHelp(),
                   "Deletes the pages visited on Sunday, July 8 that match the search or filter")
    menu.performActionForItem(at: 0)
    await section.pendingCount?.value
    let view = try XCTUnwrap(section.deleteDaySheet?.sheet.view)
    XCTAssertTrue(view.paragraphFields[0].stringValue.hasPrefix("1 page "))
    XCTAssertEqual(view.paragraphFields.last?.stringValue, HistoryDeleteDaySheet.note)
    view.primaryButton.performClick(nil)
    await suspendUntil("the day is deleted") { section.deleteDaySheet == nil && section.isSettled }
    let left = try await memory.visits(matching: .init(), after: nil, limit: 9).visits.map(\.title)
    XCTAssertEqual(left, ["a", "b", "d", "e"])
    XCTAssertTrue(said.contains("1 page deleted"), "\(said)")
  }

  /// Asks to delete the day `title` names and confirms; `beforeYes` runs while the sheet asks.
  private func deleteDay(_ title: String, beforeYes: () async throws -> Void = {}) async throws -> String {
    let index = try row(title)
    let day: HistoryDay? = if case .day(let day) = section.entries[index] { day } else { nil }
    section.askToDelete(try XCTUnwrap(day))
    await section.pendingCount?.value
    let view = try XCTUnwrap(section.deleteDaySheet?.sheet.view)
    let words = view.paragraphFields[0].stringValue
    try await beforeYes()
    view.primaryButton.performClick(nil)
    await suspendUntil("the day is deleted") { section.deleteDaySheet == nil && section.isSettled }
    await section.pendingLoad?.value
    return words
  }

  /// Another window opens pages after the list was read: before the user asks, and while the sheet asks.
  func testDeleteDayLeavesVisitsMadeAfterTheListWasRead() async throws {
    visit("a", hoursAgo: 1)
    visit("b", hoursAgo: 2)
    visit("c", hoursAgo: 17)
    await open()
    history.holdsReads = true
    visit("a", hoursAgo: -0.1)
    visit("new", hoursAgo: -0.1)
    await suspendUntil("the list is read again") { history.held.count == 1 }
    let words = try await deleteDay("Today") {
      history.holdsReads = false
      history.release()
      await section.pendingLoad?.value
      XCTAssertEqual(Set(lines), ["Today", "a", "new", "b", "Yesterday", "c"], "the new list is on screen")
      visit("newer", hoursAgo: -0.2)
    }
    XCTAssertTrue(words.hasPrefix("2 pages "), words)
    XCTAssertTrue(said.contains("2 pages deleted"), "\(said)")
    XCTAssertEqual(Set(lines), ["Today", "a", "new", "newer", "Yesterday", "c"])
    let old = DateInterval(start: ArchiveRow.sampleNow.addingTimeInterval(-3 * 3_600), end: ArchiveRow.sampleNow)
    let left = try await memory.count(matching: .init(interval: old))
    XCTAssertEqual(left, 0, "the visits the user saw are gone, also the one to a page visited again")
  }

  /// The time counts from which the list was asked for, not from which it came.
  func testDeleteDayLeavesAVisitMadeWhileTheListWasRead() async throws {
    visit("a", hoursAgo: 1)
    await open()
    var clock = ArchiveRow.sampleNow
    section.now = { clock }
    history.holdsReads = true
    visit("b", hoursAgo: 0.5)
    await suspendUntil("the list is read") { history.held.count == 1 }
    visit("new", hoursAgo: -0.01)
    clock += 60
    history.releaseFirst()
    await suspendUntil("the list came") { lines == ["Today", "b", "a"] }
    let words = try await deleteDay("Today") {
      history.holdsReads = false
      history.release()
      await section.pendingLoad?.value
    }
    XCTAssertTrue(words.hasPrefix("2 pages "), words)
    XCTAssertEqual(lines, ["Today", "new"])
  }

  /// Visits made while the clock ran ahead: the user sees them on the day and wants them gone.
  func testDeleteDayTakesVisitsDatedInTheFuture() async throws {
    visit("a", hoursAgo: 1)
    visit("ahead", hoursAgo: -1)
    visit("tomorrow", hoursAgo: -24)
    visit("c", hoursAgo: 17)
    await open()
    let titles = lines
    let words = try await deleteDay("Today")
    XCTAssertTrue(words.hasPrefix("2 pages "), words)
    XCTAssertEqual(lines, titles.filter { !["Today", "a", "ahead"].contains($0) })
    _ = try await deleteDay(try XCTUnwrap(lines.first))
    XCTAssertEqual(lines, ["Yesterday", "c"], "a day that has not come yet")
  }

  /// A search finds and marks a title by its plain letters.
  func testASearchByPlainLettersFindsATitleWithOthers() async throws {
    visit("a", title: "Trams of \u{141}\u{F3}d\u{17A}")
    visit("b", title: "Trams")
    await open()
    section.setSearchText("lodz")
    await section.pendingLoad?.value
    XCTAssertEqual(lines, ["Today", "Trams of \u{141}\u{F3}d\u{17A}"])
    XCTAssertEqual(section.resultsLabel.stringValue, "1 result")
  }

  /// One page visited here and imported on the same day: deleted under Imported, the visit made here stays.
  func testDeleteUnderAFilterLeavesWhatItHides() async throws {
    visit("both", hoursAgo: 1)
    memory.record([ImportedVisitRecord(url: url("both").absoluteString, title: "both",
                                       time: ArchiveRow.sampleNow.addingTimeInterval(-7_200), transition: 0)])
    await open()
    section.setSource(.imported)
    await section.pendingLoad?.value
    try select("both")
    section.deleteSelected()
    await settle()
    XCTAssertEqual(lines, [])
    XCTAssertEqual(section.emptyState.titleField.stringValue, "No imported history")
    for source in [BrowsingHistorySource.local, .all] {
      section.setSource(source)
      await section.pendingLoad?.value
      XCTAssertEqual(lines, ["Today", "both"])
    }
  }

  /// The filter changed and its list is not read yet: Delete goes by the rows still there, not by the new filter.
  func testDeleteBeforeTheNewFilterIsReadGoesByTheRowsShown() async throws {
    visit("both", hoursAgo: 1)
    memory.record([ImportedVisitRecord(url: url("both").absoluteString, title: "both",
                                       time: ArchiveRow.sampleNow.addingTimeInterval(-7_200), transition: 0)])
    await open()
    section.setSource(.imported)
    await section.pendingLoad?.value
    history.holdsReads = true
    section.setSource(.all)
    await suspendUntil("the new list is read") { history.held.count == 1 }
    guard case .day(let day)? = section.entries.first else { return XCTFail("no day") }
    section.askToDelete(day)
    await section.pendingCount?.value
    let view = try XCTUnwrap(section.deleteDaySheet?.sheet.view)
    XCTAssertEqual(view.paragraphFields.last?.stringValue, HistoryDeleteDaySheet.note)
    view.cancelButton?.performClick(nil)
    await suspendUntil("the sheet closed") { section.deleteDaySheet == nil }
    try select("both")
    section.deleteSelected()
    history.holdsReads = false
    history.release()
    await settle()
    let local = try await memory.count(matching: .init(source: .local))
    let imported = try await memory.count(matching: .init(source: .imported))
    XCTAssertEqual([local, imported], [1, 0], "the visit made here was not on the list")
    XCTAssertEqual(lines, ["Today", "both"])
  }

  /// The new list lands while the sheet asks: the visit made here stays on it, also until the engine is done.
  func testDeleteDayAskedUnderAnotherFilterKeepsTheRowsThatStay() async throws {
    visit("both", hoursAgo: 1)
    memory.record([ImportedVisitRecord(url: url("both").absoluteString, title: "both",
                                       time: ArchiveRow.sampleNow.addingTimeInterval(-7_200), transition: 0)])
    await open()
    section.setSource(.imported)
    await section.pendingLoad?.value
    history.holdsReads = true
    section.setSource(.all)
    await suspendUntil("the new list is read") { history.held.count == 1 }
    guard case .day(let day)? = section.entries.first else { return XCTFail("no day") }
    section.askToDelete(day)
    await section.pendingCount?.value
    history.holdsReads = false
    history.release()
    await section.pendingLoad?.value
    history.holdsDeletions = true
    section.deleteDaySheet?.sheet.view.primaryButton.performClick(nil)
    await suspendUntil("the engine deletes") { history.held.count == 1 }
    XCTAssertEqual(lines, ["Today", "both"])
    history.holdsDeletions = false
    history.release()
    await settle()
    XCTAssertEqual(lines, ["Today", "both"])
    let imported = try await memory.count(matching: .init(source: .imported))
    XCTAssertEqual(imported, 0)
  }

  /// The last row goes while a new search is read: whether that finds nothing is not known yet.
  func testNoEmptyStateBeforeTheSearchIsAnswered() async throws {
    visit("a", hoursAgo: 1)
    await open()
    history.holdsReads = true
    section.setSearchText("nothing")
    await suspendUntil("the search is read") { history.held.count == 1 }
    try select("a")
    section.deleteSelected()
    await suspendUntil("the deletion settled") { section.isSettled }
    XCTAssertEqual(lines, [])
    XCTAssertTrue(section.emptyState.isHidden)
    history.holdsReads = false
    history.release()
    await section.pendingLoad?.value
    XCTAssertFalse(section.emptyState.isHidden)
    XCTAssertEqual(section.emptyState.titleField.stringValue, "No results")
  }

  /// Midnight comes while a deleted row fades out: it does not come back.
  func testTheClockDoesNotBringBackAFadingRow() async throws {
    visitThreeDays()
    await open(reduceMotion: true)
    try select("b")
    section.deleteSelected()
    XCTAssertTrue(lines.contains("b"), "it fades")
    NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)
    XCTAssertFalse(lines.contains("b"))
    await settle()
    XCTAssertEqual(lines, ["Today", "a", "Yesterday", "c", "d", "Saturday", "e"])
  }

  // MARK: Clear browsing data

  func testClearBrowsingDataIsThereOnlyWithASheetToShow() async throws {
    visit("a")
    await open()
    XCTAssertTrue(section.clearLink.isHidden)
    var asked: NSWindow?
    section.clearBrowsingData = { window, _ in asked = window }
    XCTAssertFalse(section.clearLink.isHidden)
    section.clearLink.performClick(nil)
    XCTAssertTrue(asked === library.window)
  }

  /// With one profile the sheet names none.
  func testTheLinkClearsTheOnlyProfile() async throws {
    visit("a")
    await open()
    section.clearBrowsingData(with: BrowsingDataClearers(engine: InMemoryEngine()))
    XCTAssertTrue(section.clearLink.isHidden, "the engine cannot clear")

    let engine = InMemoryEngine(), data = InMemoryDataClearing([.init(.history, at: .now)])
    engine.dataClearing = data
    section.clearBrowsingData(with: BrowsingDataClearers(engine: engine))
    XCTAssertFalse(section.clearLink.isHidden)
    section.clearLink.performClick(nil)
    let window = try XCTUnwrap(library.window)
    let sheet = try XCTUnwrap(window.attachedSheet?.windowController as? ClearBrowsingDataSheet)
    XCTAssertNil(sheet.content.profileLabel)
    await browserDataImportUntil("the count") { sheet.model.state.estimate != nil }
    sheet.content.clearButton.performClick(nil)
    await browserDataImportUntil("the sheet closing") { window.attachedSheet == nil }
    XCTAssertTrue(data.entries.isEmpty)
  }

  // MARK: Many pages

  func testALongHistoryIsReadPageByPage() async throws {
    for index in 0..<450 { visit("p\(index)", hoursAgo: Double(index) / 100) }
    await open()
    XCTAssertEqual(section.visits.count, 100)
    XCTAssertEqual(section.footerLabel.stringValue, "450 visits", "all of them are counted")
    for loaded in [200, 300, 400, 450] {
      section.tableView.scrollRowToVisible(section.tableView.numberOfRows - 1)
      section.checkAutoLoad()
      await suspendUntil("\(loaded) pages") { section.visits.count == loaded }
    }
    XCTAssertFalse(section.mayHaveMore)
    XCTAssertEqual(lines.count, 451)
    XCTAssertEqual(Set(section.visits.map(\.url)).count, 450)
    // A visit elsewhere reads the list again as deep as it is, once.
    let reads = history.limits.count
    visit("new")
    visit("newer")
    await section.pendingLoad?.value
    XCTAssertEqual(Array(history.limits.dropFirst(reads)), [450])
  }

  /// A visit comes while the next page is read, and the list, read again at its depth, ends a visit earlier: the page
  /// behind the old end would leave that visit out.
  func testAVisitDuringTheNextPageLeavesNoGap() async throws {
    for index in 0..<150 { visit("p\(index)", hoursAgo: Double(index + 1) / 100) }
    await open()
    history.holdsReads = true
    section.tableView.scrollRowToVisible(section.tableView.numberOfRows - 1)
    section.checkAutoLoad()
    await suspendUntil("the next page is read") { history.held.count == 1 }
    let next = section.pendingLoad
    history.holdsReads = false
    visit("new")
    await suspendUntil("the list is read again") { section.visits.first?.title == "new" }
    XCTAssertEqual(section.visits.count, 100)
    history.release()
    await next?.value
    XCTAssertEqual(section.visits.map(\.title), ["new"] + (0..<150).map { "p\($0)" })
  }

  func testAPageWithoutAnIconIsAskedForAgainWhenTheSectionOpens() async throws {
    visit("a")
    await open()
    await suspendUntil("the icon is asked for") { history.iconRequests.count == 1 }
    library.select(.downloads)
    library.select(.history)
    await section.pendingLoad?.value
    await suspendUntil("it is asked for again") { history.iconRequests.count == 2 }
  }

  // MARK: VoiceOver

  func testVoiceOverReadsRowsHeadingsAndTheirButtons() async throws {
    visitThreeDays()
    await open()
    let table = try XCTUnwrap(section.tableView as? ArchiveTableView)
    XCTAssertEqual(section.view.accessibilityLabel(), "History")
    XCTAssertEqual(table.axProxyRows.element.accessibilityIdentifier(), AXID.History.table)
    let heading = try XCTUnwrap(table.axProxyRows.rowElement(forRow: 0))
    XCTAssertEqual(heading.accessibilityRole(), AXProxyRowContent.headingRole)
    XCTAssertEqual(heading.accessibilityLabel(), "Today, July 9")
    let button = try XCTUnwrap(heading.accessibilityChildren()?.first as? NSButtonCell)
    XCTAssertEqual(button.accessibilityLabel(), "Delete Today")
    XCTAssertEqual(button.accessibilityHelp(), "Deletes every page visited on Monday, July 9")
    let page = try XCTUnwrap(table.axProxyRows.rowElement(forRow: 1))
    let time = ArchiveClock(calendar: .sample).time(section.visits[0].visited)
    XCTAssertEqual(page.accessibilityLabel(), "a, a.example, \(time)")
    XCTAssertEqual(page.accessibilityCustomActions()?.map(\.name), ["Delete"])
    try select("a")
    XCTAssertTrue(page.accessibilityChildren()?.first as? NSCell === section.openPill.cell)
  }

  // MARK: The smallest window

  func testNothingOverlapsInTheSmallestWindow() async throws {
    visit("a", title: String(repeating: "A long title ", count: 20))
    await open()
    section.clearBrowsingData = { _, _ in }
    let window = try XCTUnwrap(library.window)
    window.setContentSize(NSSize(width: 640, height: 420))
    section.tableView.selectRowIndexes([1], byExtendingSelection: false)
    window.contentView?.layoutSubtreeIfNeeded()
    let rowView = try XCTUnwrap(section.tableView.rowView(atRow: 1, makeIfNecessary: false))
    rowView.layoutSubtreeIfNeeded()
    let cell = try XCTUnwrap(section.tableView.view(atColumn: 0, row: 1, makeIfNecessary: false) as? HistoryRowCellView)
    cell.layoutSubtreeIfNeeded()
    XCTAssertLessThan(cell.titleView.frame.maxX, section.openPill.frame.minX)
    XCTAssertLessThan(section.openPill.frame.maxX, cell.timeField.frame.minX)
    XCTAssertLessThanOrEqual(section.sourcePopUp.frame.maxY, section.tableView.enclosingScrollView?.frame.minY ?? 0)
    XCTAssertLessThan(section.clearLink.frame.maxX, section.footerLabel.frame.maxX - 40)
  }
}

/// Which windows reach the history (#631, contract rule 28), with the shell's windows and with real loads.
@MainActor
final class HistoryRecordingTests: XCTestCase {
  func testTheShellTellsTheEngineWhichWindowsArePrivate() {
    _ = NSApplication.shared
    let engine = InMemoryEngine()
    let regular = ShellWindowController(engine: engine, sidebar: StubSidebar.sample())
    let incognito = ShellWindowController(engine: engine, sidebar: StubSidebar.sample())
    let blank = ShellWindowController(engine: engine, sidebar: StubSidebar.sample())
    defer { for window in [blank, incognito, regular] { window.close() } }
    incognito.makeIncognito()
    blank.makeBlank()
    XCTAssertFalse(regular.engineHost.isPrivate)
    XCTAssertTrue(incognito.engineHost.isPrivate)
    XCTAssertTrue(blank.engineHost.isPrivate)
  }

  /// Nobody can say whether the window was private: then it was.
  func testAHostWithoutItsControllerIsPrivate() {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled],
                          backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    XCTAssertTrue(ShellEngineHost(window: window, cardView: NSView()).isPrivate)
    XCTAssertTrue(LittleArktEngineHost(window: window, cardView: NSView()).isPrivate)
  }

  func testLittleArktTellsWhetherItsPageIsPrivate() {
    let little = LittleArktWindowController(engine: InMemoryEngine(), isPopup: false,
                                            frame: CGRect(x: 0, y: 0, width: 600, height: 400))
    XCTAssertFalse(little.engineHost.isPrivate)
    little.isPrivate = true
    XCTAssertTrue(little.engineHost.isPrivate)
  }

  /// WebKit's commits and titles, from files in a folder of the test's own.
  func testFakeEngineWritesLoadedPagesWithTheirTitles() async throws {
    _ = NSApplication.shared
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let engine = FakeEngine()
    XCTAssertNil(engine.browsingHistory, "the app's engine offers none")
    engine.offersBrowsingHistory = true
    let privateHost = StubWindowHost()
    privateHost.isPrivate = true
    for (name, host) in [("hidden", privateHost), ("listed", StubWindowHost())] {
      let page = folder.appendingPathComponent("\(name).html")
      try Data("<title>\(name)</title><p>\(name)</p>".utf8).write(to: page)
      let tab = engine.createTab(url: page, in: engine.createWindow(host: host))
      try await EngineContract.waitUntil(timeout: .seconds(10)) {
        engine.snapshot(of: tab).map { !$0.isLoading && $0.title == name } ?? false
      }
    }
    let visits = try await engine.pageHistory.visits(matching: .init(), after: nil, limit: 9).visits
    XCTAssertEqual(visits.map(\.title), ["listed"])
    XCTAssertEqual(visits.map(\.url.lastPathComponent), ["listed.html"])
  }
}
