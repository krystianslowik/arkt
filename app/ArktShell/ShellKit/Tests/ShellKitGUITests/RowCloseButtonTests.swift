import AppKit
import Archive
import CoreBridge
import EngineAPI
import EngineAPITestSupport
import Motion
import SidebarModel
import XCTest
@testable import ShellUI

/// GS-043: the hover close (X) button on sidebar rows. Visibility follows the row's hover state; a click or the
/// VoiceOver action runs the same close as Cmd-W (BH-071 Today archives, BH-067 pinned closes and keeps the pin).
/// Events are delivered in-process (posted to the app queue or sent to the view); nothing goes through the OS.
@MainActor
final class RowCloseButtonTests: XCTestCase {
  private static let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

  /// One pinned tab, a pinned folder with one tab, Today tabs, then a two-pane split in Today.
  private struct World {
    var sidebar = SidebarModel.Sidebar()
    var space: UUID
    var pinned: UUID
    var folder: UUID
    var today: [UUID]
    var split: UUID
    var panes: [UUID]
  }

  @MainActor
  private final class Harness {
    let source: ModelSidebarSource
    let engine = InMemoryEngine()
    let controller: ShellWindowController
    var archived: [[UUID]] = []

    init(_ sidebar: SidebarModel.Sidebar) {
      let source = ModelSidebarSource(sidebar: sidebar, now: { RowCloseButtonTests.now })
      self.source = source
      controller = ShellWindowController(engine: engine, sidebar: source)
      controller.window?.setFrame(NSRect(x: 0, y: 0, width: 1200, height: 800), display: false)
      controller.window?.contentView?.layoutSubtreeIfNeeded()
      controller.onArchive = { [unowned self] ids in
        archived.append(ids)
        _ = source.archive(ids, reason: .manual, at: RowCloseButtonTests.now)
      }
    }

    var outlineController: SidebarOutlineController? { controller.sidebarController.currentPage?.outlineController }

    func rowView(_ id: UUID) throws -> SidebarRowView {
      let outline = try XCTUnwrap(controller.sidebarController.view.currentOutline)
      outline.layoutSubtreeIfNeeded()
      let row = try XCTUnwrap(outlineController?.row(for: id))
      XCTAssertGreaterThanOrEqual(row, 0)
      return try XCTUnwrap(outline.rowView(atRow: row, makeIfNecessary: true) as? SidebarRowView)
    }

    /// The row's accessibility element: the outline's proxy for it (#269).
    func proxy(_ id: UUID) throws -> AXProxyRow {
      let outline = try XCTUnwrap(controller.sidebarController.view.currentOutline)
      let row = try XCTUnwrap(outlineController?.row(for: id))
      return try XCTUnwrap(outline.axProxyRows.rowElement(forRow: row))
    }

    func cell(_ id: UUID) throws -> SidebarTabCellView {
      let outline = try XCTUnwrap(controller.sidebarController.view.currentOutline)
      outline.layoutSubtreeIfNeeded()
      let row = try XCTUnwrap(outlineController?.row(for: id))
      return try XCTUnwrap(outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? SidebarTabCellView)
    }

    /// Hovers the row, checks that a click at the X's center lands on the X (not on the row, which would activate
    /// it), then clicks it in-process.
    func clickClose(_ id: UUID) throws {
      try rowView(id).isHovered = true
      let button = try cell(id).closeButton
      XCTAssertFalse(button.isHidden, "the X is clickable while the row is hovered")
      let content = try XCTUnwrap(button.window?.contentView)
      let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
      let hit = content.hitTest(content.superview?.convert(center, from: nil) ?? center)
      XCTAssertTrue(hit === button, "a click on the X goes to the X")
      button.performClick(nil)
    }
  }

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  private static func url(_ path: String) -> URL { URL(string: "https://example.com/\(path)")! }

