import AppKit
@testable import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// #883: sequences around a main window close that waits at a leave-site prompt: mixed Leave and Stay, a page that
/// changes windows meanwhile, a Peek that holds the close, and a close right after Cmd-W. On `InMemoryEngine`, which
/// prompts one page at a time as Chromium does.
@MainActor
final class WindowCloseSequenceTests: XCTestCase {
  private var sets: [ShellWindowSet] = []

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  // XCTest keeps each test case object until the run ends: release the windows too, not only hide them (#805).
  override func tearDown() async throws {
    for set in sets { for controller in set.controllers { controller.close() } }
    for set in sets { set.closeAllForTesting() }
    sets = []
  }

  @MainActor
  private final class Fixture {
    let world: EngineWorld
    let source: ModelSidebarSource
    let engine = InMemoryEngine()
    let set: ShellWindowSet
    let window: ShellWindowController
    var hidden: [NodeID] = []

    init() throws {
      world = try EngineWorld.make()
      source = ModelSidebarSource(sidebar: world.sidebar, now: { EngineWorld.now })
      engine.reportsLeaveSiteDialogs = true
      set = ShellWindowSet(engine: engine, sidebar: source, hostLookup: { [engine] in engine.host(of: $0) })
      window = set.openWindow(opensFirstTab: false)
      window.onArchive = { [source] in source.archive($0, reason: .manual, at: EngineWorld.now) }
      window.onTabHidden = { [weak self] in self?.hidden.append($0) }
    }

    /// Loads `nodes` in the first window, the last one shown, and returns their tabs.
    func load(_ nodes: [NodeID]) throws -> [TabID] {
      try nodes.map {
        window.activate(node: $0)
        return try XCTUnwrap(window.engineTab(of: $0))
      }
    }

    /// A page the engine opens on its own keeps its tab only in a window that is not closing.
    func adoptsAnEnginePage() throws -> Bool {
      let tab = engine.engineCreateTab(url: EngineWorld.url("later"), in: try XCTUnwrap(window.engineWindow))
      return engine.snapshot(of: tab) != nil
    }
  }

  private func makeFixture() throws -> Fixture {
    let fixture = try Fixture()
    sets.append(fixture.set)
    return fixture
  }

  // MARK: Mixed Leave and Stay

  func testStayAfterALeaveKeepsTheWindowAndEveryPage() throws {
    let f = try makeFixture()
    let tabs = try f.load([f.world.today[0], f.world.today[1]])
    for tab in tabs { f.engine.holdClose(tab) }
    f.hidden = []
    f.window.window?.performClose(nil)
    XCTAssertEqual(f.window.currentTab, tabs[1], "the shown page is asked first")

    XCTAssertTrue(f.engine.answerDialog(tabs[1], accept: true))
    XCTAssertTrue(f.window.isWindowCloseRequested, "the other page is still asked")
    XCTAssertEqual(f.window.currentTab, tabs[0], "and shown for it")
    f.hidden = []                                             // a page that made way for the next prompt was hidden
    XCTAssertTrue(f.engine.answerDialog(tabs[0], accept: false))

    XCTAssertEqual(f.window.lifecycle.phase, .open)
    XCTAssertEqual(f.window.lifecycle.log, ["open -> closeRequested", "closeRequested -> open"])
    XCTAssertEqual(f.hidden, [], "nothing is stamped by a cancelled close")
    for (node, tab) in zip(f.world.today, tabs) {
      XCTAssertEqual(f.window.engineTab(of: node), tab)
      XCTAssertEqual(f.engine.snapshot(of: tab)?.isClosing, false)
      XCTAssertNotNil(f.source.node(node))
    }
    XCTAssertTrue(try f.adoptsAnEnginePage())
  }

  func testLeaveAfterAStayIsAFreshClose() throws {
    let f = try makeFixture()
    let tabs = try f.load([f.world.today[0], f.world.today[1]])
    for tab in tabs { f.engine.holdClose(tab) }
    f.window.window?.performClose(nil)
    XCTAssertTrue(f.engine.answerDialog(tabs[1], accept: false))
    f.window.window?.performClose(nil)
    XCTAssertTrue(f.window.isWindowCloseRequested)
    XCTAssertTrue(f.engine.answerDialog(tabs[1], accept: true))
    f.hidden = []
    XCTAssertTrue(f.engine.answerDialog(tabs[0], accept: true))

    XCTAssertTrue(f.window.isClosed)
    XCTAssertEqual(f.hidden, [f.world.today[0]], "the shown page is stamped once")
  }

  // MARK: Handoff during a held close

