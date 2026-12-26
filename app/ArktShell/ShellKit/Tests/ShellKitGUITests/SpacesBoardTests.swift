import AppKit
import Carbon.HIToolbox
import XCTest
@testable import ShellUI

/// The board of Spaces in the Library (#635, design/library-spaces): what it shows, moving by drag, menu and VoiceOver,
/// Undo, the keyboard, and how little it does when the sidebar changes.
@MainActor
final class SpacesBoardTests: XCTestCase {
  private var source: StubSidebar!
  private var section: SpacesSectionController!
  private var window: NSWindow!
  private var work = SpaceID(), home = SpaceID(), empty = SpaceID()
  private var pinned = NodeID(), a = NodeID(), b = NodeID(), c = NodeID()
  private var announced: [String] = []
  private var shownTabs: [NodeID] = []

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    source = StubSidebar()
    work = source.addSpace(title: "Work")
    empty = source.addSpace(title: "Empty")
    home = source.addSpace(title: "Home")
    pinned = tab("Pinned", .pinned(work))
    a = tab("A", .today(work))
    b = tab("B", .today(work))
    c = tab("C", .today(home))
  }

  override func tearDown() async throws {
    section?.toasts.dismiss()
    window?.close()
    window = nil
    section = nil
    source = nil
  }

  @discardableResult
  private func tab(_ title: String, _ location: SidebarLocation) -> NodeID {
    let host = title.lowercased().replacing(" ", with: "-")
    return source.addTab(url: URL(string: "https://\(host).example")!, title: title, in: location)
  }

  private func open(_ sidebar: (any SidebarSource)? = nil, reduceMotion: Bool = false) {
    let sidebar = sidebar ?? source!
    section = SpacesSectionController(source: sidebar, mover: SpacesMover(source: sidebar) { [] },
                                      toastSleep: { _ in try await Task.sleep(for: .seconds(3600)) })
    section.announce = { [unowned self] in announced.append($0) }
    section.onShowTab = { [unowned self] in shownTabs.append($0) }
    section.dragClock.drivesDisplayLink = false
    section.reduceMotion = { reduceMotion }
    window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 620, height: 480), styleMask: [.titled, .closable],
                      backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.contentView = section.view
    window.orderFront(nil)
    section.open(startsOver: true)
    layOut()
  }

  private func layOut() { section.view.layoutSubtreeIfNeeded() }

  private func column(_ space: SpaceID) throws -> SpacesColumnView { try XCTUnwrap(section.column(of: space)) }
  private func nodes(_ space: SpaceID) throws -> [NodeID] { try column(space).column.nodes }

  private func rowView(_ node: NodeID, _ space: SpaceID) throws -> SpacesRowView {
    let column = try self.column(space), row = try XCTUnwrap(column.row(of: node))
    return try XCTUnwrap(column.table.rowView(atRow: row, makeIfNecessary: true) as? SpacesRowView)
  }

  /// A point of `node`'s row in its column, at `fraction` of its height.
  private func point(_ node: NodeID, _ space: SpaceID, _ fraction: CGFloat) throws -> NSPoint {
    let column = try self.column(space), rect = column.table.rect(ofRow: try XCTUnwrap(column.row(of: node)))
    return column.convert(NSPoint(x: rect.midX, y: rect.minY + rect.height * fraction), from: column.table)
  }

  private func press(_ key: Int, in table: NSTableView) throws {
    let event = try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
      characters: Self.characters[key] ?? "", charactersIgnoringModifiers: Self.characters[key] ?? "",
      isARepeat: false, keyCode: UInt16(key)))
    table.keyDown(with: event)
  }
  private static let characters = [
    kVK_DownArrow: "\u{F701}", kVK_UpArrow: "\u{F700}", kVK_LeftArrow: "\u{F702}", kVK_RightArrow: "\u{F703}",
    kVK_Return: "\r",
  ]

  // MARK: What it shows

  func testAColumnForEachSpace() throws {
    open()
    XCTAssertEqual(section.columns.map(\.titleField.stringValue), ["Work", "Empty", "Home"])
    XCTAssertEqual(section.columns.map(\.countField.stringValue), ["3", "0", "1"])
    XCTAssertEqual(section.columns.map { $0.accessibilityLabel() }, ["Work, 3 tabs", "Empty, 0 tabs", "Home, 1 tab"])
    XCTAssertEqual(try column(empty).well.isHidden, false)
    XCTAssertEqual(try column(empty).well.field.stringValue, "No tabs")
    XCTAssertEqual(try column(work).well.isHidden, true)
    let frames = section.columns.map(\.frame)
    XCTAssertEqual(frames.map(\.width), [146, 146, 146])
    XCTAssertEqual(frames[1].minX - frames[0].maxX, 8)
  }

  func testRowsShowTitleAndIcon() throws {
    let icon = NSImage(size: NSSize(width: 16, height: 16))
    open()
    section.openFavicon = { [a] in $0 == a ? icon : nil }
    try column(work).refreshRows()
    let cell = try XCTUnwrap(rowView(a, work).view(atColumn: 0) as? SpacesRowCell)
    XCTAssertEqual(cell.title, "A")
    XCTAssertTrue(cell.icon.image === icon)
    XCTAssertNotNil(try XCTUnwrap(rowView(b, work).view(atColumn: 0) as? SpacesRowCell).icon.image, "a letter tile")
  }

  /// The Space's color, the headings and the icons start on one line.
  func testAColumnHasOneLeftEdge() throws {
    open()
    let column = try self.column(work)
    let cell = try XCTUnwrap(rowView(a, work).view(atColumn: 0) as? SpacesRowCell)
    cell.layoutSubtreeIfNeeded()
    let icon = column.convert(cell.icon.bounds, from: cell.icon)
    XCTAssertEqual(column.swatchFrame.minX, icon.minX)
    let row = try XCTUnwrap(column.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? SpacesHeadingCell)
    row.layoutSubtreeIfNeeded()
    // A label's text starts 2 pt inside its frame.
    XCTAssertEqual(column.convert(row.field.bounds, from: row.field).minX + 2, icon.minX)
    XCTAssertEqual(column.titleField.frame.minX + 2, column.convert(cell.titleView.bounds, from: cell.titleView).minX)
  }

  /// The selected row has our rounded fill, not the system's square one.
  func testTheSelectionIsTheRowsOwnFill() throws {
    open()
    try column(work).select([a])
    XCTAssertEqual(try column(work).table.selectionHighlightStyle, .none)
    XCTAssertEqual(try rowView(a, work).displayedFill, SpacesTokens.selectedRow.resolve(section.board.archiveFlavor))
    XCTAssertNil(try rowView(b, work).displayedFill)
  }

  /// Rows without an icon in any window ask for the stored ones once, all in one read.
  func testStoredFaviconsAreReadOnce() async throws {
    let png = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 16, pixelsHigh: 16, bitsPerSample: 8,
                                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)?
      .representation(using: .png, properties: [:]))
    var reads: [Set<NodeID>] = []
    open()
    section.storedFavicons = { [a] ids in reads.append(ids); return ids.contains(a) ? [a: png] : [:] }
    for view in section.columns { view.refreshRows() }
    let cell = try XCTUnwrap(rowView(a, work).view(atColumn: 0) as? SpacesRowCell)
    let letter = cell.icon.image
    await section.settleFavicons()
    XCTAssertFalse(cell.icon.image === letter)
    for view in section.columns { view.refreshRows() }
    await section.settleFavicons()
    XCTAssertEqual(reads, [[pinned, a, b, c]])
  }

  func testManySpacesScrollSideways() throws {
    for index in 0..<4 { tab("T\(index)", .today(source.addSpace(title: "Space \(index)"))) }
    open()
    let clip = section.board.scrollView.contentView
    XCTAssertGreaterThan(section.board.columnsView.frame.width, clip.bounds.width)
    XCTAssertFalse(section.board.fade.isHidden)
    section.board.reveal(try XCTUnwrap(section.columns.last))
    XCTAssertGreaterThan(clip.bounds.minX, 0)
    XCTAssertTrue(section.board.fade.isHidden)
  }

  /// A sideways gesture over a column goes to the board, an upright one stays with the column.
  func testScrollingOverAColumn() throws {
    final class Recorder: NSScrollView {
      var events = 0
      override func scrollWheel(with event: NSEvent) { events += 1 }
    }
    open()
    let scrollView = try column(work).scrollView, board = Recorder()
    XCTAssertTrue(scrollView.board === section.board.scrollView)
    scrollView.board = board
    func wheel(x: Int32, y: Int32) throws -> NSEvent {
      let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: y,
                                        wheel2: x, wheel3: 0))
      return try XCTUnwrap(NSEvent(cgEvent: event))
    }
    scrollView.scrollWheel(with: try wheel(x: -4, y: -60))
    XCTAssertEqual(board.events, 0)
    scrollView.scrollWheel(with: try wheel(x: -60, y: -4))
    XCTAssertEqual(board.events, 1)
  }

  // MARK: Changes

  func testChangesAreShownOnceForTheColumnsTheyTouch() async throws {
    open()
    let reads = section.columnReads
    for index in 0..<20 { tab("New \(index)", .today(home)) }
    source.updateTab(c, url: nil, title: "Renamed")
    XCTAssertEqual(section.columnReads, reads, "collected")
    try await turns { try self.nodes(self.home).count == 21 }
    XCTAssertEqual(section.columnReads, reads + 1)
    XCTAssertEqual(try XCTUnwrap(rowView(c, home).view(atColumn: 0) as? SpacesRowCell).title, "Renamed")
  }

  func testNothingIsReadOffScreen() async throws {
    open()
    window.orderOut(nil)
    let reads = section.columnReads
    tab("New", .today(home))
    for _ in 0..<20 { await Task.yield() }
    XCTAssertEqual(section.columnReads, reads)
    window.orderFront(nil)
    section.board.onShown?()
    XCTAssertEqual(try nodes(home).count, 2)
  }

  func testSpacesComeGoAndMove() async throws {
    open()
    let kept = try column(home)
    source.removeSpace(empty)
    source.moveSpace(home, to: 0)
    let new = source.addSpace(title: "New")
    source.renameSpace(work, to: "Office")
    await turns { self.section.columns.count == 3 && self.section.columns[1].column.title == "Office" }
    XCTAssertEqual(section.columns.map(\.space), [home, work, new])
    XCTAssertTrue(section.columns[0] === kept)
  }

  func testTheSelectionStaysOnItsRowWhenRowsComeBefore() async throws {
    open()
    try column(work).select([b])
    source.addTab(url: URL(string: "https://n.example")!, title: "N", in: .today(work), at: 0)
    try await turns { try self.nodes(self.work).count == 4 }
    XCTAssertEqual(try column(work).selectedNodes, [b])
  }

  private func turns(_ done: @MainActor () throws -> Bool) async rethrows {
    for _ in 0..<200 where try !done() { await Task.yield() }
    XCTAssertTrue(try done())
  }

  // MARK: Search

  func testSearchFiltersEveryColumn() throws {
    open()
    section.setSearchText("c")
    XCTAssertEqual(try nodes(home), [c])
    XCTAssertEqual(try nodes(work), [])
    XCTAssertEqual(try column(work).well.field.stringValue, "No matches")
    XCTAssertEqual(try column(empty).well.field.stringValue, "No matches")
    XCTAssertTrue(section.clearSearchText())
    XCTAssertFalse(section.clearSearchText())
    XCTAssertEqual(try nodes(work), [pinned, a, b])
  }

  /// A folder the search holds open for what it found does not close; Left and Right go on to the next column.
  func testAFolderHeldOpenByTheSearchStaysOpen() throws {
    let folder = source.addFolder(title: "Trips", in: .today(work))
    let inside = tab("Cairo", .folder(folder))
    open()
    section.setSearchText("c")
    let work = try column(self.work), home = try column(self.home)
    XCTAssertEqual(work.column.nodes, [folder, inside])
    let row = try XCTUnwrap(work.row(of: folder))
    work.click(row: row)
    work.open(row: row)
    XCTAssertEqual(work.table.axProxyRows.performPress?(row), true)
    XCTAssertEqual(section.model.openFolders, [])
    window.makeFirstResponder(work.table)
    work.select([folder])
    try press(kVK_RightArrow, in: work.table)
    XCTAssertTrue(window.firstResponder === home.table)
    try press(kVK_LeftArrow, in: home.table)
    work.select([folder])
    try press(kVK_LeftArrow, in: work.table)
    XCTAssertEqual(section.model.openFolders, [])
    section.setSearchText("")
    XCTAssertEqual(work.column.nodes, [pinned, a, b, folder], "closed again, as before the search")
  }

  /// Left on a held folder in another one goes to that one first.
  func testLeftOnAHeldFolderGoesToTheFolderAroundIt() throws {
    let outer = source.addFolder(title: "Outer", in: .today(home))
    let inner = source.addFolder(title: "Inner", in: .folder(outer))
    let deep = tab("Zebra", .folder(inner))
    open()
    section.setSearchText("zebra")
    let column = try self.column(home)
    XCTAssertEqual(column.column.nodes, [outer, inner, deep])
    window.makeFirstResponder(column.table)
    column.select([inner])
    try press(kVK_LeftArrow, in: column.table)
    XCTAssertEqual(column.selectedNodes, [outer])
    XCTAssertEqual(column.column.nodes, [outer, inner, deep])
  }

  // MARK: Hover

  /// The pointer stands still while rows come or scroll under it.
  func testTheHoverIsOnTheRowUnderThePointer() async throws {
    for index in 0..<40 { tab("More \(index)", .today(home)) }
    open()
    let column = try self.column(home), table = column.table
    var pointer = NSPoint(x: 60, y: table.rect(ofRow: 1).midY)
    table.pointer = { pointer }
    table.hoverUnderPointer()
    XCTAssertEqual(table.hoveredRow, 1)
    XCTAssertTrue(try rowView(c, home).isHovered)
    source.addTab(url: URL(string: "https://n.example")!, title: "N", in: .today(home), at: 0)
    await turns { column.column.lines.count == 43 }
    XCTAssertFalse(try rowView(c, home).isHovered)
    let clip = column.scrollView.contentView
    pointer.y += 330                                 // ten rows down, with the rows
    clip.scroll(to: NSPoint(x: 0, y: 330))
    XCTAssertEqual(table.hoveredRow, 11)
    section.beginDrag(of: [a])
    pointer.y -= 330                                 // still in the window, so over another row
    clip.scroll(to: .zero)
    XCTAssertEqual(table.hoveredRow, 11, "a drag scrolls without it")
    section.endDrag()
    XCTAssertEqual(table.hoveredRow, 1)
    pointer = NSPoint(x: 60, y: -10)
    table.hoverUnderPointer()
    XCTAssertEqual(table.hoveredRow, -1)
  }

  // MARK: Dragging

  /// The strips of the column beside its rows count as the rows.
  func testADragBesideTheRowsLandsAsOnThem() throws {
    for index in 0..<40 { tab("More \(index)", .today(home)) }
    open()
    section.beginDrag(of: [a])
    let column = try self.column(home), clip = column.scrollView.contentView
    let y = try point(c, home, 0.9).y
    let middle = try XCTUnwrap(column.drop(at: NSPoint(x: 70, y: y)))
    XCTAssertEqual(middle.place, .at(.today(home), index: 1))
    for x in [2, column.bounds.width - 2] {
      XCTAssertEqual(column.drop(at: NSPoint(x: x, y: y)), middle)
      let before = clip.bounds.minY
      _ = column.drag(to: NSPoint(x: x, y: column.scrollView.frame.maxY - 6))
      section.scrollForDrag(seconds: 1.0 / 60)
      XCTAssertEqual(clip.bounds.minY, before + 8)
      clip.scroll(to: .zero)
    }
    section.endDrag()
  }

  /// Between two columns nothing lands, but the board goes on scrolling there.
  func testADragOverAGapScrollsTheBoard() throws {
    for index in 0..<4 { source.addSpace(title: "Space \(index)") }
    open()
    let columns = section.board.columnsView, clip = section.board.scrollView.contentView
    XCTAssertEqual(columns.registeredDraggedTypes, [.spacesBoardNode])
    section.beginDrag(of: [a])
    // Above the columns, near the trailing edge.
    let edge = section.board.convert(NSPoint(x: section.board.bounds.width - 4, y: 1), to: nil)
    XCTAssertEqual(columns.drag(at: edge), .move, "a column may come under the pointer")
    XCTAssertTrue(section.scrollForDrag(seconds: 1.0 / 60))
    XCTAssertEqual(clip.bounds.minX, 8)
    XCTAssertEqual(columns.drag(at: section.board.convert(NSPoint(x: 300, y: 1), to: nil)), [])
    XCTAssertFalse(section.scrollForDrag(seconds: 1.0 / 60))
    XCTAssertEqual(clip.bounds.minX, 8)
    section.endDrag()
  }

  /// The pointer rests at the edge and sends nothing more: the board scrolls on to its end, and the column that comes
  /// under the pointer takes the drop, also when AppKit still asks the one that was there before.
  func testTheColumnThatScrollsUnderTheDragTakesTheDrop() throws {
    for index in 0..<4 { source.addSpace(title: "Space \(index)") }
    open()
    section.beginDrag(of: [a])
    let point = section.board.convert(NSPoint(x: section.board.bounds.width - 18, y: 100), to: nil)
    let first = try XCTUnwrap(section.columns.first { $0.bounds.contains($0.convert(point, from: nil)) })
    let last = try XCTUnwrap(section.columns.last)
    XCTAssertEqual(first.drag(to: first.convert(point, from: nil)), .move)
    XCTAssertNotNil(first.drop)
    var frames = 0
    while frames < 1000, section.scrollForDrag(seconds: 1.0 / 60) { frames += 1 }
    XCTAssertLessThan(frames, 1000)
    let clip = section.board.scrollView.contentView.bounds
    XCTAssertEqual(clip.maxX, section.board.columnsView.frame.width)
    XCTAssertEqual(section.columns.filter { $0.drop != nil }, [last])
    XCTAssertEqual(announced.last, "Drop in Space 3")
    XCTAssertTrue(first.dropDragged(at: first.convert(point, from: nil)))
    XCTAssertEqual(source.children(of: .today(last.space)), [a])
  }

  func testTheDragsClockRunsOnlyAtAnEdge() throws {
    for index in 0..<4 { source.addSpace(title: "Space \(index)") }
    open()
    let clock = section.dragClock, columns = section.board.columnsView
    clock.drivesDisplayLink = true
    let edge = section.board.convert(NSPoint(x: section.board.bounds.width - 4, y: 1), to: nil)
    let middle = section.board.convert(NSPoint(x: 300, y: 1), to: nil)
    _ = columns.drag(at: edge)
    XCTAssertFalse(clock.isRunning, "no drag of the board")
    section.beginDrag(of: [a])
    _ = columns.drag(at: edge)
    XCTAssertTrue(clock.isRunning)
    _ = columns.drag(at: middle)
    XCTAssertFalse(clock.isRunning)
    _ = columns.drag(at: edge)
    try column(home).draggingExited(nil)
    XCTAssertTrue(clock.isRunning, "a view the drag left before")
    columns.draggingExited(nil)
    XCTAssertFalse(clock.isRunning)
    _ = columns.drag(at: edge)
    XCTAssertFalse(section.performDrop(at: edge), "nothing lands in a gap")
    XCTAssertFalse(clock.isRunning)
    _ = columns.drag(at: edge)
    section.endDrag()
    XCTAssertFalse(clock.isRunning)
  }

  func testADragShowsItsTargetAndLeavesNothingBehind() throws {
    open()
    section.beginDrag(of: [a])
    XCTAssertEqual(try rowView(a, work).alphaValue, 0.3, accuracy: 0.001)
    let target = try column(empty)
    XCTAssertEqual(target.drag(to: NSPoint(x: 70, y: 90)), .move)
    XCTAssertEqual(target.drag(to: NSPoint(x: 70, y: 94)), .move)
    XCTAssertEqual(target.well.field.stringValue, "Drop to move here")
    XCTAssertEqual(announced, ["Drop in Empty"], "told once")
    let other = try column(home)
    XCTAssertEqual(other.drag(to: try point(c, home, 0.9)), .move)
    XCTAssertNil(target.drop)
    XCTAssertEqual(target.well.field.stringValue, "No tabs")
    XCTAssertEqual(other.dropLines.map(\.isHidden), [false, true])
    XCTAssertEqual(announced, ["Drop in Empty", "Drop in Home"])
    section.endDrag()
    XCTAssertNil(other.drop)
    XCTAssertEqual(other.dropLines.map(\.isHidden), [true, true])
    XCTAssertEqual(try rowView(a, work).alphaValue, 1)
    XCTAssertEqual(try nodes(work), [pinned, a, b])
  }

  func testPinnedRowsSayThatTheyStayPinned() throws {
    open()
    section.beginDrag(of: [pinned])
    _ = try column(empty).drag(to: NSPoint(x: 70, y: 90))
    XCTAssertEqual(try column(empty).well.field.stringValue, "Drop to pin here")
    section.endDrag()
  }

  func testADropOnAnEmptySpace() throws {
    open()
    section.beginDrag(of: [pinned, a])
    XCTAssertTrue(try column(empty).dropDragged(at: NSPoint(x: 70, y: 90)))
    XCTAssertEqual(source.children(of: .pinned(empty)), [pinned])
    XCTAssertEqual(source.children(of: .today(empty)), [a])
    XCTAssertEqual(try nodes(empty), [pinned, a])
    XCTAssertEqual(try column(empty).selectedNodes, [pinned, a])
    XCTAssertEqual(section.toasts.current?.text, "Moved to Empty")
    XCTAssertEqual(section.toasts.current?.actionTitle, "Undo")
    XCTAssertEqual(section.dragged, [])
    section.toasts.performAction()
    XCTAssertEqual(try nodes(work), [pinned, a, b])
    XCTAssertEqual(try nodes(empty), [])
    XCTAssertNil(section.toasts.current)
  }

  func testADropBetweenRowsPinsAndUnpins() throws {
    open()
    section.beginDrag(of: [pinned])
    XCTAssertTrue(try column(home).dropDragged(at: point(c, home, 0.9)))
    XCTAssertEqual(source.children(of: .today(home)), [c, pinned])
    section.beginDrag(of: [pinned])
    let column = try self.column(home)
    // The upper half of "Today": the end of Pinned.
    XCTAssertTrue(column.dropDragged(at: column.convert(NSPoint(x: 60, y: 3), from: column.table)))
    XCTAssertEqual(source.children(of: .pinned(home)), [pinned])
  }

  func testAReorderInOneSpaceHasNoToast() throws {
    open()
    section.beginDrag(of: [b])
    XCTAssertTrue(try column(work).dropDragged(at: point(a, work, 0.1)))
    XCTAssertEqual(source.children(of: .today(work)), [b, a])
    XCTAssertNil(section.toasts.current)
    section.undo()
    XCTAssertEqual(source.children(of: .today(work)), [a, b])
  }

  func testARefusedMoveSaysSoAndMovesNothing() throws {
    open(FailingSpaceSidebar(source, refuses: .today(home)))
    section.move([a], toSpace: home)
    XCTAssertEqual(source.children(of: .today(work)), [a, b])
    XCTAssertEqual(section.toasts.current?.kind, .error)
    XCTAssertFalse(section.board.validateMenuItem(NSMenuItem(title: "", action: #selector(SpacesBoardView.undo(_:)),
                                                            keyEquivalent: "")))
  }

  /// The toast's Undo is for the move it names. A newer move without a toast takes it down.
  func testTheToastGoesWithItsMove() throws {
    open()
    section.move([a], toSpace: home)
    XCTAssertEqual(section.toasts.current?.text, "Moved to Home")
    section.beginDrag(of: [c])
    XCTAssertTrue(try column(home).dropDragged(at: point(a, home, 0.1)))
    XCTAssertEqual(source.children(of: .today(home)), [c, a])
    XCTAssertNil(section.toasts.current)
    section.undo()
    section.undo()
    XCTAssertEqual(source.children(of: .today(work)), [a, b], "Command-Z takes both back")
  }

  /// The rows of the toast's move are gone: its Undo leaves the older move alone.
  func testTheToastsUndoTakesNoOlderMoveBack() throws {
    open()
    section.move([a], toSpace: home)
    section.move([b], toSpace: empty)
    source.removeNode(b)
    section.toasts.performAction()
    XCTAssertEqual(source.children(of: .today(home)), [a, c])
    section.undo()
    XCTAssertEqual(source.children(of: .today(work)), [a])
  }

  func testARefusedUndoSaysSo() throws {
    let sidebar = FailingSpaceSidebar(source, refuses: .today(work))
    open(sidebar)
    section.move([c], toSpace: empty)
    section.move([a], toSpace: home)
    for _ in 0..<2 {
      section.undo()
      XCTAssertEqual(source.children(of: .today(home)), [a])
      XCTAssertEqual(source.children(of: .today(empty)), [c], "no older move instead")
      XCTAssertEqual(section.toasts.current?.kind, .error)
    }
    XCTAssertFalse(announced.contains("Undone"))
    sidebar.refuses = nil
    section.undo()
    XCTAssertEqual(source.children(of: .today(work)), [a, b], "tried again")
  }

  /// Rows of the board go nowhere else, and rows of a browser window's sidebar do not land on it.
  func testTheBoardTakesOnlyItsOwnRows() throws {
    open()
    XCTAssertEqual(try column(work).registeredDraggedTypes, [.spacesBoardNode])
    XCTAssertEqual(try column(work).table.registeredDraggedTypes, [])
    let writer = try column(work).tableView(column(work).table, pasteboardWriterForRow: 1)
    XCTAssertEqual((writer as? NSPasteboardItem)?.types, [.spacesBoardNode])
    XCTAssertNil(try column(work).tableView(column(work).table, pasteboardWriterForRow: 0), "a heading")
  }

  func testADragScrollsTheRowsNearTheEdge() throws {
    for index in 0..<40 { tab("More \(index)", .today(home)) }
    open()
    section.beginDrag(of: [a])
    let column = try self.column(home), clip = column.scrollView.contentView
    let low = NSPoint(x: 70, y: column.scrollView.frame.maxY - 6)
    _ = column.drag(to: low)
    for _ in 0..<2 { section.scrollForDrag(seconds: 1.0 / 60) }
    XCTAssertEqual(clip.bounds.minY, 16)
    _ = column.drag(to: NSPoint(x: 70, y: column.scrollView.frame.midY))
    XCTAssertFalse(section.scrollForDrag(seconds: 1.0 / 60))
    XCTAssertEqual(clip.bounds.minY, 16)
    section.endDrag()
  }

  func testTheLiftedRowIsLargerUnlessMotionIsReduced() throws {
    open()
    let reduceMotion = ArchiveMotion.reduceMotion
    defer { ArchiveMotion.reduceMotion = reduceMotion }
    ArchiveMotion.reduceMotion = { false }
    let lifted = try XCTUnwrap(column(work).dragImage(ofRow: 1)).size
    ArchiveMotion.reduceMotion = { true }
    let still = try XCTUnwrap(column(work).dragImage(ofRow: 1)).size
    XCTAssertEqual(lifted.width - still.width, try column(work).table.bounds.width * 0.03, accuracy: 0.01)
  }

  /// `overlayShadow` as the panels' layers draw it, at 1x and 2x: 36 below the row a drawn shadow of the layer's own
  /// number would be nearly gone.
  func testTheLiftedRowHasTheWholeOverlayShadow() throws {
    open()
    let reduceMotion = ArchiveMotion.reduceMotion
    defer { ArchiveMotion.reduceMotion = reduceMotion }
    ArchiveMotion.reduceMotion = { true }
    let image = try XCTUnwrap(column(work).dragImage(ofRow: 1))
    for scale in [1, 2] {
      let rep = try XCTUnwrap(NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(image.size.width) * scale, pixelsHigh: Int(image.size.height) * scale,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0))
      rep.size = image.size
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
      image.draw(in: NSRect(origin: .zero, size: image.size))
      NSGraphicsContext.restoreGraphicsState()
      let below = Int(image.size.height / 2 + SpacesMetrics.rowHeight / 2 + 36) * scale
      let alpha = try XCTUnwrap(rep.colorAt(x: rep.pixelsWide / 2, y: below)).alphaComponent
      let full = try ShellTokens.overlayShadow.color.resolve(column(work).archiveFlavor).alpha
      XCTAssertEqual(alpha / full, 0.21, accuracy: 0.05, "at \(scale)x")
      XCTAssertEqual(try XCTUnwrap(rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh - 1)).alphaComponent, 0,
                     accuracy: 0.02, "not cut at \(scale)x")
    }
  }

  func testWithReduceMotionAMovedRowFadesIn() throws {
    open(reduceMotion: true)
    section.move([a], toSpace: home)
    let fade = try XCTUnwrap(rowView(a, home).layer?.animation(forKey: "settle") as? CABasicAnimation)
    XCTAssertEqual(fade.keyPath, "opacity")
    XCTAssertEqual(fade.duration, 0.15)
    XCTAssertNil(try rowView(c, home).layer?.animation(forKey: "settle"))
  }

  // MARK: Undo

  func testUndoAndRedoFromTheEditMenu() throws {
    open()
    let board = section.board
    let undo = NSMenuItem(title: "Undo", action: #selector(SpacesBoardView.undo(_:)), keyEquivalent: "")
    let redo = NSMenuItem(title: "Redo", action: #selector(SpacesBoardView.redo(_:)), keyEquivalent: "")
    XCTAssertFalse(board.validateMenuItem(undo))
    section.move([a], toSpace: home)
    section.move([b], toSpace: empty)
    XCTAssertTrue(board.validateMenuItem(undo))
    XCTAssertFalse(board.validateMenuItem(redo))
    window.makeFirstResponder(try column(empty).table)
    XCTAssertEqual(window.firstResponder?.tryToPerform(#selector(SpacesBoardView.undo(_:)), with: nil), true,
                   "from a column's rows up to the board")
    XCTAssertEqual(source.children(of: .today(work)), [b])
    board.undo(nil)
    XCTAssertEqual(source.children(of: .today(work)), [a, b])
    XCTAssertFalse(board.validateMenuItem(undo))
    board.redo(nil)
    board.redo(nil)
    XCTAssertEqual(source.children(of: .today(home)), [a, c])
    XCTAssertEqual(source.children(of: .today(empty)), [b])
    XCTAssertFalse(board.validateMenuItem(redo))
  }

  /// The newest move has nothing left to take back: Undo goes on to the one before.
  func testUndoSkipsAMoveWhoseRowsAreGone() throws {
    open()
    section.move([a], toSpace: home)
    section.move([b], toSpace: empty)
    source.removeNode(b)
    section.undo()
    XCTAssertEqual(source.children(of: .today(work)), [a])
  }

  // MARK: Keyboard

  func testArrowsMoveInAndBetweenColumns() throws {
    open()
    let work = try column(self.work), home = try column(self.home)
    window.makeFirstResponder(work.table)
    work.table.moveKeyboard(to: 1)
    XCTAssertEqual(work.selectedNodes, [pinned])
    try press(kVK_DownArrow, in: work.table)
    XCTAssertEqual(work.selectedNodes, [a], "over the heading")
    XCTAssertTrue(try rowView(a, self.work).hasKeyboardRing)
    try press(kVK_RightArrow, in: work.table)
    XCTAssertEqual(home.selectedNodes, [c], "past the empty Space")
    XCTAssertEqual(work.selectedNodes, [])
    XCTAssertTrue(window.firstResponder === home.table)
    XCTAssertTrue(section.firstView === home.table)
    try press(kVK_RightArrow, in: home.table)
    XCTAssertTrue(window.firstResponder === home.table)
    try press(kVK_Return, in: home.table)
    XCTAssertEqual(shownTabs, [c])
    try press(kVK_LeftArrow, in: home.table)
    XCTAssertTrue(window.firstResponder === work.table)
  }

  func testArrowsOpenAndCloseFolders() throws {
    let folder = source.addFolder(title: "Trips", in: .today(home))
    let inside = tab("Lisbon", .folder(folder))
    open()
    let column = try self.column(home)
    window.makeFirstResponder(column.table)
    column.select([folder])
    try press(kVK_RightArrow, in: column.table)
    XCTAssertEqual(column.column.nodes, [c, folder, inside])
    XCTAssertEqual(column.selectedNodes, [folder])
    column.select([inside])
    try press(kVK_LeftArrow, in: column.table)
    XCTAssertEqual(column.selectedNodes, [folder])
    try press(kVK_LeftArrow, in: column.table)
    XCTAssertEqual(column.column.nodes, [c, folder])
    try press(kVK_Return, in: column.table)
    XCTAssertEqual(column.column.nodes, [c, folder, inside])
    XCTAssertEqual(shownTabs, [])
  }

  func testTheFocusGoesWithTheMovedRow() throws {
    open()
    window.makeFirstResponder(try column(home).table)
    try column(home).select([c])
    section.move([c], toSpace: empty)
    XCTAssertTrue(window.firstResponder === (try column(empty).table))
    XCTAssertEqual(try column(empty).selectedNodes, [c])
  }

  /// The rows with the focus are gone: the next column with rows has it, or nothing, never a hidden table.
  func testTheFocusLeavesAColumnThatBecomesEmpty() throws {
    open()
    window.makeFirstResponder(try column(home).table)
    source.removeNode(c)
    section.flush(animated: false)
    XCTAssertTrue(try column(home).scrollView.isHidden)
    XCTAssertTrue(window.firstResponder === (try column(work).table))
    for node in [pinned, a, b] { source.removeNode(node) }
    section.flush(animated: false)
    XCTAssertNil(section.firstView)
    XCTAssertTrue(window.firstResponder === window)
    let new = tab("New", .today(empty))
    section.flush(animated: false)
    XCTAssertTrue(window.firstResponder === (try column(empty).table))
    XCTAssertEqual(try nodes(empty), [new])
    // A Space goes with its column, and the focus to the one that is left with rows.
    source.addTab(url: URL(string: "https://z.example")!, title: "Z", in: .today(home))
    source.removeSpace(empty)
    section.flush(animated: false)
    XCTAssertTrue(window.firstResponder === (try column(home).table))
  }

  func testTheNearestColumnTakesTheFocusAndComesIntoSight() throws {
    let more = (0..<5).map { source.addSpace(title: "Space \($0)") }
    let near = tab("Near", .today(more[1])), last = tab("Last", .today(more[4]))
    open()
    let clip = section.board.scrollView.contentView
    section.board.reveal(try column(more[4]))
    window.makeFirstResponder(try column(more[4]).table)
    clip.scroll(to: .zero)
    source.removeNode(last)
    section.flush(animated: false)
    XCTAssertTrue(window.firstResponder === (try column(more[1]).table))
    XCTAssertEqual(try nodes(more[1]), [near])
    let frame = try column(more[1]).frame
    XCTAssertTrue(clip.bounds.minX <= frame.minX && frame.maxX <= clip.bounds.maxX)
  }

  /// The last row of a Space goes to a column far away: the board stays there, and does not go back to the columns near
  /// the old place. Undo brings the old place into sight.
  func testTheBoardStaysWithARowMovedFarAway() throws {
    let more = (0..<5).map { source.addSpace(title: "Space \($0)") }
    open()
    let clip = section.board.scrollView.contentView, last = try column(more[4])
    window.makeFirstResponder(try column(home).table)
    section.board.reveal(last)
    let end = clip.bounds.minX
    XCTAssertGreaterThan(end, try column(home).frame.minX)
    section.beginDrag(of: [c])
    XCTAssertTrue(last.dropDragged(at: NSPoint(x: 70, y: 90)))
    XCTAssertEqual(try nodes(home), [])
    XCTAssertEqual(clip.bounds.minX, end)
    XCTAssertTrue(window.firstResponder === last.table)
    XCTAssertEqual(last.selectedNodes, [c])
    section.undo()
    XCTAssertTrue(window.firstResponder === (try column(home).table))
    let frame = try column(home).frame
    XCTAssertTrue(clip.bounds.minX <= frame.minX && frame.maxX <= clip.bounds.maxX)
  }

  func testAMoveIntoAClosedFolderSelectsTheFolder() throws {
    let folder = source.addFolder(title: "Trips", in: .today(home))
    open()
    section.beginDrag(of: [a])
    XCTAssertTrue(try column(home).dropDragged(at: point(folder, home, 0.5)))
    XCTAssertEqual(source.children(of: .folder(folder)), [a])
    XCTAssertEqual(try column(home).selectedNodes, [folder])
  }

  func testAMoveIntoAFolderInAClosedOneSelectsTheOuterOne() throws {
    let outer = source.addFolder(title: "Outer", in: .today(home))
    let inner = source.addFolder(title: "Inner", in: .folder(outer))
    let deep = tab("Deep", .folder(inner))
    open()
    try column(home).select([deep])
    XCTAssertEqual(try column(home).selectedNodes, [outer])
  }

  func testReturnOnASplitShowsItsFirstTab() throws {
    let split = source.addSplit(in: .today(home))
    let left = tab("Left", .split(split))
    tab("Right", .split(split))
    open()
    section.open(split)
    XCTAssertEqual(shownTabs, [left])
  }

  // MARK: Menu and VoiceOver

  func testTheMenuMovesTheSelection() throws {
    open()
    try column(work).select([a, b])
    let row = try XCTUnwrap(column(work).row(of: b))
    let menu = try XCTUnwrap(column(work).menu(forRow: row))
    XCTAssertEqual(menu.items.map(\.title), ["Move to Space"])
    let spaces = try XCTUnwrap(menu.items[0].submenu)
    XCTAssertEqual(spaces.items.map(\.title), ["Empty", "Home"])
    spaces.performActionForItem(at: 1)
    XCTAssertEqual(source.children(of: .today(home)), [a, b, c])
    let single = try XCTUnwrap(column(home).menu(forRow: XCTUnwrap(column(home).row(of: c))))
    XCTAssertEqual(single.items.map(\.title), ["Show Tab", "", "Move to Space"], "a row outside the selection")
    XCTAssertNil(try column(home).menu(forRow: 0), "a heading")
  }

  func testASpaceWithAnotherProfileIsNoTarget() throws {
    source.addSpace(title: "Other", profile: "other", theme: ToastView.plainTheme(.light))
    open()
    XCTAssertEqual(section.moveTargets(from: work).map(\.title), ["Empty", "Home"])
    section.beginDrag(of: [a])
    let other = try XCTUnwrap(section.columns.last)
    XCTAssertEqual(other.drag(to: NSPoint(x: 70, y: 90)), [])
    XCTAssertFalse(other.dropDragged(at: NSPoint(x: 70, y: 90)))
    section.endDrag()
    section.move([a], toSpace: other.space)
    XCTAssertEqual(source.children(of: .today(work)), [a, b])
    XCTAssertEqual(section.toasts.current?.kind, .error)
  }

  func testVoiceOverReadsAndMovesRows() throws {
    open()
    let column = try self.column(work)
    let table = try XCTUnwrap(column.accessibilityChildren()?.first as? NSAccessibilityElement)
    let rows = try XCTUnwrap(table.accessibilityRows() as? [NSAccessibilityElement])
    let labels = (table.accessibilityChildren() as? [NSAccessibilityElement])?.compactMap { $0.accessibilityLabel() }
    XCTAssertEqual(labels, ["Pinned", "Pinned, pinned", "Today", "A", "B"])
    let rowA = try XCTUnwrap(rows.first { $0.accessibilityLabel() == "A" })
    XCTAssertEqual(rowA.accessibilityIdentifier(), AXID.LibrarySpaces.row)
    let actions = try XCTUnwrap(rowA.accessibilityCustomActions())
    XCTAssertEqual(actions.map(\.name), ["Move to Empty", "Move to Home"])
    XCTAssertTrue(actions[1].performForTesting())
    XCTAssertEqual(source.children(of: .today(home)), [a, c])
    XCTAssertEqual(try self.column(empty).accessibilityChildren()?.count, 0)
  }

  /// Two Spaces with one name: the later one is told apart by its position, and each action goes to its own Space.
  func testSpacesWithOneNameAreToldApart() throws {
    let second = source.addSpace(title: "Home"), third = source.addSpace(title: "Work")
    open()
    let proxies = try column(work).table.axProxyRows, row = try XCTUnwrap(column(work).row(of: a))
    let names = try XCTUnwrap(proxies.customActionNames?(row))
    XCTAssertEqual(names, ["Move to Empty", "Move to Home", "Move to Home, 4 of 5", "Move to Work, 5 of 5"])
    XCTAssertEqual(proxies.performCustomAction?(row, names[2]), true)
    XCTAssertEqual(source.parent(of: a), .today(second))
    let next = try XCTUnwrap(column(work).row(of: b))
    XCTAssertEqual(proxies.performCustomAction?(next, names[3]), true)
    XCTAssertEqual(source.parent(of: b), .today(third))
    let spaces = try XCTUnwrap(section.menu(for: [pinned], in: work)?.items.last?.submenu)
    XCTAssertEqual(spaces.items.map(\.title), ["Empty", "Home", "Home, 4 of 5", "Work, 5 of 5"])
    spaces.performActionForItem(at: 2)
    XCTAssertEqual(source.parent(of: pinned), .pinned(second))
  }

  func testVoiceOversMenuOpensInAViewClientsReach() throws {
    open()
    let column = try self.column(work)
    var shown: NSMenu?
    column.presentMenu = { menu, _ in shown = menu }
    let row = try XCTUnwrap(column.row(of: a))
    XCTAssertEqual(column.table.axProxyRows.performShowMenu?(row), true)
    XCTAssertEqual(shown?.items.first?.title, "Show Tab")
  }
}
