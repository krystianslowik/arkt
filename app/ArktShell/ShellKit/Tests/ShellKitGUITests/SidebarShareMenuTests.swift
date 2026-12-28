import AppKit
import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// Share chosen in a sidebar menu (#362): the links and the place the window gives to the share picker. The picker is
/// always replaced here, so no share sheet opens and nothing is sent.
@MainActor
final class SidebarShareMenuTests: XCTestCase {
  private var engine: InMemoryEngine?
  private var source: ModelSidebarSource?
  private var controller: ShellWindowController?
  private var requests: [SidebarShareRequest] = []

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  override func tearDown() async throws {
    controller?.close()
    controller = nil
    source = nil
    engine = nil
    requests = []
  }

  private static func url(_ path: String) -> URL { URL(string: "https://example.com/\(path)")! }

  private func show(_ sidebar: SidebarModel.Sidebar, replacesPicker: Bool = true) throws -> ShellWindowController {
    let engine = InMemoryEngine()
    let source = ModelSidebarSource(sidebar: sidebar)
    let controller = ShellWindowController(engine: engine, sidebar: source)
    if replacesPicker { controller.showSharePicker = { [weak self] in self?.requests.append($0) } }
    controller.window?.setFrame(NSRect(x: 0, y: 0, width: 1200, height: 900), display: false)
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    self.engine = engine
    self.source = source
    self.controller = controller
    return controller
  }

  private func outline() throws -> SidebarOutlineController {
    try XCTUnwrap(controller?.sidebarController.currentPage?.outlineController)
  }

  private func choose(_ title: String, on node: UUID) throws {
    let outline = try outline()
    let menu = try XCTUnwrap(outline.menu(forRow: outline.row(for: node)))
    let index = menu.indexOfItem(withTitle: title)
    XCTAssertGreaterThanOrEqual(index, 0, "no item \(title)")
    XCTAssertTrue(menu.item(at: index)?.isEnabled ?? false, "\(title) is disabled")
    menu.performActionForItem(at: index)
  }

  private func rowRect(_ node: UUID, in view: NSView) throws -> NSRect {
    let outline = try outline()
    return outline.outlineView.convert(outline.outlineView.rect(ofRow: outline.row(for: node)), to: view)
  }

  /// A folder's Share gives the picker its web links, nested ones included, next to the folder's row.
  func testFolderShareGivesEveryLinkAtTheRow() throws {
    var sidebar = SidebarModel.Sidebar()
    let space = sidebar.addSpace(title: "Work")
    let folder = try sidebar.addFolder(title: "F", in: .pinned(space))
    _ = try sidebar.addTab(url: Self.url("1"), title: "1", in: .folder(folder))
    let inner = try sidebar.addFolder(title: "Inner", in: .folder(folder))
    _ = try sidebar.addTab(url: Self.url("2"), title: "2", in: .folder(inner))
    _ = try sidebar.addTab(url: URL(string: "about:blank")!, title: "blank", in: .folder(inner))
    _ = try show(sidebar)

    try choose("Share", on: folder)

    let request = try XCTUnwrap(requests.first)
    XCTAssertEqual(requests.count, 1)
    XCTAssertEqual(request.links, [Self.url("1"), Self.url("2")])
    let row = try rowRect(folder, in: request.view)
    XCTAssertEqual(request.rect.minY, row.minY, accuracy: 0.5)
    XCTAssertEqual(request.rect.height, row.height, accuracy: 0.5)
    XCTAssertGreaterThan(request.rect.width, 0)
  }

