import AppKit
import EngineAPITestSupport
import XCTest
@_spi(Smoke) @testable import ShellUI

/// The UI test suite drives the shell only through accessibility identifiers (`AXID`). These tests walk the window's
/// accessibility tree the way an accessibility client sees it (unignored children only) and check each identifier
/// with its role, label and value or enabled state. Group U4a: window, content card, empty state, Toolbar, toasts.
@MainActor
final class AccessibilityIdentifierTests: XCTestCase {
  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  private func makeController(_ sidebar: StubSidebar = .sample()) -> ShellWindowController {
    let controller = ShellWindowController(engine: InMemoryEngine(), sidebar: sidebar, toolbarSetting: .ephemeral())
    controller.window?.setFrame(NSRect(x: 0, y: 0, width: 1200, height: 800), display: false)
    controller.rootView.layoutSubtreeIfNeeded()
    return controller
  }

  // MARK: Tree walking

  /// Every unignored accessibility element below `root`, depth first.
  private func descendants(of root: Any) -> [Any] {
    guard let element = root as? NSAccessibilityProtocol else { return [] }
    let children = NSAccessibility.unignoredChildren(from: element.accessibilityChildren() ?? [])
    return children.flatMap { [$0] + descendants(of: $0) }
  }

  /// The identifier an accessibility client reads from the element itself. For a control that element is its cell,
  /// so the identifier must be set on the cell too (`setAccessibilityIdentifierWithCell`).
  private func identifier(of element: Any) -> String? {
    guard let id = (element as? NSAccessibilityProtocol)?.accessibilityIdentifier(), !id.isEmpty else { return nil }
    return id
  }

  /// The label set on a control is kept on the control, not on the cell the tree lists.
  private func label(of element: NSAccessibilityProtocol) -> String? {
    if let control = (element as? NSCell)?.controlView { return control.accessibilityLabel() }
    return element.accessibilityLabel()
  }

  private func elements(_ id: String, in controller: ShellWindowController) throws -> [NSAccessibilityProtocol] {
    let window = try XCTUnwrap(controller.window)
    return descendants(of: window).filter { identifier(of: $0) == id }.compactMap { $0 as? NSAccessibilityProtocol }
  }

  private func element(_ id: String, in controller: ShellWindowController,
                       file: StaticString = #filePath, line: UInt = #line) throws -> NSAccessibilityProtocol {
    let found = try elements(id, in: controller)
    XCTAssertEqual(found.count, 1, "exactly one element with identifier \(id)", file: file, line: line)
    return try XCTUnwrap(found.first, "no element with identifier \(id)", file: file, line: line)
  }

  // MARK: Window and content card

  func testWindowAndContentCardHaveIdentifiers() throws {
    let controller = makeController()
    let window = try XCTUnwrap(controller.window)
    XCTAssertEqual(window.accessibilityIdentifier(), AXID.Shell.window)
    XCTAssertEqual(window.accessibilityRole(), .window)
    let card = try element(AXID.Content.card, in: controller)
    XCTAssertEqual(card.accessibilityRole(), .group)
    XCTAssertTrue(card as AnyObject === controller.rootView.card)
    controller.close()
  }

  // MARK: Empty state

  func testEmptyStateHasIdentifiersAndImportIsAbsentWhileHidden() throws {
    let controller = makeController(StubSidebar())
    let group = try element(AXID.EmptyState.root, in: controller)
    XCTAssertEqual(group.accessibilityRole(), .group)
    XCTAssertTrue(group as AnyObject === controller.emptyState)
    let newSpace = try element(AXID.EmptyState.newSpace, in: controller)
    XCTAssertEqual(newSpace.accessibilityRole(), .button)
    XCTAssertEqual(newSpace.accessibilityTitle(), "New Space")
    XCTAssertEqual(try elements(AXID.EmptyState.importFromArc, in: controller).count, 0,
                   "Import from Arc is absent from the tree while hidden")

    controller.isArcImportAvailable = true
    controller.rootView.layoutSubtreeIfNeeded()
    let importButton = try element(AXID.EmptyState.importFromArc, in: controller)
    XCTAssertEqual(importButton.accessibilityRole(), .button)
    XCTAssertEqual(importButton.accessibilityTitle(), "Import")
    controller.close()
  }

