import AppKit
import EngineAPI
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// The Archive as the Library's first section (#1199, design/look-2027, group 8): how it opens, the rail, the days, the
/// buttons on the rows, several items at once, and the smallest window.
@MainActor
final class ArchiveInLibraryTests: XCTestCase {
  private let settings = AppSettings.ephemeral()
  private let engine = InMemoryEngine()

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  private func shown(_ source: DayArchiveSource) async throws -> ArchiveSectionController {
    let archive = openArchive(source, settings: settings, engine: engine)
    archive.searchDebounce = .zero
    archive.show()
    await archive.pendingLoad?.value
    archive.window?.contentView?.layoutSubtreeIfNeeded()
    return archive
  }

  /// A file for Downloads, which has no list without one.
  @discardableResult
  private func addDownload() throws -> DownloadID {
    let item = DownloadItem(url: try XCTUnwrap(URL(string: "https://files.example/item")), filename: "Field guide.pdf",
                            state: .complete)
    engine.addScriptedDownload(item)
    return item.id
  }

  private func rail(_ section: LibrarySection, _ archive: ArchiveSectionController) throws -> LibraryRailItem {
    try XCTUnwrap(archive.window?.contentView?.subviews.compactMap { $0 as? LibraryRailItem }
      .first { $0.section == section })
  }