  func testAPageHandedOverDuringAHeldCloseStaysInTheOtherWindow() throws {
    for leaves in [true, false] {
      let f = try makeFixture()
      let tabs = try f.load([f.world.today[0], f.world.today[1]])
      f.engine.holdClose(tabs[1])
      f.window.window?.performClose(nil)
      f.window.activate(node: f.world.today[0])               // the prompt covers its own page only
      let other = f.set.openWindow(opensFirstTab: false)
      other.activate(node: f.world.today[0])
      f.hidden = []
      XCTAssertEqual(other.currentTab, tabs[0], "the page moved over")
      XCTAssertNil(f.window.currentTab, "the placeholder stays, over the engine's own pick")
      XCTAssertTrue(f.window.isWindowCloseRequested, "the move is no answer to the prompt")

      XCTAssertTrue(f.engine.answerDialog(tabs[1], accept: leaves))

      XCTAssertEqual(f.window.isClosed, leaves)
      XCTAssertFalse(f.window.isWindowCloseRequested)
      XCTAssertFalse(other.isClosed)
      XCTAssertEqual(other.currentTab, tabs[0])
      XCTAssertNotNil(f.engine.snapshot(of: tabs[0]))
      XCTAssertEqual(f.hidden, [], "the answer stamps no page that is shown elsewhere")
    }
  }

  func testTheHeldPageIsNotHandedOver() throws {
    let f = try makeFixture()
    let tab = try f.load([f.world.today[0]])[0]
    f.engine.holdClose(tab)
    f.window.window?.performClose(nil)
    let other = f.set.openWindow(opensFirstTab: false)
    other.activate(node: f.world.today[0])
    XCTAssertNil(other.currentTab)
    XCTAssertEqual(f.window.currentTab, tab)
    XCTAssertTrue(f.window.isWindowCloseRequested)
    XCTAssertTrue(f.engine.answerDialog(tab, accept: true))
    XCTAssertTrue(f.window.isClosed)
    XCTAssertFalse(other.isClosed)
  }

  // MARK: A Peek holds the close

  func testStayOnAPeekCancelsTheWindowClose() throws {
    let f = try makeFixture()
    let source = try f.load([f.world.pinned])[0]
    f.window.peek.open(EngineWorld.url("peeked"), from: source)
    let peeked = try XCTUnwrap(f.window.peek.session?.tab)
    f.engine.holdClose(peeked)
    f.window.window?.performClose(nil)
    XCTAssertTrue(f.window.isWindowCloseRequested)

    XCTAssertTrue(f.engine.answerDialog(peeked, accept: false))

    XCTAssertFalse(f.window.isWindowCloseRequested)
    XCTAssertTrue(try f.adoptsAnEnginePage())
  }

  // MARK: A close right after Cmd-W

  /// Cmd-W closed the shown page and the engine reported no pick of its own, so the shell still expects one. The
  /// window close then shows another page for its prompt: that is not the expected pick, and the page stays shown.
  func testThePromptedPageStaysShownRightAfterCmdW() throws {
    let f = try makeFixture()
    f.window.scheduleReactivationLapse = { _, _ in }          // the grace lasts for the whole test
    f.engine.activatesSuccessorBeforeReportingClose = true
    let tabs = try f.load([f.world.today[0], f.world.today[2], f.world.today[1]])
    f.engine.holdClose(tabs[0])
    f.engine.holdClose(tabs[2])
    f.window.closeTab(nil)
    XCTAssertTrue(f.engine.answerDialog(tabs[2], accept: true))
    XCTAssertEqual(f.window.currentTab, tabs[1])
    XCTAssertTrue(f.window.expectsEngineReactivation)

    f.window.window?.performClose(nil)

    XCTAssertEqual(f.window.currentTab, tabs[0], "the page with the prompt is shown")
    XCTAssertEqual(f.engine.activeTab(in: try XCTUnwrap(f.window.engineWindow)), tabs[0])
  }

  // MARK: A window closed directly

  /// The window went without the engine's word, with its close still waiting or never asked for: a page the engine
  /// opens in the engine window left behind gets no row.
  func testAPageOpenedInAClosedWindowGetsNoRow() throws {
    for waits in [true, false] {
      let f = try makeFixture()
      let tab = try f.load([f.world.today[0]])[0]
      f.engine.holdClose(tab)
      if waits { f.window.window?.performClose(nil) }
      f.window.close()
      XCTAssertTrue(f.window.isClosed)
      let rows = f.source.children(of: .today(f.world.space))

      XCTAssertFalse(try f.adoptsAnEnginePage())

      XCTAssertEqual(f.source.children(of: .today(f.world.space)), rows)
    }
  }
}
