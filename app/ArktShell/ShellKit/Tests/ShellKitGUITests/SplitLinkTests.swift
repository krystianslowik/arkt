import AppKit
@testable import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// Open Link in Split View from the page menu (#907): the engine asks with `.newSplitView` and no modifiers, and the
/// window opens the link in a pane right after the page it is on. InMemoryEngine stands in for the page menu.
@MainActor
final class SplitLinkTests: XCTestCase {
  private static let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
  private static let linked = URL(string: "https://atlas.example/lisbon")!

  /// A Space with one pinned tab and Today `[t0, split(panes)]`.
  @MainActor
  private final class Harness {
    let source: ModelSidebarSource
    let engine = InMemoryEngine()
    let controller: ShellWindowController
    let space: UUID
    let pinned: UUID
    let today: UUID
    let split: UUID
    let panes: [UUID]
    var refusals: [SplitEditError] = []

    init(panes count: Int = 2) throws {
      func url(_ path: String) -> URL { URL(string: "https://example.com/\(path)")! }
      var sidebar = SidebarModel.Sidebar()
      let space = sidebar.addSpace(title: "Work")
      pinned = try sidebar.addTab(url: url("pinned"), title: "Pinned", in: .pinned(space))
      today = try sidebar.addTab(url: url("today"), title: "Today", in: .today(space))
      let split = try sidebar.addSplit(orientation: .horizontal,
                                       widthFactors: Array(repeating: 1 / Double(count), count: count),
                                       in: .today(space))
      panes = try (0..<count).map { try sidebar.addTab(url: url("s\($0)"), title: "S\($0)", in: .split(split)) }
      self.space = space
      self.split = split
      source = ModelSidebarSource(sidebar: sidebar, now: { SplitLinkTests.now })
      controller = ShellWindowController(engine: engine, sidebar: source)
      controller.window?.setFrame(NSRect(x: 0, y: 0, width: 1200, height: 800), display: false)
      controller.window?.contentView?.layoutSubtreeIfNeeded()
      controller.peek.reduceMotion = { true }
      controller.peek.linkSettings = { PeekLinkSettings() }
      controller.onError = { [unowned self] _, error in
        if let error = error as? SplitEditError { refusals.append(error) }
      }
    }

    /// The menu pick on a link of `tab`'s page, or an Opt-Cmd-click when `modifiers` says so.
    func pick(in tab: TabID, modifiers: EngineLinkModifiers = []) -> EngineLinkDecision {
      engine.simulateLinkActivation(in: tab, url: SplitLinkTests.linked, modifiers: modifiers,
                                    disposition: .newSplitView)
    }

    func tab(_ node: UUID) throws -> TabID { try XCTUnwrap(controller.engineTab(of: node)) }

    /// The panes of the split `node` is in; empty outside a split.
    func panes(around node: UUID) -> [UUID] {
      if case .split(let split)? = source.parent(of: node) { source.children(of: .split(split)) } else { [] }
    }

    func url(of node: UUID) -> URL? {
      if case .tab(_, let url, _)? = source.node(node) { url } else { nil }
    }
  }

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  /// A plain tab becomes the left pane, the link the right one with the focus. The page itself does not navigate, and
  /// nothing changes before the engine has its answer.
  func testALinkOfAPlainTabOpensInAPaneOnItsRight() throws {
    let harness = try Harness()
    harness.controller.activate(node: harness.today)
    let page = try harness.tab(harness.today)
    let before = try XCTUnwrap(harness.engine.snapshot(of: page)?.url)

    XCTAssertEqual(harness.pick(in: page), .cancel)
    XCTAssertEqual(harness.panes(around: harness.today), [], "the split waits until the call returned")

    waitUntil("the link's pane") { harness.panes(around: harness.today).count == 2 }
    let panes = harness.panes(around: harness.today)
    XCTAssertEqual(panes.first, harness.today)
    XCTAssertEqual(harness.url(of: try XCTUnwrap(panes.last)), Self.linked)
    XCTAssertEqual(harness.controller.currentNode, panes.last)
    XCTAssertEqual(harness.engine.snapshot(of: page)?.url, before)
    harness.controller.close()
  }

  /// A pinned tab's link to another site is a Peek on a plain click; from the menu item it is a pane.
  func testALinkOfAPinnedTabIsAPaneNotAPeek() throws {
    let harness = try Harness()
    harness.controller.activate(node: harness.pinned)

    XCTAssertEqual(harness.pick(in: try harness.tab(harness.pinned)), .cancel)

    waitUntil("the link's pane") { harness.panes(around: harness.pinned).count == 2 }
    XCTAssertNil(harness.controller.peek.session)
    harness.controller.close()
  }

  /// The pane goes next to the page with the link, which need not be the focused pane.
  func testALinkOfAnUnfocusedPaneOpensRightAfterThatPane() throws {
    let harness = try Harness()
    harness.controller.activate(node: harness.panes[1])

    XCTAssertEqual(harness.pick(in: try harness.tab(harness.panes[0])), .cancel)

    waitUntil("the link's pane") { harness.panes(around: harness.panes[0]).count == 3 }
    let panes = harness.panes(around: harness.panes[0])
    XCTAssertEqual([panes[0], panes[2]], harness.panes)
    XCTAssertEqual(harness.url(of: panes[1]), Self.linked)
    XCTAssertEqual(harness.controller.currentNode, panes[1])
    harness.controller.close()
  }