  private func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
    try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                   context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
                                   keyCode: code))
  }

  // MARK: The section

  func testShowArchiveOpensTheArchiveAndShowLibraryTheLastSection() async throws {
    let center = try XCTUnwrap(DownloadsCenter(engine: engine, settings: settings) {
      ArchiveSectionController(dataSource: DayArchiveSource())
    })
    defer { center.library.window?.close() }
    settings.libraryLastSection = .history
    center.showLibrary()
    XCTAssertEqual(center.library.section, .history)
    center.showLibrary(section: .archive)
    XCTAssertEqual(center.library.section, .archive)
    XCTAssertEqual(settings.libraryLastSection, .archive)
    center.library.window?.close()
    center.showLibrary()
    XCTAssertEqual(center.library.section, .archive, "the last one")
    XCTAssertTrue(center.library.window?.firstResponder === center.library.archive?.tableView)
  }

  /// The window and its Archive are made when they are first shown, not at launch.
  func testNothingIsBuiltBeforeTheLibraryIsShown() throws {
    var made = 0
    let center = try XCTUnwrap(DownloadsCenter(engine: engine, settings: settings) {
      made += 1
      return ArchiveSectionController(dataSource: DayArchiveSource())
    })
    center.onChangeLocation = {}
    XCTAssertEqual(made, 0)
    center.showLibrary(section: .downloads)
    center.showLibrary(section: .archive)
    XCTAssertEqual(made, 1)
    XCTAssertNotNil(center.library.onChangeLocation)
    center.library.window?.close()
  }

  func testTheSidebarsArchiveButtonShowsTheArchive() throws {
    // An engine of its own: the engine keeps the window alive, and XCTest keeps this object until the run ends.
    let controller = ShellWindowController(engine: InMemoryEngine(), sidebar: StubSidebar.sample())
    defer { controller.close() }
    var asked: [LibrarySection] = []
    controller.onShowLibrary = { asked.append($0) }
    let button = controller.sidebarController.view.archiveButton
    button.performClick(nil)
    XCTAssertEqual(asked, [.archive])
    XCTAssertEqual(button.menu?.items.first?.title, "Clear Today Tabs", "the right click keeps its menu")
  }

  func testALibraryWithoutAnArchiveLeavesItOut() throws {
    settings.libraryLastSection = .archive
    let library = LibraryWindowController(model: DownloadsModel(engine: engine, settings: settings), settings: settings)
    defer { library.window?.close() }
    XCTAssertEqual(library.section, .downloads)
    library.show(section: .archive)
    XCTAssertEqual(library.section, .downloads)
    let rail = library.window?.contentView?.subviews.compactMap { ($0 as? LibraryRailItem)?.section }
    XCTAssertEqual(rail, [.downloads, .history])
  }

  /// Each section has its own search field, in the same place; the search ends when another section shows.
  func testSwitchingSectionsSwapsTheTitleBarAndTheContent() async throws {
    try addDownload()
    let archive = try await shown(DayArchiveSource(days: [2]))
    let library = try XCTUnwrap(archive.library)
    XCTAssertTrue(library.searchField.isHidden)
    XCTAssertFalse(archive.view.isHidden || archive.searchField.isHidden || archive.filterButton.isHidden)
    archive.setSearchText("Item")
    await archive.pendingLoad?.value
    archive.focusSearch()
    let before = String(describing: archive.window?.firstResponder)

    try rail(.downloads, archive).performClick(nil)
    XCTAssertEqual(library.section, .downloads)
    XCTAssertTrue(archive.view.isHidden && archive.searchField.isHidden && archive.filterButton.isHidden)
    XCTAssertFalse(library.searchField.isHidden)
    XCTAssertEqual(library.empty, .none)
    XCTAssertEqual(library.searchField.frame, archive.searchField.frame)
    XCTAssertTrue(archive.window?.firstResponder === library.listView, "the focus leaves the hidden field: \(before), "
                  + "then \(String(describing: archive.window?.firstResponder))")

    try rail(.archive, archive).performClick(nil)
    await archive.pendingLoad?.value
    XCTAssertFalse(archive.view.isHidden)
    XCTAssertEqual(archive.query, ArchiveQuery(), "it starts unfiltered")
  }

  /// A search typed just before another section shows does not start, and one being read is not announced over it.
  func testAHiddenArchiveNeitherSearchesNorSpeaks() async throws {
    let source = DayArchiveSource(days: [3])
    let archive = try await shown(source)
    var said: [String] = []
    archive.announce = { text, _ in said.append(text) }
    archive.setSearchText("Item 1")
    await archive.pendingLoad?.value
    XCTAssertEqual(said, ["1 result"])

    archive.setSearchText("Item")
    let waiting = archive.pendingLoad
    let pages = source.pagesRead
    try rail(.downloads, archive).performClick(nil)
    await waiting?.value
    XCTAssertEqual(source.pagesRead, pages, "the search did not start")

    await archive.reload()
    archive.select(0, 1)
    XCTAssertEqual(said, ["1 result"], "nothing said over Downloads")
  }

  /// History's search is off, so it does not take the focus, and Tab starts at the rail.
  func testHistoryDoesNotFocusItsDisabledSearch() async throws {
    let archive = try await shown(DayArchiveSource(days: [1]))
    let window = try XCTUnwrap(archive.window)
    try rail(.history, archive).performClick(nil)
    XCTAssertTrue(window.firstResponder === window, "\(String(describing: window.firstResponder))")
    XCTAssertTrue(window.initialFirstResponder === (try rail(.history, archive)))
    try rail(.archive, archive).performClick(nil)
    XCTAssertTrue(window.initialFirstResponder === archive.tableView)
  }

  /// A section that shows takes the focus, also when nothing had it, as on History, so the arrow keys work in its list
  /// at once. A rail item keeps the focus. All of it also in a window that is not the key window.
  func testAnotherSectionTakesTheFocusAlsoWhenNothingHasIt() async throws {
    try addDownload()
    let archive = try await shown(DayArchiveSource(days: [1]))
    let window = try XCTUnwrap(archive.window)
    let list = try XCTUnwrap(archive.library?.listView)
    let other = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 80, height: 40), styleMask: [.titled],
                        backing: .buffered, defer: false)
    other.isReleasedWhenClosed = false
    defer { other.close() }
    for isKey in [true, false] {
      if !isKey {
        other.makeKeyAndOrderFront(nil)
        XCTAssertFalse(window.isKeyWindow)
      }
      for (section, view) in [(LibrarySection.downloads, list as NSView), (.archive, archive.tableView)] {
        try rail(.history, archive).performClick(nil)
        XCTAssertTrue(window.firstResponder === window, "\(String(describing: window.firstResponder))")
        try rail(section, archive).performClick(nil)
        XCTAssertTrue(window.firstResponder === view,
                      "\(section), key \(window.isKeyWindow): \(String(describing: window.firstResponder))")
      }
      let item = try rail(.downloads, archive)
      window.makeFirstResponder(item)
      item.performClick(nil)
      XCTAssertTrue(window.firstResponder === item, "the keyboard stays in the rail")
      window.makeFirstResponder(nil)
    }
  }

  /// Without a file Downloads has no list: nothing has the focus, not its search field either (macOS 26 moves the focus
  /// of a hidden list there). The list takes the focus when it comes.
  func testDownloadsWithoutAListHasNoFocus() async throws {
    let archive = try await shown(DayArchiveSource(days: [1]))
    let window = try XCTUnwrap(archive.window)
    let library = try XCTUnwrap(archive.library)
    try rail(.downloads, archive).performClick(nil)
    XCTAssertEqual(library.empty, .noDownloads)
    XCTAssertTrue(window.firstResponder === window, "\(String(describing: window.firstResponder))")
    XCTAssertTrue(window.initialFirstResponder === (try rail(.downloads, archive)))

    let id = try addDownload()
    library.reload()
    XCTAssertTrue(window.firstResponder === library.listView, "\(String(describing: window.firstResponder))")
    XCTAssertTrue(window.initialFirstResponder === library.listView)
    library.model.remove(id)
    library.reload()
    XCTAssertEqual(library.empty, .noDownloads)
    XCTAssertTrue(window.firstResponder === window, "\(String(describing: window.firstResponder))")

    window.displayIfNeeded()
    XCTAssertTrue(window.firstResponder === window, "also after the window has drawn")

    library.focusSearch()
    try addDownload()
    library.reload()
    XCTAssertNotNil(library.searchField.currentEditor(), "a list that comes does not interrupt typing")

    window.close()
    library.show(section: .downloads)
    XCTAssertTrue(window.firstResponder === library.listView, "opened with a file")
    window.close()
    library.model.clearList()
    library.show(section: .downloads)
    window.displayIfNeeded()
    XCTAssertTrue(window.firstResponder === window, "opened without one")
  }

  /// Escape closes the window also when nothing has the focus, or a rail item.
  func testEscapeClosesTheLibraryWithoutAFocusedList() async throws {
    let archive = try await shown(DayArchiveSource(days: [1]))
    let window = try XCTUnwrap(archive.window)
    for (section, focusesRail) in [(LibrarySection.history, false), (.downloads, false), (.history, true)] {
      archive.library?.show(section: section)
      window.makeFirstResponder(focusesRail ? try rail(section, archive) : nil)
      XCTAssertTrue(window.isVisible)
      window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
        context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)))
      XCTAssertFalse(window.isVisible, "\(section), rail \(focusesRail)")
    }
  }

  /// Show Archive and the rail's item leave an Archive that is on screen as it is.
  func testShowingTheArchiveAgainKeepsTheSearch() async throws {
    let archive = try await shown(DayArchiveSource(days: [2]))
    archive.setSearchText("Item 1")
    await archive.pendingLoad?.value
    archive.show()
    await archive.pendingLoad?.value
    try rail(.archive, archive).performClick(nil)
    XCTAssertEqual(archive.query.text, "Item 1")
    XCTAssertEqual(archive.searchField.stringValue, "Item 1")
  }

  func testTheRailCountsTheArchiveAlsoBesideAnotherSection() async throws {
    let source = DayArchiveSource(days: [2, 3])
    let archive = try await shown(source)
    XCTAssertEqual(try rail(.archive, archive).count, 5)
    try rail(.history, archive).performClick(nil)
    source.stored = 1_234
    source.onChange?()
    for _ in 0..<1_000 where archive.count != 1_234 { await Task.yield() }
    XCTAssertEqual(try rail(.archive, archive).count, 1_234)
    XCTAssertEqual(try rail(.archive, archive).accessibilityLabel(), "Archive, \(1_234.formatted())")
    XCTAssertEqual(source.pagesRead, 1, "the list is not read while it is hidden")
  }

  /// The dot on the sidebar's Library button says there are downloads nobody saw: the Archive does not clear it.
  func testOnlyDownloadsClearsTheUnseenDot() async throws {
    let archive = try await shown(DayArchiveSource())
    let model = try XCTUnwrap(archive.library?.model)
    let id = engine.beginDownload(url: try XCTUnwrap(URL(string: "https://files.example/a.zip")), filename: "a.zip",
                                  totalBytes: 10)
    engine.deliverDownloadBytes(id, 10)
    let unseen = model.ringState
    archive.show()
    XCTAssertEqual(model.ringState, unseen)
    XCTAssertTrue(model.hasUnseen)
    try rail(.downloads, archive).performClick(nil)
    XCTAssertFalse(model.hasUnseen)
  }

  // MARK: Days

  func testHeadingsAreNoItems() async throws {
    let archive = try await shown(DayArchiveSource(days: [2, 1]))
    XCTAssertEqual(archive.days.map(\.label), ["Today, July 9", "Yesterday, July 8"])
    XCTAssertEqual(archive.entries, [.day(archive.days[0]), .item(0), .item(1), .day(archive.days[1]), .item(2)])
    let table = archive.tableView
    XCTAssertEqual(archive.tableView(table, heightOfRow: 0), 25)
    XCTAssertEqual(archive.tableView(table, heightOfRow: 3), 35)
    XCTAssertFalse(archive.tableView(table, shouldSelectRow: 3))
    let rows = try XCTUnwrap((table as? ArchiveTableView)?.axProxyRows.element.accessibilityRows() as? [AXProxyRow])
    XCTAssertEqual(rows.map { $0.accessibilityRole()?.rawValue }, ["AXHeading", "AXRow", "AXRow", "AXHeading", "AXRow"])
    XCTAssertEqual(rows.map { $0.accessibilityIdentifier() },
                   [AXID.Archive.day, AXID.Archive.row, AXID.Archive.row, AXID.Archive.day, AXID.Archive.row])
  }

  /// The day is as wide as its ink: the last letter is not cut off.
  func testTheDayIsNotCutOff() throws {
    for title in ["Today", "Yesterday", "Saturday"] {
      let cell = ArchiveDayCellView()
      cell.wantsLayer = true   // as in the window: a layer cuts off what is outside the field
      cell.show(ArchiveDay(title: title, date: ""), flavor: .light)
      cell.layoutSubtreeIfNeeded()
      let shown = try ink(of: cell.titleField, in: cell)
      cell.titleField.frame.size.width += 20
      XCTAssertEqual(shown, try ink(of: cell.titleField, in: cell), accuracy: 0.001, title)
    }
  }

  /// The alpha of everything `field` draws into `cell`, summed.
  private func ink(of field: NSTextField, in cell: NSView) throws -> CGFloat {
    let rep = try XCTUnwrap(cell.bitmapImageRepForCachingDisplay(in: cell.bounds))
    field.needsDisplay = true
    cell.cacheDisplay(in: cell.bounds, to: rep)
    var sum: CGFloat = 0
    for x in 0..<min(rep.pixelsWide, 300) {
      for y in 0..<rep.pixelsHigh { sum += rep.colorAt(x: x, y: y)?.alphaComponent ?? 0 }
    }
    return sum
  }

  /// Midnight passes while the window is open: "Today" becomes "Yesterday", and the selection stays.
  func testTheHeadingsFollowTheDay() async throws {
    let archive = try await shown(DayArchiveSource(days: [1, 1]))
    archive.select(1)
    archive.now = { ArchiveRow.sampleNow.addingTimeInterval(86_400) }
    NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)
    XCTAssertEqual(archive.days.map(\.title), ["Yesterday", "Sunday"])
    XCTAssertEqual(archive.selectedItems, [1])
  }

  func testTheHeadingsAndTimesFollowTheTimeZone() async throws {
    let archive = try await shown(DayArchiveSource(days: [1]))
    XCTAssertEqual(archive.cell(ofItem: 0)?.timeField.stringValue, "3:00\u{202F}PM")
    archive.calendar = {
      var calendar = Calendar.sample
      calendar.timeZone = TimeZone(identifier: "Pacific/Auckland") ?? .gmt
      return calendar
    }
    NotificationCenter.default.post(name: .NSSystemTimeZoneDidChange, object: nil)
    XCTAssertEqual(archive.days.map(\.label), ["Today, July 10"])
    XCTAssertEqual(archive.cell(ofItem: 0)?.timeField.stringValue, "3:00\u{202F}AM")
  }

  /// The next page goes on under the heading of the day the first one ended in.
  func testTheNextPageContinuesTheDay() async throws {
    let source = DayArchiveSource(days: [30, 30])
    source.pageSize = 40
    let archive = try await shown(source)
    XCTAssertEqual(archive.rows.count, 40)
    await archive.loadMore()
    XCTAssertEqual(archive.rows.count, 60)
    XCTAssertEqual(archive.days.map(\.title), ["Today", "Yesterday"])
  }

  // MARK: Several

  func testShiftArrowsGrowAndShrinkTheSelectionAcrossADay() async throws {
    let archive = try await shown(DayArchiveSource(days: [2, 2]))
    archive.select(1)
    let table = archive.tableView
    table.keyDown(with: try key(125, .shift))
    XCTAssertEqual(archive.selectedItems, [1, 2], "over the heading")
    table.keyDown(with: try key(125, .shift))
    XCTAssertEqual(archive.selectedItems, [1, 2, 3])
    table.keyDown(with: try key(126, .shift))
    table.keyDown(with: try key(126, .shift))
    table.keyDown(with: try key(126, .shift))
    XCTAssertEqual(archive.selectedItems, [0, 1], "back over where it started")
    table.keyDown(with: try key(125))
    XCTAssertEqual(archive.selectedItems, [2], "a plain arrow goes on from the end of the selection")
  }

  func testCommandASelectsItemsOnlyAndTheFooterSaysHowMany() async throws {
    let archive = try await shown(DayArchiveSource(days: [2, 1]))
    archive.tableView.selectAll(nil)
    XCTAssertEqual(archive.selectedItems, [0, 1, 2])
    XCTAssertEqual(archive.tableView.numberOfSelectedRows, 3)
    XCTAssertEqual(archive.footerLabel.stringValue, "3 of 3 selected")
    XCTAssertFalse(archive.restoreSeveralPill.isHidden)
    XCTAssertEqual(archive.restoreSeveralPill.title, "Restore 3 Items")
    XCTAssertNil(archive.restorePill.window, "no Restore on a row")
  }

  /// Shift-click over a heading proposes it too; a click on a heading alone changes nothing.
  func testAClickSelectsItemsOnly() async throws {
    let archive = try await shown(DayArchiveSource(days: [2, 1]))
    let table = archive.tableView
    XCTAssertEqual(archive.tableView(table, selectionIndexesForProposedSelection: [1, 2, 3, 4]), [1, 2, 4])
    archive.select(1)
    XCTAssertEqual(archive.tableView(table, selectionIndexesForProposedSelection: [3]), [2])
    XCTAssertEqual(archive.tableView(table, selectionIndexesForProposedSelection: []), [])
  }

  func testRestoringSeveralAsksOnceAndKeepsTheOnesThatFailed() async throws {
    let source = DayArchiveSource(days: [2, 2])
    let archive = try await shown(source)
    let ids = archive.rows.map(\.id)
    source.refused = [ids[2]]
    archive.select(0, 2, 3)
    archive.restoreSeveralPill.performClick(nil)
    XCTAssertEqual(source.restores, [[ids[0], ids[2], ids[3]]])
    XCTAssertEqual(archive.rows.map(\.id), [ids[1], ids[2]])
    XCTAssertEqual(archive.selectedItems, [1], "the one that stayed")
    XCTAssertEqual(archive.days.count, 2)
    XCTAssertEqual(archive.count, 2)
    XCTAssertTrue(archive.restoreSeveralPill.isHidden)
  }

  func testReturnRestoresEverySelectedItem() async throws {
    let source = DayArchiveSource(days: [3])
    let archive = try await shown(source)
    let ids = archive.rows.map(\.id)
    archive.select(0, 1)
    archive.tableView.keyDown(with: try key(36))
    XCTAssertEqual(source.restores, [[ids[0], ids[1]]])
    XCTAssertEqual(archive.shownLines, 1)
  }

  /// What a search or filter hides is not selected any more, so Restore never takes an item nobody sees.
  func testASearchDropsHiddenItemsFromTheSelection() async throws {
    let archive = try await shown(DayArchiveSource(days: [3]))
    archive.select(0, 1, 2)
    archive.setSearchText("Item 1")
    await archive.pendingLoad?.value
    XCTAssertEqual(archive.selectedItems.map { archive.rows[$0].title }, ["Item 1"])
    archive.setSearchText("")
    await archive.pendingLoad?.value
    XCTAssertEqual(archive.selectedItems, [1])
  }

  /// Down goes from the search to the list, and stays in the field while nothing matches.
  func testDownFromTheSearchNeedsAResult() async throws {
    let archive = try await shown(DayArchiveSource(days: [2]))
    let window = try XCTUnwrap(archive.window)
    archive.setSearchText("zzz")
    await archive.pendingLoad?.value
    XCTAssertTrue(archive.rows.isEmpty)
    window.makeFirstResponder(archive.searchField)
    try window.editingText().doCommand(by: #selector(NSResponder.moveDown(_:)))
    XCTAssertNotNil(archive.searchField.currentEditor(), "\(String(describing: window.firstResponder))")
    archive.setSearchText("Item 1")
    await archive.pendingLoad?.value
    try window.editingText().doCommand(by: #selector(NSResponder.moveDown(_:)))
    XCTAssertTrue(window.firstResponder === archive.tableView, "\(String(describing: window.firstResponder))")
    XCTAssertEqual(archive.selectedItems.count, 1)
  }

  // MARK: The look

  /// Every current section has the fill of a current tab, and an edge under Increase Contrast.
  func testTheCurrentSectionHasAnEdgeUnderIncreaseContrast() throws {
    let setting = ControlStyle.increaseContrast
    defer { ControlStyle.increaseContrast = setting }
    for appearance in [NSAppearance.Name.aqua, .darkAqua] {
      for section in [LibrarySection.archive, .downloads, .history] {
        for increased in [false, true] {
          ControlStyle.increaseContrast = { increased }
          let item = LibraryRailItem(section: section)
          item.appearance = NSAppearance(named: appearance)
          item.isCurrent = true
          item.viewDidChangeEffectiveAppearance()
          XCTAssertEqual(item.plate.backgroundColor, ShellTokens.tabCurrent.resolve(item.archiveFlavor).cgColor)
          XCTAssertEqual(item.plate.borderWidth, increased ? 1 : 0)
          item.isCurrent = false
          XCTAssertNil(item.plate.backgroundColor)
          XCTAssertEqual(item.plate.borderWidth, 0)
        }
      }
    }
  }

  func testTheFooterStandsUnderTheHeadingsAndTheTimes() async throws {
    let archive = try await shown(DayArchiveSource(days: [1]))
    let day = try XCTUnwrap(archive.tableView.view(atColumn: 0, row: 0, makeIfNecessary: true) as? ArchiveDayCellView)
    day.layoutSubtreeIfNeeded()
    let heading = day.convert(day.titleField.frame, to: archive.view).minX + 2   // a label's text starts 2 pt in
    XCTAssertEqual(archive.clearLink.frame.minX + archive.clearLink.textInset, heading)
    let cell = try XCTUnwrap(archive.cell(ofItem: 0))
    cell.layoutSubtreeIfNeeded()
    XCTAssertEqual(archive.footerLabel.frame.maxX, cell.convert(cell.timeField.frame, to: archive.view).maxX)
  }

  // MARK: Buttons on the rows

  func testRestoreStandsOnTheSelectedRowBeforeTheTime() async throws {
    let archive = try await shown(DayArchiveSource(days: [2]))
    XCTAssertNil(archive.restorePill.window)
    archive.select(1)
    archive.window?.contentView?.layoutSubtreeIfNeeded()
    let row = try XCTUnwrap(archive.tableView.rowView(atRow: 2, makeIfNecessary: false) as? ArchiveRowView)
    let cell = try XCTUnwrap(archive.cell(ofItem: 1))
    XCTAssertTrue(row.button === archive.restorePill)
    XCTAssertEqual(archive.restorePill.frame.maxX, cell.timeField.frame.minX - 11)
    XCTAssertEqual(cell.titleView.frame.maxX, archive.restorePill.frame.minX - 11)
    archive.select(0)
    XCTAssertNil(row.button)
    XCTAssertTrue(archive.restorePill.window != nil)
  }

  /// The row under the pointer has a Restore of its own, which leaves the selection alone.
  func testTheRowUnderThePointerCanBeRestored() async throws {
    let source = DayArchiveSource(days: [3])
    let archive = try await shown(source)
    let ids = archive.rows.map(\.id)
    let table = try XCTUnwrap(archive.tableView as? ArchiveTableView)
    archive.select(2)
    table.hover(1)
    let row = try XCTUnwrap(table.rowView(atRow: 1, makeIfNecessary: false) as? ArchiveRowView)
    XCTAssertTrue(row.button === archive.hoverRestoreButton)
    archive.hoverRestoreButton.performClick(nil)
    XCTAssertEqual(source.restores, [[ids[0]]])
    XCTAssertEqual(archive.selectedItems.map { archive.rows[$0].id }, [ids[2]])
    XCTAssertEqual(table.hoveredRow, 1, "the next item came under the pointer")
    table.hover(2)
    XCTAssertNil(archive.hoverRestoreButton.window, "the selected row has the pill")
    table.hover(0)
    XCTAssertEqual(table.hoveredRow, -1, "a heading")
  }

  /// A double-click on Restore: the next item moves under the pointer after the first click and stays.
  func testADoubleClickOnRestoreRestoresOneItem() async throws {
    let source = DayArchiveSource(days: [4])
    let archive = try await shown(source)
    let ids = archive.rows.map(\.id)
    let table = try XCTUnwrap(archive.tableView as? ArchiveTableView)
    let first = archive.row(ofItem: 0)
    // On the selected row's button: the second click hits the list.
    archive.rowClicked(first)
    archive.select(0)
    archive.restorePill.performClick(nil)
    archive.rowDoubleClicked(at: first)
    XCTAssertEqual(source.restores, [[ids[0]]])
    // On the button under the pointer: the second click hits it again.
    table.hover(first)
    archive.restoreHovered(clickCount: 1)
    archive.restoreHovered(clickCount: 2)
    XCTAssertEqual(source.restores, [[ids[0]], [ids[1]]])
    // On a row: both clicks hit the same item.
    archive.rowClicked(first)
    archive.rowDoubleClicked(at: first + 1)
    XCTAssertEqual(source.restores.count, 2, "two items, one click each")
    archive.rowDoubleClicked(at: first)
    XCTAssertEqual(source.restores.last, [ids[2]])
  }

  /// The list moves under a still pointer: the button goes to the row that is there now.
  func testAScrollMovesTheButtonToTheRowUnderThePointer() async throws {
    let archive = try await shown(DayArchiveSource(days: [40]))
    let table = try XCTUnwrap(archive.tableView as? ArchiveTableView)
    let clip = try XCTUnwrap(table.enclosingScrollView?.contentView)
    let first = archive.row(ofItem: 0)
    let start = table.rect(ofRow: first)
    let top = clip.bounds.minY
    table.pointer = { NSPoint(x: start.midX, y: start.midY + clip.bounds.minY - top) }
    table.hoverUnderPointer()
    XCTAssertEqual(table.hoveredRow, first)
    clip.scroll(to: NSPoint(x: 0, y: clip.bounds.minY + table.rect(ofRow: first + 3).minY - start.minY))
    table.enclosingScrollView?.reflectScrolledClipView(clip)
    archive.window?.contentView?.layoutSubtreeIfNeeded()
    XCTAssertEqual(table.hoveredRow, first + 3)
    table.pointer = { NSPoint(x: -10, y: 0) }
    table.hoverUnderPointer()
    XCTAssertEqual(table.hoveredRow, -1)
  }

  func testNoRestoreOnRowsWithoutASpace() async throws {
    let source = DayArchiveSource(days: [2])
    source.canRestore = false
    let archive = try await shown(source)
    archive.select(0, 1)
    XCTAssertFalse(archive.restoreSeveralPill.isEnabled)
    archive.restoreSelected(nil)
    XCTAssertEqual(source.restores, [])
  }

  /// The ring marks where the keyboard is: after an arrow key, not after a click.
  func testTheFocusRingFollowsTheKeyboard() async throws {
    let archive = try await shown(DayArchiveSource(days: [2]))
    let table = try XCTUnwrap(archive.tableView as? ArchiveTableView)
    archive.window?.makeFirstResponder(table)
    archive.select(0)
    XCTAssertFalse(table.hasKeyboardRing(1))
    table.keyDown(with: try key(125))
    XCTAssertTrue(table.hasKeyboardRing(2))
    archive.focusSearch()
    XCTAssertFalse(table.hasKeyboardRing(2))
  }

  // MARK: The smallest window

  func testAtTheSmallestSizeOnlyTheTitlesGetShorter() async throws {
    let source = DayArchiveSource(days: [2], title: String(repeating: "A very long title ", count: 12))
    let archive = try await shown(source)
    let window = try XCTUnwrap(archive.window)
    window.setContentSize(DownloadsMetrics.libraryMinimum)
    window.setFrame(NSRect(origin: window.frame.origin, size: window.minSize), display: false)
    archive.select(0)
    window.contentView?.layoutSubtreeIfNeeded()
    let cell = try XCTUnwrap(archive.cell(ofItem: 0)), other = try XCTUnwrap(archive.cell(ofItem: 1))
    XCTAssertEqual(cell.timeField.frame.maxX, cell.bounds.width - 10)
    XCTAssertEqual(cell.timeField.frame.minX, other.timeField.frame.minX)
    XCTAssertEqual(archive.restorePill.frame.width, archive.restorePill.intrinsicContentSize.width)
    XCTAssertGreaterThan(cell.titleView.frame.width, 100)
    XCTAssertLessThanOrEqual(cell.titleView.frame.maxX, archive.restorePill.frame.minX - 11)
    archive.tableView.selectAll(nil)
    window.contentView?.layoutSubtreeIfNeeded()
    XCTAssertLessThanOrEqual(archive.footerLabel.frame.maxX, archive.restoreSeveralPill.frame.minX)
    XCTAssertGreaterThanOrEqual(archive.footerLabel.frame.width, archive.footerLabel.intrinsicContentSize.width)
    XCTAssertLessThan(try XCTUnwrap(archive.library).titleLabel.frame.maxX, archive.filterButton.frame.minX)
  }
}

/// An archive with so many items on each day before `ArchiveRow.sampleNow`, newest first, which searches titles.
@MainActor
final class DayArchiveSource: ArchiveListDataSource {
  var canRestore = true
  var onChange: (@MainActor () -> Void)?
  var pageSize = 200
  /// The count beside another section, when it is another one than the items'.
  var stored: Int?
  var refused: Set<UUID> = []
  private(set) var restores: [[UUID]] = []
  private(set) var pagesRead = 0
  private var items: [ArchiveRow] = []
  private var text = ""
  private var limit = 0

  init(days: [Int] = [], title: String = "Item") {
    for (day, count) in days.enumerated() {
      for index in 0..<count {
        items.append(.sample("\(title) \(items.count)", ago: 3600 + Double(day) * 86_400 + Double(index)))
      }
    }
  }

  private func page() -> ArchiveListPage {
    pagesRead += 1
    let found = text.isEmpty ? items : items.filter { $0.title.contains(text) }
    return ArchiveListPage(rows: Array(found.prefix(limit)), unreadable: 0, mayHaveMore: found.count > limit,
                           total: items.count, matching: found.count)
  }
  func loadPage() async -> ArchiveListPage {
    limit = pageSize
    return page()
  }
  func loadMore() async -> ArchiveListPage {
    limit += pageSize
    return page()
  }
  func refresh() async -> ArchiveListPage { page() }
  func setQuery(_ query: ArchiveQuery) { text = query.text }
  func count() async -> Int? { stored ?? items.count }
  func restore(_ id: UUID) -> Bool { !restore([id]).isEmpty }
  func restore(_ ids: [UUID]) -> Set<UUID> {
    restores.append(ids)
    let gone = Set(ids).subtracting(refused)
    items.removeAll { gone.contains($0.id) }
    return gone
  }
}
