import AppKit
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// First run: a profile with no Space shows the empty state in the content card (decision 3).
@MainActor
final class EmptyStateTests: XCTestCase {
  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  private func makeController(_ stub: StubSidebar = StubSidebar()) -> ShellWindowController {
    let controller = ShellWindowController(engine: InMemoryEngine(), sidebar: stub)
    controller.window?.setFrame(NSRect(x: 0, y: 0, width: 1200, height: 800), display: false)
    controller.rootView.layoutSubtreeIfNeeded()
    return controller
  }

  func testEmptySidebarShowsTheEmptyStateAndImportFollowsAvailability() throws {
    let controller = makeController()
    XCTAssertTrue(controller.isShowingEmptyState)
    let view = controller.emptyState
    XCTAssertTrue(controller.rootView.card.emptyStateView === view)
    XCTAssertTrue(view.superview === controller.rootView.card.clipView)
    XCTAssertFalse(view.isHidden)
    XCTAssertEqual(view.titleLabel.stringValue, "Welcome to Arkt")
    XCTAssertEqual(view.sentenceLabel.stringValue, "Make a Space to start browsing.")
    XCTAssertTrue(view.secondButton.isHidden)
    XCTAssertEqual(view.mainButton.title, "New Space", "the only button is the main one")

    controller.isArcImportAvailable = true
    XCTAssertEqual(view.sentenceLabel.stringValue,
                   "Bring your Spaces, pinned tabs and Archive over, or start fresh.")
    XCTAssertFalse(view.secondButton.isHidden)
    XCTAssertEqual(view.mainButton.title, "Import")
    XCTAssertEqual(view.secondButton.title, "New Space")
    controller.close()
  }

  func testSidebarWithASpaceShowsNoEmptyState() throws {
    let controller = makeController(StubSidebar.sample())
    XCTAssertFalse(controller.isShowingEmptyState)
    XCTAssertNil(controller.rootView.card.emptyStateView)
    controller.close()
  }

  /// #1100: a window with a Space never makes the view, whatever happens to the window.
  func testAWindowWithASpaceMakesNoEmptyState() throws {
    let stub = StubSidebar.sample()
    let controller = makeController(stub)
    XCTAssertNil(controller.madeEmptyState, "after the start")
    controller.isArcImportAvailable = true
    XCTAssertNil(controller.madeEmptyState, "after Arc data was found")
    let window = try XCTUnwrap(controller.window)
    for name in [NSAppearance.Name.darkAqua, .aqua] {
      window.appearance = NSAppearance(named: name)
      controller.rootView.layoutSubtreeIfNeeded()
    }
    XCTAssertNil(controller.madeEmptyState, "after a change of appearance")
    window.setFrame(NSRect(x: 0, y: 0, width: 900, height: 600), display: true)
    controller.rootView.layoutSubtreeIfNeeded()
    XCTAssertNil(controller.madeEmptyState, "after a resize")
    XCTAssertGreaterThan(visitAccessibility(of: window), 10, "fixture: the tree was walked")
    XCTAssertNil(controller.madeEmptyState, "after a walk of the accessibility tree")
    for _ in stub.spaceOrder { controller.nextSpace(nil) }
    let added = stub.addSpace(title: "Added")
    stub.removeSpace(added)
    XCTAssertNil(controller.madeEmptyState, "after Space changes")
    controller.close()
    XCTAssertNil(controller.madeEmptyState, "after the close")
  }

  /// #1100: made when the last Space goes, the view knows what was set before and its buttons work; it goes when a
  /// Space comes back, and shows again the next time.
  func testTheEmptyStateMadeLaterWorksAndGoesAgain() throws {
    let stub = StubSidebar()
    let only = stub.addSpace(title: "Only")
    let controller = makeController(stub)
    var imports = 0
    controller.isArcImportAvailable = true
    controller.onImportFromArc = { imports += 1 }
    stub.removeSpace(only)

    let view = try XCTUnwrap(controller.madeEmptyState)
    XCTAssertTrue(controller.rootView.card.emptyStateView === view)
    XCTAssertEqual(view.frame, controller.rootView.card.clipView.bounds)
    XCTAssertFalse(view.secondButton.isHidden, "browser data was found before the view was made")
    view.mainButton.performClick(nil)
    XCTAssertEqual(imports, 1)
    controller.isArcImportAvailable = false
    XCTAssertTrue(view.secondButton.isHidden, "it follows a later change")

    view.mainButton.performClick(nil)
    let space = try XCTUnwrap(stub.spaceOrder.first)
    XCTAssertNil(controller.rootView.card.emptyStateView)
    XCTAssertNil(view.superview)
    stub.removeSpace(space)
    XCTAssertTrue(controller.rootView.card.emptyStateView === view, "the same view shows again")
    controller.close()
  }

