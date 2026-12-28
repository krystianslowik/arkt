import AppKit
@testable import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// The commands that act on a page are off and do nothing while the window shows none: in an empty Space, while a Peek
/// closes and in a Little Arkt window without its page. The engine would run them on the tab it has active, a page the
/// user cannot see. The items are the main menu's own, asked and performed on the window as the responder
/// chain would; the runner is never active.
@MainActor
final class PageCommandsTests: XCTestCase {
  private static let site = URL(string: "https://fieldguide.example/")!
  private var controllers: [ShellWindowController] = []
  private var sets: [ShellWindowSet] = []

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  override func tearDown() async throws {
    NSApp.mainMenu = nil
    controllers.forEach { $0.close() }
    controllers = []
    for set in sets {
      for little in set.littleArkts { little.window.close() }
      set.closeAllForTesting()
    }
    sets = []
  }

  // MARK: Which commands need a page

  /// Every command the shell has a name for, on purpose one by one: a new one has to be put on a side.
  func testEachCommandSaysWhetherItNeedsAPage() {
    let needs: Set<EngineCommand> = [
      .back, .forward, .reload, .stop, .reloadBypassingCache, .viewSource, .print, .savePage, .find, .findNext,
      .findPrevious, .zoomIn, .zoomReset, .zoomOut, .devTools, .console, .inspect,
    ]
    let known = Set(EngineCommand.all + PendingEngineCommands.all)
    XCTAssertEqual(known.filter(PageCommands.needsPage), needs)
    XCTAssertEqual(known.subtracting(needs), PageCommands.withoutPage)
    XCTAssertTrue(PageCommands.needsPage(EngineCommand(rawValue: 35000)), "an id without a name")
  }

  // MARK: An empty Space

  func testInAnEmptySpaceThePageCommandsAreOffAndDoNothing() throws {
    let world = try makeWorld()
    let window = try XCTUnwrap(world.controller.window as? ShellWindow)
    let items = commandItems()
    XCTAssertTrue(enabled(items, in: window).isSuperset(of: [.reload, .print, .zoomIn, .find, .devTools]))

    try world.showEmptySpace()
    XCTAssertEqual(enabled(items, in: window), [.history, .downloads])
    items.forEach { window.commandDispatch($0) }
    items.forEach { window.commandDispatchUsingKeyModifiers($0) }
    XCTAssertEqual(world.engine.executedCommands.map(\.command), [])
    XCTAssertFalse(world.controller.findBar.isOpen(world.tab))
    XCTAssertEqual(world.shownLibrary, [.history, .downloads, .history, .downloads], "these need no page")

    world.controller.sidebarController.showSpace(world.space)
    world.controller.activate(node: world.node)
    XCTAssertTrue(enabled(items, in: window).isSuperset(of: [.reload, .print, .zoomIn, .find, .devTools]))
    try send(.reload, in: items, to: window)
    XCTAssertEqual(world.engine.executedCommands.map(\.command), [.reload])
  }

  /// The keys go the same way: Cmd-R through the window and the main menu.
  func testInAnEmptySpaceCmdRReloadsNothing() throws {
    let world = try makeWorld()
    let window = try XCTUnwrap(world.controller.window as? ShellWindow)
    let menu = MainMenu.make(commands: AppCommands()).menu
    let view = try XCTUnwrap(menu.items.first { $0.title == "View" }?.submenu)
    view.items.filter { $0.action == #selector(ShellWindow.commandDispatch(_:)) }.forEach { $0.target = window }
    NSApp.mainMenu = menu
    let key = try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber,
      context: nil, characters: "r", charactersIgnoringModifiers: "r", isARepeat: false, keyCode: 15))
    /// AppKit's order: the window, then the main menu.
    func press() { _ = window.performKeyEquivalent(with: key) || menu.performKeyEquivalent(with: key) }
    press()
    XCTAssertEqual(world.engine.executedCommands.map(\.command), [.reload], "fixture: the key reaches the page")

