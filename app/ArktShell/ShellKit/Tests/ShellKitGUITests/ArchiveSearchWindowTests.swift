import AppKit
import XCTest
@testable import ShellUI

/// #111 (design/archive-search): the Archive's title bar, search, filters and chips, rows with
/// opened folders and match highlights, the footer count, Clear Archive, the education banner and the keyboard.
@MainActor
final class ArchiveSearchWindowTests: XCTestCase {
  private var windows: [NSWindow] = []
  private var savedReduceMotion: (@MainActor () -> Bool)?

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    savedReduceMotion = ArchiveMotion.reduceMotion
    ArchiveMotion.reduceMotion = { true }           // deterministic: no fades while asserting visibility
  }

  override func tearDown() async throws {
    for window in windows {
      for sheet in window.sheets { window.endSheet(sheet) }
      window.close()
    }
    windows = []
    if let savedReduceMotion { ArchiveMotion.reduceMotion = savedReduceMotion }
  }

  private func makeWindow(_ source: RecordingArchiveSource) -> ArchiveSectionController {
    let controller = openArchive(source)
    controller.searchDebounce = .zero
    if let window = controller.window { windows.append(window) }
    return controller
  }

  /// The search fields of the Library and Settings: an x has gaps between its arms, a filled dot has none.
  func testTheClearButtonOfASearchFieldIsAnX() throws {
    let field = ArchiveSearchField(frame: NSRect(x: 0, y: 0, width: 200, height: 32))
    let image = try XCTUnwrap(field.clearButton.image)
    let rep = try XCTUnwrap(image.representations.first as? NSBitmapImageRep)
    let middle = rep.pixelsWide / 2, side = rep.pixelsWide / 6
    XCTAssertGreaterThan(rep.colorAt(x: middle, y: middle)?.alphaComponent ?? 0, 0.3, "the arms meet")
    let far = rep.pixelsWide - 1 - side
    for (x, y) in [(middle, side), (side, middle), (far, middle), (middle, far)] {
      XCTAssertLessThan(rep.colorAt(x: x, y: y)?.alphaComponent ?? 1, 0.05, "a gap at \(x), \(y)")
    }
  }

  private func shownField(_ text: String) -> ArchiveSearchField {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 260, height: 60), styleMask: [.titled],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    windows.append(window)
    let field = ArchiveSearchField(frame: NSRect(x: 20, y: 14, width: 220, height: 32))
    field.stringValue = text
    window.contentView?.addSubview(field)
    window.makeKeyAndOrderFront(nil)
    window.contentView?.layoutSubtreeIfNeeded()
    return field
  }

  /// The same steps as every other close button, and as much room beside the x as above it.
  func testTheClearButtonLightsUpLikeEveryCloseButton() throws {
    let field = shownField("moss"), button = field.clearButton
    XCTAssertEqual(button.frame, NSRect(x: 192, y: 4, width: 24, height: 24))
    let content = try XCTUnwrap(field.window?.contentView)
    let middle = field.convert(NSPoint(x: button.frame.midX, y: button.frame.midY), to: content.superview)
    XCTAssertTrue(content.hitTest(middle) === button, "a click on the x reaches it")

    XCTAssertNil(button.displayedFill)
    button.setHovering(true)
    XCTAssertEqual(button.displayedFill, ShellTokens.controlFill1.resolve(button.drawnFlavor))
    XCTAssertEqual(button.displayedGlyphColor, ShellTokens.primaryText.resolve(button.drawnFlavor))
    button.setPressed(true)
    XCTAssertEqual(button.displayedFill, ShellTokens.controlFill2.resolve(button.drawnFlavor))
    button.setPressed(false)
    button.setHovering(false)
    XCTAssertNil(button.displayedFill)
  }

  func testVoiceOverReadsTheClearButton() throws {
    let field = shownField("moss"), button = field.clearButton
    XCTAssertEqual(button.accessibilityLabel(), "Clear Search")
    XCTAssertEqual(button.toolTip, "Clear Search")
    func listed(_ element: Any, depth: Int = 0) -> [any NSAccessibilityProtocol] {
      guard depth < 6, let element = element as? any NSAccessibilityProtocol else { return [] }
      return [element] + (element.accessibilityChildren() ?? []).flatMap { listed($0, depth: depth + 1) }
    }
    let content = try XCTUnwrap(field.window?.contentView)
    func buttons() -> [any NSAccessibilityProtocol] {
      NSAccessibility.unignoredChildren(from: [content]).flatMap { listed($0) }
        .filter { $0.accessibilityRole() == .button }
    }
    XCTAssertEqual(buttons().map { $0.accessibilityLabel() }, ["Clear Search"], "VoiceOver finds it once")
    _ = buttons().first?.accessibilityPerformPress()
    XCTAssertEqual(field.stringValue, "")
    XCTAssertTrue(buttons().isEmpty, "nothing to clear")
    XCTAssertFalse(button.acceptsFirstResponder, "Tab passes it; Esc clears from the keyboard")
  }

  /// It shows only with text, whoever puts it there, and clearing counts as typing.
  func testTheClearButtonEmptiesTheFieldLikeTyping() throws {
    final class Listener: NSObject, NSSearchFieldDelegate {
      var texts: [String] = []
      func controlTextDidChange(_ note: Notification) {
        texts.append((note.object as? NSSearchField)?.stringValue ?? "-")
      }
    }
    let listener = Listener()
    let field = shownField(""), button = field.clearButton
    field.delegate = listener
    XCTAssertTrue(button.isHidden)
    field.stringValue = "moss"
    XCTAssertFalse(button.isHidden)

    button.performClick(nil)
    XCTAssertEqual(field.stringValue, "")
    XCTAssertEqual(listener.texts, [""])
    XCTAssertTrue(button.isHidden)
    let editor = try XCTUnwrap(field.currentEditor() as? NSTextView, "the field has focus")

    editor.insertText("fern", replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertFalse(button.isHidden, "typing shows it")
    button.performClick(nil)
    XCTAssertEqual(field.stringValue, "")
    XCTAssertEqual(listener.texts, ["", "fern", ""])
    XCTAssertTrue(field.window?.firstResponder === editor)
  }

  /// AppKit changes the text on Undo and Redo without telling the field: the x follows it all the same.
  func testTheClearButtonFollowsUndoAndRedo() throws {
    let field = shownField(""), button = field.clearButton
    let window = try XCTUnwrap(field.window)
    window.makeFirstResponder(field)
    // Typed without ending the step, as by hand: the clearing must not join it.
    let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
    for character in "fern" {
      editor.insertText(String(character), replacementRange: NSRange(location: editor.string.utf16.count, length: 0))
    }
    RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    button.performClick(nil)
    XCTAssertEqual(field.stringValue, "")
    XCTAssertTrue(button.isHidden)

    window.sendEdit("undo:")
    XCTAssertEqual(field.stringValue, "fern", "one Undo takes back the clearing, not the typing before it")
    XCTAssertFalse(button.isHidden)
    window.sendEdit("redo:")
    XCTAssertEqual(field.stringValue, "")
    XCTAssertTrue(button.isHidden)

    window.sendEdit("undo:")
    window.sendEdit("undo:")
    XCTAssertEqual(field.stringValue, "", "the typing is taken back too")
    XCTAssertTrue(button.isHidden)
  }

  private static func row(_ title: String, kind: ArchiveRowKind = .tab(URL(string: "https://a.example")),
                          children: [ArchiveChildRow] = []) -> ArchiveRow {
    .sample(title, kind: kind, children: children)
  }

  private static func page(_ rows: [ArchiveRow], total: Int? = nil, matching: Int? = nil,
                           more: Bool = false, kept: [ArchiveKeptCopy]? = []) -> ArchiveListPage {
    ArchiveListPage(rows: rows, unreadable: 0, mayHaveMore: more, total: total ?? rows.count,
                    matching: matching ?? rows.count, keptCopies: kept)
  }

  private func shown(_ source: RecordingArchiveSource) async throws -> ArchiveSectionController {
    let controller = makeWindow(source)
    controller.show()
    await controller.pendingLoad?.value
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    return controller
  }

  // MARK: - The bar

  /// The title, the filter button and the search field share the 52 pt bar (design/look-2027, group 8); the rail and
  /// the list start below it.
  func testTitleSearchAndFilterShareOneBar() async throws {
    let source = RecordingArchiveSource()
    source.pages = [Self.page([Self.row("One")])]
    let controller = try await shown(source)
    let bar = DownloadsMetrics.barHeightWindow
    let titleLabel = try XCTUnwrap(controller.library?.titleLabel)

    for view in [titleLabel, controller.searchField, controller.filterButton] as [NSView] {
      XCTAssertGreaterThanOrEqual(view.frame.minY, 0)
      XCTAssertLessThanOrEqual(view.frame.maxY, bar)
    }
    XCTAssertEqual(controller.searchField.frame.height, 32)
    XCTAssertEqual(controller.filterButton.frame.size, NSSize(width: 32, height: 32))
    XCTAssertLessThan(titleLabel.frame.maxX, controller.filterButton.frame.minX)
    XCTAssertEqual(controller.filterButton.frame.maxX + 8, controller.searchField.frame.minX)
    let width = try XCTUnwrap(controller.window?.contentView?.bounds.width)
    XCTAssertEqual(controller.searchField.frame.maxX, width - 16)
    XCTAssertEqual(controller.view.frame.minY, bar)
    XCTAssertEqual(controller.tableView.enclosingScrollView?.frame.minY, 0)
    XCTAssertEqual(titleLabel.stringValue, "Library")
    XCTAssertTrue(controller.window?.firstResponder === controller.tableView, "focus starts on the list")
  }

  // MARK: - Search

  func testTypingSearchesTheStoreAndHighlightsTheMatch() async throws {
    let source = RecordingArchiveSource()
    source.pages = [
      Self.page([Self.row("Quarterly report"), Self.row("Lichens")], total: 42),
      Self.page([Self.row("Quarterly report")], total: 42, matching: 1),
    ]
    let controller = try await shown(source)

    controller.setSearchText("REPORT")
    await controller.pendingLoad?.value

    XCTAssertEqual(source.queries.last, ArchiveQuery(text: "REPORT"))
    XCTAssertEqual(controller.rows.map(\.title), ["Quarterly report"])
    XCTAssertEqual(controller.footerLabel.stringValue, "1 result")
    let cell = try XCTUnwrap(controller.cell(ofItem: 0))
    XCTAssertEqual(cell.titleView.highlights.map { String(cell.title[$0]) }, ["report"])
  }

  func testHighlightIgnoresCaseAndDiacritics() {
    let text = "Crème brûlée and CREME"
    let matches = ArchiveTitleView.matches(of: "creme", in: text)
    XCTAssertEqual(matches.map { String(text[$0]) }, ["Crème", "CREME"])
    XCTAssertTrue(ArchiveTitleView.matches(of: "  ", in: text).isEmpty)
  }

  /// A cut title marks only the letters it shows: a match under the "..." or after it has no mark.
  func testACutTitleHasNoMarkOnItsDots() throws {
    let view = ArchiveTitleView(frame: NSRect(x: 0, y: 0, width: 1000, height: 20))
    let font = ShellType.rowTitle.font, text = "Report on the long year and its last report"
    func width(_ text: String) -> CGFloat { (text as NSString).size(withAttributes: [.font: font]).width }
    func show(_ query: String) { view.show(text, query: query, font: font, color: .black(1), flavor: .light) }
    show("report")
    XCTAssertEqual(view.marks.count, 2, "the whole title fits")
    // Room for "Report on the long" and the dots.
    let shown = width("Report on the long")
    view.frame.size.width = shown + width("\u{2026}") + 1
    let first = try XCTUnwrap(view.marks.first)
    XCTAssertEqual(view.marks.count, 1)
    XCTAssertEqual(first.width, width("Report"), accuracy: 0.5)
    show("year")
    XCTAssertEqual(view.highlights.count, 1)
    XCTAssertEqual(view.marks, [], "the dots stand there")
    show("long year")
    let part = try XCTUnwrap(view.marks.first)
    XCTAssertEqual(part.maxX, shown, accuracy: 2, "up to the dots")
    view.frame.size.width = 2
    XCTAssertEqual(view.marks, [])
  }

  /// Escape clears a non-empty search (the list reloads unfiltered), then closes the window.
  func testEscapeClearsTheSearchThenCloses() async throws {
    let source = RecordingArchiveSource()
    let controller = try await shown(source)
    controller.setSearchText("zebra")
    await controller.pendingLoad?.value
    let window = try XCTUnwrap(controller.window)

    controller.cancelOperation(nil)
    await controller.pendingLoad?.value
    XCTAssertEqual(controller.searchField.stringValue, "")
    XCTAssertEqual(source.queries.last, ArchiveQuery())
    XCTAssertTrue(window.isVisible)

    controller.cancelOperation(nil)
    XCTAssertFalse(window.isVisible)
  }

  func testDownFromTheSearchFieldSelectsTheFirstRow() async throws {
    let source = RecordingArchiveSource()
    source.pages = [Self.page([Self.row("One"), Self.row("Two")])]
    let controller = try await shown(source)
    let window = try XCTUnwrap(controller.window)
    controller.focusSearch()
    let editor = try XCTUnwrap(controller.searchField.currentEditor() as? NSTextView)

    XCTAssertTrue(controller.control(controller.searchField, textView: editor,
                                     doCommandBy: #selector(NSResponder.moveDown(_:))))

    XCTAssertTrue(window.firstResponder === controller.tableView)
    XCTAssertEqual(controller.selectedItems, [0])
  }

  /// The store is searched for what the field shows after an undo and after a redo (#1067).
  func testUndoAndRedoSearchForTheTextOnScreen() async throws {
    let source = RecordingArchiveSource()
    let controller = try await shown(source)
    let window = try XCTUnwrap(controller.window)
    controller.focusSearch()
    try window.typeSteps(["zeb", "ra"])
    for (command, text) in [("undo:", "zeb"), ("redo:", "zebra")] {
      window.sendEdit(command)
      await controller.pendingLoad?.value
      XCTAssertEqual(controller.searchField.stringValue, text)
      XCTAssertEqual(source.queries.last, ArchiveQuery(text: text), command)
    }
  }

  func testCommandFFocusesTheSearchField() async throws {
    let source = RecordingArchiveSource()
    let controller = try await shown(source)
    let window = try XCTUnwrap(controller.window)
    let event = try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber,
      context: nil, characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3))

    XCTAssertTrue(window.performKeyEquivalent(with: event))

    XCTAssertNotNil(controller.searchField.currentEditor())
  }

  /// Every opening starts unfiltered with an empty search.
  func testReopeningStartsUnfiltered() async throws {
    let source = RecordingArchiveSource()
    let controller = try await shown(source)
    controller.setSearchText("old")
    await controller.pendingLoad?.value
    controller.setCloseTypeFilter(.closed)
    await controller.pendingLoad?.value
    controller.close()

    controller.show()
    await controller.pendingLoad?.value

    XCTAssertEqual(controller.query, ArchiveQuery())
    XCTAssertEqual(source.queries.last, ArchiveQuery())
    XCTAssertEqual(controller.searchField.stringValue, "")
    XCTAssertTrue(controller.chipStrip.isHidden)
  }

  // MARK: - Filters

  func testFilterMenuListsSpacesLittleArktAndCloseTypesWithChecks() async throws {
    let source = RecordingArchiveSource()
    let work = UUID()
    source.spaceOptions = [ArchiveSpaceOption(id: work, title: "Work", color: .srgb(hex: 0x3B82F6)),
                           ArchiveSpaceOption(id: UUID(), title: "Personal", color: nil)]
    let controller = try await shown(source)

    let menu = controller.makeFilterMenu()
    let titles = menu.items.map { $0.isSeparatorItem ? "-" : $0.title }
    XCTAssertEqual(titles, ["Space", "Everywhere", "Work", "Personal", "Little Arkt", "-", "Close Type",
                            "Closed and Auto Archived", "Closed", "Auto Archived"])
    XCTAssertTrue(menu.items[0].isSectionHeader)
    XCTAssertEqual(menu.items.filter { $0.state == .on }.map(\.title), ["Everywhere", "Closed and Auto Archived"])
    XCTAssertNotNil(menu.items[2].image, "the Space's color dot")

    let workItem = menu.items[2]
    _ = workItem.target?.perform(workItem.action, with: workItem)
    await controller.pendingLoad?.value

    XCTAssertEqual(source.queries.last, ArchiveQuery(space: .space(work)))
    XCTAssertEqual(controller.makeFilterMenu().items.filter { $0.state == .on }.map(\.title),
                   ["Work", "Closed and Auto Archived"])
  }

  /// Active filters show as chips (a Space chip tinted with the Space color), the filter button stays filled, and
  /// a chip's remove button or Clear Filters takes them off.
  func testChipsShowActiveFiltersAndRemoveThem() async throws {
    let source = RecordingArchiveSource()
    let work = UUID()
    let blue = RGBA.srgb(hex: 0x3B82F6)
    source.spaceOptions = [ArchiveSpaceOption(id: work, title: "Work", color: blue)]
    source.pages = [Self.page([Self.row("One")], total: 42, matching: 3)]
    let controller = try await shown(source)
    XCTAssertTrue(controller.chipStrip.isHidden)
    XCTAssertFalse(controller.filterButton.isActive)

    controller.setSpaceFilter(.space(work))
    await controller.pendingLoad?.value
    controller.setCloseTypeFilter(.closed)
    await controller.pendingLoad?.value
    controller.window?.contentView?.layoutSubtreeIfNeeded()

    XCTAssertFalse(controller.chipStrip.isHidden)
    XCTAssertEqual(controller.chipStrip.chips.map(\.filterName), ["Work", "Closed"])
    XCTAssertEqual(controller.chipStrip.chips.map { $0.accessibilityIdentifier() },
                   [AXID.Archive.chip("Work"), AXID.Archive.chip("Closed")])
    let surface = BrandTokens.surfaceBrand.resolve(controller.chipStrip.archiveFlavor)
    XCTAssertEqual(controller.chipStrip.chips[0].displayedFill, ArchiveTokens.chipFill(blue, over: surface))
    XCTAssertTrue(controller.filterButton.isActive)
    XCTAssertEqual(controller.filterButton.accessibilityValue() as? String, "2 filters active")
    XCTAssertEqual(controller.footerLabel.stringValue, "3 of 42 items")
    XCTAssertEqual(controller.chipStrip.frame.minY, ArchiveMetrics.stripAbove)
    XCTAssertGreaterThan(controller.tableView.enclosingScrollView?.frame.minY ?? 0, controller.chipStrip.frame.maxY)

    controller.chipStrip.chips[0].removeButton.performClick(nil)
    await controller.pendingLoad?.value
    XCTAssertEqual(source.queries.last, ArchiveQuery(closeType: .closed))
    XCTAssertEqual(controller.chipStrip.chips.map(\.filterName), ["Closed"])

    controller.chipStrip.clearFilters.performClick(nil)
    await controller.pendingLoad?.value
    XCTAssertEqual(source.queries.last, ArchiveQuery())
    XCTAssertTrue(controller.chipStrip.isHidden)
    XCTAssertFalse(controller.filterButton.isActive)
  }

  func testCountTextFollowsTheQuery() {
    typealias C = ArchiveSectionController
    XCTAssertEqual(C.countText(query: ArchiveQuery(), shown: 3, total: 42, matching: 42), "42 items")
    XCTAssertEqual(C.countText(query: ArchiveQuery(), shown: 1, total: 1, matching: 1), "1 item")
    XCTAssertEqual(C.countText(query: ArchiveQuery(text: "x"), shown: 3, total: 42, matching: 3), "3 results")
    XCTAssertEqual(C.countText(query: ArchiveQuery(text: "x"), shown: 1, total: 42, matching: 1), "1 result")
    XCTAssertEqual(C.countText(query: ArchiveQuery(text: "x"), shown: 0, total: 42, matching: 0), "")
    XCTAssertEqual(C.countText(query: ArchiveQuery(closeType: .closed), shown: 3, total: 42, matching: 3),
                   "3 of 42 items")
    XCTAssertEqual(C.countText(query: ArchiveQuery(), shown: 0, total: 0, matching: 0), "")
  }

  // MARK: - Rows

  /// A folder matched through a tab inside opens with that tab indented under it; the tab is not selectable and
  /// Up / Down skip it.
  func testFolderMatchedThroughAChildShowsItOpen() async throws {
    let source = RecordingArchiveSource()
    let child = ArchiveChildRow(id: UUID(), title: "Q3 report outline", url: URL(string: "https://docs.example"))
    source.pages = [Self.page([
      Self.row("Quarterly report"),
      .sample("Research", origin: "4 tabs, from Work", kind: .folder(tabCount: 4), children: [child]),
      Self.row("Expense report"),
    ])]
    let controller = try await shown(source)
    controller.setSearchText("report")
    await controller.pendingLoad?.value

    XCTAssertEqual(controller.lines, [.item(0), .item(1), .child(item: 1, child: 0), .item(2)])
    XCTAssertEqual(controller.shownLines, 4)
    let folder = try XCTUnwrap(controller.cell(ofItem: 1))
    XCTAssertEqual(folder.lineField.stringValue, "4 tabs, from Work")
    let childRow = controller.row(ofItem: 1) + 1
    let tab = try XCTUnwrap(controller.tableView.view(atColumn: 0, row: childRow, makeIfNecessary: true)
      as? ArchiveRowCellView)
    tab.layoutSubtreeIfNeeded()
    XCTAssertGreaterThanOrEqual(tab.icon.frame.minX, folder.titleView.frame.minX, "indented")
    XCTAssertTrue(tab.timeField.isHidden && tab.lineField.isHidden, "one line, no time")
    XCTAssertEqual(tab.accessibilityLabel(), "Q3 report outline, in Research")

    let table = try XCTUnwrap(controller.tableView as? ArchiveTableView)
    controller.select(1)
    table.moveSelection(by: 1)
    XCTAssertEqual(controller.selectedItems, [2], "Down skips the tab under the folder")
    table.moveSelection(by: -1)
    XCTAssertEqual(controller.selectedItems, [1])
    XCTAssertFalse(controller.tableView(controller.tableView, shouldSelectRow: childRow))
  }

  func testRestoringAnOpenedFolderDropsItsTabsToo() async throws {
    let source = RecordingArchiveSource()
    let child = ArchiveChildRow(id: UUID(), title: "Inside", url: nil)
    let rows = [Self.row("Research", kind: .folder(tabCount: 2), children: [child]), Self.row("Other")]
    source.pages = [Self.page(rows)]
    let controller = try await shown(source)
    controller.select(0)

    controller.restoreSelected(nil)

    XCTAssertEqual(source.restored, [rows[0].id])
    XCTAssertEqual(controller.lines, [.item(0)])
    XCTAssertEqual(controller.shownLines, 1)
  }

  func testReturnOnTheListRestoresTheSelectedRow() async throws {
    let source = RecordingArchiveSource()
    let rows = [Self.row("One"), Self.row("Two")]
    source.pages = [Self.page(rows)]
    let controller = try await shown(source)
    let table = try XCTUnwrap(controller.tableView as? ArchiveTableView)
    controller.select(1)
    let window = try XCTUnwrap(controller.window)
    let event = try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
      context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))

    table.keyDown(with: event)

    XCTAssertEqual(source.restored, [rows[1].id])
  }

  func testRowsShowStoredFaviconsAndFallBackToTheLetterTile() async throws {
    let source = RecordingArchiveSource()
    let rows = [Self.row("With icon"), Self.row("Without")]
    source.pages = [Self.page(rows)]
    let png = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)?.representation(using: .png, properties: [:])
    source.faviconData = [rows[0].id: try XCTUnwrap(png)]
    let controller = try await shown(source)
    for _ in 0..<50 where source.faviconRequests.isEmpty { await Task.yield() }
    for _ in 0..<50 { await Task.yield() }
    await controller.settleFaviconDecodes()

    XCTAssertEqual(source.faviconRequests.first, Set(rows.map(\.id)))
    let first = try XCTUnwrap(controller.cell(ofItem: 0))
    XCTAssertEqual(first.icon.image?.size, NSSize(width: 4, height: 4), "the stored favicon")
    let second = try XCTUnwrap(controller.cell(ofItem: 1))
    XCTAssertEqual(second.icon.image?.size, NSSize(width: 28, height: 28), "the letter tile")
  }

  /// Restore is the one main button; disabled it is not.
  func testRestoreIsTheMainButtonOnlyWhileEnabled() async throws {
    let source = RecordingArchiveSource()
    source.pages = [Self.page([Self.row("One")])]
    let controller = try await shown(source)
    let flavor = controller.restorePill.archiveFlavor

    XCTAssertFalse(controller.restorePill.isEnabled)
    XCTAssertNotEqual(controller.restorePill.displayedFill, ShellTokens.mainButton.resolve(flavor))

    controller.select(0)
    XCTAssertTrue(controller.restorePill.isEnabled)
    XCTAssertEqual(controller.restorePill.displayedFill, ShellTokens.mainButton.resolve(flavor))
    XCTAssertEqual(controller.restorePill.displayedTitleColor, ShellTokens.mainButtonText.resolve(flavor))
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    XCTAssertEqual(controller.restorePill.frame.height, 24)
  }

  // MARK: - Empty states

  func testNoResultsSaysWhatWasSearched() async throws {
    let source = RecordingArchiveSource()
    source.pages = [Self.page([Self.row("One")]), Self.page([], total: 1, matching: 0)]
    let controller = try await shown(source)
    XCTAssertTrue(controller.emptyState.isHidden)

    controller.setSearchText("zebra")
    await controller.pendingLoad?.value

    XCTAssertFalse(controller.emptyState.isHidden)
    XCTAssertEqual(controller.emptyState.titleField.stringValue, "No results")
    XCTAssertEqual(controller.emptyState.detailField.stringValue, "Nothing in the Archive matches \u{201C}zebra\u{201D}.")
    XCTAssertFalse(controller.restoreButton.isEnabled)
    XCTAssertTrue(controller.footerLabel.isHidden)
  }

  func testEmptyArchiveSaysSoAndDisablesClearArchive() async throws {
    let source = RecordingArchiveSource()
    source.pages = [Self.page([], total: 0, matching: 0)]
    let controller = try await shown(source)

    XCTAssertEqual(controller.emptyState.titleField.stringValue, "No archived tabs")
    XCTAssertFalse(controller.clearLink.isEnabled)
  }

  // MARK: - Clear Archive

  func testClearArchiveAsksWithTheCountThenClearsAndConfirms() async throws {
    let source = RecordingArchiveSource()
    source.pages = [Self.page([Self.row("One")], total: 42), Self.page([], total: 0, matching: 0)]
    let controller = try await shown(source)
    XCTAssertTrue(controller.clearLink.isEnabled)

    controller.clearLink.performClick(nil)
    let sheet = try XCTUnwrap(controller.clearSheet)
    XCTAssertEqual(sheet.titleField.stringValue, "Clear the Archive?")
    XCTAssertEqual(sheet.bodyField.stringValue,
                   "All 42 archived items are removed from Arkt. This cannot be undone. "
                     + "Backups on this Mac may keep them for a while.")
    XCTAssertNil(sheet.noteField)
    XCTAssertEqual(sheet.clearButton.keyEquivalent, "", "the destructive button has no Return key")
    XCTAssertEqual(sheet.cancelButton?.keyEquivalent, "")
    XCTAssertTrue(sheet.window?.firstResponder === sheet.cancelButton, "focus starts on Cancel")
    XCTAssertEqual(sheet.clearButton.displayedTitleColor,
                   ControlStyle.text(.destructive, hovering: false, pressing: false, enabled: true)
                     .resolve(sheet.clearButton.archiveFlavor))

    sheet.clearButton.performClick(nil)
    await controller.pendingLoad?.value

    XCTAssertEqual(source.clearCount, 1)
    XCTAssertNil(controller.clearSheet)
    XCTAssertEqual(controller.toasts.current?.text, "The Archive has been cleared.")
    XCTAssertEqual(controller.emptyState.titleField.stringValue, "No archived tabs")
  }

  func testTheClearArchiveTextFitsOneItemAndAnUnknownCount() {
    XCTAssertEqual(ArchiveClearSheet.body(count: 1),
                   "The 1 archived item is removed from Arkt. This cannot be undone. "
                     + "Backups on this Mac may keep it for a while.")
    XCTAssertEqual(ArchiveClearSheet.body(count: nil),
                   "All archived items are removed from Arkt. This cannot be undone. "
                     + "Backups on this Mac may keep them for a while.")
  }

  func testCancellingClearArchiveKeepsEverything() async throws {
    let source = RecordingArchiveSource()
    source.pages = [Self.page([Self.row("One")])]
    let controller = try await shown(source)

    controller.confirmClearArchive()
    let sheet = try XCTUnwrap(controller.clearSheet)
    sheet.window?.cancelOperation(nil)

    XCTAssertEqual(source.clearCount, 0)
    XCTAssertNil(controller.clearSheet)
    XCTAssertEqual(controller.rows.count, 1)
  }

  func testClearArchiveWithFiltersSaysHiddenItemsAreIncluded() async throws {
    let source = RecordingArchiveSource()
    source.pages = [Self.page([Self.row("One")], total: 42, matching: 1)]
    let controller = try await shown(source)
    controller.setCloseTypeFilter(.autoArchived)
    await controller.pendingLoad?.value

    controller.confirmClearArchive()

    let sheet = try XCTUnwrap(controller.clearSheet)
    XCTAssertEqual(try XCTUnwrap(sheet.noteField).stringValue, "This includes items hidden by the current filters.")
    XCTAssertTrue(sheet.bodyField.stringValue.contains("42"), "the whole archive is cleared")
  }

  func testAFailedClearSaysSo() async throws {
    let source = RecordingArchiveSource()
    source.clearSucceeds = false
    source.pages = [Self.page([Self.row("One")])]
    let controller = try await shown(source)

    controller.confirmClearArchive()
    try XCTUnwrap(controller.clearSheet).clearButton.performClick(nil)
    await controller.pendingLoad?.value

    XCTAssertEqual(controller.toasts.current?.text, "The Archive could not be cleared.")
  }

  // MARK: - Kept copies (#1087)

  /// The middle of 15 January 2001, the same day in nearly every time zone.
  private static let copy = ArchiveKeptCopy(id: "a", date: Date(timeIntervalSinceReferenceDate: 14.5 * 86_400))

  /// The copy is named and its box is off. It goes only when the box is on and the Archive was cleared.
  func testClearArchiveDeletesTheKeptCopyOnlyWhenAskedAndAfterTheClear() async throws {
    let cases: [(checks: Bool, clears: Bool, deletes: Bool, deletions: Int, toast: String)] = [
      (false, true, true, 0, "The Archive has been cleared."),
      (true, true, true, 1, "The Archive has been cleared and the copy deleted."),
      (true, false, true, 0, "The Archive could not be cleared."),
      (true, true, false, 1, "The Archive has been cleared, but the copy could not be deleted."),
    ]
    for (checks, clears, deletes, deletions, toast) in cases {
      let source = RecordingArchiveSource()
      (source.clearSucceeds, source.deleteSucceeds) = (clears, deletes)
      source.pages = [Self.page([Self.row("One")], kept: [Self.copy])]
      let controller = try await shown(source)
      controller.confirmClearArchive()
      let sheet = try XCTUnwrap(controller.clearSheet)
      XCTAssertEqual(sheet.titleField.stringValue, "Clear the Archive?")
      XCTAssertEqual(sheet.sheet.view.paragraphFields.last?.stringValue,
                     ArchiveClearSheet.keptNote([Self.copy], also: true))
      XCTAssertNil(sheet.noteField, "no filter hides anything")
      let box = try XCTUnwrap(sheet.sheet.view.checkbox)
      XCTAssertFalse(box.isOn)
      if checks { _ = box.accessibilityPerformPress() }
      sheet.clearButton.performClick(nil)
      await controller.pendingLoad?.value
      XCTAssertEqual(source.clearCount, 1)
      XCTAssertEqual(source.deleted, Array(repeating: [Self.copy], count: deletions), toast)
      XCTAssertEqual(controller.toasts.current?.text, toast)
    }
  }

  /// With an empty Archive the question is only about the copy, and nothing is cleared.
  func testAnEmptyArchiveAsksOnlyAboutTheKeptCopy() async throws {
    for (deletes, toast) in [(true, "The copy has been deleted."), (false, "The copy could not be deleted.")] {
      let source = RecordingArchiveSource()
      source.deleteSucceeds = deletes
      source.pages = [Self.page([], kept: [Self.copy]), Self.page([])]
      let controller = try await shown(source)
      XCTAssertTrue(controller.clearLink.isEnabled)
      controller.clearLink.performClick(nil)
      try XCTUnwrap(controller.clearSheet).window?.cancelOperation(nil)
      XCTAssertEqual(source.deleted, [])

      controller.clearLink.performClick(nil)
      let sheet = try XCTUnwrap(controller.clearSheet)
      XCTAssertEqual(sheet.titleField.stringValue, "Delete the Kept Copy?")
      XCTAssertEqual(sheet.bodyField.stringValue, ArchiveClearSheet.keptNote([Self.copy], also: false)
        + " Tabs that are only in it are lost.")
      XCTAssertNil(sheet.sheet.view.checkbox)
      XCTAssertEqual(sheet.clearButton.title, "Delete Copy")
      sheet.clearButton.performClick(nil)
      await controller.pendingLoad?.value
      XCTAssertEqual(source.clearCount, 0)
      XCTAssertEqual(source.deleted, [[Self.copy]])
      XCTAssertEqual(controller.toasts.current?.text, toast)
      XCTAssertFalse(controller.clearLink.isEnabled)
    }
  }

  /// Another copy that a refresh finds while the sheet is open was not named, so it stays.
  func testOnlyTheCopyTheSheetNamedIsDeleted() async throws {
    let source = RecordingArchiveSource()
    let later = ArchiveKeptCopy(id: "b", date: Self.copy.date)
    source.pages = [Self.page([Self.row("One")], kept: [Self.copy]),
                    Self.page([Self.row("One")], kept: [later, Self.copy])]
    let controller = try await shown(source)
    controller.confirmClearArchive()
    let sheet = try XCTUnwrap(controller.clearSheet)
    await controller.reload()
    XCTAssertTrue(try XCTUnwrap(sheet.sheet.view.checkbox).accessibilityPerformPress())
    sheet.clearButton.performClick(nil)
    await controller.pendingLoad?.value
    XCTAssertEqual(source.deleted, [[Self.copy]])
    XCTAssertEqual(controller.toasts.current?.text, "The Archive has been cleared and the copy deleted.")
  }

  /// An Archive that could not be read, or not be counted while a filter hides all, is not empty: no sheet, so nothing
  /// offers to delete what may be the only good data.
  func testAnUnreadableArchiveOffersNoDeletion() async throws {
    var failed = Self.page([], kept: [Self.copy])
    (failed.failed, failed.total) = (true, nil)
    var uncounted = Self.page([], kept: [Self.copy])
    (uncounted.total, uncounted.matching) = (nil, nil)
    for page in [failed, uncounted] {
      let source = RecordingArchiveSource()
      source.pages = [page]
      let controller = try await shown(source)
      controller.confirmClearArchive()
      XCTAssertNil(controller.clearSheet)
      XCTAssertEqual(controller.toasts.current?.text, "The Archive could not be read.")
      XCTAssertEqual(source.deleted, [])
    }
  }

  func testCopiesThatCannotBeListedAreSaidAndNotDeleted() async throws {
    let source = RecordingArchiveSource()
    source.pages = [Self.page([Self.row("One")], kept: nil)]
    let controller = try await shown(source)
    controller.confirmClearArchive()
    let sheet = try XCTUnwrap(controller.clearSheet)
    XCTAssertEqual(sheet.sheet.view.paragraphFields.last?.stringValue,
                   "Arkt could not check whether it kept a copy of your data from before an update.")
    XCTAssertNil(sheet.sheet.view.checkbox)
    sheet.clearButton.performClick(nil)
    await controller.pendingLoad?.value
    XCTAssertEqual(source.clearCount, 1)
    XCTAssertEqual(source.deleted, [])

    let empty = RecordingArchiveSource()
    empty.pages = [Self.page([], kept: nil)]
    let other = try await shown(empty)
    XCTAssertFalse(other.clearLink.isEnabled)
    other.confirmClearArchive()                              // from the menu, whose state can be old
    XCTAssertNil(other.clearSheet)
    XCTAssertEqual(other.toasts.current?.text, ArchiveClearSheet.unlistedNote)
  }

  func testTheKeptCopyTexts() throws {
    for (locale, day) in [("en_US", "January 15, 2001"), ("pl_PL", "15 January 2001"), ("de_DE", "15 January 2001"),
                          ("th_TH@calendar=buddhist", "15 January 2001")] {
      XCTAssertEqual(ArchiveClearSheet.keptNote([Self.copy], also: true, locale: Locale(identifier: locale)),
                     "Arkt also kept a copy of your data from before an update, made on \(day). It may hold archived "
                       + "items and stays on this Mac until you delete it.", locale)
    }
    XCTAssertEqual(ArchiveClearSheet.keptNote([Self.copy, Self.copy], also: false),
                   "Arkt kept 2 copies of your data from before updates. They may hold archived items and stay on this "
                     + "Mac until you delete them.")
    let two = ArchiveClearSheet.content(count: 0, hiddenByFilters: false, keptCopies: [Self.copy, Self.copy])
    XCTAssertEqual([two.title, two.primaryTitle], ["Delete the 2 Kept Copies?", "Delete Copies"])
    XCTAssertEqual(ArchiveClearSheet.result(cleared: nil, deleted: false, copies: 2).text,
                   "Not all copies could be deleted.")
    XCTAssertNil(ArchiveClearSheet.content(count: 0, hiddenByFilters: false).checkbox, "nothing kept: as before")
    for copies in 1...2 {                                          // a checkbox title is one line
      let sheet = ArchiveClearSheet(count: 3, hiddenByFilters: true,
                                    keptCopies: Array(repeating: Self.copy, count: copies))
      XCTAssertEqual(sheet.noteField?.stringValue, ArchiveClearSheet.note)
      let title = try XCTUnwrap(sheet.sheet.view.checkboxTitleLabel)
      sheet.window?.contentView?.layoutSubtreeIfNeeded()
      XCTAssertLessThanOrEqual(try XCTUnwrap(title.cell).cellSize.width, title.frame.width, title.stringValue)
    }
  }

  // MARK: - Education banner (BH-089)

  func testBannerShowsAboveTheListAndGotItDismissesIt() async throws {
    let source = RecordingArchiveSource()
    source.banner = ArchiveBanner(headline: "Arkt archives Today tabs.", detail: "Restored tabs return.")
    source.pages = [Self.page([Self.row("One")])]
    let controller = try await shown(source)

    let banner = try XCTUnwrap(controller.bannerView)
    XCTAssertEqual(banner.headline.stringValue, "Arkt archives Today tabs.")
    XCTAssertEqual(banner.accessibilityIdentifier(), AXID.Archive.banner)
    XCTAssertTrue(banner.openSettings.isHidden, "no Settings window to open")
    XCTAssertEqual(banner.frame.minY, ArchiveMetrics.stripAbove)
    XCTAssertGreaterThan(controller.tableView.enclosingScrollView?.frame.minY ?? 0, banner.frame.maxY)

    banner.gotIt.performClick(nil)

    XCTAssertNil(controller.bannerView)
    XCTAssertEqual(source.bannerDismissals, 1)
  }

  func testOpenSettingsDismissesTheBannerAndOpensSettings() async throws {
    let source = RecordingArchiveSource()
    source.banner = ArchiveBanner(headline: "H", detail: "D")
    let controller = makeWindow(source)
    var opened = 0
    controller.onOpenSettings = { opened += 1 }
    controller.show()
    await controller.pendingLoad?.value
    let banner = try XCTUnwrap(controller.bannerView)
    XCTAssertFalse(banner.openSettings.isHidden)

    banner.openSettings.performClick(nil)

    XCTAssertEqual(opened, 1)
    XCTAssertEqual(source.bannerDismissals, 1)
    XCTAssertNil(controller.bannerView)
  }

  func testNoBannerWhenNoneIsDue() async throws {
    let source = RecordingArchiveSource()
    let controller = try await shown(source)
    XCTAssertNil(controller.bannerView)
  }

  // MARK: - Motion

  /// The pill presses to 0.97 (160 ms ease-out) and back; Reduce Motion keeps the fill change only.
  func testPillPressScalesUnlessReduceMotion() throws {
    ArchiveMotion.reduceMotion = { false }
    let pill = ArchivePillButton(style: .primary, title: "Restore")
    pill.frame = NSRect(x: 0, y: 0, width: 80, height: 28)
    let cell = try XCTUnwrap(pill.cell as? ArchivePillCell)

    cell.isHighlighted = true
    let body = try XCTUnwrap(pill.layer?.sublayers?.first)
    XCTAssertEqual(body.transform.m11, 0.97, accuracy: 0.001)
    XCTAssertEqual((body.animation(forKey: "transform") as? CABasicAnimation)?.duration, 0.16)
    XCTAssertTrue(pill.pressing)
    cell.isHighlighted = false
    XCTAssertEqual(body.transform.m11, 1, accuracy: 0.001)

    ArchiveMotion.reduceMotion = { true }
    cell.isHighlighted = true
    XCTAssertEqual(body.transform.m11, 1, accuracy: 0.001, "Reduce Motion: fill only")
    XCTAssertEqual(pill.displayedFill, ShellTokens.mainButtonPressed.resolve(pill.archiveFlavor))
  }

  // MARK: - Auto-load

  func testTheLoadingRowShowsWhileTheNextPageLoads() async throws {
    let source = RecordingArchiveSource()
    source.pages = [Self.page([Self.row("One")], more: true), Self.page([Self.row("One"), Self.row("Two")])]
    source.holdsLoadMore = true
    let controller = makeWindow(source)
    controller.show()
    await controller.pendingLoad?.value

    XCTAssertTrue(controller.isLoadingMore)
    XCTAssertEqual(controller.entries.last, .loading)
    XCTAssertEqual(controller.shownLines, 2)

    source.releaseLoadMore()
    await controller.pendingLoad?.value
    XCTAssertFalse(controller.isLoadingMore)
    XCTAssertEqual(controller.lines, [.item(0), .item(1)])
  }
}