  /// Visits every accessibility element under `element`; returns how many there are.
  private func visitAccessibility(of element: Any, depth: Int = 0) -> Int {
    guard depth < 40, let element = element as? any NSAccessibilityProtocol else { return 0 }
    _ = element.accessibilityLabel()
    return 1 + (element.accessibilityChildren() ?? []).reduce(0) { $0 + visitAccessibility(of: $1, depth: depth + 1) }
  }

  func testNewSpaceCallsHandlerOnce() throws {
    let stub = StubSidebar()
    let controller = makeController(stub)
    var calls = 0
    controller.onNewSpace = { calls += 1 }
    controller.emptyState.mainButton.performClick(nil)
    XCTAssertEqual(calls, 1)
    XCTAssertTrue(stub.spaceOrder.isEmpty)
    controller.close()
  }

  func testDefaultNewSpaceCreatesOneSpaceAndHidesTheEmptyState() throws {
    let stub = StubSidebar()
    let controller = makeController(stub)
    controller.emptyState.mainButton.performClick(nil)
    XCTAssertEqual(stub.spaceOrder.count, 1)
    let space = try XCTUnwrap(stub.spaceOrder.first)
    XCTAssertEqual(stub.space(space)?.title, "Space 1", "decision on #106")
    XCTAssertFalse(controller.isShowingEmptyState)
    XCTAssertNil(controller.emptyState.superview)
    XCTAssertEqual(controller.currentSpace, space)
    controller.close()
  }

  func testImportFromArcCallsHandlerOnceAndCreatesNothing() throws {
    let stub = StubSidebar()
    let controller = makeController(stub)
    controller.isArcImportAvailable = true
    var calls = 0
    controller.onImportFromArc = { calls += 1 }
    controller.emptyState.mainButton.performClick(nil)
    XCTAssertEqual(calls, 1)
    XCTAssertTrue(stub.spaceOrder.isEmpty)
    XCTAssertTrue(controller.isShowingEmptyState)
    controller.close()
  }

  func testNewTabWithNoSpaceCreatesASpaceThenTheTab() throws {
    let stub = StubSidebar()
    let controller = makeController(stub)
    let url = try XCTUnwrap(URL(string: "https://example.com/page"))
    controller.commandBar.onOpen?(url, .newTab)
    XCTAssertEqual(stub.spaceOrder.count, 1)
    let space = try XCTUnwrap(stub.spaceOrder.first)
    let tabs = stub.children(of: .today(space))
    XCTAssertEqual(tabs.count, 1)
    XCTAssertEqual(controller.sidebarController.current, tabs.first)
    XCTAssertNotNil(controller.currentTab)
    XCTAssertFalse(controller.isShowingEmptyState)
    controller.close()
  }

  func testRemovingTheLastSpaceShowsTheEmptyStateAgain() throws {
    let stub = StubSidebar()
    let space = stub.addSpace(title: "Only")
    let controller = makeController(stub)
    XCTAssertFalse(controller.isShowingEmptyState)
    stub.removeSpace(space)
    XCTAssertTrue(controller.isShowingEmptyState)
    XCTAssertTrue(controller.rootView.card.emptyStateView === controller.emptyState)
    controller.close()
  }

  func testEmptyStateCoversThePageAndSitsBelowToasts() throws {
    let controller = makeController()
    let card = controller.rootView.card
    let page = NSView()
    card.setContent(page)
    XCTAssertTrue(card.clipView.subviews.last === controller.emptyState, "a page set later stays under it")
    XCTAssertTrue(card.subviews.last === controller.toasts.view, "toasts draw above the clip view")
    controller.close()
  }
}
