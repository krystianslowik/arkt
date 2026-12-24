import AppKit
import Carbon.HIToolbox
@testable import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// Little Arkt (#314): popups open in a small window with the brand frame, "Open in" moves the page into the main
/// window as the first Today tab without a reload, the window closes through the engine, several windows cascade, and
/// Reduce Motion only fades.
@MainActor
final class LittleArktWindowTests: XCTestCase {
  private var sets: [ShellWindowSet] = []
  private let popupURL = URL(string: "arkt-test://page/SignIn")!

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  // XCTest keeps each test case object until the run ends: release the windows too, not only hide them (#805).
  override func tearDown() async throws {
    for set in sets {
      for controller in set.controllers { controller.close() }
      for little in set.littleArkts { little.window.close() }
    }
    for set in sets { set.closeAllForTesting() }
    sets = []
  }

  private func makeSet(reduceMotion: Bool = false) throws
    -> (set: ShellWindowSet, engine: InMemoryEngine, world: EngineWorld) {
    let engine = InMemoryEngine()
    let world = try EngineWorld.make()
    let source = ModelSidebarSource(sidebar: world.sidebar, now: { EngineWorld.now })
    let set = ShellWindowSet(engine: engine, sidebar: source, hostLookup: { [engine] in engine.host(of: $0) })
    set.littleArktReduceMotion = { reduceMotion }
    engine.windowHostProvider = { [weak set] request in
      guard let set else { preconditionFailure("the set outlives the test") }
      return set.host(for: request)
    }
    sets.append(set)
    return (set, engine, world)
  }

  private func popupRequest(bounds: CGRect? = nil) -> EngineWindowRequest {
    EngineWindowRequest(kind: .page, bounds: bounds, profile: EngineProfileID("default"), initialURL: popupURL,
                        isPopup: true)
  }

  private func openPopup(_ engine: InMemoryEngine, _ set: ShellWindowSet, bounds: CGRect? = nil) throws
    -> (LittleArktWindowController, EngineWindowID, TabID) {
    let id = try XCTUnwrap(engine.openEngineWindow(popupRequest(bounds: bounds)))
    let little = try XCTUnwrap(set.littleArkts.first { $0.engineWindow == id })
    let tab = try XCTUnwrap(engine.activeTab(in: id))
    return (little, id, tab)
  }

  // MARK: Open

  func testAPagePopupOpensInALittleArktWindowNotABrowserWindow() throws {
    let (set, engine, _) = try makeSet()
    _ = set.openWindow()

    let (little, _, tab) = try openPopup(engine, set)

    XCTAssertEqual(set.controllers.count, 1, "no second browser window")
    XCTAssertTrue(little.window.isVisible)
    XCTAssertEqual(little.window.accessibilityLabel(), LittleArktCopy.windowDescription)
    let page = try XCTUnwrap(engine.contentView(for: tab))
    XCTAssertTrue(page.isDescendant(of: little.card), "the page is mounted in the card")
    XCTAssertEqual(little.topBar.hostLabel.stringValue, "page")
    XCTAssertEqual(little.topBar.openButton.title, "Open as Tab", "a popup's action is the quiet Open as Tab")
    XCTAssertFalse(little.topBar.usesAccent)
    XCTAssertEqual(little.topBar.chooserButton.title, "", "the chevron segment draws no title")
    XCTAssertTrue(little.topBar.lockView.isHidden, "no lock for a page that is not secure")
  }

  // MARK: Lock (#1115)

  private func openSecurePage(_ engine: InMemoryEngine, _ set: ShellWindowSet) throws
    -> (little: LittleArktWindowController, tab: TabID) {
    _ = set.openWindow(opensFirstTab: false)
    let little = set.openLittleArkt(url: try XCTUnwrap(URL(string: "https://atlas.example/three-days")))
    let id = try XCTUnwrap(little.engineWindow)
    return (little, try XCTUnwrap(engine.activeTab(in: id)))
  }

  /// What VoiceOver gets for the host: AppKit offers the label's cell.
  private func spokenHost(_ little: LittleArktWindowController) -> String? {
    little.topBar.hostLabel.cell?.accessibilityValue() as? String
  }

