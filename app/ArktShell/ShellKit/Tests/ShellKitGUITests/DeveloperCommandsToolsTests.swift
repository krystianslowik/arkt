import AppKit
import EngineAPI
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// View > Developer's site commands (#630) together with Developer Tools (#996): where Network Inspector puts the
/// tools, who has the keyboard, and that a clear leaves open tools alone.
@MainActor
final class DeveloperCommandsToolsTests: DockedToolsTestCase {
  private var commands: InMemoryDeveloperCommands!

  override func setUp() async throws {
    try await super.setUp()
    commands = InMemoryDeveloperCommands(engine: engine)
    engine.developerCommands = commands
  }

  override func tearDown() async throws {
    commands = nil
    try await super.tearDown()
  }

  func testNetworkInspectorDocksTheToolsAndGivesThemTheKeyboard() throws {
    let controller = makeWindow()
    let tab = try shown(controller, world.today[0])
    controller.openNetworkInspector(nil)
    layout(controller)
    let tools = try XCTUnwrap(engine.inMemoryTools(of: tab))
    try assertFits(controller.rootView.card, tab, "opened by the menu item")
    XCTAssertTrue(controller.window?.firstResponder === tools.view)
  }

  /// Open tools keep their side and panel; the keyboard goes from the page to them.
  func testNetworkInspectorBringsOpenToolsForward() throws {
    let controller = makeWindow()
    let tab = try shown(controller, world.today[0])
    engine.dockTools(of: tab, .bottom, length: 220)
    let tools = try XCTUnwrap(engine.inMemoryTools(of: tab))
    engine.focusPage(of: tab)
    controller.window?.makeFirstResponder(try page(tab))
    XCTAssertFalse(controller.window?.firstResponder === tools.view)
    controller.openNetworkInspector(nil)
    XCTAssertTrue(engine.inMemoryTools(of: tab) === tools)
    XCTAssertEqual(tools.side, .bottom)
    XCTAssertTrue(controller.window?.firstResponder === tools.view)
  }

  /// In a split the commands act on the pane in front, and the tools' keyboard makes theirs that one.
  func testTheCommandsActOnThePaneWhoseToolsHaveTheKeyboard() async throws {
    let controller = makeWindow()
    let first = try shown(controller, world.panes[0])
    let second = try XCTUnwrap(controller.engineTab(of: world.panes[1]))
    engine.dockTools(of: second, .bottom)
    layout(controller)
    controller.window?.makeFirstResponder(try XCTUnwrap(engine.inMemoryTools(of: second)).view)
    controller.openNetworkInspector(nil)
    await controller.developerCommands.clearCache()?.value
    XCTAssertEqual(commands.calls, [.networkInspector(second), .clearCache(second)])
    XCTAssertFalse(engine.hasOpenTools(first))
  }

  /// The reload after a clear is a reload like any other: the tools keep their place and the keyboard.
  func testAClearLeavesOpenToolsAndTheirKeyboard() async throws {
    let controller = makeWindow()
    let tab = try shown(controller, world.today[0])
    engine.navigate(tab, to: try XCTUnwrap(URL(string: "https://fieldguide.example/")))
    engine.finishLoad(tab, title: "Field Guide")
    engine.dockTools(of: tab, .right)
    let tools = try XCTUnwrap(engine.inMemoryTools(of: tab))
    XCTAssertTrue(controller.window?.firstResponder === tools.view)
    await controller.developerCommands.clearCookies()?.value
    XCTAssertEqual(engine.snapshot(of: tab)?.isLoading, true)
    engine.finishLoad(tab, title: "Field Guide")
    layout(controller)
    XCTAssertTrue(engine.inMemoryTools(of: tab) === tools)
    XCTAssertTrue(controller.window?.firstResponder === tools.view)
    try assertFits(controller.rootView.card, tab, "after the reload")
  }

