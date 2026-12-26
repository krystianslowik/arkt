import AppKit
@testable import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// A click on a web notification shows the tab that sent it (#627, BH-194), on InMemoryEngine. No test uses
/// Notification Center or brings the app forward: the windows that would come to the front are recorded.
@MainActor
final class WebNotificationTests: XCTestCase {
  private var sets: [ShellWindowSet] = []

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  override func tearDown() async throws {
    for set in sets {
      for controller in set.controllers { controller.close() }
      for little in set.littleArkts { little.window.close() }
      set.closeAllForTesting()
    }
    sets = []
  }

  /// Two Spaces with Today tabs, a pinned tab and a split, one window open on the first Space.
  @MainActor
  private final class Fixture {
    let engine = InMemoryEngine()
    let seam: InMemoryWebNotifications
    let source: ModelSidebarSource
    let set: ShellWindowSet
    let work: SpaceID, other: SpaceID
    let today: [NodeID], pinned: NodeID, panes: [NodeID]
    var fronted: [NSWindow] = []

    init() throws {
      var sidebar = SidebarModel.Sidebar()
      work = sidebar.addSpace(title: "Work")
      other = sidebar.addSpace(title: "Other")
      pinned = try sidebar.addTab(url: EngineWorld.url("p"), title: "P", in: .pinned(other))
      let split = try sidebar.addSplit(orientation: .horizontal, widthFactors: [0.5, 0.5], in: .today(other))
      panes = try ["l", "r"].map { try sidebar.addTab(url: EngineWorld.url($0), title: $0, in: .split(split)) }
      today = try [work, other].map { try sidebar.addTab(url: EngineWorld.url("t"), title: "T", in: .today($0)) }
      seam = InMemoryWebNotifications(of: engine)
      source = ModelSidebarSource(sidebar: sidebar, now: { EngineWorld.now })
      set = ShellWindowSet(engine: engine, sidebar: source, hostLookup: { [engine] in engine.host(of: $0) })
      engine.webNotifications = seam
      engine.windowHostProvider = { [weak set] request in
        guard let set else { preconditionFailure("the set outlives the test") }
        return set.host(for: request)
      }
    }

    func start() {
      set.startWebNotifications()
      set.webNotifications?.bringForward = { [weak self] in self?.fronted.append($0) }
    }

    func send(from tab: TabID, title: String = "Hello") throws -> WebNotificationID {
      try XCTUnwrap(seam.send(from: tab, title: title))
    }

    func rows(in space: SpaceID) -> [NodeID] { source.children(of: .today(space)) }
  }

  private func make(starts: Bool = true) throws -> (Fixture, ShellWindowController) {
    let fixture = try Fixture()
    sets.append(fixture.set)
    let window = fixture.set.openWindow(opensFirstTab: false)
    window.activate(node: fixture.today[0])
    if starts { fixture.start() }
    return (fixture, window)
  }

  // MARK: The page is there

  func testAClickShowsTheTabInItsSpaceAndWindow() throws {
    let (fixture, first) = try make()
    let second = fixture.set.openWindow(opensFirstTab: false)
    second.activate(node: fixture.pinned)
    let id = try fixture.send(from: try XCTUnwrap(second.currentTab))
    second.activate(node: fixture.panes[0])
    second.sidebarController.showSpace(fixture.work)
    fixture.seam.click(id)
    XCTAssertEqual(second.currentNode, fixture.pinned)
    XCTAssertEqual(second.currentSpace, fixture.other)
    XCTAssertEqual(first.currentNode, fixture.today[0], "the other window stays as it is")
    XCTAssertEqual(fixture.fronted, [try XCTUnwrap(second.window)])
    XCTAssertEqual(fixture.seam.clicksInPage, [id], "and the page got the click")
  }

  /// The engine reports no new active tab then: it is active already.
  func testAClickShowsAnActiveTabWhoseSpaceIsNotShown() throws {
    let (fixture, window) = try make()
    let id = try fixture.send(from: try XCTUnwrap(window.currentTab))
    window.sidebarController.showSpace(fixture.other)
    fixture.seam.click(id)
    XCTAssertEqual(window.currentSpace, fixture.work)
    XCTAssertEqual(window.currentNode, fixture.today[0])
  }

