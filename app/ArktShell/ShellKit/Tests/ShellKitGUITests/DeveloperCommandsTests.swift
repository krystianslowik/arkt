import AppKit
import EngineAPI
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// View > Developer's site commands (#630): listed only for an engine that has them, enabled by the page, and run on
/// the tab the engine has active in the window.
@MainActor
final class DeveloperCommandsTests: XCTestCase {
  private static let titles = ["Clear Cookies and Refresh", "Clear Cache and Refresh", "Network Inspector"]
  private var controllers: [ShellWindowController] = []

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  override func tearDown() async throws {
    controllers.forEach { $0.close() }
    controllers = []
  }

  private func developerMenu(_ hasDeveloperCommands: Bool) throws -> NSMenu {
    let menu = MainMenu.make(commands: AppCommands(), hasDeveloperCommands: hasDeveloperCommands).menu
    let view = try XCTUnwrap(menu.items.first { $0.title == "View" }?.submenu)
    return try XCTUnwrap(view.items.first { $0.title == "Developer" }?.submenu)
  }

  private func makeWindow(_ addresses: [String]) throws -> (ShellWindowController, InMemoryEngine, [UUID]) {
    let engine = InMemoryEngine()
    let sidebar = StubSidebar()
    let space = sidebar.addSpace(title: "Work")
    let nodes = try addresses.map {
      sidebar.addTab(url: try XCTUnwrap(URL(string: $0)), title: "Page", in: .today(space))
    }
    let controller = ShellWindowController(engine: engine, sidebar: sidebar)
    controllers.append(controller)
    return (controller, engine, nodes)
  }

  // MARK: The menu

  func testTheItemsAreListedOnlyForAnEngineThatHasThem() throws {
    XCTAssertTrue(try developerMenu(false).items.allSatisfy { !Self.titles.contains($0.title) })
    XCTAssertFalse(try XCTUnwrap(developerMenu(false).items.last).isSeparatorItem)

    let items = try developerMenu(true).items
    XCTAssertEqual(items.suffix(3).map(\.title), Self.titles)
    XCTAssertTrue(items[items.count - 4].isSeparatorItem)
    for item in items.suffix(3) {
      XCTAssertEqual(item.keyEquivalent, "", item.title)
      XCTAssertNil(item.target, item.title)
      let action = try XCTUnwrap(item.action)
      XCTAssertFalse(NSWindow.instancesRespond(to: action), item.title)
      XCTAssertTrue(ShellWindowController.instancesRespond(to: action), item.title)
      XCTAssertTrue(LittleArktWindowController.instancesRespond(to: action), item.title)
    }
  }

  /// The editor's catalog is made before the engine is known, so it always has them; Settings lists what the menu has.
  func testTheShortcutCatalogKnowsThemWithoutAKey() {
    let menu = MainMenu.make(commands: AppCommands(), hasDeveloperCommands: true).menu
    let found = ShortcutCatalog.definitions(from: menu).filter { Self.titles.contains($0.title) }
    XCTAssertEqual(found.map(\.id.rawValue),
                   ["clearSiteCookiesAndReload", "clearSiteCacheAndReload", "openNetworkInspector"])
    XCTAssertTrue(found.allSatisfy { $0.defaultBinding == nil })
  }

  // MARK: Enabled

  func testTheClearsNeedAWebsiteAndTheInspectorAPage() throws {
    let (controller, engine, nodes) = try makeWindow(["https://fieldguide.example/", "chrome://version"])
    let items = try developerMenu(true).items.suffix(3)
    func enabled() -> [Bool] { items.map(controller.validateMenuItem) }

    controller.activate(node: nodes[0])
    XCTAssertEqual(enabled(), [false, false, false], "an engine without the commands")
    engine.developerCommands = InMemoryDeveloperCommands(engine: engine)
    XCTAssertEqual(enabled(), [true, true, true])
    controller.activate(node: nodes[1])
    XCTAssertEqual(enabled(), [false, false, true])
  }

  /// A private window's pages are on the normal profile (#557): a clear there would sign the user out everywhere.
  func testAPrivateWindowHasOnlyTheInspector() throws {
    for incognito in [true, false] {
      let (controller, engine, _) = try makeWindow([])
      let commands = InMemoryDeveloperCommands(engine: engine)
      engine.developerCommands = commands
      if incognito { controller.makeIncognito() } else { controller.makeBlank() }
      controller.openPrivately(try XCTUnwrap(URL(string: "https://fieldguide.example/")), inNewPage: true)
      XCTAssertEqual(try developerMenu(true).items.suffix(3).map(controller.validateMenuItem), [false, false, true])
      XCTAssertNil(controller.developerCommands.clearCookies())
      XCTAssertNil(controller.developerCommands.clearCache())
      XCTAssertEqual(commands.calls, [])
    }
  }