  /// Share Split View gives every pane, Share on a pane only that pane, with the address its page shows now.
  func testSplitAndPaneShareTheOpenPages() throws {
    var sidebar = SidebarModel.Sidebar()
    let space = sidebar.addSpace(title: "Work")
    let split = try sidebar.addSplit(orientation: .horizontal, widthFactors: [0.5, 0.5], in: .today(space))
    let panes = try (0..<2).map { try sidebar.addTab(url: Self.url("s\($0)"), title: "S\($0)", in: .split(split)) }
    let controller = try show(sidebar)
    controller.activate(node: panes[0])
    let tab = try XCTUnwrap(controller.engineTab(of: panes[0]))
    engine?.navigate(tab, to: Self.url("now"))

    try choose("Share Split View", on: split)
    try choose("Share", on: panes[0])
    try choose("Share", on: panes[1])

    XCTAssertEqual(requests.map(\.links), [[Self.url("now"), Self.url("s1")], [Self.url("now")], [Self.url("s1")]])
  }

  /// A tab in a folder keeps its pinned address while its page moves on: Share goes by the page. A page without a web
  /// link leaves nothing to share.
  func testAFolderTabSharesItsOpenPageAndNotItsPinnedAddress() throws {
    var sidebar = SidebarModel.Sidebar()
    let space = sidebar.addSpace(title: "Work")
    let folder = try sidebar.addFolder(title: "F", in: .pinned(space))
    let node = try sidebar.addTab(url: Self.url("pinned"), title: "P", in: .folder(folder))
    let controller = try show(sidebar)
    controller.activate(node: node)
    let tab = try XCTUnwrap(controller.engineTab(of: node))

    engine?.navigate(tab, to: Self.url("now"))
    try choose("Share", on: folder)
    XCTAssertEqual(requests.map(\.links), [[Self.url("now")]])

    engine?.navigate(tab, to: URL(string: "about:blank")!)
    guard case .tab(_, let saved, _)? = source?.node(node) else { return XCTFail("not a tab") }
    XCTAssertEqual(saved, Self.url("pinned"), "the saved link could be shared, the page's cannot")
    let outline = try outline()
    let menu = try XCTUnwrap(outline.menu(forRow: outline.row(for: folder)))
    XCTAssertEqual(menu.item(withTitle: "Share")?.isEnabled, false)
  }

  /// Share on a tab, and on a selection of two: the sheet opens at the first selected row.
  func testATabAndASelectionShareTheirLinks() throws {
    var sidebar = SidebarModel.Sidebar()
    let space = sidebar.addSpace(title: "Work")
    let tabs = try (0..<3).map { try sidebar.addTab(url: Self.url("t\($0)"), title: "T\($0)", in: .today(space)) }
    let controller = try show(sidebar)

    try choose("Share", on: tabs[2])
    controller.activate(node: tabs[0])
    try outline().handleClick(row: outline().row(for: tabs[1]), modifiers: .command)
    let selected = try outline().selectedNodes
    try choose("Share", on: tabs[1])

    XCTAssertEqual(requests.map(\.links), [[Self.url("t2")], [Self.url("t0"), Self.url("t1")]])
    let request = try XCTUnwrap(requests.last)
    XCTAssertEqual(request.rect.minY, try rowRect(selected[0], in: request.view).minY, accuracy: 0.5)
  }

  /// A Favorite's Share goes by its open page and points at its tile; without a web link the item is disabled.
  func testAFavoriteSharesItsOpenPageAtItsTile() throws {
    var sidebar = SidebarModel.Sidebar()
    _ = sidebar.addSpace(title: "Work")
    let node = try sidebar.addTab(url: Self.url("fav"), title: "Fav", in: .favorites(profile: "default"))
    let controller = try show(sidebar)
    let grid = controller.sidebarController.view.favorites
    controller.activate(node: node)
    let tab = try XCTUnwrap(controller.engineTab(of: node))
    engine?.navigate(tab, to: Self.url("now"))

    let menu = try XCTUnwrap(grid.contextMenu(for: node))
    menu.performActionForItem(at: menu.indexOfItem(withTitle: "Share"))

    let request = try XCTUnwrap(requests.first)
    XCTAssertEqual(request.links, [Self.url("now")])
    let tile = try XCTUnwrap(grid.tile(for: node))
    XCTAssertEqual(request.rect, tile.convert(tile.bounds, to: request.view))

    engine?.navigate(tab, to: URL(string: "about:blank")!)
    XCTAssertEqual(grid.contextMenu(for: node)?.item(withTitle: "Share")?.isEnabled, false)
  }

