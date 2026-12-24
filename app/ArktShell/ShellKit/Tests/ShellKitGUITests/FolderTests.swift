import AppKit
import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@_spi(Smoke) @testable import ShellUI

/// Folders (#109): the spring that opens and closes a folder (interruptible, with a Reduce Motion variant), rows
/// peeking out of a closed folder (BH-092, BH-105), Collapse All / Expand All Folders (BH-097), each window's own
/// open folders (BH-098), New Folder inside a folder (BH-094) and from the Tabs menu (KB-040), and rename commit on
/// focus loss (BH-096).
@MainActor
final class FolderTests: XCTestCase {
  private static let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

  /// Work: Pinned `[folder [f0, f1, inner [g0]], p0]`, Today `[t0, t1]`.
  private struct World {
    var sidebar = SidebarModel.Sidebar()
    var work: UUID
    var folder: UUID
    var inner: UUID
    var folderTabs: [UUID]
    var innerTab: UUID
    var pinnedTab: UUID
    var today: [UUID]
  }

  @MainActor
  private final class Harness {
    let source: ModelSidebarSource
    let engine = InMemoryEngine()
    let controller: ShellWindowController
    /// The folder springs' clock; tests move it by hand.
    var clock: CFTimeInterval = 1000

    init(_ sidebar: SidebarModel.Sidebar, source shared: ModelSidebarSource? = nil) {
      let source = shared ?? ModelSidebarSource(sidebar: sidebar, now: { FolderTests.now })
      self.source = source
      controller = ShellWindowController(engine: engine, sidebar: source)
      controller.window?.setFrame(NSRect(x: 0, y: 0, width: 1200, height: 900), display: false)
      controller.window?.contentView?.layoutSubtreeIfNeeded()
      controller.onArchive = { ids in _ = source.archive(ids, reason: .manual, at: FolderTests.now) }
    }

    func outline() throws -> SidebarOutlineController {
      try XCTUnwrap(controller.sidebarController.currentPage?.outlineController)
    }

    /// Shows the window and puts the folder springs on this harness's clock, frames driven by `advance`.
    func show(current: UUID) throws {
      controller.showWindow(nil)
      controller.activate(node: current)
      let motion = try outline().folderMotion
      motion.now = { [unowned self] in self.clock }
      motion.drivesFramesItself = false
      motion.reduceMotion = { false }
      controller.window?.contentView?.layoutSubtreeIfNeeded()
    }

    func advance(by seconds: CFTimeInterval) throws {
      clock += seconds
      try outline().folderMotion.presentFrame()
    }

    func row(_ node: UUID) throws -> Int { try outline().row(for: node) }

    /// Every node the outline has a row for, from the top.
    func shownNodes() throws -> [UUID] {
      let outline = try outline()
      return (0..<outline.outlineView.numberOfRows).compactMap(outline.nodeID(atRow:))
    }

    func click(_ node: UUID) throws {
      let row = try row(node)
      XCTAssertGreaterThanOrEqual(row, 0, "no row for the node")
      try outline().handleClick(row: row, modifiers: [])
    }

    func style(_ node: UUID) throws -> FolderMotionLayout.RowStyle {
      try outline().rowStyle(for: node)
    }

    /// The realized row view's layer, as Core Animation draws it.
    func rowLayer(_ node: UUID) throws -> CALayer {
      let view = try outline().outlineView
      return try XCTUnwrap(view.rowView(atRow: try row(node), makeIfNecessary: false)?.layer)
    }

    func children(_ location: SidebarLocation) -> [UUID] { source.children(of: location) }
  }

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  private static func url(_ path: String) -> URL { URL(string: "https://example.com/\(path)")! }

  private static func makeWorld() throws -> World {
    var sidebar = SidebarModel.Sidebar()
    let work = sidebar.addSpace(title: "Work")
    let folder = try sidebar.addFolder(title: "Folder", in: .pinned(work))
    let folderTabs = try (0..<2).map { try sidebar.addTab(url: url("f\($0)"), title: "F\($0)", in: .folder(folder)) }
    let inner = try sidebar.addFolder(title: "Inner", in: .folder(folder))
    let innerTab = try sidebar.addTab(url: url("g0"), title: "G0", in: .folder(inner))
    let pinnedTab = try sidebar.addTab(url: url("p0"), title: "P0", in: .pinned(work))
    let today = try (0..<2).map { try sidebar.addTab(url: url("t\($0)"), title: "T\($0)", in: .today(work)) }
    return World(sidebar: sidebar, work: work, folder: folder, inner: inner, folderTabs: folderTabs,
                 innerTab: innerTab, pinnedTab: pinnedTab, today: today)
  }

  // MARK: Open and close spring

  /// A click closes the folder at once (its glyph and state), the rows slide under it and fade on a spring, and they
  /// leave the outline only when the spring settles.
  func testAClickClosesOnASpringAndTheRowsLeaveWhenItSettles() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    defer { harness.controller.close() }
    try harness.show(current: world.today[0])

    try harness.click(world.folder)
    let outline = try harness.outline()
    XCTAssertFalse(outline.isFolderOpen(world.folder))
    XCTAssertGreaterThanOrEqual(try harness.row(world.folderTabs[1]), 0, "the rows stay while the spring runs")
    XCTAssertEqual(try harness.style(world.folderTabs[1]), .rest, "the first frame is the open layout")

    try harness.advance(by: 0.06)
    let child = try harness.style(world.folderTabs[1])
    let below = try harness.style(world.pinnedTab)
    XCTAssertTrue((0.01..<0.99).contains(child.alpha), "the child fades: \(child.alpha)")
    XCTAssertLessThan(below.offsetY, 0, "the row below rises")
    XCTAssertEqual(below.alpha, 1)
    let outlineController = try harness.outline()
    XCTAssertEqual(outlineController.rowStyle(atRow: outlineController.dividerRow).offsetY, below.offsetY,
                   "the Pinned / Today divider moves with the rows around it")
    XCTAssertEqual(try harness.rowLayer(world.pinnedTab).transform.m42, below.offsetY,
                   "the frame reaches the row view as a layer transform, not a frame change")
    XCTAssertEqual(CGFloat(try harness.rowLayer(world.folderTabs[1]).opacity), child.alpha, accuracy: 0.001)
    // Whatever way the layers are flipped, the row below draws closer to the folder row by the offset.
    let folderLayer = try harness.rowLayer(world.folder)
    let belowLayer = try harness.rowLayer(world.pinnedTab)
    let common = try XCTUnwrap(harness.controller.window?.contentView?.layer)
    func drawnGap() -> CGFloat {
      abs(belowLayer.convert(CGPoint(x: belowLayer.bounds.midX, y: belowLayer.bounds.midY), to: common).y
          - folderLayer.convert(CGPoint(x: folderLayer.bounds.midX, y: folderLayer.bounds.midY), to: common).y)
    }
    let layoutGap = try harness.outline().outlineView.rect(ofRow: try harness.row(world.pinnedTab)).midY
      - (try harness.outline().outlineView.rect(ofRow: try harness.row(world.folder)).midY)
    XCTAssertEqual(drawnGap(), layoutGap + below.offsetY, accuracy: 0.5, "the row below draws closer to the folder")