  func testEmptyStateIsAbsentWhenASpaceExists() throws {
    let controller = makeController()
    XCTAssertEqual(try elements(AXID.EmptyState.root, in: controller).count, 0)
    controller.close()
  }

  // MARK: Toolbar

  func testToolbarIsAbsentWhileHidden() throws {
    let controller = makeController()
    XCTAssertFalse(controller.isToolbarVisible)
    for id in [AXID.Toolbar.root, AXID.Toolbar.back, AXID.Toolbar.forward, AXID.Toolbar.reload, AXID.Toolbar.urlBar] {
      XCTAssertEqual(try elements(id, in: controller).count, 0, "\(id) is absent while the Toolbar is hidden")
    }
    controller.close()
  }

  func testToolbarButtonsAndURLBarHaveIdentifiersLabelsAndState() throws {
    let engine = InMemoryEngine()
    let controller = ShellWindowController(engine: engine, sidebar: StubSidebar.sample(), toolbarSetting: .ephemeral())
    controller.window?.setFrame(NSRect(x: 0, y: 0, width: 1200, height: 800), display: false)
    controller.toggleToolbar(nil)
    controller.rootView.layoutSubtreeIfNeeded()

    let toolbar = try element(AXID.Toolbar.root, in: controller)
    XCTAssertEqual(toolbar.accessibilityRole(), .toolbar)
    XCTAssertEqual(toolbar.accessibilityLabel(), "Toolbar")
    let back = try element(AXID.Toolbar.back, in: controller)
    let forward = try element(AXID.Toolbar.forward, in: controller)
    let reload = try element(AXID.Toolbar.reload, in: controller)
    for (button, label) in [(back, "Back"), (forward, "Forward"), (reload, "Reload")] {
      XCTAssertEqual(button.accessibilityRole(), .button, label)
      XCTAssertEqual(self.label(of: button), label)
    }
    XCTAssertFalse(back.isAccessibilityEnabled(), "no history yet")
    XCTAssertFalse(forward.isAccessibilityEnabled(), "no history yet")
    XCTAssertTrue(reload.isAccessibilityEnabled())

    let tab = try XCTUnwrap(controller.currentTab)
    let next = try XCTUnwrap(URL(string: "https://second.example/page"))
    engine.navigate(tab, to: next)
    XCTAssertTrue(back.isAccessibilityEnabled(), "Back follows setHistory")
    XCTAssertFalse(forward.isAccessibilityEnabled())

    let urlBar = try element(AXID.Toolbar.urlBar, in: controller)
    XCTAssertEqual(urlBar.accessibilityRole(), .button)
    XCTAssertEqual(urlBar.accessibilityValue() as? String, controller.rootView.card.toolbar.urlBar.displayedText)
    XCTAssertTrue((urlBar.accessibilityValue() as? String)?.contains("second.example/page") == true, "the full address")
    controller.close()
  }

  // MARK: Toasts

  func testToastIsAbsentWhileIdle() throws {
    let controller = makeController()
    XCTAssertEqual(try elements(AXID.Toast.root, in: controller).count, 0)
    XCTAssertEqual(try elements(AXID.Toast.action, in: controller).count, 0)
    controller.close()
  }

  func testTimedToastHasIdentifierLabelAndValueAndNoActionWithoutTitle() throws {
    let controller = makeController()
    controller.toasts.show(Toast(text: "Saved"))
    controller.rootView.layoutSubtreeIfNeeded()
    let toast = try element(AXID.Toast.root, in: controller)
    XCTAssertEqual(toast.accessibilityRole(), .group)
    XCTAssertEqual(toast.accessibilityLabel(), "Saved")
    XCTAssertEqual(toast.accessibilityValue() as? String, AXID.Toast.timed)
    XCTAssertEqual(try elements(AXID.Toast.action, in: controller).count, 0, "no action button without a title")
    controller.close()
  }