/// Returns the queued pages in order (the last one repeats) and records queries, restores, clears and the banner.
@MainActor
private final class RecordingArchiveSource: ArchiveListDataSource {
  var onChange: (@MainActor () -> Void)?
  var canRestore = true
  var pages: [ArchiveListPage] = []
  var spaceOptions: [ArchiveSpaceOption] = []
  var banner: ArchiveBanner?
  var clearSucceeds = true
  var faviconData: [UUID: Data] = [:]
  var holdsLoadMore = false
  private(set) var queries: [ArchiveQuery] = []
  private(set) var restored: [UUID] = []
  private(set) var clearCount = 0
  var deleteSucceeds = true
  private(set) var deleted: [[ArchiveKeptCopy]] = []
  private(set) var bannerDismissals = 0
  private(set) var faviconRequests: [Set<UUID>] = []
  private var served = 0
  private var heldLoadMore: CheckedContinuation<Void, Never>?

  func loadPage() async -> ArchiveListPage { next() }

  func loadMore() async -> ArchiveListPage {
    if holdsLoadMore { await withCheckedContinuation { heldLoadMore = $0 } }
    return next()
  }

  func releaseLoadMore() {
    holdsLoadMore = false
    heldLoadMore?.resume()
    heldLoadMore = nil
  }

  func refresh() async -> ArchiveListPage { next() }

  func restore(_ id: UUID) -> Bool {
    restored.append(id)
    return true
  }

  func setQuery(_ query: ArchiveQuery) { queries.append(query) }

  func clearArchive() async -> Bool {
    clearCount += 1
    return clearSucceeds
  }

  func deleteKeptCopies(_ copies: [ArchiveKeptCopy]) async -> Bool {
    deleted.append(copies)
    return deleteSucceeds
  }

  func educationBanner() async -> ArchiveBanner? { banner }

  func dismissEducationBanner() {
    bannerDismissals += 1
    banner = nil
  }

  func favicons(for ids: Set<UUID>) async -> [UUID: Data] {
    faviconRequests.append(ids)
    return faviconData.filter { ids.contains($0.key) }
  }

  private func next() -> ArchiveListPage {
    defer { served += 1 }
    return pages.isEmpty ? ArchiveListPage(rows: [], unreadable: 0, mayHaveMore: false)
      : pages[min(served, pages.count - 1)]
  }
}