  /// A Peek's tools never dock, also by this way.
  func testNetworkInspectorOfAPeekOpensAWindowOfItsOwn() throws {
    let controller = makeWindow()
    controller.peek.animator.drivesDisplayLink = false
    let source = try shown(controller, world.today[0])
    controller.peek.open(EngineWorld.url("peeked"), from: source)
    controller.peek.animator.settleNow()
    let peek = try XCTUnwrap(controller.peek.session).tab
    controller.openNetworkInspector(nil)
    XCTAssertEqual(commands.calls, [.networkInspector(peek)])
    XCTAssertTrue(engine.hasOpenTools(peek))
    XCTAssertNil(engine.inMemoryTools(of: peek))
    XCTAssertFalse(engine.hasOpenTools(source))
  }

  // MARK: Little Arkt

  private static let items = [#selector(ShellWindowController.clearSiteCookiesAndReload(_:)),
                              #selector(ShellWindowController.clearSiteCacheAndReload(_:)),
                              #selector(ShellWindowController.openNetworkInspector(_:))]
    .map { NSMenuItem(title: "", action: $0, keyEquivalent: "") }

  private func openLittleArkt() throws -> (LittleArktWindowController, TabID) {
    let set = makeSet()
    set.littleArktReduceMotion = { true }
    let little = set.openLittleArkt(url: try XCTUnwrap(URL(string: "https://fieldguide.example/")))
    let tab = try XCTUnwrap(engine.tabIDs.last)
    engine.finishLoad(tab, title: "Field Guide")
    return (little, tab)
  }

  /// The commands act on Little Arkt's page. Its tools never dock, also by this way.
  func testTheCommandsInLittleArkt() async throws {
    let (little, tab) = try openLittleArkt()
    defer { little.window.close() }
    XCTAssertEqual(Self.items.map(little.validateMenuItem), [true, true, true])
    little.openNetworkInspector(nil)
    XCTAssertTrue(engine.hasOpenTools(tab))
    XCTAssertNil(engine.inMemoryTools(of: tab))
    commands.hostsWithCookies = ["fieldguide.example"]
    await little.developerCommands.clearCookies()?.value
    XCTAssertTrue(commands.hostsWithCookies.isEmpty)
    XCTAssertTrue(engine.hasOpenTools(tab))
  }

  private func makeSheet() -> NSWindow {
    let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: .titled,
                         backing: .buffered, defer: true)
    sheet.isReleasedWhenClosed = false
    return sheet
  }

  /// A sheet on the window is answered first.
  func testASheetOnABrowserWindowTurnsTheCommandsOff() throws {
    let controller = makeWindow()
    let tab = try shown(controller, world.today[0])
    engine.navigate(tab, to: try XCTUnwrap(URL(string: "https://fieldguide.example/")))
    let window = try XCTUnwrap(controller.window), sheet = makeSheet()
    XCTAssertEqual(Self.items.map(controller.validateMenuItem), [true, true, true])
    window.beginSheet(sheet)
    XCTAssertEqual(Self.items.map(controller.validateMenuItem), [false, false, false])
    window.endSheet(sheet)
    XCTAssertEqual(Self.items.map(controller.validateMenuItem), [true, true, true])
  }

  func testASheetOnLittleArktTurnsTheCommandsOff() throws {
    let (little, _) = try openLittleArkt()
    defer { little.window.close() }
    let sheet = makeSheet()
    little.window.beginSheet(sheet)
    XCTAssertEqual(Self.items.map(little.validateMenuItem), [false, false, false])
    little.window.endSheet(sheet)
    XCTAssertEqual(Self.items.map(little.validateMenuItem), [true, true, true])
  }

  /// In a private window the tools dock as for any page. `DeveloperCommandsTests` has the clears, which are off there.
  func testNetworkInspectorInAPrivateWindow() throws {
    let controller = makeWindow()
    controller.makeIncognito()
    controller.sidebarController.view.privatePages.reduceMotion = { true }
    controller.openPrivately(try XCTUnwrap(URL(string: "https://fieldguide.example/")))
    layout(controller)
    let tab = try XCTUnwrap(controller.currentTab)
    engine.finishLoad(tab, title: "Field Guide")
    controller.openNetworkInspector(nil)
    layout(controller)
    try assertFits(controller.rootView.card, tab, "a private page")
    XCTAssertEqual(commands.calls, [.networkInspector(tab)])
  }
}