  func testPersistentToastWithActionHasActionButton() throws {
    let controller = makeController()
    controller.toasts.show(Toast(text: "Could not save", kind: .persistent, actionTitle: "Retry"))
    controller.rootView.layoutSubtreeIfNeeded()
    let toast = try element(AXID.Toast.root, in: controller)
    XCTAssertEqual(toast.accessibilityLabel(), "Could not save")
    XCTAssertEqual(toast.accessibilityValue() as? String, AXID.Toast.persistent)
    let action = try element(AXID.Toast.action, in: controller)
    XCTAssertEqual(action.accessibilityRole(), .button)
    XCTAssertEqual(action.accessibilityTitle(), "Retry")

    controller.toasts.show(Toast(text: "Opened"))
    XCTAssertEqual(toast.accessibilityValue() as? String, AXID.Toast.timed, "a timed toast over it updates the value")
    XCTAssertEqual(try elements(AXID.Toast.action, in: controller).count, 0)
    controller.close()
  }

  // MARK: Sidebar chrome, Space dots and Space pages (U4b)

  func testSidebarURLBarNewTabAndSpaceDotsHaveIdentifiersLabelsAndSelection() throws {
    let sidebar = StubSidebar.sample()
    let controller = makeController(sidebar)
    let urlBar = try element(AXID.Sidebar.urlBar, in: controller)
    XCTAssertEqual(urlBar.accessibilityRole(), .button)
    XCTAssertEqual(urlBar.accessibilityValue() as? String,
                   controller.rootView.sidebarContainer.urlBar.displayedText)

    let newTab = try element(AXID.Sidebar.newTab, in: controller)
    XCTAssertEqual(newTab.accessibilityRole(), .button)
    XCTAssertEqual(label(of: newTab), "New Tab")

    let dotsGroup = try element(AXID.Sidebar.spaceDots, in: controller)
    XCTAssertEqual(dotsGroup.accessibilityRole(), .group)
    XCTAssertEqual(dotsGroup.accessibilityLabel(), "Spaces")

    let dots = try elements(AXID.Sidebar.spaceDot, in: controller)
    XCTAssertEqual(dots.count, 3)
    XCTAssertEqual(dots.map { $0.accessibilityLabel() }, ["Personal", "Work", "Dev"])
    XCTAssertEqual(dots.map { $0.isAccessibilitySelected() }, [true, false, false])

    controller.sidebarController.showSpace(sidebar.spaceOrder[1])
    controller.rootView.layoutSubtreeIfNeeded()
    let updatedDots = try elements(AXID.Sidebar.spaceDot, in: controller)
    XCTAssertEqual(updatedDots.map { $0.isAccessibilitySelected() }, [false, true, false])
    controller.close()
  }

  func testSpacePagesAndTitlesHaveIdentifiersLabelsAndSelection() throws {
    let sidebar = StubSidebar.sample()
    let controller = makeController(sidebar)
    // At rest, SpacePagerView hides offscreen pages so only the current Space's page is in the accessibility tree.
    let page = try element(AXID.Sidebar.page, in: controller)
    XCTAssertEqual(page.accessibilityRole(), .group)
    XCTAssertEqual(page.accessibilityLabel(), "Personal")
    XCTAssertTrue(page.isAccessibilitySelected())

    let title = try element(AXID.Sidebar.spaceTitle, in: controller)
    XCTAssertEqual(title.accessibilityValue() as? String, "Personal")

    let pager = controller.rootView.sidebarContainer.pager
    XCTAssertEqual(pager.pages.map { $0.accessibilityIdentifier() }, Array(repeating: AXID.Sidebar.page, count: 3))
    XCTAssertEqual(pager.pages.map { $0.accessibilityLabel() }, ["Personal", "Work", "Dev"])
    XCTAssertEqual(pager.pages.map { $0.isAccessibilitySelected() }, [true, false, false])

    controller.sidebarController.showSpace(sidebar.spaceOrder[2])
    controller.rootView.layoutSubtreeIfNeeded()
    let updatedPage = try element(AXID.Sidebar.page, in: controller)
    XCTAssertEqual(updatedPage.accessibilityLabel(), "Dev")
    XCTAssertTrue(updatedPage.isAccessibilitySelected())
    XCTAssertEqual(pager.pages.map { $0.isAccessibilitySelected() }, [false, false, true])
    let updatedTitle = try element(AXID.Sidebar.spaceTitle, in: controller)
    XCTAssertEqual(updatedTitle.accessibilityValue() as? String, "Dev")
    controller.close()
  }

  // MARK: Sidebar outline rows, divider and close button (U4b)