  private static func makeWorld() throws -> World {
    var sidebar = SidebarModel.Sidebar()
    let space = sidebar.addSpace(title: "Work")
    let pinned = try sidebar.addTab(url: url("p"), title: "Pinned", in: .pinned(space))
    let folder = try sidebar.addFolder(title: "Folder", in: .pinned(space))
    _ = try sidebar.addTab(url: url("pf"), title: "In folder", in: .folder(folder))
    let today = try (0..<3).map { try sidebar.addTab(url: url("t\($0)"), title: "T\($0)", in: .today(space)) }
    let split = try sidebar.addSplit(orientation: .horizontal, widthFactors: [0.5, 0.5], in: .today(space))
    let panes = try ["l", "r"].map { try sidebar.addTab(url: url($0), title: $0, in: .split(split)) }
    return World(sidebar: sidebar, space: space, pinned: pinned, folder: folder, today: today, split: split,
                 panes: panes)
  }

  // MARK: Visibility

  func testCloseButtonShowsOnlyWhileTheRowIsHovered() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let row = try harness.rowView(world.today[0])
    let cell = try harness.cell(world.today[0])
    XCTAssertFalse(cell.isCloseButtonShown)
    XCTAssertTrue(cell.closeButton.isHidden)
    let content = try XCTUnwrap(row.window?.contentView)
    let center = cell.closeButton.convert(NSPoint(x: cell.closeButton.bounds.midX,
                                                  y: cell.closeButton.bounds.midY), to: nil)
    XCTAssertFalse(content.hitTest(content.superview?.convert(center, from: nil) ?? center) === cell.closeButton,
                   "a hidden X takes no clicks")

    row.isHovered = true
    XCTAssertTrue(cell.isCloseButtonShown)
    XCTAssertFalse(cell.closeButton.isHidden)