  /// The address stays the same throughout: only the connection changes, as after a certificate decision.
  func testTheLockFollowsTheConnectionAtTheSameAddress() throws {
    let (set, engine, _) = try makeSet()
    let (little, tab) = try openSecurePage(engine, set)
    let address = "https://atlas.example/three-days"
    XCTAssertFalse(little.topBar.lockView.isHidden, "a secure page has the lock")
    XCTAssertEqual(spokenHost(little), "atlas.example")
    XCTAssertEqual(little.topBar.hostLabel.accessibilityHelp(), address)

    let refused: [(PageConnection, String)] = [
      (.certificateError, "Not secure"), (.notSecure, "Not secure"), (.notFullySecure, "Not fully secure"),
      (.flagged, "Dangerous"),
    ]
    for (connection, words) in refused {
      engine.setConnection(tab, connection)
      XCTAssertTrue(little.topBar.lockView.isHidden, "no lock: \(connection)")
      XCTAssertEqual(spokenHost(little), "\(words), atlas.example", "\(connection)")
      XCTAssertEqual(little.topBar.hostLabel.stringValue, "atlas.example", "the drawn host stays: \(connection)")

      engine.setConnection(tab, .secure)
      XCTAssertFalse(little.topBar.lockView.isHidden, "the lock is back after \(connection)")
      XCTAssertEqual(spokenHost(little), "atlas.example", "after \(connection)")
    }
  }

  func testTheLockFollowsANewAddress() throws {
    let (set, engine, _) = try makeSet()
    let (little, tab) = try openSecurePage(engine, set)

    engine.navigate(tab, to: try XCTUnwrap(URL(string: "http://plain.example/")))
    XCTAssertEqual(little.topBar.hostLabel.stringValue, "plain.example")
    XCTAssertTrue(little.topBar.lockView.isHidden)
    XCTAssertEqual(spokenHost(little), "Not secure, plain.example")
    XCTAssertEqual(little.topBar.hostLabel.accessibilityHelp(), "http://plain.example/")

    engine.navigate(tab, to: try XCTUnwrap(URL(string: "https://atlas.example/")))
    XCTAssertEqual(little.topBar.hostLabel.stringValue, "atlas.example")
    XCTAssertFalse(little.topBar.lockView.isHidden)
    XCTAssertEqual(spokenHost(little), "atlas.example")
    XCTAssertEqual(little.topBar.hostLabel.accessibilityHelp(), "https://atlas.example/")
  }

  func testAnEngineThatDoesNotSayGetsNoLock() throws {
    let (set, engine, _) = try makeSet()
    engine.offersSiteSettings = false
    let (little, _) = try openSecurePage(engine, set)
    XCTAssertEqual(little.topBar.hostLabel.stringValue, "atlas.example")
    XCTAssertTrue(little.topBar.lockView.isHidden, "https alone is not enough")
    XCTAssertEqual(spokenHost(little), "atlas.example", "nothing is said about the connection")
  }

  func testANormalExtensionWindowStaysABrowserWindow() throws {
    let (set, engine, _) = try makeSet()
    _ = set.openWindow()
    _ = try XCTUnwrap(engine.openEngineWindow(EngineWindowRequest(kind: .extension, profile: EngineProfileID("d"))))
    XCTAssertTrue(set.littleArkts.isEmpty)
    XCTAssertEqual(set.controllers.count, 2)
  }

  func testTheWindowHasTheBrandFrameTopBarAndCard() throws {
    let (set, engine, _) = try makeSet()
    _ = set.openWindow()
    let (little, _, _) = try openPopup(engine, set)
    little.finishMotion()
    little.window.contentView?.layoutSubtreeIfNeeded()
    let bounds = try XCTUnwrap(little.window.contentView?.bounds)
    XCTAssertEqual(little.card.frame, LittleArktLayout.cardFrame(in: bounds))
    XCTAssertEqual(little.topBar.frame, LittleArktLayout.topBarFrame(in: bounds))
    XCTAssertTrue(CATransform3DIsIdentity(little.contentLayer?.transform ?? CATransform3DMakeScale(2, 2, 1)))
  }

  func testARequestedPageFrameIsHonoured() throws {
    let (set, engine, _) = try makeSet()
    _ = set.openWindow()
    let visible = try XCTUnwrap(NSScreen.main?.visibleFrame)
    let page = CGRect(x: visible.midX - 250, y: visible.midY - 200, width: 500, height: 400).integral
    let (little, _, _) = try openPopup(engine, set, bounds: page)
    XCTAssertEqual(little.window.frame, LittleArktLayout.frame(forRequestedPage: page, in: visible))
  }

  func testTheChooserOpensBelowTheChevron() throws {
    let (set, engine, _) = try makeSet()
    _ = set.openWindow()
    let (little, _, _) = try openPopup(engine, set)
    little.window.contentView?.layoutSubtreeIfNeeded()
    let chevron = little.topBar.chooserButton
    let origin = LittleArktWindowController.menuOrigin(below: chevron)
    let inWindow = chevron.convert(origin, to: nil)
    let chevronInWindow = chevron.convert(chevron.bounds, to: nil)
    XCTAssertEqual(inWindow.y, chevronInWindow.minY - 4, accuracy: 0.5, "the menu starts below the chevron")
  }