  func testSidebarOutlineRowsDividerAndHoverCloseButton() throws {
    let sidebar = StubSidebar.sample()
    let space = sidebar.spaceOrder[0]
    let split = sidebar.addSplit(in: .today(space))
    let pane0 = sidebar.addTab(url: URL(string: "https://example.com/p0")!, title: "Left Pane", in: .split(split))
    _ = sidebar.addTab(url: URL(string: "https://example.com/p1")!, title: "Right Pane", in: .split(split))
    let controller = makeController(sidebar)
    let page = try XCTUnwrap(controller.sidebarController.currentPage)
    page.outlineView.layoutSubtreeIfNeeded()

    func inCurrentPage(_ id: String) -> [NSAccessibilityProtocol] {
      descendants(of: page).filter { identifier(of: $0) == id }.compactMap { $0 as? NSAccessibilityProtocol }
    }

    // #297: the divider keeps its row in the proxy outline (row indices map), but it is a plain group and not an
    // accessibility element, so VoiceOver skips it instead of announcing a splitter that resizes nothing.
    let proxyChildren = try XCTUnwrap(page.outlineView.axProxyRows.element.accessibilityChildren())
    let dividerProxies = proxyChildren.filter { ($0 as? AXProxyRow)?.accessibilityIdentifier() == AXID.Sidebar.divider }
    XCTAssertEqual(dividerProxies.count, 1, "the divider keeps its row in the proxy outline")
    let dividerProxy = try XCTUnwrap(dividerProxies.first as? AXProxyRow)
    XCTAssertEqual(dividerProxy.accessibilityRole(), .group)
    XCTAssertFalse(dividerProxy.isAccessibilityElement())
    XCTAssertEqual(inCurrentPage(AXID.Sidebar.divider).count, 0,
                   "a client's unignored walk skips the divider")

    let folders = inCurrentPage(AXID.Sidebar.rowFolder)
    XCTAssertEqual(folders.count, 1)
    XCTAssertEqual(folders.first?.accessibilityRole(), .row)
    XCTAssertEqual(folders.first?.accessibilityLabel(), "Trips")
    XCTAssertEqual(folders.first?.isAccessibilitySelected(), false)

    let pinnedRows = inCurrentPage(AXID.Sidebar.rowPinned)
    XCTAssertEqual(pinnedRows.count, 4)
    XCTAssertEqual(pinnedRows.map { $0.accessibilityLabel() },
                   ["Family Calendar", "Inbox", "Lisbon Itinerary", "Flight Options"])
    // The initial current tab is the first Pinned tab ("Family Calendar").
    XCTAssertEqual(pinnedRows.map { $0.isAccessibilitySelected() }, [true, false, false, false],
                   "the initial current tab's row is selected without enabling outline selection")
    XCTAssertTrue(page.outlineView.selectedRowIndexes.isEmpty)

    let todayRows = inCurrentPage(AXID.Sidebar.rowToday)
    XCTAssertEqual(todayRows.count, 5)
    XCTAssertEqual(todayRows.map { $0.accessibilityLabel() },
                   ["Weekend Recipes", "Reading List", "Swift Blog", "Left Pane", "Right Pane"])
    XCTAssertEqual(todayRows.map { $0.isAccessibilitySelected() }, [false, false, false, false, false])

    let splitRows = inCurrentPage(AXID.Sidebar.rowSplit)
    XCTAssertEqual(splitRows.count, 1)
    XCTAssertEqual(splitRows.first?.accessibilityLabel(), "Left Pane | Right Pane")
    XCTAssertEqual(splitRows.first?.isAccessibilitySelected(), false)

    controller.activate(node: pane0)
    page.outlineView.layoutSubtreeIfNeeded()
    XCTAssertEqual(inCurrentPage(AXID.Sidebar.rowSplit).first?.isAccessibilitySelected(), true,
                   "a split row is selected while one of its panes is current")
    XCTAssertEqual(inCurrentPage(AXID.Sidebar.rowPinned).map { $0.isAccessibilitySelected() },
                   [false, false, false, false])
    XCTAssertEqual(inCurrentPage(AXID.Sidebar.rowToday).map { $0.isAccessibilitySelected() },
                   [false, false, false, true, false])

    XCTAssertEqual(inCurrentPage(AXID.Sidebar.rowClose).count, 0, "close button absent while no row is hovered")
    let todayNode = sidebar.children(of: .today(space))[0]
    let todayRowIndex = page.outlineController.row(for: todayNode)
    let todayRowView = try XCTUnwrap(page.outlineView.rowView(atRow: todayRowIndex, makeIfNecessary: false)
                                       as? SidebarRowView)
    todayRowView.isHovered = true
    let closeButtons = inCurrentPage(AXID.Sidebar.rowClose)
    XCTAssertEqual(closeButtons.count, 1)
    XCTAssertEqual(closeButtons.first?.accessibilityRole(), .button)
    if let firstClose = closeButtons.first {
      XCTAssertEqual(label(of: firstClose), "Archive this tab")
    }
    let todayCell = try XCTUnwrap(page.outlineView.view(atColumn: 0, row: todayRowIndex, makeIfNecessary: false)
                                    as? SidebarTabCellView)
    todayRowView.isHovered = false
    todayCell.setCloseButtonShown(false, animated: false)
    XCTAssertEqual(inCurrentPage(AXID.Sidebar.rowClose).count, 0)
    controller.close()
  }

