import AppKit
@testable import CoreBridge
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// The commands of the menu of a Space (#1271) act on the clicked Space, here mostly one that is not the current one:
/// only New Tab, New Folder and Rename go there first, and New Space to the new one. The window stays off screen.
@MainActor
final class SpaceMenuCommandTests: XCTestCase {
  private var source: ModelSidebarSource!
  private var controller: ShellWindowController!
  private let engine = InMemoryEngine()
  private let board = NSPasteboard.withUniqueName()
  private var prompts: [SpaceRemovalPrompt] = []
  private var removed: [SpaceID] = []
  private var archived: [NodeID] = []
  private var home: SpaceID!, work: SpaceID!, reading: SpaceID!
  private var pin: NodeID!, foldered: NodeID!, today: NodeID!

  /// Home (one Today tab, current), Work (a pinned tab, a folder with one, a Today tab), Reading (empty).
  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    var sidebar = SidebarModel.Sidebar()
    home = sidebar.addSpace(title: "Home")
    _ = try sidebar.addTab(url: Self.url("home"), title: "Home page", in: .today(home))
    work = sidebar.addSpace(title: "Work")
    pin = try sidebar.addTab(url: Self.url("pin"), title: "Pin", in: .pinned(work))
    let folder = try sidebar.addFolder(title: "Folder", in: .pinned(work))
    foldered = try sidebar.addTab(url: Self.url("foldered"), title: "Foldered", in: .folder(folder))
    today = try sidebar.addTab(url: Self.url("today"), title: "Today", in: .today(work))
    reading = sidebar.addSpace(title: "Reading")
    source = ModelSidebarSource(sidebar: sidebar)
    controller = ShellWindowController(engine: engine, sidebar: source)
    controller.window?.setFrame(NSRect(x: 0, y: 0, width: 1200, height: 800), display: false)
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    controller.linkPasteboard = board
    controller.onRemoveSpace = { [unowned self] in removed.append($0) }
    controller.onArchive = { [unowned self] in archived += $0 }
    controller.confirmSpaceRemoval = { [unowned self] prompt, answer in
      prompts.append(prompt)
      answer(true)
    }
    XCTAssertEqual(controller.currentSpace, home)
  }

  override func tearDown() async throws {
    for id in engine.windowIDs { engine.closeWindow(id) }        // the engine keeps each window's host (#805)
    controller.close()
    controller = nil
    source = nil
    board.releaseGlobally()
  }

  private static func url(_ path: String) -> URL { URL(string: "https://example.com/\(path)")! }

  private func run(_ action: SpaceMenuAction, on space: SpaceID) { controller.perform(.space(action, space)) }

  private func navigate(_ node: NodeID, to path: String) throws {
    controller.activate(node: node)
    let tab = try XCTUnwrap(controller.tabsByNode[node])
    engine.navigate(tab, to: Self.url(path))
    engine.finishLoad(tab, title: path)
  }

  // MARK: Goes to the Space first

  func testNewTabGoesToTheSpaceThenOpensTheCommandBar() {
    run(.newTab, on: work)
    XCTAssertEqual(controller.currentSpace, work)
    XCTAssertTrue(controller.commandBar.isVisible)
  }

  func testNewFolderOpensItsNameInThatSpaceEvenWhilePinnedIsCollapsed() throws {
    run(.setPinnedCollapsed(true), on: work)
    run(.newFolder, on: work)
    XCTAssertEqual(controller.currentSpace, work)
    let folder = try XCTUnwrap(source.children(of: .pinned(work)).last)
    guard case .folder? = source.node(folder) else { return XCTFail("no folder at the end of Pinned") }
    XCTAssertEqual(controller.sidebarController.currentPage?.outlineController.renamingNode, folder)
    XCTAssertTrue(source.children(of: .pinned(home)).isEmpty)
  }

  func testRenameOpensTheNameOfThatSpace() {
    run(.rename, on: work)
    XCTAssertEqual(controller.currentSpace, work)
    XCTAssertEqual(controller.sidebarController.currentPage?.isRenaming, true)
  }

  func testNewSpaceComesRightAfterTheClickedOne() throws {
    run(.newSpace, on: work)
    let new = try XCTUnwrap(controller.currentSpace)
    XCTAssertEqual(source.spaceOrder, [home, work, new, reading])
    XCTAssertEqual(controller.sidebarController.currentPage?.isRenaming, true)
  }

  // MARK: Stays where one is

  func testCollapsePinnedFoldsThatSpaceOnly() {
    run(.setPinnedCollapsed(true), on: work)
    XCTAssertEqual(controller.page(of: work)?.isPinnedCollapsed, true)
    XCTAssertEqual(controller.page(of: home)?.isPinnedCollapsed, false)
    XCTAssertEqual(controller.spaceMenuState(of: work).isPinnedCollapsed, true)
    XCTAssertEqual(controller.currentSpace, home)
  }

  func testResetPinnedTabsReachesFoldersOfThatSpace() throws {
    try navigate(pin, to: "pin/away")
    try navigate(foldered, to: "foldered/away")
    controller.sidebarController.showSpace(home)
    XCTAssertTrue(controller.spaceMenuState(of: work).canResetPinned)
    XCTAssertFalse(controller.spaceMenuState(of: home).canResetPinned)

    run(.resetPinnedTabs, on: work)

    XCTAssertEqual(engine.snapshot(of: try XCTUnwrap(controller.tabsByNode[pin]))?.url, Self.url("pin"))
    XCTAssertEqual(engine.snapshot(of: try XCTUnwrap(controller.tabsByNode[foldered]))?.url, Self.url("foldered"))
    XCTAssertFalse(controller.spaceMenuState(of: work).canResetPinned)
    XCTAssertEqual(controller.currentSpace, home)
  }

  func testClearTodayTabsArchivesThatSpacesTabs() {
    run(.clearToday, on: work)
    XCTAssertEqual(archived, [today])
    XCTAssertEqual(controller.currentSpace, home)
  }

  /// A Space whose only Today tab is on screen has nothing to clear.
  func testClearTodayTabsIsOffWhenItsOnlyTabIsOnScreen() throws {
    controller.activate(node: today)
    XCTAssertFalse(controller.spaceMenuState(of: work).canClearToday)
    XCTAssertTrue(controller.spaceMenuState(of: home).canClearToday)
    XCTAssertFalse(controller.spaceMenuState(of: reading).canClearToday)
  }

  func testCopyAllLinksTakesPinnedThenTodayWithFolders() {
    run(.copyAllLinks(markdown: false), on: work)
    XCTAssertEqual(board.string(forType: .string),
                   ["pin", "foldered", "today"].map { Self.url($0).absoluteString }.joined(separator: "\n"))
    run(.copyAllLinks(markdown: true), on: work)
    XCTAssertEqual(board.string(forType: .string)?.hasPrefix("[Pin](https://example.com/pin)"), true)
    XCTAssertFalse(controller.spaceMenuState(of: reading).hasTabs)
    XCTAssertEqual(controller.currentSpace, home)
  }

  func testMoveSwapsWithTheNeighbourAndTheEndsAreOff() {
    run(.moveLeft, on: work)
    XCTAssertEqual(source.spaceOrder, [work, home, reading])
    XCTAssertFalse(controller.spaceMenuState(of: work).canMoveLeft)
    XCTAssertTrue(controller.spaceMenuState(of: work).canMoveRight)
    run(.moveLeft, on: work)
    XCTAssertEqual(source.spaceOrder, [work, home, reading], "nothing at the end")
    run(.moveRight, on: work)
    run(.moveRight, on: work)
    XCTAssertEqual(source.spaceOrder, [home, reading, work])
    XCTAssertFalse(controller.spaceMenuState(of: work).canMoveRight)
    XCTAssertEqual(controller.currentSpace, home)
  }

  func testDeleteAsksAboutTheClickedSpace() {
    run(.delete, on: work)
    XCTAssertEqual(prompts, [SpaceRemovalPrompt(space: work, title: "Work", hasItems: true)])
    XCTAssertEqual(removed, [work])
    XCTAssertEqual(controller.currentSpace, home)
  }

  // MARK: State

  func testOnlyTheCurrentSpaceIsCurrentAndNeverOnTheBoard() {
    XCTAssertTrue(controller.spaceMenuState(of: home).isCurrent)
    XCTAssertFalse(controller.spaceMenuState(of: work).isCurrent)
    let onBoard = controller.spaceMenuState(of: home, onBoard: true)
    XCTAssertFalse(onBoard.isCurrent)
    XCTAssertNil(onBoard.isPinnedCollapsed)
  }

  /// The Space went away while its menu was open.
  func testAGoneSpaceDoesNothing() {
    for action in [SpaceMenuAction.newTab, .newFolder, .newSpace, .rename, .clearToday, .moveLeft, .delete] {
      run(action, on: UUID())
    }
    XCTAssertEqual(source.spaceOrder, [home, work, reading])
    XCTAssertEqual(controller.currentSpace, home)
    XCTAssertFalse(controller.commandBar.isVisible)
    XCTAssertTrue(prompts.isEmpty)
  }

  // MARK: The menu at the name and at a dot

  private func dotMenu(_ index: Int) throws -> NSMenu {
    let dots = controller.sidebarController.view.spaceDots
    let frame = dots.dotFrame(index)
    let event = try XCTUnwrap(NSEvent.mouseEvent(
      with: .rightMouseDown, location: dots.convert(NSPoint(x: frame.midX, y: frame.midY), to: nil), modifierFlags: [],
      timestamp: 0, windowNumber: controller.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1,
      pressure: 1))
    return try XCTUnwrap(dots.menu(for: event), "no menu at dot \(index)")
  }

  func testADotsMenuIsAboutItsSpaceAndDoesNotGoThere() throws {
    let menu = try dotMenu(1)
    XCTAssertEqual(menu.accessibilityLabel(), "Work, Space Options")
    XCTAssertEqual(controller.currentSpace, home)
    menu.performActionForItem(at: menu.indexOfItem(withTitle: "Clear Today Tabs"))
    XCTAssertEqual(archived, [today])
    menu.performActionForItem(at: menu.indexOfItem(withTitle: "Move Right"))
    XCTAssertEqual(source.spaceOrder, [home, reading, work])
    XCTAssertEqual(controller.currentSpace, home)
  }

  func testTheNameAndTheDotOfASpaceHaveTheSameMenu() throws {
    let page = try XCTUnwrap(controller.page(of: home))
    XCTAssertEqual(try dotMenu(0).items.map(\.title), page.makeOptionsMenu().items.map(\.title))
    XCTAssertEqual(try dotMenu(2).items.filter { $0.isEnabled && !$0.isSeparatorItem }.map(\.title),
                   ["Icon", "Theme", "New Tab", "New Folder", "New Space", "Rename", "Move Left", "Delete Space..."])
  }

  func testCustomBringsTheKeptThemeBack() throws {
    let made = SpaceThemeInfo(baseColors: [.srgb(hex: 0x3A2E1C), .srgb(hex: 0x1E1F1B)], isDark: true)
    source.setTheme(work, to: made)
    source.pickTheme(work, SpaceThemeCatalog.defaultFamily.light)
    let theme = try XCTUnwrap(try dotMenu(1).item(withTitle: "Theme")?.submenu)
    XCTAssertEqual(theme.item(withTitle: "Custom")?.state, .off)
    theme.performActionForItem(at: theme.indexOfItem(withTitle: "Custom"))
    XCTAssertEqual(source.space(work)?.theme, made)
    XCTAssertNil(try dotMenu(0).item(withTitle: "Theme")?.submenu?.item(withTitle: "Custom"), "none was made there")
  }

  func testVoiceOverOpensTheMenuOfADot() async throws {
    let dots = controller.sidebarController.view.spaceDots
    let shown = expectation(description: "menu")
    dots.presentMenu = { menu, _, _ in
      XCTAssertEqual(menu.accessibilityLabel(), "Work, Space Options")
      shown.fulfill()
    }
    let element = try XCTUnwrap(dots.accessibilityChildren()?[1] as? SpaceDotElement)
    XCTAssertTrue(element.accessibilityPerformShowMenu())
    await fulfillment(of: [shown], timeout: 5)
    XCTAssertEqual(controller.currentSpace, home)
  }
}