  /// #863: the window's top rim spans the window at its smallest size, in light and dark; only the buttons' host is
  /// narrowed, and the host label and Open as Tab in the same bar keep their clicks.
  func testWindowTopRimSpansTheWindow() throws {
    let (set, engine, _) = try makeSet()
    _ = set.openWindow()
    for appearance in [NSAppearance.Name.aqua, .darkAqua] {
      let (little, _, _) = try openPopup(engine, set)
      little.finishMotion()
      let window = little.window
      window.appearance = NSAppearance(named: appearance)
      window.setFrame(NSRect(origin: window.frame.origin, size: window.minSize), display: false)
      window.contentView?.layoutSubtreeIfNeeded()
      window.layoutTrafficLights()
      let close = try XCTUnwrap(window.standardWindowButton(.closeButton))
      let metrics = ShellMetrics.standard
      let hostWidth = metrics.trafficLightOrigin.x * 2 + metrics.trafficLightSpacing * 2 + close.frame.width
      try assertTopRimSpansTheWindow(window, buttonHostWidth: hostWidth,
                                     clicks: [(centerInWindow(little.topBar.hostLabel), little.topBar),
                                              (centerInWindow(little.topBar.openButton), little.topBar.openButton)],
                                     appearance.rawValue)
      XCTAssertEqual(close.convert(close.bounds, to: nil).minX, metrics.trafficLightOrigin.x, "\(appearance.rawValue)")
    }
  }

  /// #989: the window takes its page's title (`titleChanged`, `mount`), and a new title makes AppKit lay the titlebar
  /// out again at once. The buttons and their host stay where the window put them.
  func testTrafficLightsStayPutWhenThePageTitleChanges() throws {
    let (set, engine, _) = try makeSet()
    _ = set.openWindow()
    let (little, _, _) = try openPopup(engine, set)
    little.finishMotion()
    little.window.layoutIfNeeded()
    try assertTitlebarStaysPut(little.window, "Little Arkt")
    let close = try XCTUnwrap(little.window.standardWindowButton(.closeButton))
    XCTAssertEqual(close.convert(close.bounds, to: nil).minX, ShellMetrics.standard.trafficLightOrigin.x)
  }

  // MARK: Cascade

  func testSeveralWindowsCascadeFromTheTopRight() throws {
    let (set, engine, _) = try makeSet()
    _ = set.openWindow()
    let visible = try XCTUnwrap(NSScreen.main?.visibleFrame)
    let (first, _, _) = try openPopup(engine, set)
    let (second, _, _) = try openPopup(engine, set)
    let expected = LittleArktLayout.placement(size: LittleArktLayout.defaultSize, frontmost: nil, in: visible)
    XCTAssertEqual(first.window.frame, expected)
    XCTAssertEqual(second.window.frame, expected.offsetBy(dx: -28, dy: -28))
  }

  // MARK: Open in

  func testOpenInMovesThePageToTheTopOfTodaySelected() throws {
    let (set, engine, _) = try makeSet()
    let main = set.openWindow()
    let (little, littleWindow, tab) = try openPopup(engine, set)
    let view = try XCTUnwrap(engine.contentView(for: tab))
    let space = try XCTUnwrap(main.currentSpace)

    little.openIn()
    little.flight?.runToEnd()                               // the flight's own steps: LittleArktFlightTests
    waitUntil("the page is in the main window") { main.currentTab == tab }

    XCTAssertEqual(engine.snapshot(of: tab)?.window, main.engineWindow)
    XCTAssertTrue(engine.contentView(for: tab) === view, "the same page view, not a reload")
    XCTAssertTrue(view.isDescendant(of: main.rootView.card))
    let firstToday = main.sidebar.children(of: .today(space)).first
    XCTAssertEqual(firstToday.flatMap { main.tabsByNode[$0] }, tab)
    waitUntil("the emptied Little Arkt window closes") { !little.window.isVisible }
    XCTAssertFalse(engine.windowIDs.contains(littleWindow))
    XCTAssertTrue(set.littleArkts.isEmpty)
  }

  func testOpenInWithoutAMainWindowOpensOne() throws {
    let (set, engine, _) = try makeSet()
    let (little, _, tab) = try openPopup(engine, set)
    XCTAssertTrue(set.controllers.isEmpty)

    little.openIn()

    waitUntil("a main window opened") { !set.controllers.isEmpty }
    let main = try XCTUnwrap(set.controllers.first)
    waitUntil("the page is in the new main window") { main.currentTab == tab }
    XCTAssertEqual(engine.snapshot(of: tab)?.window, main.engineWindow)
  }

  // MARK: Close