  // MARK: Favorites grid and tiles (U4b)

  func testFavoritesGridTilesAndCloseButton() throws {
    let sidebar = StubSidebar.sample()
    let favorites = sidebar.children(of: .favorites(profile: "default"))
    let controller = makeController(sidebar)
    controller.rootView.sidebarContainer.favorites.collectionView.layoutSubtreeIfNeeded()

    let grid = try element(AXID.Favorites.grid, in: controller)
    XCTAssertEqual(grid.accessibilityRole(), .group)

    let tiles = try elements(AXID.Favorites.tile, in: controller)
    XCTAssertEqual(tiles.count, 6)
    for tile in tiles { XCTAssertEqual(tile.accessibilityRole(), .button) }
    XCTAssertEqual(tiles.map { $0.accessibilityLabel() },
                   ["Example", "Wikipedia", "Hacker News", "GitHub", "Apple Developer", "Swift"])
    // The initial current tab is in Pinned, so all six Favorites start unloaded.
    XCTAssertEqual(tiles.compactMap { $0.accessibilityValue() as? String },
                   Array(repeating: AXID.Favorites.unloaded, count: 6))
    XCTAssertEqual(try elements(AXID.Favorites.tileClose, in: controller).count, 0)

    controller.activate(node: favorites[1])
    controller.rootView.sidebarContainer.favorites.collectionView.layoutSubtreeIfNeeded()
    let loadedTiles = try elements(AXID.Favorites.tile, in: controller)
    XCTAssertEqual(loadedTiles.compactMap { $0.accessibilityValue() as? String },
                   [AXID.Favorites.unloaded, AXID.Favorites.loaded, AXID.Favorites.unloaded,
                    AXID.Favorites.unloaded, AXID.Favorites.unloaded, AXID.Favorites.unloaded])
    XCTAssertEqual(try elements(AXID.Favorites.tileClose, in: controller).count, 0,
                   "close button absent until the loaded tile is hovered")

    let tileView = try XCTUnwrap(controller.rootView.sidebarContainer.favorites.tile(for: favorites[1]))
    tileView.isHovered = true
    let close = try element(AXID.Favorites.tileClose, in: controller)
    XCTAssertEqual(close.accessibilityRole(), .button)
    XCTAssertEqual(label(of: close), "Close this tab")
    tileView.isHovered = false
    tileView.setCloseButtonShown(false, animated: false)
    XCTAssertEqual(try elements(AXID.Favorites.tileClose, in: controller).count, 0)
    controller.close()
  }

  // MARK: Command bar (U4c)

