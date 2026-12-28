import AppKit
@testable import CoreBridge
import EngineAPI
@testable import EngineAPITestSupport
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

    init(_ prepare: (inout SidebarModel.Sidebar, SpaceID) throws -> Void) throws {
      var sidebar = SidebarModel.Sidebar()
      work = sidebar.addSpace(title: "Work")
      other = sidebar.addSpace(title: "Other")
      pinned = try sidebar.addTab(url: EngineWorld.url("p"), title: "P", in: .pinned(other))
      let split = try sidebar.addSplit(orientation: .horizontal, widthFactors: [0.5, 0.5], in: .today(other))
      panes = try ["l", "r"].map { try sidebar.addTab(url: EngineWorld.url($0), title: $0, in: .split(split)) }
      today = try [(work, "t"), (other, "u")].map {
        try sidebar.addTab(url: EngineWorld.url($0.1), title: "T", in: .today($0.0))
      }
      try prepare(&sidebar, work)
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

    func send(from tab: TabID, title: String = "Hello", tag: String? = nil) throws -> WebNotificationID {
      try XCTUnwrap(seam.send(from: tab, title: title, tag: tag))
    }

    /// One that still stands from the run before is clicked: no tab id means anything now.
    func clickFromBefore(_ url: URL, profile: EngineProfileID? = nil, isPrivate: Bool? = false) {
      seam.click(seam.show(url: url, profile: profile, isPrivate: isPrivate))
    }

    /// The shell's answer to such a click, without what the engine does after it.
    func shellTakesClick(_ url: URL, profile: String?) throws -> Bool {
      try XCTUnwrap(set.webNotifications).notificationClicked(WebNotification(
        id: WebNotificationID("before"), tab: nil, host: "example.com", url: url,
        profile: profile.map { EngineProfileID($0) }, isPrivate: false))
    }

    func rows(in space: SpaceID) -> [NodeID] { source.children(of: .today(space)) }
  }

  private func make(starts: Bool = true, prepare: (inout SidebarModel.Sidebar, SpaceID) throws -> Void = { _, _ in })
      throws -> (Fixture, ShellWindowController) {
    let fixture = try Fixture(prepare)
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
    XCTAssertEqual(fixture.seam.clicksInPage.map(\.id), [id], "and the page got the click")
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

  /// The same tag replaces it, and the new version is told when the tab is gone: its Space is still known.
  func testALateReplacementKeepsItsSpace() throws {
    let (fixture, window) = try make()
    window.activate(node: fixture.today[1])
    let tab = try XCTUnwrap(window.currentTab), id = try fixture.send(from: tab, tag: "same")
    window.activate(node: fixture.today[0])
    fixture.seam.holdsReports = true
    XCTAssertEqual(try fixture.send(from: tab, title: "Again", tag: "same"), id)
    fixture.engine.closeTab(tab, mode: .skipUnloadHandlers)
    if fixture.source.node(fixture.today[1]) != nil { fixture.source.removeNode(fixture.today[1]) }
    fixture.seam.holdsReports = false
    fixture.seam.click(id)
    XCTAssertEqual(window.currentSpace, fixture.other)
    XCTAssertEqual(window.currentNode, fixture.rows(in: fixture.other).first)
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
    fixture.clickFromBefore(EngineWorld.url("p"))
    XCTAssertEqual(window.currentNode, fixture.today[0], "nothing before the launch is done")
    fixture.start()
    XCTAssertEqual(window.currentNode, fixture.pinned)
  }

  func testAnUnknownAddressOpensInTodayAndOtherSchemesDoNot() throws {
    let (fixture, window) = try make()
    let before = fixture.rows(in: fixture.work).count
    fixture.clickFromBefore(try XCTUnwrap(URL(string: "javascript:alert(1)")))
    XCTAssertEqual(fixture.rows(in: fixture.work).count, before)
    fixture.clickFromBefore(EngineWorld.url("new"))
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

  /// The engine tells a turn late and wrongly says normal: the tab or the whole window is gone by then.
  func testALatePrivateNotificationIsWithdrawnWhateverTheEngineSays() throws {
    for kind in [ShellWindowSet.WindowKind.blank, .incognito] {
      for closesWindow in [false, true] {
        let (fixture, regular) = try make()
        let hidden = fixture.set.openWindow(opensFirstTab: false, kind: kind)
        hidden.openPrivately(EngineWorld.url("one"))
        let one = try XCTUnwrap(hidden.currentTab)
        hidden.openPrivately(EngineWorld.url("two"), inNewPage: true)
        fixture.seam.holdsReports = true
        XCTAssertNotNil(fixture.seam.send(from: one, title: "Late", mark: false))
        let normal = try fixture.send(from: try XCTUnwrap(regular.currentTab))
        if closesWindow { hidden.close() } else { fixture.engine.closeTab(one, mode: .skipUnloadHandlers) }
        fixture.engine.closeTab(try XCTUnwrap(regular.currentTab), mode: .skipUnloadHandlers)
        fixture.seam.holdsReports = false
        XCTAssertEqual(fixture.seam.shown.map(\.id), [normal], "\(kind) \(closesWindow): only the normal one stays")
      }
    }
  }

  /// The same tag replaces it: the new version comes when the tab is gone, and must not make it a normal one.
  func testALateReplacementStaysPrivate() throws {
    let (fixture, _) = try make()
    let hidden = fixture.set.openWindow(opensFirstTab: false, kind: .blank)
    hidden.openPrivately(EngineWorld.url("one"))
    let one = try XCTUnwrap(hidden.currentTab)
    hidden.openPrivately(EngineWorld.url("two"), inNewPage: true)
    _ = try fixture.send(from: one, tag: "same")
    fixture.seam.holdsReports = true
    fixture.seam.send(from: one, title: "Again", tag: "same", mark: false)
    fixture.engine.closeTab(one, mode: .skipUnloadHandlers)
    fixture.seam.holdsReports = false
    XCTAssertTrue(fixture.seam.shown.isEmpty)
  }

  /// After a crash only the stored mark is left: what it does not call normal goes, and its click opens nothing.
  func testAfterACrashOnlyProvenNormalOnesStay() throws {
    for mark in [true, nil] as [Bool?] {
      let (fixture, window) = try make(starts: false)
      let rows = fixture.source.sidebar.nodes.count, url = EngineWorld.url("p")
      let normal = fixture.seam.show(url: url, isPrivate: false)
      fixture.seam.show(url: url, isPrivate: mark)
      fixture.clickFromBefore(url, isPrivate: mark)
      fixture.clickFromBefore(EngineWorld.url("secret"), isPrivate: mark)
      fixture.start()
      XCTAssertEqual(fixture.seam.shown.map(\.id), [normal])
      XCTAssertEqual(window.currentNode, fixture.today[0], "the click opened nothing")
      XCTAssertEqual(fixture.source.sidebar.nodes.count, rows)
    }
  }

  func testAPrivateLittleArktLeavesNothing() throws {
    let (fixture, _) = try make()
    let little = fixture.set.openLittleArkt(url: EngineWorld.url("little"))
    little.isPrivate = true
    _ = try fixture.send(from: try XCTUnwrap(little.shownTab))
    XCTAssertEqual(fixture.seam.shown.count, 1)
    little.window.close()
    XCTAssertTrue(fixture.seam.shown.isEmpty)
  }

  // MARK: Service workers

  func testAWorkersClickIsItsOwnUnlessItIsPrivate() throws {
    let (fixture, window) = try make()
    let push = fixture.seam.show(url: EngineWorld.url("p"), source: .serviceWorker, isPrivate: false)
    fixture.seam.click(push)
    XCTAssertEqual(fixture.seam.clicksInPage.map(\.id), [push])
    XCTAssertEqual(window.currentNode, fixture.today[0], "the shell does nothing")

    let hidden = fixture.set.openWindow(opensFirstTab: false, kind: .incognito)
    hidden.openPrivately(EngineWorld.url("one"))
    let one = try XCTUnwrap(hidden.currentTab)
    fixture.seam.click(try XCTUnwrap(fixture.seam.send(from: one, title: "Page", source: .serviceWorker)))
    fixture.seam.click(fixture.seam.show(url: EngineWorld.url("one"), source: .serviceWorker, isPrivate: true))
    XCTAssertEqual(fixture.seam.clicksInPage.map(\.id), [push], "a private worker opens nothing by itself")
  }

  func testAPrivateWorkersNotificationsLeaveWithTheLastPrivateWindow() throws {
    let (fixture, _) = try make()
    let show = { fixture.seam.show(url: EngineWorld.url("w"), source: .serviceWorker, isPrivate: true) }
    _ = show()
    XCTAssertTrue(fixture.seam.shown.isEmpty, "no private window is open")
    let first = fixture.set.openWindow(opensFirstTab: false, kind: .incognito)
    let second = fixture.set.openWindow(opensFirstTab: false, kind: .blank)
    let id = show()
    first.close()
    XCTAssertEqual(fixture.seam.shown.map(\.id), [id])
    second.close()
    XCTAssertTrue(fixture.seam.shown.isEmpty)
  }

  // MARK: Which row

  /// Two profiles are signed in to one site: each one's notification finds its own row, and the site opens in it.
  func testAClickAfterARestartFindsTheRowOfItsProfile() throws {
    let (fixture, window, second) = try makeWithSecondProfile()
    for (page, row) in [("p", second.tab), ("f", second.favorite)] {
      XCTAssertTrue(try fixture.shellTakesClick(EngineWorld.url("p"), profile: "default"))
      XCTAssertEqual(window.currentNode, fixture.pinned)
      XCTAssertTrue(try fixture.shellTakesClick(EngineWorld.url(page), profile: "second"), page)
      XCTAssertEqual(window.currentNode, row, page)
      XCTAssertEqual(window.currentSpace, second.space, page)
      XCTAssertEqual(try profile(ofPage: row, in: window, fixture), "second", page)
    }
    window.sidebarController.showSpace(fixture.work)
    let before = fixture.rows(in: fixture.work)
    XCTAssertTrue(try fixture.shellTakesClick(EngineWorld.url("new"), profile: "second"))
    let new = try XCTUnwrap(fixture.rows(in: second.space).first)
    XCTAssertEqual(fixture.rows(in: second.space), [new, second.tab], "its site, in Today of its profile")
    XCTAssertEqual(window.currentNode, new)
    XCTAssertEqual(try profile(ofPage: new, in: window, fixture), "second")
    XCTAssertEqual(fixture.rows(in: fixture.work), before)
  }

  func testAClosedTabOfAnotherProfileLoadsAgainInItsRow() throws {
    let (fixture, window, second) = try makeWithSecondProfile()
    window.activate(node: second.tab)
    let tab = try XCTUnwrap(window.currentTab)
    let id = try XCTUnwrap(fixture.seam.send(from: tab, title: "Hello", profile: EngineProfileID("second")))
    window.activate(node: fixture.today[0])
    fixture.engine.closeTab(tab, mode: .skipUnloadHandlers)
    XCTAssertNil(window.engineTab(of: second.tab), "fixture: closed")
    let rows = fixture.source.sidebar.nodes.count
    fixture.seam.click(id)
    XCTAssertEqual(window.currentNode, second.tab)
    XCTAssertEqual(try profile(ofPage: second.tab, in: window, fixture), "second")
    XCTAssertEqual(fixture.source.sidebar.nodes.count, rows)
    XCTAssertTrue(fixture.seam.sitesOpened.isEmpty)
    XCTAssertEqual(fixture.fronted, [try XCTUnwrap(window.window)])
  }

  /// The row waits for its profile and never loads in another one.
  func testAClickOpensItsProfileFirst() throws {
    let (fixture, window, second) = try makeWithSecondProfile(isOpen: false)
    let work = EngineProfileID("second")
    fixture.engine.heldProfiles = [work]
    XCTAssertTrue(try fixture.shellTakesClick(EngineWorld.url("p"), profile: "second"))
    XCTAssertEqual(window.sidebarController.current, second.tab, "its row is selected")
    XCTAssertNil(window.currentTab, "and has no page yet")
    waitUntil("the profile is asked for") { fixture.engine.waitingOpens(of: work) == 1 }
    fixture.engine.finishOpening(work)
    waitUntil("the page is there") { window.currentTab != nil }
    XCTAssertEqual(window.currentNode, second.tab)
    XCTAssertEqual(try profile(ofPage: second.tab, in: window, fixture), "second")
  }

  func testAnotherProfilesClickWithoutAWindowOpensOneInItsSpace() throws {
    let (fixture, window, second) = try makeWithSecondProfile()
    fixture.engine.closeWindow(try XCTUnwrap(window.engineWindow))
    window.close()
    XCTAssertTrue(fixture.set.controllers.isEmpty, "fixture: no window")
    XCTAssertTrue(try fixture.shellTakesClick(EngineWorld.url("new"), profile: "second"))
    let opened = try XCTUnwrap(fixture.set.controllers.first)
    XCTAssertEqual(opened.currentSpace, second.space)
    XCTAssertEqual(opened.currentNode, fixture.rows(in: second.space).first)
  }

  /// No Space can show it, or it is being deleted: the engine opens the site, no window and no row do.
  func testAProfileThatNoSpaceCanShowIsLeftToTheEngine() throws {
    let (fixture, window, _) = try makeWithSecondProfile()
    let rows = fixture.source.sidebar.nodes.count, tabs = fixture.engine.tabIDs
    XCTAssertFalse(try fixture.shellTakesClick(EngineWorld.url("p"), profile: "third"))
    XCTAssertTrue(fixture.set.beginDeleting("second"))
    XCTAssertFalse(try fixture.shellTakesClick(EngineWorld.url("p"), profile: "second"))
    XCTAssertEqual(window.currentNode, fixture.today[0])
    XCTAssertEqual(fixture.engine.tabIDs, tabs)
    XCTAssertEqual(fixture.source.sidebar.nodes.count, rows)
    fixture.clickFromBefore(EngineWorld.url("p"), profile: EngineProfileID("third"))
    XCTAssertEqual(fixture.seam.sitesOpened.map(\.profile), [EngineProfileID("third")])
  }

  /// The default fixture with a Space and a Favorite of the profile "second".
  private func makeWithSecondProfile(isOpen: Bool = true) throws
      -> (Fixture, ShellWindowController, (space: SpaceID, tab: NodeID, favorite: NodeID)) {
    var second: (space: SpaceID, tab: NodeID, favorite: NodeID)?
    let (fixture, window) = try make { sidebar, _ in
      let space = sidebar.addSpace(title: "Second", profile: "second")
      second = (space, try sidebar.addTab(url: EngineWorld.url("p"), title: "P", in: .today(space)),
                try sidebar.addTab(url: EngineWorld.url("f"), title: "F", in: .favorites(profile: "second")))
    }
    if isOpen { fixture.engine.openProfiles.insert(EngineProfileID("second")) }
    return (fixture, window, try XCTUnwrap(second))
  }

  private func profile(ofPage row: NodeID, in window: ShellWindowController, _ fixture: Fixture) throws -> String {
    let tab = try XCTUnwrap(window.engineTab(of: row))
    return fixture.engine.profile(of: try XCTUnwrap(fixture.engine.snapshot(of: tab)?.window)).rawValue
  }

  /// An engine with one profile names none: a row of another one, as an import leaves it, is not found either.
  func testAnEngineWithOneProfileFindsNoRowOfAnother() throws {
    let (fixture, window) = try make { sidebar, _ in
      let space = sidebar.addSpace(title: "Second", profile: "second")
      _ = try sidebar.addTab(url: EngineWorld.url("only"), title: "O", in: .today(space))
    }
    let before = fixture.rows(in: fixture.work).count
    XCTAssertTrue(try fixture.shellTakesClick(EngineWorld.url("only"), profile: nil))
    XCTAssertEqual(fixture.rows(in: fixture.work).count, before + 1)
    XCTAssertEqual(window.currentNode, fixture.rows(in: fixture.work).first)
  }

  /// The sender's row moved to another profile's Space meanwhile: its site opens in Today, the row stays unloaded.
  func testARowMovedToAnotherProfileIsNotShown() throws {
    var second: SpaceID?
    let (fixture, window) = try make { sidebar, _ in second = sidebar.addSpace(title: "Second", profile: "second") }
    window.activate(node: fixture.pinned)
    let tab = try XCTUnwrap(window.currentTab), id = try fixture.send(from: tab)
    window.activate(node: fixture.today[0])
    fixture.engine.closeTab(tab, mode: .skipUnloadHandlers)
    try fixture.source.moveNode(fixture.pinned, to: .today(try XCTUnwrap(second)), at: 0)
    fixture.seam.click(id)
    XCTAssertEqual(window.currentSpace, fixture.other)
    XCTAssertEqual(window.currentNode, fixture.rows(in: fixture.other).first)
    XCTAssertNil(window.engineTab(of: fixture.pinned))
  }

  func testAnArchivedRowsAddressFindsAnotherRow() throws {
    var twin: NodeID?
    let (fixture, window) = try make { twin = try $0.addTab(url: EngineWorld.url("u"), title: "U", in: .pinned($1)) }
    window.activate(node: fixture.today[1])
    let tab = try XCTUnwrap(window.currentTab), id = try fixture.send(from: tab)
    window.activate(node: fixture.today[0])
    fixture.engine.closeTab(tab, mode: .skipUnloadHandlers)
    if fixture.source.node(fixture.today[1]) != nil { fixture.source.removeNode(fixture.today[1]) }
    fixture.seam.click(id)
    XCTAssertEqual(window.currentNode, twin)
  }

  /// A Peek hidden with its page in another Space: its site opens there, not in the Space shown when it was sent.
  func testAHiddenPeeksSiteOpensInItsPagesSpace() throws {
    let (fixture, window) = try make()
    window.activate(node: fixture.today[1])
    window.peek.open(EngineWorld.url("peeked"), from: try XCTUnwrap(window.currentTab))
    let peek = try XCTUnwrap(window.peek.session?.tab)
    window.activate(node: fixture.today[0])
    XCTAssertEqual(window.currentSpace, fixture.work, "fixture: another Space")
    let id = try fixture.send(from: peek)
    fixture.engine.closeTab(peek, mode: .skipUnloadHandlers)
    fixture.seam.click(id)
    XCTAssertEqual(window.currentSpace, fixture.other)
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