  func testAClickFocusesTheSendersPane() throws {
    let (fixture, window) = try make()
    window.activate(node: fixture.panes[0])
    let id = try fixture.send(from: try XCTUnwrap(window.engineTab(of: fixture.panes[1])))
    window.activate(node: fixture.today[0])
    fixture.seam.click(id)
    XCTAssertEqual(window.currentNode, fixture.panes[1])
    XCTAssertEqual(window.splitState.panes, fixture.panes, "with the pane beside it")
  }

  func testAClickOfAPeekShowsThePageItIsOver() throws {
    let (fixture, window) = try make()
    window.peek.open(EngineWorld.url("peeked"), from: try XCTUnwrap(window.currentTab))
    let id = try fixture.send(from: try XCTUnwrap(window.peek.session?.tab))
    window.activate(node: fixture.pinned)
    fixture.seam.click(id)
    XCTAssertEqual(window.currentNode, fixture.today[0])
  }

  func testAClickBringsALittleArktWindowForward() throws {
    let (fixture, window) = try make()
    let little = fixture.set.openLittleArkt(url: EngineWorld.url("little"))
    let id = try fixture.send(from: try XCTUnwrap(little.shownTab))
    fixture.seam.click(id)
    XCTAssertEqual(fixture.fronted, [little.window])
    XCTAssertEqual(window.currentNode, fixture.today[0])
  }

  // MARK: The page is gone

  func testAnUnloadedRowLoadsAgainInsteadOfASecondTab() throws {
    let (fixture, window) = try make()
    window.activate(node: fixture.pinned)
    let tab = try XCTUnwrap(window.currentTab), id = try fixture.send(from: tab)
    fixture.engine.closeTab(tab, mode: .skipUnloadHandlers)
    XCTAssertNil(window.engineTab(of: fixture.pinned), "fixture: unloaded")
    window.activate(node: fixture.today[0])
    let rows = fixture.source.sidebar.nodes.count
    fixture.seam.click(id)
    XCTAssertEqual(window.currentNode, fixture.pinned)
    XCTAssertEqual(fixture.source.sidebar.nodes.count, rows)
  }

  func testAnArchivedTabsSiteOpensInTodayOfItsSpace() throws {
    let (fixture, window) = try make()
    window.activate(node: fixture.today[1])
    let tab = try XCTUnwrap(window.currentTab), id = try fixture.send(from: tab)
    window.activate(node: fixture.today[0])
    fixture.engine.closeTab(tab, mode: .skipUnloadHandlers)
    if fixture.source.node(fixture.today[1]) != nil { fixture.source.removeNode(fixture.today[1]) }
    let before = fixture.rows(in: fixture.other).count, tabs = fixture.engine.tabIDs.count
    fixture.seam.click(id)
    XCTAssertEqual(fixture.rows(in: fixture.other).count, before + 1)
    XCTAssertEqual(window.currentSpace, fixture.other)
    XCTAssertEqual(window.currentNode, fixture.rows(in: fixture.other).first)
    XCTAssertEqual(fixture.engine.tabIDs.count, tabs + 1, "the engine opened none of its own")
  }

  func testAClickWithoutAWindowOpensOne() throws {
    let (fixture, window) = try make()
    window.activate(node: fixture.pinned)
    let id = try fixture.send(from: try XCTUnwrap(window.currentTab))
    fixture.engine.closeWindow(try XCTUnwrap(window.engineWindow))
    window.close()
    XCTAssertTrue(fixture.set.controllers.isEmpty, "fixture: no window")
    fixture.seam.click(id)
    let opened = try XCTUnwrap(fixture.set.controllers.first)
    XCTAssertEqual(opened.currentNode, fixture.pinned)
    XCTAssertEqual(fixture.fronted, [try XCTUnwrap(opened.window)])
  }

  // MARK: The app was closed meanwhile