  func testCommandBarAndResultRowsHaveIdentifiersLabelsValuesAndSelection() throws {
    let controller = makeController()
    let bar = controller.commandBar
    bar.prewarm()

    // While hidden, the panel stays ordered in but is inert and leaves the tree. The root carries no "open" / "closed"
    // value for VoiceOver to read (#608).
    XCTAssertEqual(bar.barView.accessibilityIdentifier(), AXID.CommandBar.root)
    XCTAssertNil(bar.barView.accessibilityValue())
    XCTAssertEqual(descendants(of: bar.panel).count, 0, "hidden panel exposes no accessibility children")

    controller.newTab(nil)
    bar.setQueryForTesting("example.com")
    bar.panel.layoutIfNeeded()
    bar.barView.layoutSubtreeIfNeeded()

    let panelElements = descendants(of: bar.panel).compactMap { $0 as? NSAccessibilityProtocol }
    func inPanel(_ id: String) -> [NSAccessibilityProtocol] {
      panelElements.filter { identifier(of: $0) == id }
    }

    let root = try XCTUnwrap(inPanel(AXID.CommandBar.root).first)
    XCTAssertEqual(root.accessibilityRole(), .group)
    XCTAssertNil(root.accessibilityValue())
    XCTAssertEqual(inPanel(AXID.CommandBar.field).count, 1)
    XCTAssertEqual(inPanel(AXID.CommandBar.results).count, 1)

    let rows = inPanel(AXID.CommandBar.row)
    XCTAssertEqual(rows.count, bar.results.count)
    XCTAssertGreaterThanOrEqual(rows.count, 2)
    for row in rows { XCTAssertEqual(row.accessibilityRole(), .row) }
    let expectedLabels = bar.results.enumerated().map { $0.element.commandBarLabel(position: $0.offset + 1, of: bar.results.count) }
    XCTAssertEqual(rows.map { $0.accessibilityLabel() }, expectedLabels, "title, host, kind, k of n (#371)")
    XCTAssertEqual(rows.first?.accessibilityValue() as? String, "Open")
    XCTAssertEqual(rows.last?.accessibilityValue() as? String, "Search")
    XCTAssertEqual(rows.map { $0.isAccessibilitySelected() }, [true] + Array(repeating: false, count: rows.count - 1))

    bar.barView.table.selectRowIndexes([rows.count - 1], byExtendingSelection: false)
    let reselected = inPanel(AXID.CommandBar.row)
    XCTAssertEqual(reselected.map { $0.isAccessibilitySelected() },
                   Array(repeating: false, count: rows.count - 1) + [true])

    bar.hide(restoreFocus: false)
    XCTAssertNil(bar.barView.accessibilityValue())
    XCTAssertEqual(descendants(of: bar.panel).count, 0, "hidden again: out of the tree")
    controller.close()
  }

  // MARK: Archive (U4c)

  func testArchiveWindowTableRowsButtonsAndFooterHaveIdentifiers() async throws {

    @MainActor
    final class FixedArchiveDataSource: ArchiveListDataSource {
      var canRestore = true
      var onChange: (@MainActor () -> Void)?
      func loadPage() async -> ArchiveListPage {
        ArchiveListPage(
          rows: [
            .sample("First Archived", detail: "a.example - Work"),
            .sample("Second Archived", detail: "b.example - Work", reason: "Auto archived", auto: true),
          ],
          unreadable: 2,
          mayHaveMore: true)
      }
      func loadMore() async -> ArchiveListPage { await loadPage() }
      func refresh() async -> ArchiveListPage { await loadPage() }
      func restore(_ id: UUID) -> Bool { true }
    }

    let source = FixedArchiveDataSource()
    let archive = openArchive(source)
    await archive.reload()
    let window = try XCTUnwrap(archive.window)
    window.contentView?.layoutSubtreeIfNeeded()
    archive.tableView.layoutSubtreeIfNeeded()

    XCTAssertEqual(window.accessibilityIdentifier(), AXID.Downloads.libraryWindow)
    let all = descendants(of: window).compactMap { $0 as? NSAccessibilityProtocol }
    func inArchive(_ id: String) -> [NSAccessibilityProtocol] {
      all.filter { identifier(of: $0) == id }
    }

    XCTAssertEqual(inArchive(AXID.Archive.table).count, 1)
    let rows = inArchive(AXID.Archive.row)
    XCTAssertEqual(rows.count, 2)
    for row in rows { XCTAssertEqual(row.accessibilityRole(), .row) }
    XCTAssertEqual(rows.map { $0.accessibilityLabel() }, ["First Archived", "Second Archived"])
    XCTAssertEqual(rows.map { $0.isAccessibilitySelected() }, [false, false])

    let heading = try XCTUnwrap(inArchive(AXID.Archive.day).first)
    XCTAssertEqual(heading.accessibilityRole()?.rawValue, "AXHeading")
    XCTAssertEqual(heading.accessibilityLabel(), "Today, July 9")

    archive.select(1)
    window.contentView?.layoutSubtreeIfNeeded()
    XCTAssertEqual(inArchive(AXID.Archive.row).map { $0.isAccessibilitySelected() }, [false, true])

    let restore = try XCTUnwrap(descendants(of: window).compactMap { $0 as? NSAccessibilityProtocol }
      .first { identifier(of: $0) == AXID.Archive.restore }, "on the selected row")
    XCTAssertEqual(restore.accessibilityRole(), .button)
    XCTAssertTrue(restore.isAccessibilityEnabled())

    // #111: the search field, the filter button and Clear Archive.
    XCTAssertEqual(inArchive(AXID.Archive.search).count, 1)
    let filter = try XCTUnwrap(inArchive(AXID.Archive.filter).first)
    XCTAssertEqual(filter.accessibilityRole(), .button)
    XCTAssertEqual(filter.accessibilityLabel(), "Filter")
    let clear = try XCTUnwrap(inArchive(AXID.Archive.clear).first)
    XCTAssertEqual(clear.accessibilityRole(), .button, "a button for the rotor, not a link")
    XCTAssertEqual(clear.accessibilityLabel(), "Clear Archive")

    let footer = try XCTUnwrap(inArchive(AXID.Archive.footer).first)
    XCTAssertEqual(footer.accessibilityValue() as? String, "2 items, 2 items could not be read")
    archive.close()
  }

