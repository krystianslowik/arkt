import AppKit
@testable import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// Links from other apps in Little Arkt (#353): each link its own cascaded window (BH-129, BH-133), the same link again
/// its window with the nudge (BH-134), the last size across launches (BH-142), and a launch by a link that leaves the
/// main window behind. The links come in both ways: handed to the shell (`openFromOtherApp`) and as the engine's
/// `.startupURL` window request (`host(for:)`).
@MainActor
final class LittleArktLinksTests: XCTestCase {
  private var sets: [ShellWindowSet] = []
  private var suites: [String] = []
  /// The area new windows are placed in. AppKit moves a shown window onto the machine's real screen, so this one lies
  /// inside the visible part of the smallest screen the tests run on (1024 x 768, with a menu bar and a Dock).
  private let screen = CGRect(x: 0, y: 80, width: 1000, height: 640)
  private let link = URL(string: "https://example.com/story")!
  private let other = URL(string: "https://example.com/other")!

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  // XCTest keeps each test case object until the run ends: release the windows too, not only hide them (#805).
  override func tearDown() async throws {
    for set in sets {
      for controller in set.controllers { controller.close() }
      for little in set.littleArkts { little.window.close() }
      set.closeAllForTesting()
    }
    sets = []
    for suite in suites { UserDefaults.standard.removePersistentDomain(forName: suite) }
    suites = []
  }

  private struct Rig {
    let set: ShellWindowSet
    let engine: InMemoryEngine
    let source: ModelSidebarSource
    let recovery: Records
  }

  private final class Records: RecoveryPageSource {
    var pages: [ShellRecoveryPage] = []
  }

  private func makeRig(sizes: LittleArktSizeStore = .ephemeral()) throws -> Rig {
    let engine = InMemoryEngine()
    let world = try EngineWorld.make()
    let source = ModelSidebarSource(sidebar: world.sidebar, now: { EngineWorld.now })
    let recovery = Records()
    let set = ShellWindowSet(engine: engine, sidebar: source, littleArktSizeStore: sizes,
                             hostLookup: { [engine] in engine.host(of: $0) }, recoveryPageSource: recovery)
    set.littleArktReduceMotion = { false }
    set.littleArktVisibleFrame = { [screen] in screen }
    set.littleArktConfigure = { $0.drivesDisplayLink = false }
    engine.windowHostProvider = { [unowned set] in set.host(for: $0) }
    sets.append(set)
    return Rig(set: set, engine: engine, source: source, recovery: recovery)
  }

  /// A remembered size of which three windows, cascaded, fit into `screen`.
  private func cascadingSizes() throws -> LittleArktSizeStore {
    let suite = "arkt.links.\(UUID().uuidString)"
    suites.append(suite)
    let sizes = LittleArktSizeStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
    sizes.save(CGSize(width: 400, height: 420))
    return sizes
  }

  private func request(_ url: URL?) -> EngineWindowRequest {
    EngineWindowRequest(kind: .startupURL, profile: EngineProfileID("default"), initialURL: url)
  }

  /// What the set put off until the engine's call returned has run.
  private func finishTurn() {
    let done = expectation(description: "the next main-queue turn")
    DispatchQueue.main.async { DispatchQueue.main.async { done.fulfill() } }
    wait(for: [done], timeout: 10)
  }

  private func shownURL(_ little: LittleArktWindowController, _ engine: InMemoryEngine) -> URL? {
    little.shownTab.flatMap { engine.snapshot(of: $0)?.url }
  }

  private func shownURLs(_ rig: Rig) -> [URL?] { rig.set.littleArkts.map { shownURL($0, rig.engine) } }

  private func todayURLs(_ controller: ShellWindowController) -> [URL] {
    guard let space = controller.currentSpace else { return [] }
    return controller.sidebar.children(of: .today(space)).compactMap { node in
      if case .tab(_, let url, _)? = controller.sidebar.node(node) { return url }
      return nil
    }
  }

  /// Front to back: whether `front` is above `back` on the screen.
  private func isAbove(_ front: NSWindow?, _ back: NSWindow?) throws -> Bool {
    let order = NSApp.orderedWindows
    let first = try XCTUnwrap(order.firstIndex { $0 === front }, "on screen")
    let second = try XCTUnwrap(order.firstIndex { $0 === back }, "on screen")
    return first < second
  }