    try world.showEmptySpace()
    press()
    XCTAssertEqual(world.engine.executedCommands.map(\.command), [.reload])
  }

  /// What else speaks of the page: nothing is left of the hidden one.
  func testInAnEmptySpaceTheAddressShareAndCopyHaveNoPage() throws {
    let world = try makeWorld()
    let controller = world.controller
    let titles = ["Share", "Copy URL", "Copy URL as Markdown", "Copy URL as Quote"]
    let items = allItems().filter { titles.contains($0.title) }
    XCTAssertEqual(items.count, titles.count, "fixture")
    XCTAssertEqual(items.map(controller.validateMenuItem), [true, true, true, true])
    XCTAssertEqual(controller.urlBar.url, Self.site)

    try world.showEmptySpace()
    XCTAssertEqual(items.map(controller.validateMenuItem), [false, false, false, false])
    XCTAssertNil(controller.urlBar.url)
    XCTAssertNil(controller.rootView.card.toolbar.urlBar.url)
    XCTAssertNil(controller.urlBar.siteSymbol)
    XCTAssertNil(controller.zoomPill.visibleTab)
    world.engine.zoomIn(world.tab)
    XCTAssertNil(controller.zoomPill.display, "a hidden page's zoom is not shown")
  }

  // MARK: Peek

  /// Open, the commands act on the Peek's page; from the moment it closes until it is gone the engine still has that
  /// page active, and nothing runs; then they act on the page under it.
  func testWhileAPeekClosesThePageCommandsAreOff() throws {
    let world = try makeWorld()
    let controller = world.controller, window = try XCTUnwrap(controller.window as? ShellWindow)
    controller.peek.reduceMotion = { false }
    controller.peek.animator.drivesDisplayLink = false
    controller.peek.announce = { _, _ in }
    controller.peek.scheduleClosedToast = { _, _ in }
    let reload = try XCTUnwrap(commandItems().first { $0.tag == EngineCommand.reload.rawValue })
    controller.peek.open(URL(string: "https://atlas.example/")!, from: world.tab)
    controller.peek.animator.settleNow()
    let peek = try XCTUnwrap(controller.peek.session?.tab)
    XCTAssertEqual(controller.commandPage, peek)
    XCTAssertTrue(window.validateUserInterfaceItem(reload))

    controller.peek.close(.keyboard)
    let engineWindow = try XCTUnwrap(controller.engineWindow)
    XCTAssertTrue(controller.peek.isClosing, "fixture: its motion runs")
    XCTAssertEqual(world.engine.latestActiveTab(in: engineWindow), peek, "fixture: the engine has it active")
    XCTAssertFalse(window.validateUserInterfaceItem(reload))
    window.commandDispatch(reload)
    XCTAssertEqual(world.engine.executedCommands.map(\.command), [])

    controller.peek.animator.settleNow()
    XCTAssertEqual(controller.commandPage, world.tab)
    XCTAssertTrue(window.validateUserInterfaceItem(reload))
  }

  // MARK: Little Arkt

  func testALittleArktWindowWithoutItsPageTurnsThePageCommandsOff() throws {
    let engine = InMemoryEngine()
    let source = ModelSidebarSource(sidebar: try EngineWorld.make().sidebar, now: { EngineWorld.now })
    let set = ShellWindowSet(engine: engine, sidebar: source, hostLookup: { [engine] in engine.host(of: $0) })
    set.littleArktReduceMotion = { true }
    set.littleArktConfigure = { $0.drivesDisplayLink = false }
    engine.windowHostProvider = { [weak set] request in
      guard let set else { preconditionFailure("the set outlives the test") }
      return set.host(for: request)
    }
    sets.append(set)
    let id = try XCTUnwrap(engine.openEngineWindow(EngineWindowRequest(
      kind: .page, bounds: nil, profile: EngineProfileID("default"), initialURL: Self.site, isPopup: true)))
    let little = try XCTUnwrap(set.littleArkts.first { $0.engineWindow == id })
    little.finishMotion()
    let items = commandItems()
    XCTAssertTrue(enabled(items, in: little.window).isSuperset(of: [.reload, .print, .zoomIn, .find]))
    XCTAssertEqual(little.commandPage, little.shownTab)
    let other = engine.createTab(url: URL(string: "https://atlas.example/"), in: id)
    XCTAssertNil(PageCommands.page(shown: other, in: id, of: engine), "a tab the engine does not have active")

    let bare = LittleArktWindowController(engine: engine, isPopup: false,
                                           frame: CGRect(x: 0, y: 0, width: 600, height: 500))
    defer { bare.window.close() }
    _ = engine.createWindow(host: bare.engineHost)
    XCTAssertNil(bare.shownTab, "fixture: its page has not come yet")
    XCTAssertEqual(bare.engineHost.forward?.validate(.reload), true, "fixture: the engine would take it")
    XCTAssertEqual(enabled(items, in: bare.window), [.history, .downloads])
    items.filter { PageCommands.needsPage(EngineCommand(rawValue: $0.tag)) }.forEach { bare.window.commandDispatch($0) }
    XCTAssertEqual(engine.executedCommands.map(\.command), [])
  }

  // MARK: Fixtures

  @MainActor
  private final class World {
    let engine = InMemoryEngine()
    let controller: ShellWindowController
    let space: UUID, empty: UUID, node: UUID
    var tab: TabID!
    var shownLibrary: [EngineCommand] = []

    init(site: URL) throws {
      let sidebar = StubSidebar()
      space = sidebar.addSpace(title: "Work")
      empty = sidebar.addSpace(title: "Empty")
      node = sidebar.addTab(url: site, title: "Page", in: .today(space))
      controller = ShellWindowController(engine: engine, sidebar: sidebar)
      controller.onShowLibrary = { [weak self] in self?.shownLibrary.append($0 == .history ? .history : .downloads) }
      controller.activate(node: node)
      tab = try XCTUnwrap(controller.currentTab)
    }

    func showEmptySpace() throws {
      controller.sidebarController.showSpace(empty)
      XCTAssertNil(controller.currentTab, "fixture: no page is shown")
      XCTAssertEqual(engine.latestActiveTab(in: try XCTUnwrap(controller.engineWindow)), tab,
                     "fixture: the engine keeps its page")
    }
  }

  private func makeWorld() throws -> World {
    let world = try World(site: Self.site)
    controllers.append(world.controller)
    return world
  }

  private func allItems(of menu: NSMenu? = nil) -> [NSMenuItem] {
    (menu ?? MainMenu.make(commands: AppCommands()).menu).items.flatMap { item in
      item.submenu.map { allItems(of: $0) } ?? [item]
    }
  }

  /// The main menu's page commands, the hidden second keys too.
  private func commandItems() -> [NSMenuItem] {
    allItems().filter { $0.action == #selector(ShellWindow.commandDispatch(_:)) && !$0.isHidden }
  }

  private func enabled(_ items: [NSMenuItem], in window: NSWindow) -> Set<EngineCommand> {
    Set(items.filter(window.validateUserInterfaceItem).map { EngineCommand(rawValue: $0.tag) })
  }

  private func send(_ command: EngineCommand, in items: [NSMenuItem], to window: ShellWindow) throws {
    window.commandDispatch(try XCTUnwrap(items.first { $0.tag == command.rawValue }))
  }
}