  // MARK: Split View (U4c)

  func testSplitViewContainerPanesDividerAndReopenButtonHaveIdentifiers() throws {
    let sidebar = StubSidebar.sample()
    let space = sidebar.spaceOrder[0]
    let split = sidebar.addSplit(in: .pinned(space),
                                 layout: SplitLayoutInfo(orientation: .horizontal, widthFactors: [0.4, 0.6]))
    let pane0 = sidebar.addTab(url: URL(string: "https://example.com/a")!, title: "Pane A", in: .split(split))
    let pane1 = sidebar.addTab(url: URL(string: "https://example.com/b")!, title: "Pane B", in: .split(split))
    let controller = makeController(sidebar)

    // Before showing a split, Split View elements are absent from the unignored tree.
    XCTAssertEqual(try elements(AXID.Split.container, in: controller).count, 0)
    XCTAssertEqual(try elements(AXID.Split.pane, in: controller).count, 0)

    controller.activate(node: pane0)
    controller.rootView.layoutSubtreeIfNeeded()

    let container = try element(AXID.Split.container, in: controller)
    XCTAssertEqual(container.accessibilityRole(), .splitGroup)

    let panes = try elements(AXID.Split.pane, in: controller)
    XCTAssertEqual(panes.count, 2)
    XCTAssertEqual(panes.map { $0.isAccessibilitySelected() }, [true, false])

    let divider = try element(AXID.Split.divider, in: controller)
    XCTAssertEqual(divider.accessibilityRole(), .splitter)
    XCTAssertEqual((divider.accessibilityValue() as? NSNumber)?.doubleValue ?? 0, 0.4, accuracy: 0.001)
    XCTAssertEqual(try elements(AXID.Split.reopen, in: controller).count, 0, "both panes are open")
    // #388: every pane with a page has its X in the tree, hover or not.
    let closeButtons = try elements(AXID.Split.close, in: controller)
    XCTAssertEqual(closeButtons.count, 2)
    XCTAssertEqual(closeButtons.map { $0.accessibilityRole() }, [.button, .button])
    XCTAssertEqual(closeButtons.map { $0.accessibilityLabel() }, ["Close Pane", "Close Pane"])

    controller.activate(node: pane1)
    controller.rootView.layoutSubtreeIfNeeded()
    XCTAssertEqual(try elements(AXID.Split.pane, in: controller).map { $0.isAccessibilitySelected() }, [false, true])

    // Close the Pinned pane1 (Cmd-W on a Pinned pane closes its page and leaves a placeholder with `split.reopen`).
    controller.close(node: pane1)
    controller.rootView.layoutSubtreeIfNeeded()
    let reopen = try element(AXID.Split.reopen, in: controller)
    XCTAssertEqual(reopen.accessibilityRole(), .button)
    XCTAssertEqual(reopen.accessibilityLabel(), "Reopen page")
    XCTAssertEqual(try elements(AXID.Split.close, in: controller).count, 1, "a placeholder has no X")
    controller.close()
  }
}