  // MARK: Where a link opens (BH-129, BH-156)

  func testALinkOpensInALittleArktWindowAndTheMainWindowStaysAsItIs() throws {
    let rig = try makeRig()
    let main = rig.set.openWindow()
    let rows = todayURLs(main)
    let current = main.currentNode

    rig.set.openFromOtherApp([link])

    XCTAssertEqual(shownURLs(rig), [link])
    XCTAssertEqual(todayURLs(main), rows, "no Today row")
    XCTAssertEqual(main.currentNode, current)
    XCTAssertEqual(rig.set.controllers.count, 1)
    XCTAssertTrue(try isAbove(rig.set.littleArkts.first?.window, main.window))
  }

  func testALinkOpensWhileTheMainWindowShowsASheet() throws {
    let rig = try makeRig()
    let main = rig.set.openWindow()
    let sheet = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled],
                         backing: .buffered, defer: false)
    sheet.isReleasedWhenClosed = false
    main.window?.beginSheet(sheet) { _ in }
    defer { main.window?.endSheet(sheet) }

    rig.set.openFromOtherApp([link])

    XCTAssertEqual(shownURLs(rig), [link])
    XCTAssertTrue(rig.set.littleArkts.first?.window.isVisible ?? false)
    XCTAssertTrue(main.window?.attachedSheet === sheet, "the sheet stays")
  }

  func testALinkWithEveryWindowClosedOpensNoMainWindow() throws {
    let rig = try makeRig()

    rig.set.openFromOtherApp([link])

    XCTAssertEqual(shownURLs(rig), [link])
    XCTAssertTrue(rig.set.controllers.isEmpty)
  }

  func testTheEnginesLinkRequestOpensInLittleArkt() throws {
    let rig = try makeRig()
    let main = rig.set.openWindow(opensFirstTab: false)

    let id = try XCTUnwrap(rig.engine.openEngineWindow(request(link)))

    let little = try XCTUnwrap(rig.set.littleArkts.first)
    XCTAssertEqual(little.engineWindow, id)
    XCTAssertEqual(shownURLs(rig), [link])
    XCTAssertTrue(little.window.isVisible)
    XCTAssertFalse(little.isPopup, "Open in is the primary action")
    XCTAssertNil(main.engineWindow, "the empty main window is not taken")
    XCTAssertEqual(rig.set.controllers.count, 1)
  }

  /// The first Dock reopen of a session can come as `.startupURL` without a URL (`ChromiumEngine+NewTabPage`).
  func testAStartupRequestWithoutALinkIsStillADockReopen() throws {
    let rig = try makeRig()
    let main = rig.set.openWindow(opensFirstTab: false)

    let id = rig.engine.openEngineWindow(request(nil))

    XCTAssertEqual(main.engineWindow, id)
    XCTAssertTrue(rig.set.littleArkts.isEmpty)
  }

  func testAFileOpensInTheMainWindowAndALinkOpenedWithItInLittleArkt() throws {
    let rig = try makeRig()
    let main = rig.set.openWindow()
    let file = URL(fileURLWithPath: "/tmp/arkt-links-test.html")

    rig.set.openFromOtherApp([link, file])

    XCTAssertEqual(todayURLs(main).first, file)
    XCTAssertFalse(todayURLs(main).contains(link))
    XCTAssertEqual(shownURLs(rig), [link])
    XCTAssertTrue(try isAbove(rig.set.littleArkts.first?.window, main.window), "the link's window is in front")
  }

  func testAFileTheEngineOpensGetsAMainWindow() throws {
    let rig = try makeRig()
    rig.engine.openEngineWindow(request(URL(fileURLWithPath: "/tmp/arkt-links-test.html")))
    XCTAssertTrue(rig.set.littleArkts.isEmpty)
    XCTAssertEqual(rig.set.controllers.count, 1)
  }

  func testTheSettingOffKeepsLinksInTheMainWindow() throws {
    let rig = try makeRig()
    rig.set.opensLinksInLittleArkt = { false }
    let main = rig.set.openWindow()

    rig.set.openFromOtherApp([link])
    XCTAssertEqual(todayURLs(main).first, link)

    rig.engine.openEngineWindow(request(other))
    XCTAssertTrue(rig.set.littleArkts.isEmpty)
    XCTAssertEqual(rig.set.controllers.count, 2)
  }

  func testALinkDuringTheFirstRunGoesToTheMainWindow() throws {
    let rig = try makeRig()
    let main = rig.set.openWindow()
    main.presentOnboarding(services: FakeOnboardingServices(sidebar: StubSidebar(), arcFound: false),
                           options: .init(mode: .firstRun, includesExtensions: false),
                           stage: CoreAnimationOnboardingStage())

    rig.set.openFromOtherApp([link])

    XCTAssertTrue(rig.set.littleArkts.isEmpty)
    XCTAssertEqual(todayURLs(main).first, link)
  }

  // MARK: Every link its own window (BH-133)

  func testEveryLinkGetsItsOwnCascadedWindow() throws {
    let rig = try makeRig(sizes: try cascadingSizes())
    let third = try XCTUnwrap(URL(string: "https://example.org/third"))

    rig.set.openFromOtherApp([link, other])
    rig.engine.openEngineWindow(request(third))

    XCTAssertEqual(shownURLs(rig), [link, other, third])
    let frames = rig.set.littleArkts.map(\.window.frame)
    guard frames.count == 3 else { return XCTFail("three windows") }
    XCTAssertEqual(frames[0], CGRect(x: screen.maxX - LittleArktLayout.rightInset - 400,
                                     y: screen.maxY - LittleArktLayout.topInset - 420, width: 400, height: 420))
    XCTAssertEqual(frames[1], frames[0].offsetBy(dx: -28, dy: -28))
    XCTAssertEqual(frames[2], frames[0].offsetBy(dx: -56, dy: -56))
  }

  /// Two links in one open reach the shell as one engine window with two tabs (#328, smoke w7).
  func testLinksTheEngineOpensInOneWindowAreGivenAWindowEach() throws {
    let rig = try makeRig(sizes: try cascadingSizes())
    let id = try XCTUnwrap(rig.engine.openEngineWindow(request(link)))
    rig.engine.engineCreateTab(url: other, in: id)
    finishTurn()

    XCTAssertEqual(shownURLs(rig), [link, other], "neither page is behind the other")
    let littles = rig.set.littleArkts
    guard littles.count == 2 else { return XCTFail("two windows") }
    XCTAssertEqual(littles[1].window.frame, littles[0].window.frame.offsetBy(dx: -28, dy: -28))
    XCTAssertNotEqual(littles[0].engineWindow, littles[1].engineWindow)
  }

  /// Chromium adds a link to its last active window, which can be a Little Arkt window.
  func testTheSameLinkAddedToAnOpenLittleArktWindowOnlyNudges() throws {
    let rig = try makeRig()
    rig.set.openFromOtherApp([link])
    let little = try XCTUnwrap(rig.set.littleArkts.first)
    let tab = try XCTUnwrap(little.shownTab)
    little.finishMotion()

    rig.engine.engineCreateTab(url: link, in: try XCTUnwrap(little.engineWindow))
    finishTurn()

    XCTAssertEqual(rig.set.littleArkts.count, 1)
    XCTAssertEqual(little.shownTab, tab, "the page it had")
    XCTAssertEqual(rig.engine.tabIDs, [tab], "the second page is closed")
    XCTAssertEqual(little.lastTransition, .nudge)
  }

  /// With the setting off the engine gets the link, and its last active window can be a Little Arkt window (a quick
  /// lookup, or one from before the switch went off). The link is still a Today tab.
  func testTheSettingOffMovesALinkOutOfAnOpenLittleArktWindow() throws {
    let rig = try makeRig()
    let main = rig.set.openWindow()
    rig.set.openFromOtherApp([link])
    let little = try XCTUnwrap(rig.set.littleArkts.first)
    let shown = try XCTUnwrap(little.shownTab)
    rig.set.opensLinksInLittleArkt = { false }

    let tab = rig.engine.engineCreateTab(url: other, in: try XCTUnwrap(little.engineWindow))
    finishTurn()

    XCTAssertEqual(rig.set.littleArkts.count, 1, "no window for the link")
    XCTAssertEqual(little.shownTab, shown, "the page it had")
    XCTAssertEqual(todayURLs(main).first, other)
    XCTAssertEqual(rig.engine.snapshot(of: tab)?.window, main.engineWindow, "the page itself moved")
  }

  /// Also the address the Little Arkt window shows: nothing is closed.
  func testTheSettingOffKeepsTheSameLinkAsAPageOfItsOwn() throws {
    let rig = try makeRig()
    let main = rig.set.openWindow()
    rig.set.openFromOtherApp([link])
    let little = try XCTUnwrap(rig.set.littleArkts.first)
    rig.set.opensLinksInLittleArkt = { false }

    let tab = rig.engine.engineCreateTab(url: link, in: try XCTUnwrap(little.engineWindow))
    finishTurn()

    XCTAssertEqual(rig.engine.snapshot(of: tab)?.window, main.engineWindow)
    XCTAssertEqual(rig.set.littleArkts.count, 1)
  }

  func testAFileTheEngineAddsToALittleArktWindowMovesToTheMainWindow() throws {
    let rig = try makeRig()
    rig.set.openFromOtherApp([link])
    let little = try XCTUnwrap(rig.set.littleArkts.first)
    let file = URL(fileURLWithPath: "/tmp/page.html")

    let tab = rig.engine.engineCreateTab(url: file, in: try XCTUnwrap(little.engineWindow))
    finishTurn()

    XCTAssertEqual(shownURLs(rig), [link])
    let main = try XCTUnwrap(rig.set.controllers.first, "a main window opens when there is none")
    XCTAssertEqual(todayURLs(main).first, file)
    XCTAssertEqual(rig.engine.snapshot(of: tab)?.window, main.engineWindow)
  }

  // MARK: Never an incognito window

  /// An incognito window as the most recent main window. Its pages, to see that none is added.
  private func openIncognito(_ rig: Rig) throws -> (window: ShellWindowController, pages: Int) {
    let incognito = rig.set.openWindow(kind: .incognito)
    NotificationCenter.default.post(name: NSWindow.didBecomeMainNotification, object: incognito.window)
    XCTAssertTrue(rig.set.primary === incognito, "the case under test")
    return (incognito, pages(incognito, rig))
  }

  private func pages(_ window: ShellWindowController, _ rig: Rig) -> Int {
    guard let id = window.engineWindow else { return 0 }
    return rig.engine.tabIDs.filter { rig.engine.snapshot(of: $0)?.window == id }.count
  }

  func testALinkMovedOutOfLittleArktSkipsAnIncognitoWindow() throws {
    let rig = try makeRig()
    rig.set.openFromOtherApp([link])
    let little = try XCTUnwrap(rig.set.littleArkts.first)
    let (incognito, before) = try openIncognito(rig)
    rig.set.opensLinksInLittleArkt = { false }

    let tab = rig.engine.engineCreateTab(url: other, in: try XCTUnwrap(little.engineWindow))
    finishTurn()

    let regular = try XCTUnwrap(rig.set.primaryRegular, "a regular window opens")
    XCTAssertEqual(rig.engine.snapshot(of: tab)?.window, regular.engineWindow)
    XCTAssertEqual(todayURLs(regular).first, other)
    XCTAssertEqual(pages(incognito, rig), before)
  }

  /// A page's own new tab is not a link from another app.
  func testATabAPageOpensInALittleArktWindowStaysThere() throws {
    let rig = try makeRig()
    rig.set.openFromOtherApp([link])
    let little = try XCTUnwrap(rig.set.littleArkts.first)
    rig.engine.engineCreateTab(url: other, in: try XCTUnwrap(little.engineWindow), opener: little.shownTab)
    finishTurn()

    XCTAssertEqual(rig.set.littleArkts.count, 1)
    XCTAssertEqual(shownURLs(rig), [other], "as before")
  }

  // MARK: The same link again (BH-134)

  func testTheSameLinkAgainBringsItsWindowForwardWithTheNudge() throws {
    let rig = try makeRig()
    rig.set.openFromOtherApp([link, other])
    let first = try XCTUnwrap(rig.set.littleArkts.first), second = try XCTUnwrap(rig.set.littleArkts.last)
    first.finishMotion()
    let frame = first.window.frame
    XCTAssertTrue(try isAbove(second.window, first.window))

    rig.set.openFromOtherApp([link])

    XCTAssertEqual(rig.set.littleArkts.count, 2, "no duplicate")
    XCTAssertEqual(rig.engine.tabIDs.count, 2)
    XCTAssertTrue(try isAbove(first.window, second.window))
    XCTAssertEqual(first.lastTransition, .nudge)
    XCTAssertTrue(first.isAnimating)
    XCTAssertEqual(first.window.frame, frame, "the nudge never moves the window")
    XCTAssertEqual(second.lastTransition, .appear, "only the link's own window nudges")
  }

  func testReduceMotionNudgesWithoutMoving() throws {
    let rig = try makeRig()
    rig.set.littleArktReduceMotion = { true }
    rig.set.openFromOtherApp([link])
    let little = try XCTUnwrap(rig.set.littleArkts.first)
    little.finishMotion()
    rig.set.openFromOtherApp([link])
    XCTAssertEqual(little.lastTransition, .nudge)
    XCTAssertTrue(little.isAnimating)
    XCTAssertEqual(little.currentScene[.scale], 1)
    XCTAssertEqual(little.currentScene[.lift], 0)
  }

  func testTheNextWindowCascadesFromTheOneBroughtForward() throws {
    let rig = try makeRig(sizes: try cascadingSizes())
    rig.set.openFromOtherApp([link, other, link])
    let first = try XCTUnwrap(rig.set.littleArkts.first { shownURL($0, rig.engine) == link })

    rig.set.openFromOtherApp([try XCTUnwrap(URL(string: "https://example.org/third"))])

    let third = try XCTUnwrap(rig.set.littleArkts.last)
    XCTAssertEqual(third.window.frame, first.window.frame.offsetBy(dx: -28, dy: -28))
  }

  func testTheSameLinkBringsAHiddenWindowBack() throws {
    let rig = try makeRig()
    rig.set.openFromOtherApp([link])
    let little = try XCTUnwrap(rig.set.littleArkts.first)
    rig.set.littleArktMenus.hideAllWindows(nil)
    XCTAssertFalse(little.window.isVisible)

    rig.set.openFromOtherApp([link])

    XCTAssertTrue(little.window.isVisible)
    XCTAssertEqual(rig.set.littleArkts.count, 1)
  }

  func testTheSameLinkFromTheEngineClosesItsWindowUnseen() throws {
    let rig = try makeRig()
    var archived: [LittleArktClosedWindow] = []
    rig.set.onLittleArktArchive = { archived.append($0); return UUID() }
    rig.engine.openEngineWindow(request(link))
    let little = try XCTUnwrap(rig.set.littleArkts.first)
    little.finishMotion()
    let pages = rig.recovery.pages

    let duplicate = try XCTUnwrap(rig.engine.openEngineWindow(request(link)))
    let window = try XCTUnwrap(rig.engine.host(of: duplicate)?.window)
    window.makeKeyAndOrderFront(nil)                     // as Chromium's `Show()` does
    XCTAssertFalse(window.isVisible, "the duplicate is never on screen")
    finishTurn()

    XCTAssertNil(rig.engine.host(of: duplicate), "its engine window is closed")
    XCTAssertEqual(rig.set.littleArkts.map(\.id), [little.id])
    XCTAssertEqual(rig.engine.tabIDs.count, 1)
    XCTAssertEqual(little.lastTransition, .nudge)
    XCTAssertTrue(archived.isEmpty, "nothing was closed for the user")
    XCTAssertFalse(rig.set.canReopenClosedLittleArkt)
    XCTAssertEqual(rig.recovery.pages, pages)
  }

  /// The links the Chromium engine queued at a cold launch are asked for one after the other.
  func testTheSameLinkTwiceBeforeTheFirstWindowIsAnnouncedOpensOneWindow() throws {
    let rig = try makeRig()
    let first = rig.set.host(for: request(link)), second = rig.set.host(for: request(link))
    rig.engine.createTab(url: link, in: rig.engine.createWindow(host: first))
    rig.engine.createTab(url: link, in: rig.engine.createWindow(host: second))
    finishTurn()
    XCTAssertEqual(shownURLs(rig), [link])
    XCTAssertEqual(rig.engine.tabIDs.count, 1)
  }

  /// The window the link belonged to can close while the engine builds the duplicate.
  func testTheDuplicatesPageGetsAWindowWhenTheFirstOneIsGone() throws {
    let rig = try makeRig()
    rig.engine.openEngineWindow(request(link))
    let first = try XCTUnwrap(rig.set.littleArkts.first)
    rig.engine.openEngineWindow(request(link))
    rig.engine.engineEndWindow(try XCTUnwrap(first.engineWindow), reason: .userClose)
    finishTurn()

    let little = try XCTUnwrap(rig.set.littleArkts.last { $0.isOpen })
    XCTAssertNotEqual(little.id, first.id)
    XCTAssertEqual(shownURL(little, rig.engine), link, "the link is not lost")
    XCTAssertTrue(little.window.isVisible)
  }

  func testAnotherLinkInTheDuplicatesWindowIsKept() throws {
    let rig = try makeRig()
    rig.engine.openEngineWindow(request(link))
    let duplicate = try XCTUnwrap(rig.engine.openEngineWindow(request(link)))
    rig.engine.engineCreateTab(url: other, in: duplicate)
    finishTurn()

    XCTAssertEqual(Set(shownURLs(rig)), [link, other])
    XCTAssertEqual(rig.set.littleArkts.count, 2)
    XCTAssertNil(rig.engine.host(of: duplicate))
  }

  func testARedirectedLinkIsStillTheSameLink() throws {
    let rig = try makeRig()
    rig.set.openFromOtherApp([link])
    let little = try XCTUnwrap(rig.set.littleArkts.first)
    rig.engine.simulateRedirect(try XCTUnwrap(little.shownTab), to: other)
    XCTAssertEqual(shownURLs(rig), [other])

    rig.set.openFromOtherApp([link])
    XCTAssertEqual(rig.set.littleArkts.count, 1)
    XCTAssertEqual(little.lastTransition, .nudge)

    rig.set.openFromOtherApp([other])
    XCTAssertEqual(rig.set.littleArkts.count, 1, "the address it shows counts too")
  }

  func testALinkWhoseWindowMovedOnGetsANewWindow() throws {
    let rig = try makeRig()
    rig.set.openFromOtherApp([link])
    let little = try XCTUnwrap(rig.set.littleArkts.first)
    rig.engine.navigate(try XCTUnwrap(little.shownTab), to: other)

    rig.set.openFromOtherApp([link])

    XCTAssertEqual(shownURLs(rig), [other, link])
  }

  func testAnAddressWithoutAPathIsTheSameLinkAsItsRoot() throws {
    let rig = try makeRig()
    rig.set.openLittleArkt(url: try XCTUnwrap(URL(string: "https://example.com/")))
    rig.set.openFromOtherApp([try XCTUnwrap(URL(string: "HTTPS://Example.com"))])
    XCTAssertEqual(rig.set.littleArkts.count, 1)
    rig.set.openFromOtherApp([try XCTUnwrap(URL(string: "https://example.com/#part"))])
    XCTAssertEqual(rig.set.littleArkts.count, 2, "another fragment is another address")
  }

  func testAPopupOnTheSameAddressDoesNotCount() throws {
    let rig = try makeRig()
    rig.engine.openEngineWindow(EngineWindowRequest(kind: .page, profile: EngineProfileID("default"),
                                                    initialURL: link, isPopup: true))
    rig.set.openFromOtherApp([link])
    XCTAssertEqual(rig.set.littleArkts.count, 2)
  }

  func testAClosingWindowDoesNotCount() throws {
    let rig = try makeRig()
    rig.set.openFromOtherApp([link])
    let first = try XCTUnwrap(rig.set.littleArkts.first)
    first.window.performClose(nil)
    XCTAssertEqual(first.phaseName, .closing)

    rig.set.openFromOtherApp([link])

    let open = rig.set.littleArkts.filter(\.isOpen)
    XCTAssertEqual(open.count, 1)
    XCTAssertNotEqual(open.first?.id, first.id)
  }

  // MARK: The last size (BH-142)

  func testTheLastSizeIsKeptAcrossLaunches() throws {
    let suite = "arkt.links.\(UUID().uuidString)"
    suites.append(suite)
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    let first = try makeRig(sizes: LittleArktSizeStore(defaults: defaults))
    first.set.openFromOtherApp([link])
    let little = try XCTUnwrap(first.set.littleArkts.first)
    XCTAssertEqual(little.window.frame.size, LittleArktLayout.defaultSize)
    little.window.setContentSize(CGSize(width: 600, height: 500))
    little.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification))

    let next = try makeRig(sizes: LittleArktSizeStore(defaults: defaults))
    next.set.openFromOtherApp([link])
    XCTAssertEqual(next.set.littleArkts.first?.window.frame.size, CGSize(width: 600, height: 500))
    XCTAssertEqual(next.set.littleArkts.first?.window.frame.maxX, screen.maxX - LittleArktLayout.rightInset)
  }

  // MARK: A link starts Arkt

  func testALaunchByALinkLeavesTheMainWindowBehind() throws {
    let rig = try makeRig()
    let onScreen = NSWindow(contentRect: CGRect(x: 40, y: 40, width: 200, height: 200), styleMask: [.titled],
                            backing: .buffered, defer: false)          // stands for the window the link was clicked in
    onScreen.isReleasedWhenClosed = false
    onScreen.orderFrontRegardless()
    defer { onScreen.close() }

    let main = rig.set.openLaunchWindow(links: [link])
    XCTAssertTrue(try isAbove(onScreen, main.window), "at the back, also before the link's window opens")
    rig.set.openLaunchPages(links: [link], homepage: nil)

    XCTAssertEqual(shownURLs(rig), [link])
    XCTAssertTrue(main.window?.isVisible ?? false, "restored, not in front")
    XCTAssertNotNil(main.currentNode, "on its tab")
    XCTAssertTrue(try isAbove(rig.set.littleArkts.first?.window, main.window))
    XCTAssertTrue(main.savesSession)
  }

  /// The Chromium engine's queued link opens before the launch window.
  func testALaunchWindowOpenedAfterTheEnginesLinkStaysBehind() throws {
    let rig = try makeRig()
    rig.engine.openEngineWindow(request(link))
    let little = try XCTUnwrap(rig.set.littleArkts.first)

    let main = rig.set.openLaunchWindow(links: [])

    XCTAssertTrue(try isAbove(little.window, main.window))
    XCTAssertTrue(main.savesSession, "the main window keeps the session")
  }

  func testALinksButtonNamesTheSpaceOfTheLaunchWindowOpenedAfterIt() throws {
    let rig = try makeRig()
    rig.engine.openEngineWindow(request(link))
    let little = try XCTUnwrap(rig.set.littleArkts.first)
    XCTAssertEqual(little.topBar.openButton.title, "Open in New Window", "no main window yet")

    let main = rig.set.openLaunchWindow(links: [])

    let space = try XCTUnwrap(main.littleArktTargetSpace)
    XCTAssertEqual(little.topBar.openButton.title, "Open in \(space.title)")
  }

  func testALaunchWithoutALinkOpensTheMainWindowInFront() throws {
    let rig = try makeRig()
    let earlier = rig.set.openWindow(opensFirstTab: false)
    let main = rig.set.openLaunchWindow(links: [URL(fileURLWithPath: "/tmp/arkt-links-test.html")])
    XCTAssertTrue(try isAbove(main.window, earlier.window))
  }

  func testTheHomepageStaysOutOfALaunchByALink() throws {
    let engine = InMemoryEngine()
    let sidebar = StubSidebar()
    _ = sidebar.addSpace(title: "Empty")
    let set = ShellWindowSet(engine: engine, sidebar: sidebar, hostLookup: { [engine] in engine.host(of: $0) })
    sets.append(set)
    let main = set.openLaunchWindow(links: [link])

    set.openLaunchPages(links: [link], homepage: URL(string: "https://home.example/"))

    XCTAssertEqual(set.littleArkts.count, 1)
    XCTAssertNil(main.currentNode)
  }

  // MARK: Settings > Links

  func testTheLinksSectionCarriesTheSwitch() throws {
    let settings = AppSettings.ephemeral()
    let controller = SettingsWindowController(settings: settings, services: SettingsServices())
    defer { controller.close() }
    controller.show(pane: .general)
    let id = AXID.Settings.control("general", "littleArktExternalLinks")
    let content = try XCTUnwrap(controller.window?.contentView)
    let toggle = try XCTUnwrap(Self.view(id, in: content) as? SettingsSwitch)
    XCTAssertEqual(toggle.state, .on)
    XCTAssertEqual(toggle.enclosingSettingsRow?.labelText, "Links from other apps open in Little Arkt")

    toggle.onChange?(false)
    XCTAssertFalse(settings.opensLinksInLittleArkt)
    settings.resetToDefaults()
    XCTAssertEqual(toggle.state, .on, "it follows the setting")
  }

  private static func view(_ identifier: String, in root: NSView) -> NSView? {
    if root.accessibilityIdentifier() == identifier { return root }
    for child in root.subviews { if let hit = view(identifier, in: child) { return hit } }
    return nil
  }
}