  /// Four panes: "Cannot Add New Pane", as the other split commands say, and the link opens nowhere.
  func testAFullSplitRefusesTheLink() throws {
    let harness = try Harness(panes: SplitLayoutInfo.maximumPanes)
    harness.controller.activate(node: harness.panes[0])
    let rows = harness.source.children(of: .today(harness.space))

    XCTAssertEqual(harness.pick(in: try harness.tab(harness.panes[0])), .cancel)

    waitUntil("the refusal") { !harness.refusals.isEmpty }
    XCTAssertEqual(harness.refusals, [.splitFull])
    XCTAssertEqual(harness.panes(around: harness.panes[0]), harness.panes)
    XCTAssertEqual(harness.source.children(of: .today(harness.space)), rows)
    harness.controller.close()
  }

  /// The page's row goes away before the window acts: the link still opens, as a tab.
  func testALinkWhoseTabIsGoneOpensAsATab() throws {
    let harness = try Harness()
    harness.controller.activate(node: harness.today)
    XCTAssertEqual(harness.pick(in: try harness.tab(harness.today)), .cancel)
    _ = harness.source.archive([harness.today], reason: .manual, at: Self.now)

    waitUntil("the link's tab") {
      harness.source.children(of: .today(harness.space)).contains { harness.url(of: $0) == Self.linked }
    }
    XCTAssertEqual(harness.refusals, [])
    harness.controller.close()
  }

  /// The window closes before it acts: the sidebar is shared and still has the page's row, but it gets no pane, and the
  /// closed window opens no page.
  func testAWindowClosedInBetweenAddsNoPane() throws {
    let harness = try Harness()
    harness.controller.activate(node: harness.today)
    let page = try harness.tab(harness.today)

    XCTAssertEqual(harness.pick(in: page), .cancel)
    harness.controller.close()
    XCTAssertTrue(harness.controller.isClosed)
    var turned = false
    DispatchQueue.main.async { turned = true }       // runs after the window's own block
    waitUntil("the turn in which the pane would open") { turned }

    XCTAssertNotNil(harness.source.node(harness.today))
    XCTAssertEqual(harness.panes(around: harness.today), [])
    let rows = harness.source.children(of: .today(harness.space))
    XCTAssertFalse(rows.contains { harness.url(of: $0) == Self.linked })
    XCTAssertEqual(harness.refusals, [])
  }

  /// The window waits at a leave-site prompt: it adds no pane, and Stay does not bring the pick back.
  func testAWindowWaitingToCloseAddsNoPane() throws {
    let harness = try Harness()
    harness.controller.showWindow(nil)
    harness.controller.activate(node: harness.today)
    let page = try harness.tab(harness.today)
    harness.engine.holdClose(page)

    XCTAssertEqual(harness.pick(in: page), .cancel)
    harness.controller.window?.performClose(nil)
    XCTAssertTrue(harness.controller.isWindowCloseRequested)
    XCTAssertFalse(harness.controller.isClosed)
    var turned = false
    DispatchQueue.main.async { turned = true }       // runs after the window's own block
    waitUntil("the turn in which the pane would open") { turned }
    XCTAssertEqual(harness.panes(around: harness.today), [])

    XCTAssertTrue(harness.engine.answerDialog(page, accept: false))
    XCTAssertFalse(harness.controller.isWindowCloseRequested)
    XCTAssertEqual(harness.panes(around: harness.today), [])
    let rows = harness.source.children(of: .today(harness.space))
    XCTAssertFalse(rows.contains { harness.url(of: $0) == Self.linked })
    harness.controller.close()
  }

  /// A Peek has no pane of its own: the engine opens the link, as Open Link in New Tab does.
  func testALinkInAPeekIsTheEngines() throws {
    let harness = try Harness()
    harness.controller.activate(node: harness.pinned)
    harness.controller.peek.open(Self.linked, from: try harness.tab(harness.pinned))
    let peek = try XCTUnwrap(harness.controller.peek.session)

    XCTAssertEqual(harness.pick(in: peek.tab), .navigate)
    XCTAssertEqual(harness.controller.peek.session?.tab, peek.tab)
    harness.controller.close()
  }

  func testALinkInAPrivateWindowIsTheEngines() throws {
    let harness = try Harness()
    harness.controller.makeIncognito()
    harness.controller.openPrivately(Self.linked, inNewPage: true)

    XCTAssertEqual(harness.pick(in: try XCTUnwrap(harness.controller.currentTab)), .navigate)
    harness.controller.close()
  }

  /// An Opt-Cmd-click has the same disposition in Chromium but stays Little Arkt's (#356), and with that setting off it
  /// is a background tab, never a split.
  func testAnOptionCommandClickIsNeverASplit() throws {
    let harness = try Harness()
    harness.controller.activate(node: harness.today)
    let page = try harness.tab(harness.today)
    var opened: [URL] = []
    harness.controller.onOpenLinkInLittleArkt = { url, _ in opened.append(url) }

    XCTAssertEqual(harness.pick(in: page, modifiers: [.command, .option]), .cancel)
    waitUntil("Little Arkt") { !opened.isEmpty }
    XCTAssertEqual(opened, [Self.linked])

    harness.controller.opensLittleArktOnOptionCommandClick = { false }
    XCTAssertEqual(harness.pick(in: page, modifiers: [.command, .option]), .navigate)
    XCTAssertEqual(harness.panes(around: harness.today), [])
    harness.controller.close()
  }
}