  func testWithoutATabNothingIsEnabled() throws {
    let (controller, engine, _) = try makeWindow([])
    engine.developerCommands = InMemoryDeveloperCommands(engine: engine)
    XCTAssertEqual(try developerMenu(true).items.suffix(3).map(controller.validateMenuItem), [false, false, false])
    controller.clearSiteCookiesAndReload(nil)
    XCTAssertEqual((engine.developerCommands as? InMemoryDeveloperCommands)?.calls, [])
  }

  /// An empty Space shows no page, while the engine keeps the last one active: a clear would sign the user out of a
  /// site that is nowhere to be seen.
  func testInAnEmptySpaceNothingIsEnabled() throws {
    let engine = InMemoryEngine(), sidebar = StubSidebar()
    let space = sidebar.addSpace(title: "Work"), empty = sidebar.addSpace(title: "Empty")
    let url = try XCTUnwrap(URL(string: "https://fieldguide.example/"))
    let node = sidebar.addTab(url: url, title: "Page", in: .today(space))
    let controller = ShellWindowController(engine: engine, sidebar: sidebar)
    controllers.append(controller)
    let commands = InMemoryDeveloperCommands(engine: engine)
    engine.developerCommands = commands
    let items = try developerMenu(true).items.suffix(3)
    controller.activate(node: node)
    let tab = try XCTUnwrap(controller.engineTab(of: node)), window = try XCTUnwrap(controller.engineWindow)
    XCTAssertEqual(items.map(controller.validateMenuItem), [true, true, true])

    controller.sidebarController.showSpace(empty)
    XCTAssertNil(controller.currentTab, "fixture: no page is shown")
    XCTAssertEqual(engine.latestActiveTab(in: window), tab, "fixture: the engine keeps its page")
    XCTAssertEqual(items.map(controller.validateMenuItem), [false, false, false])
    XCTAssertNil(controller.developerCommands.clearCookies())
    XCTAssertNil(controller.developerCommands.clearCache())
    controller.openNetworkInspector(nil)
    XCTAssertEqual(commands.calls, [])

    controller.sidebarController.showSpace(space)
    controller.activate(node: node)
    XCTAssertEqual(items.map(controller.validateMenuItem), [true, true, true])
  }

  // MARK: Run

  func testEachCommandRunsOnTheActiveTabAndTheClearReloadsIt() async throws {
    let (controller, engine, nodes) = try makeWindow(["https://fieldguide.example/", "https://atlas.example/"])
    let commands = InMemoryDeveloperCommands(engine: engine)
    engine.developerCommands = commands
    commands.hostsWithCookies = ["fieldguide.example", "atlas.example"]
    commands.hostsWithCache = ["fieldguide.example", "atlas.example"]
    controller.activate(node: nodes[0])
    controller.activate(node: nodes[1])
    let tab = try XCTUnwrap(controller.engineTab(of: nodes[1]))
    engine.finishLoad(tab, title: "Atlas")

    await controller.developerCommands.clearCookies()?.value
    XCTAssertEqual(commands.hostsWithCookies, ["fieldguide.example"])
    XCTAssertEqual(engine.snapshot(of: tab)?.isLoading, true)
    engine.finishLoad(tab, title: "Atlas")
    await controller.developerCommands.clearCache()?.value
    XCTAssertEqual(commands.hostsWithCache, ["fieldguide.example"])
    controller.openNetworkInspector(nil)
    XCTAssertEqual(commands.calls, [.clearCookies(tab), .clearCache(tab), .networkInspector(tab)])
  }

  /// A tab the engine has active and the shell does not show is left alone. `PeekWindowTests` has the Peek case.
  func testATabTheShellDoesNotShowIsLeftAlone() throws {
    let (controller, engine, nodes) = try makeWindow(["https://fieldguide.example/"])
    let commands = InMemoryDeveloperCommands(engine: engine)
    engine.developerCommands = commands
    controller.activate(node: nodes[0])
    let window = try XCTUnwrap(controller.engineWindow)
    let other = engine.createTab(url: URL(string: "https://atlas.example/"), in: window)
    engine.activateTab(other)
    XCTAssertEqual(engine.latestActiveTab(in: window), other, "fixture: the engine has it active")
    XCTAssertNotEqual(controller.frontPage, other, "fixture: the shell does not show it")
    XCTAssertEqual(try developerMenu(true).items.suffix(3).map(controller.validateMenuItem), [false, false, false])
    controller.openNetworkInspector(nil)
    XCTAssertEqual(commands.calls, [])
  }
}