  /// The links can go while a menu is open: the picker is never opened with nothing.
  func testNothingToShareOpensNoPicker() throws {
    var sidebar = SidebarModel.Sidebar()
    let space = sidebar.addSpace(title: "Work")
    let folder = try sidebar.addFolder(title: "Empty", in: .pinned(space))
    let controller = try show(sidebar)

    controller.perform(.share([folder]))
    controller.perform(.share([UUID()]))

    XCTAssertTrue(requests.isEmpty)
  }

  /// A tab without a row on the page shown (here one of another Space) still gets a place: the sidebar itself.
  func testATabWithoutARowUsesTheSidebar() throws {
    var sidebar = SidebarModel.Sidebar()
    _ = sidebar.addSpace(title: "Work")
    let other = sidebar.addSpace(title: "Personal")
    let tab = try sidebar.addTab(url: Self.url("1"), title: "1", in: .today(other))
    let controller = try show(sidebar)
    XCTAssertEqual(try outline().row(for: tab), -1)

    controller.perform(.share([tab]))

    let request = try XCTUnwrap(requests.first)
    XCTAssertEqual(request.links, [Self.url("1")])
    let sidebarView = controller.sidebarController.view
    XCTAssertEqual(request.rect, sidebarView.convert(sidebarView.bounds, to: request.view))
  }

  // MARK: File > Share (#1171)