    row.isHovered = false
    XCTAssertFalse(cell.isCloseButtonShown)
    harness.controller.close()
  }

  private func buttons(in cell: SidebarTabCellView) -> [HoverCloseButton] {
    cell.subviews.compactMap { $0 as? HoverCloseButton }
  }

  /// #838: a new window's rows make no X. VoiceOver closes such a row without one; the first hover makes it, with
  /// its place, label and action, and later hovers use the same one.
  func testARowMakesItsCloseButtonOnTheFirstHover() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    for id in [world.pinned, world.folder, world.split] + world.today {
      XCTAssertEqual(buttons(in: try harness.cell(id)), [])
    }
    let row = try harness.rowView(world.today[0])
    let cell = try harness.cell(world.today[0])

    row.isHovered = true
    let made = buttons(in: cell)
    XCTAssertEqual(made.count, 1)
    let button = try XCTUnwrap(made.first)
    XCTAssertFalse(button.isHidden)
    XCTAssertNotNil(button.image)
    XCTAssertEqual(button.toolTip, cell.closeAction?.tooltip)
    XCTAssertEqual(button.accessibilityLabel(), cell.closeAction?.tooltip)
    XCTAssertEqual(button.accessibilityIdentifier(), AXID.Sidebar.rowClose)
    XCTAssertEqual(button.frame.maxX, cell.bounds.width - SidebarMetrics.closeButtonTrailing, accuracy: 0.5)

    row.isHovered = false
    row.isHovered = true
    XCTAssertEqual(buttons(in: cell), [button])
    try harness.clickClose(world.today[0])
    XCTAssertEqual(harness.archived, [[world.today[0]]])

    XCTAssertEqual(buttons(in: try harness.cell(world.today[1])), [])
    let actions = try XCTUnwrap(harness.proxy(world.today[1]).accessibilityCustomActions())
    XCTAssertEqual(actions.map(\.name), ["Archive"])
    XCTAssertTrue(actions[0].performForTesting())
    XCTAssertEqual(harness.archived, [[world.today[0]], [world.today[1]]])
    harness.controller.close()
  }

  /// #838: a new cell that lands in a row already under the pointer makes and shows its X at once.
  func testANewCellInAHoveredRowShowsItsCloseButton() {
    let row = SidebarRowView(frame: NSRect(x: 0, y: 0, width: 200, height: 36))
    row.isHovered = true
    let cell = SidebarTabCellView(frame: row.bounds)
    cell.configure(title: "Tab", image: NSImage(), flavor: .dark, closeAction: .archiveTab)
    XCTAssertEqual(buttons(in: cell), [])
    row.addSubview(cell)
    XCTAssertEqual(buttons(in: cell).map(\.isHidden), [false])
  }

  /// The X sits at the trailing edge, and the title stops before it while it is shown; frames are set directly.
  func testCloseButtonSitsAtTheTrailingEdgeAndTheTitleMakesRoom() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let row = try harness.rowView(world.today[0])
    let cell = try harness.cell(world.today[0])
    let restingTitleWidth = cell.titleField.frame.width

    row.isHovered = true

    let button = cell.closeButton.frame
    XCTAssertEqual(button.width, SidebarMetrics.closeButtonSize)
    XCTAssertEqual(button.maxX, cell.bounds.width - SidebarMetrics.closeButtonTrailing, accuracy: 0.5)
    XCTAssertEqual(button.midY, cell.bounds.midY, accuracy: 1)
    XCTAssertLessThanOrEqual(cell.titleField.frame.maxX, button.minX)
    XCTAssertLessThan(cell.titleField.frame.width, restingTitleWidth)

    row.isHovered = false
    XCTAssertEqual(cell.titleField.frame.width, restingTitleWidth)
    harness.controller.close()
  }

  func testFolderRowsHaveNoCloseButton() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let row = try harness.rowView(world.folder)
    let cell = try harness.cell(world.folder)
    row.isHovered = true
    XCTAssertFalse(cell.isCloseButtonShown)
    XCTAssertTrue(cell.closeButton.isHidden)
    XCTAssertEqual(try harness.proxy(world.folder).accessibilityCustomActions() ?? [], [])
    harness.controller.close()
  }

  /// #601: a pinned row with no loaded page has nothing to close, so hovering it shows no X, the title keeps the
  /// full width, and VoiceOver offers no Close action.
  func testAPinnedRowWithNoLoadedPageHasNoCloseButton() throws {
    var world = try Self.makeWorld()
    let idle = try world.sidebar.addTab(url: Self.url("idle"), title: "Idle", in: .pinned(world.space))
    let harness = Harness(world.sidebar)          // the window opens the first pinned tab, not this one
    let row = try harness.rowView(idle)
    let cell = try harness.cell(idle)
    let restingTitleWidth = cell.titleField.frame.width

    row.isHovered = true
    cell.layoutSubtreeIfNeeded()

    XCTAssertNil(cell.closeAction)
    XCTAssertFalse(cell.isCloseButtonShown)
    XCTAssertTrue(cell.closeButton.isHidden)
    XCTAssertEqual(cell.titleField.frame.width, restingTitleWidth, "the title keeps the full width")
    XCTAssertEqual(try harness.proxy(idle).accessibilityCustomActions() ?? [], [])
    harness.controller.close()
  }

  /// #601: the X comes with the page. Activating the pinned tab under a hovered row shows its X; closing the page
  /// takes it away again.
  func testAPinnedRowShowsTheCloseButtonWhileItsPageIsLoaded() throws {
    var world = try Self.makeWorld()
    let idle = try world.sidebar.addTab(url: Self.url("idle"), title: "Idle", in: .pinned(world.space))
    let harness = Harness(world.sidebar)
    try harness.rowView(idle).isHovered = true
    XCTAssertFalse(try harness.cell(idle).isCloseButtonShown)

    harness.controller.activate(node: idle)

    let loaded = try harness.cell(idle)
    XCTAssertEqual(loaded.closeAction, .closeKeepPinned)
    XCTAssertTrue(loaded.isCloseButtonShown)
    XCTAssertFalse(loaded.closeButton.isHidden)
    XCTAssertEqual(try harness.proxy(idle).accessibilityCustomActions()?.map(\.name), ["Close"])

    try harness.clickClose(idle)

    let closed = try harness.cell(idle)
    XCTAssertNil(closed.closeAction)
    XCTAssertFalse(closed.isCloseButtonShown)
    XCTAssertTrue(closed.closeButton.isHidden)
    XCTAssertEqual(try harness.proxy(idle).accessibilityCustomActions() ?? [], [])
    harness.controller.close()
  }

  /// #601: a page loaded in the background (not current) still gets its X.
  func testABackgroundPinnedPageKeepsTheCloseButton() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    harness.controller.activate(node: world.pinned)
    harness.controller.activate(node: world.today[0])

    try harness.rowView(world.pinned).isHovered = true

    XCTAssertTrue(try harness.cell(world.pinned).isCloseButtonShown)
    harness.controller.close()
  }

  /// #601: a pinned split row shows its X only while one of its panes has a page; a pane row keeps its X either
  /// way, since taking a pane out of its split works without a page.
  func testAPinnedSplitRowHasNoCloseButtonUntilAPaneLoads() throws {
    var world = try Self.makeWorld()
    let split = try world.sidebar.addSplit(orientation: .horizontal, widthFactors: [0.5, 0.5],
                                           in: .pinned(world.space))
    let panes = try ["pl", "pr"].map { try world.sidebar.addTab(url: Self.url($0), title: $0, in: .split(split)) }
    let harness = Harness(world.sidebar)
    try harness.rowView(split).isHovered = true
    XCTAssertNil(try harness.cell(split).closeAction)
    XCTAssertFalse(try harness.cell(split).isCloseButtonShown)
    XCTAssertEqual(try harness.cell(panes[0]).closeAction, .removeFromSplit)

    harness.controller.activate(node: panes[1])

    XCTAssertEqual(try harness.cell(split).closeAction, .closeKeepPinned)
    XCTAssertTrue(try harness.cell(split).isCloseButtonShown)
    harness.controller.close()
  }

  /// A reused row or cell starts without the X.
  func testReuseHidesTheCloseButton() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let row = try harness.rowView(world.today[0])
    let cell = try harness.cell(world.today[0])
    row.isHovered = true
    XCTAssertTrue(cell.isCloseButtonShown)

    row.prepareForReuse()
    XCTAssertFalse(cell.isCloseButtonShown)

    row.isHovered = true
    cell.prepareForReuse()
    XCTAssertFalse(cell.isCloseButtonShown)
    XCTAssertTrue(cell.closeButton.isHidden)
    harness.controller.close()
  }

  /// A row reloaded under the pointer (title change) keeps its X: the new cell picks up the row's hover state.
  func testReloadedCellUnderTheHoveredRowShowsTheCloseButton() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let row = try harness.rowView(world.today[0])
    row.isHovered = true

    harness.source.updateTab(world.today[0], url: nil, title: "Renamed")

    let cell = try harness.cell(world.today[0])
    XCTAssertEqual(cell.titleField.stringValue, "Renamed")
    XCTAssertTrue(cell.isCloseButtonShown)
    harness.controller.close()
  }

  /// Rows scrolled or reused under a still pointer resync their hover state when tracking areas update.
  func testHoverResyncsFromThePointerLocation() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let row = try harness.rowView(world.today[0])
    let cell = try harness.cell(world.today[0])
    let inside = row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil)

    row.syncHover(pointerInWindow: inside)
    XCTAssertTrue(row.isHovered)
    XCTAssertTrue(cell.isCloseButtonShown)

    row.syncHover(pointerInWindow: NSPoint(x: inside.x, y: inside.y + 10 * SidebarMetrics.rowPitch))
    XCTAssertFalse(row.isHovered)
    XCTAssertFalse(cell.isCloseButtonShown)

    row.isHovered = true
    row.syncHover(pointerInWindow: nil)
    XCTAssertFalse(row.isHovered, "no pointer in the window means no hover")
    harness.controller.close()
  }

  // MARK: Hover resync

  /// The resync reads the pointer in any visible window, key or not (tracking areas are active always, so a
  /// background window shows hover too): the row under the pointer is hovered, the others are not.
  func testResyncHoversTheRowUnderThePointerInANonKeyWindow() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let outline = try XCTUnwrap(harness.controller.sidebarController.view.currentOutline)
    let window = try XCTUnwrap(outline.window)
    let row = try harness.rowView(world.today[0])
    let other = try harness.rowView(world.today[1])
    other.isHovered = true
    let pointer = HoverPointerStub(window: window)
    pointer.move(toCenterOf: row)
    outline.hoverPointerLookup = pointer.lookup
    XCTAssertFalse(window.isKeyWindow)

    outline.resyncHoverWithPointer()

    XCTAssertTrue(row.isHovered)
    XCTAssertTrue(try harness.cell(world.today[0]).isCloseButtonShown)
    XCTAssertFalse(other.isHovered, "a row the pointer left while it did not move drops its hover")
    XCTAssertFalse(try harness.cell(world.today[1]).isCloseButtonShown)
    harness.controller.close()
  }

  /// A child panel (the command bar) or any other window over the pointer: no row stays hovered under it.
  func testResyncClearsHoverWhenAnotherWindowCoversThePointer() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let outline = try XCTUnwrap(harness.controller.sidebarController.view.currentOutline)
    let window = try XCTUnwrap(outline.window)
    let row = try harness.rowView(world.today[0])
    row.isHovered = true
    let pointer = HoverPointerStub(window: window)
    pointer.move(toCenterOf: row)
    pointer.coveringWindowNumber = window.windowNumber + 1
    outline.hoverPointerLookup = pointer.lookup

    outline.resyncHoverWithPointer()

    XCTAssertFalse(row.isHovered)
    XCTAssertFalse(try harness.cell(world.today[0]).isCloseButtonShown)
    harness.controller.close()
  }

  /// A window that is not on screen keeps its hover state; nothing is read from the window server.
  func testResyncSkipsAWindowThatIsNotVisible() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let outline = try XCTUnwrap(harness.controller.sidebarController.view.currentOutline)
    let row = try harness.rowView(world.today[0])
    row.isHovered = true
    let pointer = HoverPointerStub(window: try XCTUnwrap(outline.window))
    pointer.isVisible = false
    outline.hoverPointerLookup = pointer.lookup

    outline.resyncHoverWithPointer()

    XCTAssertTrue(row.isHovered)
    XCTAssertEqual(pointer.windowServerQueries, 0)
    harness.controller.close()
  }

  /// Every row updates its tracking areas on a scroll; the outline coalesces them into one window-server query on
  /// the next main-queue turn.
  func testTrackingAreaUpdatesOfAllRowsQueryTheWindowServerOnce() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let outline = try XCTUnwrap(harness.controller.sidebarController.view.currentOutline)
    let row = try harness.rowView(world.today[2])
    let pointer = HoverPointerStub(window: try XCTUnwrap(outline.window))
    pointer.move(toCenterOf: row)
    outline.hoverPointerLookup = pointer.lookup
    outline.hoverResyncEnqueue = pointer.enqueue
    outline.hoverResyncEnqueueWhenStill = pointer.enqueueWhenStill
    var rows: [SidebarRowView] = []
    outline.enumerateAvailableRowViews { rowView, _ in
      if let rowView = rowView as? SidebarRowView { rows.append(rowView) }
    }
    XCTAssertGreaterThan(rows.count, 3)

    for rowView in rows { rowView.updateTrackingAreas() }
    XCTAssertEqual(pointer.windowServerQueries, 0, "coalesced to the next turn")
    XCTAssertEqual(pointer.pendingTurns.count, 1, "one resync for all rows")
    pointer.runNextTurn()

    XCTAssertEqual(pointer.windowServerQueries, 1)
    XCTAssertTrue(row.isHovered)
    XCTAssertEqual(rows.filter(\.isHovered).count, 1)
    harness.controller.close()
  }

  /// Rows moved under a still pointer (#1015): the outline asks for the resync in its own layout. No run-loop pass
  /// here, so AppKit's own tracking-area update, which macOS 27 leaves out while the pointer rests, cannot ask.
  func testARemovedRowResyncsTheHoverOfTheRowThatTakesItsPlace() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let outline = try XCTUnwrap(harness.controller.sidebarController.view.currentOutline)
    let row = try harness.rowView(world.today[0])
    let next = try harness.rowView(world.today[1])
    let pointer = HoverPointerStub(window: try XCTUnwrap(outline.window))
    pointer.move(toCenterOf: row)
    outline.hoverPointerLookup = pointer.lookup
    outline.hoverResyncEnqueue = pointer.enqueue
    outline.hoverResyncEnqueueWhenStill = pointer.enqueueWhenStill
    outline.resyncHoverWithPointer()
    XCTAssertTrue(row.isHovered)
    XCTAssertFalse(next.isHovered)

    harness.source.mutate { $0.remove(world.today[0]) }
    outline.layoutSubtreeIfNeeded()
    XCTAssertEqual(pointer.pendingTurns.count, 1, "one resync for all the rows that moved")
    pointer.runNextTurn()

    XCTAssertTrue(try harness.rowView(world.today[1]).isHovered, "moved under the pointer")
    XCTAssertTrue(try harness.cell(world.today[1]).isCloseButtonShown)
    harness.controller.close()
  }

  /// The first Favorites push the whole page down under a still pointer (#1015).
  func testRowsPushedDownByTheFavoritesResyncTheirHover() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let outline = try XCTUnwrap(harness.controller.sidebarController.view.currentOutline)
    let row = try harness.rowView(world.today[1])
    let pointer = HoverPointerStub(window: try XCTUnwrap(outline.window))
    pointer.move(toCenterOf: row)
    outline.hoverPointerLookup = pointer.lookup
    outline.hoverResyncEnqueue = pointer.enqueue
    outline.hoverResyncEnqueueWhenStill = pointer.enqueueWhenStill
    outline.resyncHoverWithPointer()
    XCTAssertTrue(row.isHovered)
    let before = row.convert(row.bounds, to: nil)

    harness.source.mutate { sidebar in
      for index in 0..<3 {
        _ = try? sidebar.addTab(url: URL(string: "https://example.com/fav\(index)")!, title: "Fav \(index)",
                                in: .favorites(profile: "default"))
      }
    }
    harness.controller.window?.contentView?.layoutSubtreeIfNeeded()
    XCTAssertNotEqual(row.convert(row.bounds, to: nil), before, "the page moved")
    pointer.becomeStill()
    XCTAssertEqual(pointer.pendingTurns.count, 1)
    pointer.runNextTurn()
    XCTAssertFalse(row.isHovered, "moved out from under the pointer")
    harness.controller.close()
  }

  /// A scroll too short to bring in a row still moves the rows under a still pointer (#1015). A read can take most of
  /// a frame, so no step reads the pointer, even when AppKit updates the rows' tracking areas: one read at the end.
  func testAScrollResyncsTheHoverOnceItEnds() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    harness.source.mutate { sidebar in
      for index in 0..<60 {
        _ = try? sidebar.addTab(url: URL(string: "https://example.com/long\(index)")!, title: "Long \(index)",
                                in: .today(world.space))
      }
    }
    let outline = try XCTUnwrap(harness.controller.sidebarController.view.currentOutline)
    let scrollView = try XCTUnwrap(outline.enclosingScrollView)
    harness.controller.window?.contentView?.layoutSubtreeIfNeeded()
    let row = try harness.rowView(world.today[0])
    let pointer = HoverPointerStub(window: try XCTUnwrap(outline.window))
    // One point above the row's lower edge as drawn, so a 3 pt scroll takes the row away from the pointer.
    pointer.pointInWindow = row.convert(NSPoint(x: row.bounds.midX, y: row.isFlipped ? row.bounds.minY + 1
                                                                                       : row.bounds.maxY - 1), to: nil)
    outline.hoverPointerLookup = pointer.lookup
    outline.hoverResyncEnqueue = pointer.enqueue
    outline.hoverResyncEnqueueWhenStill = pointer.enqueueWhenStill
    outline.resyncHoverWithPointer()
    XCTAssertTrue(row.isHovered)
    let before = pointer.windowServerQueries

    let clip = scrollView.contentView
    for _ in 0..<3 {
      clip.scroll(to: NSPoint(x: 0, y: clip.bounds.minY - 1))
      scrollView.reflectScrolledClipView(clip)
      scrollView.layoutSubtreeIfNeeded()
      row.updateTrackingAreas()
      XCTAssertEqual(pointer.pendingTurns.count, 0, "no read during the scroll")
    }
    pointer.becomeStill()
    XCTAssertEqual(pointer.pendingTurns.count, 1)
    pointer.runNextTurn()

    XCTAssertFalse(row.isHovered, "scrolled away from the pointer")
    XCTAssertEqual(pointer.windowServerQueries, before + 1)
    harness.controller.close()
  }

  // MARK: Fade

  /// Hover out during the fade-in: the fade-out starts from the opacity on screen (no jump to full opacity first),
  /// and the replaced fade-in's completion does not hide the X early (no pop). The on-screen opacity and both
  /// completions are stepped by hand, so a stalled main actor cannot move the fade off the value under test.
  func testFadeOutInterruptingAFadeInStartsFromTheCurrentOpacity() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let row = try harness.rowView(world.today[0])
    let button = try harness.cell(world.today[0]).closeButton
    button.reducesMotion = { false }
    button.fadeDuration = 1
    let onScreen: CGFloat = 0.4
    var completions: [@MainActor () -> Void] = []
    button.fadeFinisher = { completions.append($0) }

    row.isHovered = true
    button.presentedOpacity = onScreen
    row.isHovered = false

    let fade = try XCTUnwrap(button.layer?.animation(forKey: "opacity") as? CABasicAnimation)
    let from = (fade.fromValue as? NSNumber)?.doubleValue ?? -1
    XCTAssertEqual(from, Double(onScreen), accuracy: 0.001, "starts from the opacity on screen, not from 1")
    XCTAssertEqual(fade.duration, Double(onScreen), accuracy: 0.001, "the remaining distance at the same speed")
    XCTAssertFalse(button.isHidden, "still fading out")
    XCTAssertEqual(completions.count, 2)

    completions[0]()
    XCTAssertFalse(button.isHidden, "the replaced fade-in's completion does not hide the X")
    completions[1]()
    XCTAssertTrue(button.isHidden, "the fade-out hides the X when it ends")
    harness.controller.close()
  }

  /// Both ways on the shell's ease-out. Core Animation's own default is linear.
  func testTheFadeEasesOut() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    defer { harness.controller.close() }
    let row = try harness.rowView(world.today[0])
    let button = try harness.cell(world.today[0]).closeButton
    button.reducesMotion = { false }
    button.fadeFinisher = { _ in }
    for (hovered, onScreen) in [(true, 0.0), (false, 1.0)] {
      button.presentedOpacity = CGFloat(onScreen)
      row.isHovered = hovered
      let fade = try XCTUnwrap(button.layer?.animation(forKey: "opacity") as? CABasicAnimation, "hovered \(hovered)")
      XCTAssertEqual(fade.timingFunction?.points, MotionCurve.strongEaseOut.timingFunction.points, "hovered \(hovered)")
    }
  }

  /// Reduce Motion: the X appears and hides at once, without a fade.
  func testReduceMotionShowsAndHidesTheCloseButtonWithoutAFade() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let row = try harness.rowView(world.today[0])
    let button = try harness.cell(world.today[0]).closeButton
    button.reducesMotion = { true }

    row.isHovered = true
    XCTAssertEqual(button.alphaValue, 1)
    XCTAssertFalse(button.isHidden)
    XCTAssertNil(button.layer?.animation(forKey: "opacity"))

    row.isHovered = false
    XCTAssertEqual(button.alphaValue, 0)
    XCTAssertTrue(button.isHidden)
    XCTAssertNil(button.layer?.animation(forKey: "opacity"))
    harness.controller.close()
  }

  // MARK: Tooltips

  /// GS-043 [S]: "Archive this tab" on Today, "Close and Keep Pinned" on pinned; a pane's X removes it from its split
  /// (BH-121 [S]).
  func testTooltipsPerKind() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    XCTAssertEqual(try harness.cell(world.today[0]).closeButton.toolTip, "Archive this tab")
    XCTAssertEqual(try harness.cell(world.pinned).closeButton.toolTip, "Close and Keep Pinned")
    XCTAssertEqual(try harness.cell(world.split).closeButton.toolTip, "Archive this split")
    XCTAssertEqual(try harness.cell(world.panes[0]).closeButton.toolTip, "Remove Tab from Split View")
    XCTAssertEqual(try harness.cell(world.today[0]).closeButton.accessibilityLabel(), "Archive this tab")
    harness.controller.close()
  }

  // MARK: Click

  /// BH-071: the X on a Today tab that is not current archives it; the current tab stays and the row is never
  /// activated by the click.
  func testClosingANonCurrentTodayTabArchivesItAndKeepsTheCurrentTab() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    harness.controller.activate(node: world.today[0])
    let current = try XCTUnwrap(harness.controller.currentTab)

    try harness.clickClose(world.today[2])

    XCTAssertEqual(harness.archived, [[world.today[2]]])
    XCTAssertNil(harness.source.node(world.today[2]))
    XCTAssertEqual(harness.controller.currentTab, current)
    XCTAssertEqual(harness.controller.sidebarController.current, world.today[0])
    harness.controller.close()
  }

  /// Same as Cmd-W on the current Today tab: archived, the next sibling below becomes current.
  func testClosingTheCurrentTodayTabActivatesTheNextSibling() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    harness.controller.activate(node: world.today[1])

    try harness.clickClose(world.today[1])

    XCTAssertEqual(harness.archived, [[world.today[1]]])
    XCTAssertEqual(harness.controller.sidebarController.current, world.today[2])
    XCTAssertEqual(harness.controller.visibleNodes, [world.today[2]])
    harness.controller.close()
  }

  /// BH-067: the X on the current pinned tab closes its page and keeps the pin; nothing is archived.
  func testClosingThePinnedTabClosesItsPageAndKeepsThePin() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    harness.controller.activate(node: world.pinned)
    let tab = try XCTUnwrap(harness.controller.currentTab)

    try harness.clickClose(world.pinned)

    XCTAssertEqual(harness.archived, [])
    XCTAssertFalse(harness.engine.tabIDs.contains(tab))
    XCTAssertNotNil(harness.source.node(world.pinned))
    XCTAssertNil(harness.controller.currentTab)
    harness.controller.close()
  }

  /// A pinned tab whose page is loaded in the background closes that page; the current tab is untouched.
  func testClosingABackgroundPinnedTabClosesOnlyItsPage() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    harness.controller.activate(node: world.pinned)
    let pinnedTab = try XCTUnwrap(harness.controller.currentTab)
    harness.controller.activate(node: world.today[0])
    let current = try XCTUnwrap(harness.controller.currentTab)

    try harness.clickClose(world.pinned)

    XCTAssertEqual(harness.archived, [])
    XCTAssertFalse(harness.engine.tabIDs.contains(pinnedTab))
    XCTAssertEqual(harness.controller.currentTab, current)
    XCTAssertNotNil(harness.source.node(world.pinned))
    harness.controller.close()
  }

  /// The X on a Today split row archives the whole split; its current pane hands over to the next sibling.
  func testClosingATodaySplitRowArchivesTheWholeSplit() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    harness.controller.activate(node: world.panes[1])

    try harness.clickClose(world.split)

    XCTAssertEqual(harness.archived, [[world.split]])
    XCTAssertNil(harness.source.node(world.split))
    XCTAssertEqual(harness.controller.sidebarController.current, world.today[2], "nearest sibling above")
    harness.controller.close()
  }

  /// BH-121 (maintainer decision on #56): the X on a pane removes it from its split as its own tab, right after the
  /// split, and archives nothing; a split left with one pane becomes that tab.
  func testTheXOnAPaneRemovesItFromTheSplit() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    harness.controller.activate(node: world.today[0])

    try harness.clickClose(world.panes[0])

    XCTAssertEqual(harness.archived, [])
    XCTAssertNil(harness.source.node(world.split), "the split held one pane and collapsed")
    XCTAssertEqual(harness.source.children(of: .today(world.space)), world.today + [world.panes[1], world.panes[0]])
    XCTAssertEqual(harness.controller.sidebarController.current, world.today[0])
    harness.controller.close()
  }

  // MARK: Accessibility

  /// VoiceOver: each closable row carries one custom action named for what it does, running the same close.
  func testRowsCarryACloseOrArchiveAccessibilityAction() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    harness.controller.activate(node: world.today[0])
    let pinnedActions = try XCTUnwrap(harness.proxy(world.pinned).accessibilityCustomActions())
    XCTAssertEqual(pinnedActions.map(\.name), ["Close"])
    let todayActions = try XCTUnwrap(harness.proxy(world.today[1]).accessibilityCustomActions())
    XCTAssertEqual(todayActions.map(\.name), ["Archive"])

    XCTAssertTrue(todayActions[0].performForTesting())

    XCTAssertEqual(harness.archived, [[world.today[1]]])
    XCTAssertEqual(harness.controller.sidebarController.current, world.today[0])
    harness.controller.close()
  }
}