    try harness.advance(by: 2)
    XCTAssertEqual(try harness.row(world.folderTabs[0]), -1, "settled: the children left the outline")
    XCTAssertEqual(try harness.row(world.pinnedTab), try harness.row(world.folder) + 1)
    XCTAssertEqual(try harness.style(world.pinnedTab), .rest)
    XCTAssertEqual(try harness.rowLayer(world.pinnedTab).transform.m42, 0)
    XCTAssertFalse(outline.folderMotion.isRunning)
  }

  /// A second click mid-close reverses from where the rows are: no jump, no row removed, and the open settles.
  func testAClickMidCloseReversesFromWhereTheRowsAre() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    defer { harness.controller.close() }
    try harness.show(current: world.today[0])
    let rowsBefore = try harness.outline().outlineView.numberOfRows

    try harness.click(world.folder)
    try harness.advance(by: 0.06)
    let mid = try harness.style(world.pinnedTab)
    try harness.click(world.folder)
    XCTAssertTrue(try harness.outline().isFolderOpen(world.folder))
    try harness.outline().folderMotion.presentFrame()
    XCTAssertEqual(try harness.style(world.pinnedTab).offsetY, mid.offsetY, accuracy: 0.001,
                   "the reversal starts from the presented offset")
    try harness.advance(by: 0.02)
    XCTAssertLessThan(try harness.style(world.pinnedTab).offsetY, mid.offsetY,
                      "the rows still move up for a moment: the spring carries its velocity into the reversal")

    try harness.advance(by: 2)
    XCTAssertEqual(try harness.outline().outlineView.numberOfRows, rowsBefore, "no row left and none came twice")
    XCTAssertEqual(try harness.style(world.pinnedTab), .rest)
  }

  /// An open reverses a close the same way: the rows come back with the spring and stay.
  func testOpeningInsertsTheRowsAndSpringsThemOutFromUnderTheFolder() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    defer { harness.controller.close() }
    try harness.show(current: world.today[0])
    try harness.outline().toggleFolder(world.folder, animated: false)
    XCTAssertEqual(try harness.row(world.folderTabs[0]), -1)

    try harness.click(world.folder)
    XCTAssertGreaterThanOrEqual(try harness.row(world.folderTabs[0]), 0, "the rows are inserted at once")
    let start = try harness.style(world.folderTabs[1])
    XCTAssertEqual(start.alpha, 0, "they start hidden under the folder row")
    XCTAssertLessThan(try harness.style(world.pinnedTab).offsetY, 0, "the row below starts where it was")
    try harness.advance(by: 2)
    XCTAssertEqual(try harness.style(world.folderTabs[1]), .rest)
    XCTAssertEqual(try harness.style(world.pinnedTab), .rest)
  }

  /// A click mid-open reverses the same way: the rows close from where they are, keep their velocity, and leave
  /// once, when the close settles (#109 review).
  func testAClickMidOpenReversesFromWhereTheRowsAre() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    defer { harness.controller.close() }
    try harness.show(current: world.today[0])
    try harness.outline().toggleFolder(world.folder, animated: false)
    let closedRows = try harness.outline().outlineView.numberOfRows

    try harness.click(world.folder)
    try harness.advance(by: 0.06)
    let mid = try harness.style(world.pinnedTab)
    XCTAssertLessThan(mid.offsetY, 0, "mid-open: the row below is still on its way down")
    let rowsMidOpen = try harness.outline().outlineView.numberOfRows
    try harness.click(world.folder)
    XCTAssertFalse(try harness.outline().isFolderOpen(world.folder))
    XCTAssertEqual(try harness.outline().outlineView.numberOfRows, rowsMidOpen, "the rows stay while it closes")
    try harness.outline().folderMotion.presentFrame()
    XCTAssertEqual(try harness.style(world.pinnedTab).offsetY, mid.offsetY, accuracy: 0.001,
                   "the reversal starts from the presented offset")
    try harness.advance(by: 0.02)
    XCTAssertGreaterThan(try harness.style(world.pinnedTab).offsetY, mid.offsetY,
                         "the rows still move down for a moment: the spring carries its velocity into the reversal")

    try harness.advance(by: 2)
    XCTAssertEqual(try harness.outline().outlineView.numberOfRows, closedRows, "no row left behind and none twice")
    XCTAssertEqual(try harness.row(world.folderTabs[0]), -1)
    XCTAssertEqual(try harness.style(world.pinnedTab), .rest)
    XCTAssertFalse(try harness.outline().folderMotion.isRunning)
  }

  /// Reduce Motion: no movement. A close applies at once; an open shows the rows in place and fades them in.
  func testReduceMotionAppliesAtOnceAndFadesNewRowsIn() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    defer { harness.controller.close() }
    try harness.show(current: world.today[0])
    try harness.outline().folderMotion.reduceMotion = { true }

    try harness.click(world.folder)
    XCTAssertEqual(try harness.row(world.folderTabs[0]), -1, "closed at once")
    XCTAssertFalse(try harness.outline().folderMotion.isRunning)

    try harness.click(world.folder)
    XCTAssertGreaterThanOrEqual(try harness.row(world.folderTabs[0]), 0)
    XCTAssertEqual(try harness.style(world.pinnedTab), .rest, "nothing moves")
    let key = SidebarOutlineController.folderFadeKey
    let fade = try XCTUnwrap(try harness.rowLayer(world.folderTabs[0]).animation(forKey: key) as? CABasicAnimation)
    XCTAssertEqual(fade.keyPath, "opacity")
    XCTAssertEqual(fade.fromValue as? Float, 0)
    XCTAssertNil(try harness.rowLayer(world.pinnedTab).animation(forKey: key),
                 "rows that were there already do not fade")
  }

  /// Return on a focused folder toggles it with no motion: keyboard actions never animate.
  func testKeyboardReturnTogglesWithoutMotion() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    defer { harness.controller.close() }
    try harness.show(current: world.today[0])
    let outline = try harness.outline()
    outline.focusKeyboard(on: try harness.row(world.folder))
    outline.outlineView.onKeyboardReturn?(try harness.row(world.folder))
    XCTAssertFalse(outline.isFolderOpen(world.folder))
    XCTAssertEqual(try harness.row(world.folderTabs[0]), -1)
    XCTAssertFalse(outline.folderMotion.isRunning)
  }

  // MARK: Review fixes

  /// A keyboard toggle mid-spring applies at once and stops the spring.
  func testAKeyboardToggleMidSpringStopsIt() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    defer { harness.controller.close() }
    try harness.show(current: world.today[0])
    try harness.click(world.folder)
    try harness.advance(by: 0.06)
    let outline = try harness.outline()
    outline.toggleFolder(world.folder, animated: false)
    XCTAssertTrue(outline.isFolderOpen(world.folder))
    XCTAssertFalse(outline.folderMotion.isRunning)
    XCTAssertEqual(try harness.style(world.pinnedTab), .rest)
    XCTAssertEqual(try harness.style(world.folderTabs[0]), .rest)
    try harness.advance(by: 2)
    XCTAssertGreaterThanOrEqual(try harness.row(world.folderTabs[0]), 0, "the rows stay")
  }

  /// Archiving a folder mid-close leaves no row offset behind.
  func testRemovingAFolderMidSpringRestsTheRowsBelow() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    defer { harness.controller.close() }
    try harness.show(current: world.today[0])
    try harness.click(world.folder)
    try harness.advance(by: 0.06)
    XCTAssertLessThan(try harness.style(world.pinnedTab).offsetY, 0)
    _ = harness.source.archive([world.folder], reason: .manual, at: Self.now)
    XCTAssertFalse(try harness.outline().folderMotion.isRunning)
    XCTAssertEqual(try harness.style(world.pinnedTab), .rest)
    XCTAssertEqual(try harness.rowLayer(world.pinnedTab).transform.m42, 0)
  }

  /// A folder that moves from Today to Pinned while it closes finishes the close at its new place, and a tab that comes
  /// into it afterwards peeks (#1149).
  func testAFolderMovedWhileItClosesFinishesAtItsNewPlace() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    defer { harness.controller.close() }
    let source = harness.source
    let folder = try source.addFolder(title: "Moved", in: .today(world.work), at: 0)
    let tabs = try (0..<2).map {
      try source.addTab(url: Self.url("m\($0)"), title: "M\($0)", in: .folder(folder), at: nil)
    }
    try harness.show(current: world.today[0])
    let outline = try harness.outline()
    let row = try harness.row(folder)
    XCTAssertEqual(try tabs.map(harness.row), [row + 1, row + 2], "fixture: open in Today")

    try harness.click(folder)
    try harness.advance(by: 0.06)
    try source.moveNode(folder, to: .pinned(world.work), at: 0)
    XCTAssertFalse(outline.isFolderOpen(folder))
    XCTAssertEqual(try harness.shownNodes().prefix(4), [folder] + tabs + [world.folder], "still closing, once")
    XCTAssertEqual(try harness.shownNodes().filter { $0 == folder }.count, 1)

    try harness.advance(by: 2)
    XCTAssertEqual(try tabs.map(harness.row), [-1, -1], "the rows leave when the spring settles")
    let shown = try harness.shownNodes()
    XCTAssertEqual(shown.prefix(2), [folder, world.folder])
    for node in shown { XCTAssertEqual(try harness.style(node), .rest) }

    try source.moveNode(world.today[1], to: .folder(folder), at: 0)
    XCTAssertEqual(try harness.row(world.today[1]), try harness.row(folder) + 1, "it peeks")
  }

  // MARK: Peeking rows (BH-092, BH-105)

  /// A tab moved into a folder nested in a closed folder shows with the path to it.
  func testATabMovedIntoANestedFolderOfAClosedFolderPeeksWithItsPath() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    defer { harness.controller.close() }
    try harness.show(current: world.today[0])
    try harness.outline().toggleFolder(world.folder, animated: false)
    try harness.source.moveNode(world.today[1], to: .folder(world.inner), at: 0)
    XCTAssertEqual(try harness.row(world.inner), try harness.row(world.folder) + 1)
    XCTAssertEqual(try harness.row(world.today[1]), try harness.row(world.folder) + 2)
    XCTAssertEqual(try harness.row(world.innerTab), -1)

    try harness.source.moveNode(world.today[1], to: .today(world.work), at: 0)
    XCTAssertEqual(try harness.row(world.inner), -1, "the path goes with the last peeking row")
  }

  /// A folder moved into a closed folder does not peek itself; the current tab inside it does.
  func testAFolderMovedIntoAClosedFolderShowsOnlyTheCurrentTab() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    defer { harness.controller.close() }
    let moved = try harness.source.addFolder(title: "Moved", in: .today(world.work), at: nil)
    let current = try harness.source.addTab(url: Self.url("m0"), title: "M0", in: .folder(moved), at: nil)
    let other = try harness.source.addTab(url: Self.url("m1"), title: "M1", in: .folder(moved), at: nil)
    try harness.show(current: current)
    try harness.outline().toggleFolder(world.folder, animated: false)

    try harness.source.moveNode(moved, to: .folder(world.folder), at: 0)
    XCTAssertEqual(try harness.row(moved), try harness.row(world.folder) + 1)
    XCTAssertEqual(try harness.row(current), try harness.row(world.folder) + 2)
    XCTAssertEqual(try harness.row(other), -1)
  }

  /// Opening a folder takes its peeking rows back; closing it again leaves only the current tab out.
  func testOpeningAFolderEndsItsMovedInPeek() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    defer { harness.controller.close() }
    try harness.show(current: world.today[0])
    let outline = try harness.outline()
    outline.toggleFolder(world.folder, animated: false)
    try harness.source.moveNode(world.today[1], to: .folder(world.folder), at: 0)
    XCTAssertGreaterThanOrEqual(try harness.row(world.today[1]), 0)
    outline.toggleFolder(world.folder, animated: false)
    outline.toggleFolder(world.folder, animated: false)
    XCTAssertEqual(try harness.row(world.today[1]), -1)
  }


  /// Switching to a tab inside a closed folder shows that tab alone under the folder, which stays closed; switching
  /// to another tab puts it back.
  func testATabActivatedInAClosedFolderPeeksOut() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    defer { harness.controller.close() }
    try harness.show(current: world.today[0])
    let outline = try harness.outline()
    outline.toggleFolder(world.folder, animated: false)

    harness.controller.activate(node: world.innerTab)
    XCTAssertFalse(outline.isFolderOpen(world.folder), "the folder stays closed")
    XCTAssertEqual(try harness.row(world.inner), try harness.row(world.folder) + 1, "the path to the tab shows")
    XCTAssertEqual(try harness.row(world.innerTab), try harness.row(world.folder) + 2)
    XCTAssertEqual(try harness.row(world.folderTabs[0]), -1, "its siblings stay hidden")
    XCTAssertEqual(try harness.row(world.pinnedTab), try harness.row(world.folder) + 3)

    harness.controller.activate(node: world.today[1])
    XCTAssertEqual(try harness.row(world.innerTab), -1, "the peek ends when another tab is current")
    XCTAssertEqual(try harness.row(world.pinnedTab), try harness.row(world.folder) + 1)
  }

  /// BH-092, BH-091 (the model side; the drag itself is #104): a tab moved into a closed folder peeks out under it
  /// and the folder stays closed.
  func testATabMovedIntoAClosedFolderPeeksAndTheFolderStaysClosed() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    defer { harness.controller.close() }
    try harness.show(current: world.today[0])
    let outline = try harness.outline()
    outline.toggleFolder(world.folder, animated: false)

    try harness.source.moveNode(world.today[1], to: .folder(world.folder), at: 0)
    XCTAssertFalse(outline.isFolderOpen(world.folder))
    XCTAssertEqual(try harness.row(world.today[1]), try harness.row(world.folder) + 1)
    XCTAssertEqual(try harness.row(world.folderTabs[0]), -1)
  }

  /// A closed folder moved between Today and Pinned lists the tabs moved into it afterwards as before the move, in
  /// the folder inside it too (#1149).
  func testTabsMovedIntoAClosedFolderPeekAfterItMovedToPinned() throws {
    try checkPeeksAfterMove(from: { .today($0) }, to: { .pinned($0) })
  }

  func testTabsMovedIntoAClosedFolderPeekAfterItMovedToToday() throws {
    try checkPeeksAfterMove(from: { .pinned($0) }, to: { .today($0) })
  }

  private func checkPeeksAfterMove(
    from start: (UUID) -> SidebarLocation, to end: (UUID) -> SidebarLocation, line: UInt = #line
  ) throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    defer { harness.controller.close() }
    let source = harness.source
    let added = try (0..<4).map {
      try source.addTab(url: Self.url("a\($0)"), title: "A\($0)", in: .today(world.work), at: nil)
    }
    if source.parent(of: world.folder) != start(world.work) {
      try source.moveNode(world.folder, to: start(world.work), at: 0)
    }
    // The outline is made here, with the folder in its first section.
    try harness.show(current: world.today[0])
    let outline = try harness.outline()
    outline.toggleFolder(world.folder, animated: false)
    let watched = [world.folder, world.inner, world.innerTab] + world.folderTabs + added
    func shown() throws -> [UUID] { try harness.shownNodes().filter(watched.contains) }

    try source.moveNode(world.folder, to: end(world.work), at: 0)
    try source.moveNode(added[0], to: .folder(world.folder), at: 0)
    try source.moveNode(added[1], to: .folder(world.inner), at: 0)
    try source.moveNode(added[2], to: .folder(world.folder), at: 0)
    try source.moveNode(added[3], to: .folder(world.inner), at: 0)
    XCTAssertFalse(outline.isFolderOpen(world.folder), "the folder stays closed", line: line)
    let inFolder = [world.folder, added[2], added[0], world.inner, added[3], added[1]]
    XCTAssertEqual(try shown(), inFolder, "every tab peeks, with its path", line: line)

    outline.toggleFolder(world.folder, animated: false)
    XCTAssertEqual(
      try shown(),
      [world.folder, added[2], added[0]] + world.folderTabs + [world.inner, added[3], added[1], world.innerTab],
      "an open folder lists all its rows", line: line)
  }

  /// An open folder or a split moved to any other place lists the tabs that come into it afterwards, as a new window
  /// does (#1149).
  func testAMovedFolderOrSplitListsWhatComesIntoItAfterwards() throws {
    for isSplit in [false, true] {
      for start in 0..<4 {
        for end in 0..<4 where end != start {
          var world = try Self.makeWorld()
          let places: [SidebarModel.Location] = [
            .pinned(world.work), .today(world.work), .folder(world.folder), .folder(world.inner),
          ]
          let moved: UUID
          if isSplit {
            moved = try world.sidebar.addSplit(orientation: .horizontal, widthFactors: [0.5, 0.5], in: places[start])
            for name in ["s0", "s1"] {
              try world.sidebar.addTab(url: Self.url(name), title: name, in: .split(moved))
            }
          } else {
            moved = try world.sidebar.addFolder(title: "Moved", in: places[start])
            try world.sidebar.addTab(url: Self.url("m0"), title: "M0", in: .folder(moved))
          }
          let harness = Harness(world.sidebar)
          defer { harness.controller.close() }
          try harness.show(current: world.today[0])

          let destinations: [SidebarLocation] = [
            .pinned(world.work), .today(world.work), .folder(world.folder), .folder(world.inner),
          ]
          try harness.source.moveNode(moved, to: destinations[end], at: 0)
          if isSplit {
            _ = try harness.source.addToSplit(
              .existing(world.today[1]), target: moved, at: 0, orientation: .horizontal)
          } else {
            try harness.source.moveNode(world.today[1], to: .folder(moved), at: 0)
          }

          let fresh = Harness(world.sidebar, source: harness.source)
          defer { fresh.controller.close() }
          try fresh.show(current: world.today[0])
          let label = "\(isSplit ? "split" : "folder") from place \(start) to \(end)"
          XCTAssertEqual(try harness.row(world.today[1]), try harness.row(moved) + 1, label)
          XCTAssertEqual(try harness.shownNodes(), try fresh.shownNodes(), label)
        }
      }
    }
  }

  private enum Selected: CaseIterable { case tabInFolder, split, tab }

  /// A window with one more folder with a tab, split or tab at `start`, and its tab or split selected.
  private func select(_ kind: Selected, at start: (World) -> SidebarModel.Location) throws
    -> (world: World, harness: Harness, moved: UUID, selected: UUID) {
    var world = try Self.makeWorld()
    let moved: UUID, selected: UUID
    switch kind {
    case .tabInFolder:
      moved = try world.sidebar.addFolder(title: "Moved", in: start(world))
      selected = try world.sidebar.addTab(url: Self.url("m0"), title: "M0", in: .folder(moved))
    case .split:
      moved = try world.sidebar.addSplit(orientation: .horizontal, widthFactors: [0.5, 0.5], in: start(world))
      for name in ["s0", "s1"] { try world.sidebar.addTab(url: Self.url(name), title: name, in: .split(moved)) }
      selected = moved
    case .tab:
      moved = try world.sidebar.addTab(url: Self.url("m0"), title: "M0", in: start(world))
      selected = moved
    }
    let harness = Harness(world.sidebar)
    try harness.show(current: world.today[0])
    let outline = try harness.outline()
    outline.handleClick(row: try harness.row(selected), modifiers: .command)
    XCTAssertEqual(Set(outline.selection.nodes), [world.today[0], selected], "fixture: \(kind)")
    return (world, harness, moved, selected)
  }

  /// A selected tab in a folder stays selected and drawn so when the folder moves to any place that shows it (#1150).
  func testTheSelectionFollowsAMoveToAnyPlaceThatShowsTheRow() throws {
    let places: [(World) -> SidebarModel.Location] = [
      { .pinned($0.work) }, { .today($0.work) }, { .folder($0.folder) }, { .folder($0.inner) },
    ]
    let destinations: [(World) -> SidebarLocation] = [
      { .pinned($0.work) }, { .today($0.work) }, { .folder($0.folder) }, { .folder($0.inner) },
    ]
    for kind in [Selected.tabInFolder] {
      for start in 0..<4 {
        for end in 0..<4 where end != start {
          let (world, harness, moved, selected) = try select(kind, at: places[start])
          defer { harness.controller.close() }
          try harness.source.moveNode(moved, to: destinations[end](world), at: 0)
          let outline = try harness.outline()
          let label = "\(kind) from place \(start) to \(end)"
          XCTAssertGreaterThanOrEqual(try harness.row(selected), 0, "fixture: \(label)")
          XCTAssertEqual(Set(outline.selection.nodes), [world.today[0], selected], label)
          let row = outline.outlineView.rowView(atRow: try harness.row(selected), makeIfNecessary: true)
          XCTAssertEqual((row as? SidebarRowView)?.state, .contentVisible, label)
        }
      }
    }
  }

  /// A selected tab or split that is itself moved out of Pinned leaves the selection.
  func testARowMovedOutOfPinnedLeavesTheSelection() throws {
    for kind in [Selected.split, .tab] {
      let (world, harness, moved, selected) = try select(kind, at: { .pinned($0.work) })
      defer { harness.controller.close() }
      try harness.source.moveNode(moved, to: .today(world.work), at: 0)
      XCTAssertGreaterThanOrEqual(try harness.row(selected), 0, "fixture: \(kind)")
      XCTAssertEqual(try harness.outline().selection.nodes, [world.today[0]], "\(kind)")
    }
  }

  /// The selection ends for a row that is hidden or gone after the change: its folder went into a closed folder, into
  /// the collapsed Pinned section or to another Space, or was archived (#1149, #1150).
  func testTheSelectionEndsWhenTheRowIsHiddenOrGone() throws {
    let starts: [(World) -> SidebarModel.Location] = [{ .pinned($0.work) }, { .today($0.work) }, { .folder($0.inner) }]
    for (number, start) in starts.enumerated() {
      for ending in ["closed folder", "collapsed Pinned", "other Space", "archived"] {
        if ending == "collapsed Pinned", number != 1 { continue }      // the row is hidden before the move
        let (world, harness, moved, selected) = try select(.tabInFolder, at: start)
        defer { harness.controller.close() }
        let outline = try harness.outline(), source = harness.source
        switch ending {
        case "closed folder":
          let closed = try source.addFolder(title: "Closed", in: .today(world.work), at: nil)
          outline.toggleFolder(closed, animated: false)
          try source.moveNode(moved, to: .folder(closed), at: 0)
        case "collapsed Pinned":
          outline.isPinnedCollapsed = true
          try source.moveNode(moved, to: .pinned(world.work), at: 0)
        case "other Space":
          let other = try source.addSpace(title: "Other")
          try source.moveNode(moved, to: .today(other), at: 0)
        default:
          _ = source.archive([moved], reason: .manual, at: Self.now)
        }
        let label = "\(ending) from place \(number)"
        XCTAssertEqual(try harness.row(selected), -1, "fixture: \(label)")
        XCTAssertEqual(outline.selection.nodes, [world.today[0]], label)
      }
    }
  }

  /// The Clear control goes off when the last Today row, a folder, moves to Pinned (#1149).
  func testClearIsOffAfterTheLastTodayFolderMovedToPinned() throws {
    var world = try Self.makeWorld()
    for tab in world.today { try world.sidebar.move(tab, to: .pinned(world.work), at: 0) }
    let harness = Harness(world.sidebar)
    defer { harness.controller.close() }
    let moved = try harness.source.addFolder(title: "Moved", in: .today(world.work), at: nil)
    try harness.show(current: world.today[0])
    let outline = try harness.outline()
    func isClearEnabled() throws -> Bool {
      let row = outline.outlineView.view(atColumn: 0, row: outline.dividerRow, makeIfNecessary: true)
      return try XCTUnwrap(row as? SidebarDividerView).isClearEnabled
    }
    XCTAssertTrue(try isClearEnabled(), "fixture")
    try harness.source.moveNode(moved, to: .pinned(world.work), at: 0)
    XCTAssertFalse(try isClearEnabled())
  }

  /// Closing the folder of the current tab keeps the current tab in view under it [I].
  func testClosingTheFolderOfTheCurrentTabLeavesItPeeking() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    defer { harness.controller.close() }
    try harness.show(current: world.folderTabs[1])

    try harness.click(world.folder)
    try harness.advance(by: 0.06)
    XCTAssertEqual(try harness.style(world.folderTabs[1]).alpha, 1, "the current row does not fade")
    try harness.advance(by: 2)
    XCTAssertEqual(try harness.row(world.folderTabs[1]), try harness.row(world.folder) + 1)
    XCTAssertEqual(try harness.row(world.folderTabs[0]), -1)
    XCTAssertEqual(try harness.style(world.folderTabs[1]), .rest)
  }

  // MARK: Collapse All / Expand All (BH-097)

  func testCollapseAllAndExpandAllFoldersFromTheTabsMenu() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    defer { harness.controller.close() }
    try harness.show(current: world.today[0])
    let outline = try harness.outline()
    let items = TabsMenu.items()
    let collapse = try XCTUnwrap(items.first { $0.action == #selector(ShellWindowController.collapseAllFolders(_:)) })
    let expand = try XCTUnwrap(items.first { $0.action == #selector(ShellWindowController.expandAllFolders(_:)) })
    XCTAssertEqual(collapse.title, "Collapse All Folders")
    XCTAssertEqual(expand.title, "Expand All Folders")
    XCTAssertTrue(harness.controller.validateMenuItem(collapse))

    harness.controller.collapseAllFolders(nil)
    XCTAssertFalse(outline.isFolderOpen(world.folder))
    XCTAssertFalse(outline.isFolderOpen(world.inner), "nested folders close too")
    try harness.advance(by: 0.06)
    XCTAssertLessThan(try harness.style(world.pinnedTab).offsetY, 0, "Collapse All moves on the same spring")
    try harness.advance(by: 2)
    XCTAssertEqual(try harness.row(world.pinnedTab), try harness.row(world.folder) + 1)

    harness.controller.expandAllFolders(nil)
    XCTAssertTrue(outline.isFolderOpen(world.folder))
    XCTAssertTrue(outline.isFolderOpen(world.inner))
    try harness.advance(by: 2)
    XCTAssertEqual(try harness.row(world.innerTab), try harness.row(world.inner) + 1, "nested rows are back")
    XCTAssertEqual(try harness.style(world.innerTab), .rest)
  }

  func testTheFolderItemsAreDisabledInASpaceWithoutFolders() throws {
    var sidebar = SidebarModel.Sidebar()
    let work = sidebar.addSpace(title: "Work")
    let tab = try sidebar.addTab(url: Self.url("t"), title: "T", in: .today(work))
    let harness = Harness(sidebar)
    defer { harness.controller.close() }
    harness.controller.activate(node: tab)
    let collapse = NSMenuItem(title: "", action: #selector(ShellWindowController.collapseAllFolders(_:)),
                              keyEquivalent: "")
    XCTAssertFalse(harness.controller.validateMenuItem(collapse))
  }

  // MARK: Per window (BH-098)

  /// Two windows on one sidebar: closing a folder in one leaves it open in the other.
  func testEachWindowKeepsItsOwnOpenFolders() throws {
    let world = try Self.makeWorld()
    let first = Harness(world.sidebar)
    let second = Harness(world.sidebar, source: first.source)
    defer {
      first.controller.close()
      second.controller.close()
    }
    try first.outline().toggleFolder(world.folder, animated: false)
    XCTAssertFalse(try first.outline().isFolderOpen(world.folder))
    XCTAssertTrue(try second.outline().isFolderOpen(world.folder))
    XCTAssertGreaterThanOrEqual(try second.row(world.folderTabs[0]), 0)

    second.controller.collapseAllFolders(nil)
    try second.outline().folderMotion.settleNow()
    first.controller.expandAllFolders(nil)
    try first.outline().folderMotion.settleNow()
    XCTAssertTrue(try first.outline().isFolderOpen(world.inner))
    XCTAssertFalse(try second.outline().isFolderOpen(world.inner))
  }

  // MARK: New Folder (BH-094, KB-040)

  /// Shift-selected tabs inside a folder form a folder nested at their place in it (BH-094).
  func testNewFolderOnTabsInsideAFolderNestsIt() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    defer { harness.controller.close() }
    harness.controller.activate(node: world.folderTabs[0])
    try harness.outline().handleClick(row: try harness.row(world.folderTabs[1]), modifiers: .shift)
    XCTAssertEqual(try harness.outline().selectedNodes, world.folderTabs)

    harness.controller.perform(.newFolder(world.folderTabs))

    let children = harness.children(.folder(world.folder))
    XCTAssertEqual(children.count, 2, "the new folder and Inner")
    let made = try XCTUnwrap(children.first)
    XCTAssertEqual(children.last, world.inner)
    XCTAssertEqual(harness.children(.folder(made)), world.folderTabs)
    XCTAssertEqual(harness.children(.pinned(world.work)), [world.folder, world.pinnedTab], "nothing left the folder")
    XCTAssertEqual(try harness.outline().renamingNode, made)
  }

  /// Tabs from different places still go to a new pinned folder, as #105 shipped.
  func testNewFolderOnTabsFromSeveralPlacesPinsIt() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    defer { harness.controller.close() }
    harness.controller.perform(.newFolder([world.folderTabs[0], world.today[0]]))
    let pinned = harness.children(.pinned(world.work))
    XCTAssertEqual(pinned.count, 3)
    let made = try XCTUnwrap(pinned.first { !([world.folder, world.pinnedTab]).contains($0) })
    XCTAssertEqual(harness.children(.folder(made)), [world.folderTabs[0], world.today[0]])
  }

  /// New Folder in the Tabs menu (KB-040, unbound until RT-04): the selection when there is one, else an
  /// empty pinned folder, open for naming.
  func testNewFolderFromTheTabsMenu() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    defer { harness.controller.close() }
    let item = try XCTUnwrap(TabsMenu.items().first { $0.action == #selector(ShellWindowController.newFolder(_:)) })
    XCTAssertEqual(item.title, "New Folder")
    XCTAssertEqual(item.keyEquivalent, "", "unbound: Cmd-Shift-N stays New Incognito Window (CF-02)")
    harness.controller.activate(node: world.today[0])

    harness.controller.newFolder(nil)

    let pinned = harness.children(.pinned(world.work))
    XCTAssertEqual(pinned.count, 3)
    let made = try XCTUnwrap(pinned.last)
    XCTAssertTrue(harness.children(.folder(made)).isEmpty)
    XCTAssertEqual(try harness.outline().renamingNode, made)
  }

  // MARK: Folder Preview (BH-093, GS-019)

  /// Shows the window with the folder closed and hovers its row the way the pointer does (the row view's hover).
  private func hoverClosedFolder(_ harness: Harness, _ world: World) throws -> FolderPreviewController {
    try harness.show(current: world.today[0])
    try harness.outline().toggleFolder(world.folder, animated: false)
    let rowView = try XCTUnwrap(try harness.outline().outlineView.rowView(
      atRow: try harness.row(world.folder), makeIfNecessary: false) as? SidebarRowView)
    rowView.isHovered = true
    return harness.controller.sidebarController.folderPreview
  }

  func testHoveringAClosedFolderShowsItsPreviewWithTheSearchFieldFocused() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    defer { harness.controller.close() }
    let preview = try hoverClosedFolder(harness, world)
    XCTAssertNil(preview.shownFolder, "the preview waits for the hover delay")

    preview.firePendingTimer()

    XCTAssertEqual(preview.shownFolder, world.folder)
    XCTAssertEqual(preview.view.rowViews.prefix(preview.view.rowCount).map(\.titleField.stringValue),
                   ["F0", "F1", "G0"], "every tab of the folder, nested ones included")
    XCTAssertEqual(preview.view.highlightedRow, 0)
    let window = try XCTUnwrap(harness.controller.window)
    XCTAssertTrue((window.firstResponder as? NSTextView)?.delegate === preview.view.searchField,
                  "typing goes to the search field")
    XCTAssertTrue(preview.view.isDescendant(of: try XCTUnwrap(window.contentView)))
    let sidebarRight = harness.controller.sidebarController.view.convert(
      harness.controller.sidebarController.view.bounds, to: nil).maxX
    XCTAssertGreaterThanOrEqual(preview.view.convert(preview.view.bounds, to: nil).minX, sidebarRight,
                                "it opens beside the sidebar")
    XCTAssertEqual(preview.view.accessibilityIdentifier(), AXID.FolderPreview.panel)
  }

  /// Typing selects the first match; Return activates it, the folder stays closed and the tab peeks out under it.
  func testTypingSelectsTheFirstMatchAndReturnActivatesItPeekingOut() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    defer { harness.controller.close() }
    let preview = try hoverClosedFolder(harness, world)
    preview.firePendingTimer()
    let window = try XCTUnwrap(harness.controller.window)
    let editor = try XCTUnwrap(window.firstResponder as? NSTextView)

    editor.insertText("g", replacementRange: editor.selectedRange())
    XCTAssertEqual(preview.view.rowViews.prefix(preview.view.rowCount).map(\.titleField.stringValue), ["G0"])
    XCTAssertEqual(preview.view.highlightedRow, 0)
    editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))

    XCTAssertEqual(harness.controller.sidebarController.current, world.innerTab)
    XCTAssertNil(preview.shownFolder)
    let outline = try harness.outline()
    XCTAssertFalse(outline.isFolderOpen(world.folder), "the folder stays closed")
    XCTAssertGreaterThanOrEqual(try harness.row(world.innerTab), 0, "the chosen tab peeks out")
    XCTAssertEqual(try harness.row(world.folderTabs[0]), -1)
    XCTAssertFalse((window.firstResponder as? NSTextView)?.delegate === preview.view.searchField,
                   "the field gave focus back")
  }

  /// Return opens the tab the search text on screen finds after an undo and after a redo (#1067).
  func testReturnOpensTheMatchOfTheTextOnScreenAfterUndoAndRedo() throws {
    for (commands, text, titles) in [(["undo:"], "f", ["F0", "F1"]), (["undo:", "redo:"], "f1", ["F1"])] {
      let world = try Self.makeWorld()
      let harness = Harness(world.sidebar)
      defer { harness.controller.close() }
      let preview = try hoverClosedFolder(harness, world)
      preview.firePendingTimer()
      let window = try XCTUnwrap(harness.controller.window)
      try window.typeSteps(["f", "1"])
      for command in commands { window.sendEdit(command) }
      XCTAssertEqual(preview.view.searchField.stringValue, text, "\(commands)")
      XCTAssertEqual(preview.view.rowViews.prefix(preview.view.rowCount).map(\.titleField.stringValue), titles,
                     "\(commands)")
      try window.editingText().doCommand(by: #selector(NSResponder.insertNewline(_:)))
      XCTAssertEqual(harness.controller.sidebarController.current, world.folderTabs[titles == ["F1"] ? 1 : 0],
                     "\(commands)")
    }
  }

  /// An undo of something else in the window while the search field is edited leaves the list and the highlight alone.
  func testAnotherUndoInTheWindowKeepsTheHighlight() throws {
    var world = try Self.makeWorld()
    for index in 0..<FolderPreviewSession.offMainThreshold {
      _ = try world.sidebar.addTab(url: Self.url("l\(index)"), title: "Large \(index)", in: .folder(world.folder))
    }
    let harness = Harness(world.sidebar)
    defer { harness.controller.close() }
    let preview = try hoverClosedFolder(harness, world)
    preview.firePendingTimer()
    let window = try XCTUnwrap(harness.controller.window)
    let editor = try window.editingText()
    editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
    XCTAssertEqual(preview.view.highlightedRow, 1)
    let manager = try XCTUnwrap(window.undoManager)
    XCTAssertFalse(editor.undoManager === manager, "text has its own undo manager, so this undo is not the field's")
    manager.registerUndo(withTarget: self) { _ in }
    manager.undo()
    XCTAssertNil(preview.pendingSearch)
    XCTAssertEqual(preview.view.highlightedRow, 1)
  }

  /// A large folder is searched off the main thread: typing returns before the list changes, the result lands for
  /// the latest text only, and Return right after typing acts on what was typed (#109 review).
  func testALargeFolderIsSearchedOffTheMainThread() async throws {
    var world = try Self.makeWorld()
    var large: [UUID] = []
    for index in 0..<FolderPreviewSession.offMainThreshold {
      large.append(try world.sidebar.addTab(url: Self.url("l\(index)"), title: "Large \(index)",
                                            in: .folder(world.folder)))
    }
    let harness = Harness(world.sidebar)
    defer { harness.controller.close() }
    let preview = try hoverClosedFolder(harness, world)
    preview.firePendingTimer()
    let editor = try XCTUnwrap(harness.controller.window?.firstResponder as? NSTextView)
    let shown = preview.view.rowCount

    editor.insertText("Large 1", replacementRange: editor.selectedRange())
    XCTAssertNotNil(preview.pendingSearch, "the filter runs off the main thread")
    XCTAssertEqual(preview.view.rowCount, shown, "the list waits for the search")
    editor.insertText("7", replacementRange: editor.selectedRange())
    await preview.pendingSearch?.value
    XCTAssertEqual(preview.view.rowViews.prefix(preview.view.rowCount).map(\.titleField.stringValue),
                   ["Large 17"] + (170..<180).map { "Large \($0)" }, "the result is for the latest text")
    XCTAssertEqual(preview.view.highlightedRow, 0)

    editor.insertText("5", replacementRange: editor.selectedRange())
    XCTAssertNotNil(preview.pendingSearch)
    editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    XCTAssertEqual(harness.controller.sidebarController.current, large[175], "Return acts on the typed text")
  }

  func testArrowsMoveTheHighlightAndAClickChoosesARow() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    defer { harness.controller.close() }
    let preview = try hoverClosedFolder(harness, world)
    preview.firePendingTimer()
    let editor = try XCTUnwrap(harness.controller.window?.firstResponder as? NSTextView)
    editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
    XCTAssertEqual(preview.view.highlightedRow, 1)
    preview.view.rowViews[0].onClick?()
    XCTAssertEqual(harness.controller.sidebarController.current, world.folderTabs[0])
    XCTAssertNil(preview.shownFolder)
  }

  func testEscapeClosesThePreviewAndGivesFocusBack() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    defer { harness.controller.close() }
    let preview = try hoverClosedFolder(harness, world)
    preview.firePendingTimer()
    let editor = try XCTUnwrap(harness.controller.window?.firstResponder as? NSTextView)
    editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    XCTAssertNil(preview.shownFolder)
    XCTAssertEqual(harness.controller.sidebarController.current, world.today[0], "nothing was chosen")
  }

  /// Moving from one closed folder to the next keeps the preview up and the keyboard in its field.
  func testMovingToAnotherClosedFolderSwitchesThePreview() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    defer { harness.controller.close() }
    let second = try harness.source.addFolder(title: "Second", in: .pinned(world.work), at: nil)
    try harness.source.addTab(url: Self.url("s0"), title: "S0", in: .folder(second), at: nil)
    let preview = try hoverClosedFolder(harness, world)
    try harness.outline().toggleFolder(second, animated: false)
    preview.firePendingTimer()

    preview.folderHoverChanged(world.folder, hovered: false)
    preview.folderHoverChanged(second, hovered: true)
    preview.firePendingTimer()

    XCTAssertEqual(preview.shownFolder, second)
    XCTAssertEqual(preview.view.rowViews.prefix(preview.view.rowCount).map(\.titleField.stringValue), ["S0"])
    XCTAssertTrue((harness.controller.window?.firstResponder as? NSTextView)?.delegate === preview.view.searchField)
  }

  /// An open folder shows its tabs already: no preview.
  func testAnOpenFolderShowsNoPreview() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    defer { harness.controller.close() }
    try harness.show(current: world.today[0])
    let rowView = try XCTUnwrap(try harness.outline().outlineView.rowView(
      atRow: try harness.row(world.folder), makeIfNecessary: false) as? SidebarRowView)
    rowView.isHovered = true
    let preview = harness.controller.sidebarController.folderPreview
    preview.firePendingTimer()
    XCTAssertNil(preview.shownFolder)
  }

  /// Leaving the folder row hides the preview after a short grace, unless the pointer went into the preview.
  func testLeavingTheRowHidesThePreviewUnlessThePointerIsInIt() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    defer { harness.controller.close() }
    let preview = try hoverClosedFolder(harness, world)
    preview.firePendingTimer()

    preview.folderHoverChanged(world.folder, hovered: false)
    preview.pointerInPreviewChanged(true)
    preview.firePendingTimer()
    XCTAssertEqual(preview.shownFolder, world.folder, "the pointer moved into the preview")

    preview.pointerInPreviewChanged(false)
    preview.firePendingTimer()
    XCTAssertNil(preview.shownFolder)
  }

  /// The preview scales in from its leading edge and fades; Reduce Motion keeps only the fade.
  func testThePreviewFadesInAndReduceMotionDropsTheScale() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    defer { harness.controller.close() }
    let preview = try hoverClosedFolder(harness, world)
    preview.reduceMotion = { false }
    preview.firePendingTimer()
    let layer = try XCTUnwrap(preview.view.layer)
    XCTAssertNotNil(layer.animation(forKey: FolderPreviewView.enterOpacityKey))
    let scale = try XCTUnwrap(layer.animation(forKey: FolderPreviewView.enterScaleKey) as? CABasicAnimation)
    XCTAssertLessThanOrEqual(scale.duration, 0.2)
    preview.hide(animated: false)

    preview.reduceMotion = { true }
    preview.show(folder: world.folder)
    XCTAssertNotNil(layer.animation(forKey: FolderPreviewView.enterOpacityKey))
    XCTAssertNil(layer.animation(forKey: FolderPreviewView.enterScaleKey), "Reduce Motion: no scale")
  }

  // MARK: Rename (BH-096)

  /// The folder rename field saves the typed name when focus leaves it for anything outside the sidebar.
  func testFolderRenameSavesWhenFocusLeaves() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    defer { harness.controller.close() }
    harness.controller.showWindow(nil)
    XCTAssertTrue(try harness.outline().beginRename(world.folder))
    let cell = try XCTUnwrap(try harness.outline().outlineView.view(
      atColumn: 0, row: try harness.row(world.folder), makeIfNecessary: false) as? SidebarTabCellView)
    let editor = try XCTUnwrap(cell.renameField?.currentEditor() as? NSTextView)
    editor.insertText("Reading", replacementRange: editor.selectedRange())

    harness.controller.window?.makeFirstResponder(nil)

    guard case .folder(_, let title)? = harness.source.node(world.folder) else { return XCTFail("no folder") }
    XCTAssertEqual(title, "Reading")
  }

  // MARK: Command bar (#993, BH-104, BH-105)

  /// A tab inside a closed folder is found under Tabs in the window's command bar; switching to it shows it peeking
  /// out under the folder, which stays closed (BH-105).
  func testACommandBarSwitchToATabInAClosedFolderPeeksIt() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    defer { harness.controller.close() }
    try harness.show(current: world.today[0])
    let outline = try harness.outline()
    outline.toggleFolder(world.folder, animated: false)
    XCTAssertEqual(try harness.row(world.folderTabs[1]), -1)
    let bar = harness.controller.commandBar
    bar.clipboardURLProvider = { nil }
    bar.toggle(.newTab)
    bar.setQueryForTesting("F1")
    let row = try XCTUnwrap(bar.results.firstIndex { $0.kind == .switchTo(world.folderTabs[1]) })
    XCTAssertEqual(bar.results[row].group, .tabs)
    bar.barView.table.selectRowIndexes([row], byExtendingSelection: false)
    bar.commit()
    XCTAssertFalse(outline.isFolderOpen(world.folder), "the folder stays closed")
    XCTAssertEqual(try harness.row(world.folderTabs[1]), try harness.row(world.folder) + 1, "the tab peeks out")
  }

  /// Show Folder (BH-104): a folder nested in a closed folder opens with the folders around it, and its row is in
  /// the sidebar's view.
  func testShowFolderOpensTheFolderAndRevealsIt() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    defer { harness.controller.close() }
    try harness.show(current: world.today[0])
    let outline = try harness.outline()
    outline.toggleFolder(world.inner, animated: false)
    outline.toggleFolder(world.folder, animated: false)
    let bar = harness.controller.commandBar
    bar.toggle(.newTab)
    bar.setQueryForTesting("Inner")
    let row = try XCTUnwrap(bar.results.firstIndex { $0.kind == .folder(world.inner) })
    XCTAssertEqual(bar.results[row].group, .folders)
    XCTAssertEqual(bar.results[row].secondaryText, "1 tab")
    bar.barView.table.selectRowIndexes([row], byExtendingSelection: false)
    bar.commit()
    XCTAssertFalse(bar.isVisible)
    XCTAssertTrue(outline.isFolderOpen(world.folder))
    XCTAssertTrue(outline.isFolderOpen(world.inner))
    XCTAssertGreaterThanOrEqual(try harness.row(world.innerTab), 0, "the folder's tabs show")
    let innerRow = try harness.row(world.inner)
    XCTAssertTrue(outline.outlineView.visibleRect.intersects(outline.outlineView.rect(ofRow: innerRow)))
  }

  /// Show Folder on a folder in another Space switches to that Space first, then opens and reveals the folder there.
  func testShowFolderInAnotherSpaceSwitchesToIt() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    defer { harness.controller.close() }
    let home = try harness.source.addSpace(title: "Home")
    let recipes = try harness.source.addFolder(title: "Recipes", in: .pinned(home), at: nil)
    _ = try harness.source.addTab(url: Self.url("r0"), title: "R0", in: .folder(recipes), at: nil)
    try harness.show(current: world.today[0])
    let sidebar = harness.controller.sidebarController
    XCTAssertEqual(sidebar.currentSpace, world.work)
    let bar = harness.controller.commandBar
    bar.toggle(.newTab)
    bar.setQueryForTesting("Recipes")
    let row = try XCTUnwrap(bar.results.firstIndex { $0.kind == .folder(recipes) })
    bar.barView.table.selectRowIndexes([row], byExtendingSelection: false)
    bar.commit()
    XCTAssertEqual(sidebar.currentSpace, home)
    let outline = try XCTUnwrap(sidebar.currentPage?.outlineController)
    XCTAssertTrue(outline.isFolderOpen(recipes))
    XCTAssertGreaterThanOrEqual(outline.row(for: recipes), 0)
  }

  /// The folders listed are the Pinned section's; the open folder count says what each holds.
  func testTheWindowListsItsPinnedFolders() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    defer { harness.controller.close() }
    try harness.show(current: world.today[0])
    let bar = harness.controller.commandBar
    bar.toggle(.newTab)
    bar.setQueryForTesting("folder")
    XCTAssertEqual(bar.results.filter { $0.group == .folders }.map(\.title), ["Folder"])
    XCTAssertEqual(bar.results.first { $0.group == .folders }?.secondaryText, "3 tabs")
    bar.hide()
  }
}