  private func shareItem() -> NSMenuItem {
    NSMenuItem(title: "Share", action: #selector(ShellWindowController.shareCurrentPage(_:)), keyEquivalent: "")
  }

  /// The current tab's page, at its row, and not the other selected rows.
  func testTheMenuSharesTheCurrentPageAtItsRow() throws {
    var sidebar = SidebarModel.Sidebar()
    let space = sidebar.addSpace(title: "Work")
    let tabs = try (0..<2).map { try sidebar.addTab(url: Self.url("t\($0)"), title: "T\($0)", in: .today(space)) }
    let controller = try show(sidebar)
    controller.activate(node: tabs[1])
    engine?.navigate(try XCTUnwrap(controller.engineTab(of: tabs[1])),
                     to: URL(string: "https://me:secret@example.com/now")!)

    XCTAssertTrue(controller.validateMenuItem(shareItem()))
    controller.shareCurrentPage(nil)

    let request = try XCTUnwrap(requests.first)
    XCTAssertEqual(request.links, [Self.url("now")], "without the name and password")
    XCTAssertEqual(request.edge, .maxX)
    XCTAssertEqual(request.rect.minY, try rowRect(tabs[1], in: request.view).minY, accuracy: 0.5)
  }

  /// In a split the focused pane's page.
  func testTheMenuSharesTheFocusedPane() throws {
    var sidebar = SidebarModel.Sidebar()
    let space = sidebar.addSpace(title: "Work")
    let split = try sidebar.addSplit(orientation: .horizontal, widthFactors: [0.5, 0.5], in: .today(space))
    let panes = try (0..<2).map { try sidebar.addTab(url: Self.url("s\($0)"), title: "S\($0)", in: .split(split)) }
    let controller = try show(sidebar)
    controller.activate(node: panes[1])
    controller.shareCurrentPage(nil)
    controller.rootView.sidebarVisible = false
    controller.shareCurrentPage(nil)

    XCTAssertEqual(requests.map(\.links), [[Self.url("s1")], [Self.url("s1")]])
    let root = controller.rootView
    let pane = root.convert(root.split.paneCards[1].frame, from: root.split)
    XCTAssertEqual(requests[1].rect.midX, pane.midX, accuracy: 1, "at that pane's top edge")
  }

  /// Without a row on screen the sheet opens below the top edge of the page, in the middle.
  func testWithTheSidebarHiddenTheMenuSharesAtTheTopOfThePage() throws {
    var sidebar = SidebarModel.Sidebar()
    let space = sidebar.addSpace(title: "Work")
    let tab = try sidebar.addTab(url: Self.url("t"), title: "T", in: .today(space))
    let controller = try show(sidebar)
    controller.activate(node: tab)
    controller.rootView.sidebarVisible = false
    controller.shareCurrentPage(nil)

    let request = try XCTUnwrap(requests.first)
    let card = controller.rootView.card.frame
    XCTAssertTrue(request.view === controller.rootView)
    XCTAssertEqual(request.rect.midX, card.midX, accuracy: 1)
    XCTAssertEqual(request.rect.minY, card.minY)
    XCTAssertEqual(request.edge, .maxY, "downwards in a flipped view")
  }

  func testTheMenuItemIsOffWithoutAWebLink() throws {
    var sidebar = SidebarModel.Sidebar()
    let space = sidebar.addSpace(title: "Work")
    let tab = try sidebar.addTab(url: URL(string: "about:blank")!, title: "B", in: .today(space))
    let controller = try show(sidebar)
    controller.activate(node: tab)

    XCTAssertFalse(controller.validateMenuItem(shareItem()))
    controller.shareCurrentPage(nil)
    XCTAssertTrue(requests.isEmpty)
  }

  /// An open Peek is the page the user looks at: its link, at its own top edge, not the source's at the row.
  func testTheMenuSharesAnOpenPeek() throws {
    var sidebar = SidebarModel.Sidebar()
    let space = sidebar.addSpace(title: "Work")
    let tab = try sidebar.addTab(url: Self.url("source"), title: "S", in: .today(space))
    let controller = try show(sidebar)
    controller.activate(node: tab)
    controller.peek.open(Self.url("peek"), from: try XCTUnwrap(controller.engineTab(of: tab)))
    controller.peek.animator.settleNow()
    XCTAssertTrue(controller.validateMenuItem(shareItem()))
    controller.shareCurrentPage(nil)

    let request = try XCTUnwrap(requests.first)
    let card = try XCTUnwrap(controller.peek.overlay).card
    let peek = card.convert(card.bounds, to: controller.rootView)
    XCTAssertEqual(request.links, [Self.url("peek")])
    XCTAssertEqual(request.rect.midX, peek.midX, accuracy: 1)
    XCTAssertEqual(request.rect.minY, peek.minY, accuracy: 0.5)
    XCTAssertEqual(request.edge, .maxY)
  }

  /// A window that closes takes its open share sheet with it. The window's own path to the sheet runs here; only the
  /// sheet is replaced.
  func testClosingTheWindowClosesTheSheet() throws {
    var sidebar = SidebarModel.Sidebar()
    let space = sidebar.addSpace(title: "Work")
    let tab = try sidebar.addTab(url: Self.url("1"), title: "1", in: .today(space))
    let controller = try show(sidebar, replacesPicker: false)
    var shown = 0, dismissed = 0
    controller.systemSharePicker = SystemSharePicker(present: { _, _ in shown += 1 }, dismiss: { _ in dismissed += 1 })
    try choose("Share", on: tab)
    XCTAssertEqual([shown, dismissed], [1, 0])

    controller.close()
    XCTAssertEqual([shown, dismissed], [1, 1])
  }

  /// A page of an incognito window has no row, and Share works there too.
  func testTheMenuSharesAPrivatePage() throws {
    var sidebar = SidebarModel.Sidebar()
    _ = sidebar.addSpace(title: "Work")
    let controller = try show(sidebar)
    controller.makeIncognito()
    controller.openPrivately(Self.url("private"))
    XCTAssertTrue(controller.validateMenuItem(shareItem()))
    controller.shareCurrentPage(nil)

    XCTAssertEqual(requests.map(\.links), [[Self.url("private")]])
    XCTAssertEqual(requests.first?.edge, .maxY)
  }
}