  func testTheCloseButtonAsksTheEngineAndTheWindowGoes() throws {
    let (set, engine, _) = try makeSet()
    _ = set.openWindow()
    let (little, id, _) = try openPopup(engine, set)

    little.window.performClose(nil)

    waitUntil("the window closed") { !little.window.isVisible }
    XCTAssertFalse(engine.windowIDs.contains(id))
    XCTAssertTrue(set.littleArkts.isEmpty)
  }

  func testThePageClosingItsPopupFadesTheWindowOut() throws {
    let (set, engine, _) = try makeSet()
    _ = set.openWindow()
    let (little, id, _) = try openPopup(engine, set)

    engine.closeWindow(id)                                  // window.close() in the page

    XCTAssertEqual(little.lastTransition, .fadeOut)
    waitUntil("the faded window closed") { !little.window.isVisible }
  }

  func testCommandWClosesTheLittleArktWindow() throws {
    let (set, engine, _) = try makeSet()
    _ = set.openWindow()
    let (little, id, _) = try openPopup(engine, set)
    little.closeTab(nil)
    waitUntil("the window closed") { !engine.windowIDs.contains(id) }
  }

  /// KB-047 (#599): Cmd-E is the main window's, for its pinned extensions. In a Little Arkt window the page keeps it,
  /// even with extensions pinned, and the main menu does not swallow it.
  func testCommandEReachesTheLittleArktPage() throws {
    let (set, engine, _) = try makeSet()
    let main = set.openWindow()
    let mainWindow = try XCTUnwrap(main.engineWindow)
    engine.setExtensionActions([ExtensionAction(id: "a", name: "A", isPinned: true)], in: mainWindow)
    let (little, _, _) = try openPopup(engine, set)
    let saved = NSApp.mainMenu
    NSApp.mainMenu = MainMenu.make(commands: AppCommands()).menu
    defer { NSApp.mainMenu = saved }
    let page = SwallowingPageView(frame: NSRect(x: 0, y: 0, width: 50, height: 50))
    little.window.contentView?.addSubview(page)
    XCTAssertTrue(little.window.makeFirstResponder(page))
    let source = CGEventSource(stateID: .privateState)
    let cg = try XCTUnwrap(CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_E), keyDown: true))
    cg.flags = .maskCommand
    let event = try XCTUnwrap(NSEvent(cgEvent: cg))
    XCTAssertTrue(little.window.performKeyEquivalent(with: event))
    XCTAssertEqual(page.keyEquivalents, 1, "the Little Arkt page has Cmd-E")
    XCTAssertFalse(try XCTUnwrap(NSApp.mainMenu).performKeyEquivalent(with: event), "the menu does not take it")
    XCTAssertTrue(engine.ranExtensionActions.isEmpty)
    page.removeFromSuperview()
  }

  // MARK: Motion

  func testTheAppearIsSpringDrivenOnTheContentLayerOnly() throws {
    let (set, engine, _) = try makeSet()
    _ = set.openWindow()
    let (little, _, _) = try openPopup(engine, set)
    let frame = little.window.frame
    XCTAssertEqual(little.lastTransition, .appear)
    XCTAssertTrue(little.isAnimating)
    little.finishMotion()
    XCTAssertEqual(little.window.frame, frame, "the window frame never animates")
    XCTAssertEqual(little.window.alphaValue, 1, "opacity is the window's, so its shadow fades with it")
    XCTAssertTrue(CATransform3DIsIdentity(little.contentLayer?.transform ?? CATransform3DMakeScale(2, 2, 1)))
  }

  func testReduceMotionAppearOnlyFades() throws {
    let (set, engine, _) = try makeSet(reduceMotion: true)
    _ = set.openWindow()
    let (little, _, _) = try openPopup(engine, set)
    XCTAssertTrue(CATransform3DIsIdentity(little.contentLayer?.transform ?? CATransform3DMakeScale(2, 2, 1)),
                  "no lift and no scale under Reduce Motion")
    XCTAssertLessThan(little.window.alphaValue, 1)
    little.finishMotion()
    XCTAssertEqual(little.window.alphaValue, 1)
  }

  func testAnOpenInDuringTheAppearPicksUpFromTheCurrentScene() throws {
    let (set, engine, _) = try makeSet()
    let main = set.openWindow()
    let (little, _, tab) = try openPopup(engine, set)
    XCTAssertTrue(little.isAnimating)
    little.openIn()
    let flight = try XCTUnwrap(little.flight, "the open main window takes the flight")
    flight.runToEnd()
    XCTAssertEqual(little.lastTransition, .fadeOut, "the small frame faded")
    waitUntil("the page is in the main window") { main.currentTab == tab }
  }
}