  /// The click that starts the app waits for the restored Spaces. No tab id holds across a restart: the address does.
  func testAClickThatStartsTheAppFindsTheRowByItsAddress() throws {
    let (fixture, window) = try make(starts: false)
    fixture.seam.clickFromBefore(host: "example.com", url: EngineWorld.url("p"))
    XCTAssertEqual(window.currentNode, fixture.today[0], "nothing before the launch is done")
    fixture.start()
    XCTAssertEqual(window.currentNode, fixture.pinned)
  }

  func testAnUnknownAddressOpensInTodayAndOtherSchemesDoNot() throws {
    let (fixture, window) = try make()
    let before = fixture.rows(in: fixture.work).count
    fixture.seam.clickFromBefore(host: "example.com", url: try XCTUnwrap(URL(string: "javascript:alert(1)")))
    XCTAssertEqual(fixture.rows(in: fixture.work).count, before)
    fixture.seam.clickFromBefore(host: "example.com", url: EngineWorld.url("new"))
    XCTAssertEqual(fixture.rows(in: fixture.work).count, before + 1)
    XCTAssertEqual(window.currentNode, fixture.rows(in: fixture.work).first)
  }

  // MARK: Private windows

  func testAPrivatePageStaysInItsWindowAndLeavesNothing() throws {
    for kind in [ShellWindowSet.WindowKind.blank, .incognito] {
      let (fixture, regular) = try make()
      let sidebar = fixture.source.sidebar
      let hidden = fixture.set.openWindow(opensFirstTab: false, kind: kind)
      hidden.openPrivately(EngineWorld.url("one"))
      let one = try XCTUnwrap(hidden.currentTab)
      let shown = try fixture.send(from: one), late = try fixture.send(from: one)
      let kept = try fixture.send(from: try XCTUnwrap(regular.currentTab))
      hidden.openPrivately(EngineWorld.url("two"), inNewPage: true)
      fixture.seam.click(shown)
      XCTAssertEqual(hidden.currentTab, one)
      fixture.engine.closeTab(one, mode: .skipUnloadHandlers)
      fixture.seam.click(late)
      let again = try XCTUnwrap(hidden.currentTab)
      XCTAssertEqual(fixture.engine.snapshot(of: again)?.url, EngineWorld.url("one"), "its site, in its window")
      _ = try fixture.send(from: again)
      hidden.close()
      XCTAssertEqual(fixture.seam.shown.map(\.id), [kept], "\(kind): only the regular window's is left")
      XCTAssertEqual(fixture.source.sidebar, sidebar, "and no row")
      XCTAssertEqual(regular.currentNode, fixture.today[0])
    }
  }

  /// One that comes after its window went is taken away at once.
  func testALatePrivateNotificationIsWithdrawn() throws {
    let (fixture, _) = try make()
    let window = fixture.engine.createWindow(host: StubWindowHost())
    let tab = fixture.engine.createTab(url: EngineWorld.url("gone"), in: window)
    fixture.seam.send(from: tab, title: "Late", isPrivate: true)
    XCTAssertTrue(fixture.seam.shown.isEmpty)
  }

  // MARK: Many

  func testManyFromOneSiteEachFindTheirTabAndAreForgotten() throws {
    let (fixture, window) = try make()
    window.activate(node: fixture.pinned)
    let pinned = try XCTUnwrap(window.currentTab), today = try XCTUnwrap(window.engineTab(of: fixture.today[0]))
    var ids: [WebNotificationID] = []
    for index in 0..<200 { ids.append(try fixture.send(from: index.isMultiple(of: 2) ? pinned : today)) }
    fixture.seam.click(ids[151])
    XCTAssertEqual(window.currentNode, fixture.today[0])
    fixture.seam.click(ids[40])
    XCTAssertEqual(window.currentNode, fixture.pinned)
    XCTAssertEqual(fixture.set.webNotifications?.rememberedCount, 198)
    ids.forEach(fixture.seam.close)
    XCTAssertEqual(fixture.set.webNotifications?.rememberedCount, 0)
  }

  func testAnEngineWithoutNotificationsGetsNoRouter() throws {
    let (fixture, _) = try make(starts: false)
    fixture.engine.webNotifications = nil
    fixture.set.startWebNotifications()
    XCTAssertNil(fixture.set.webNotifications)
  }
}
