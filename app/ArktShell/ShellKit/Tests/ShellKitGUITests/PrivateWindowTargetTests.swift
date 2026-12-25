import AppKit
@testable import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// #1203: a page of the shared sidebar never lands in a blank or incognito window because that window was the last one in
/// front: Little Arkt's Open in, links and files from other apps, and rows shown again use a regular window.
/// InMemoryEngine; no wall-clock waits.
@MainActor
final class PrivateWindowTargetTests: XCTestCase {
  private var sets: [ShellWindowSet] = []
  private let page = URL(string: "https://example.com/story")!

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
  }

  private struct Rig {
    let set: ShellWindowSet
    let engine: InMemoryEngine

    @MainActor func pages(in window: ShellWindowController) -> Int {
      guard let id = window.engineWindow else { return 0 }
      return engine.tabIDs.filter { engine.snapshot(of: $0)?.window == id }.count
    }
  }

  private func makeRig() throws -> Rig {
    let engine = InMemoryEngine()
    var sidebar = SidebarModel.Sidebar()
    for name in ["one", "two"] {
      let space = sidebar.addSpace(title: name)
      _ = try sidebar.addTab(url: EngineWorld.url(name), title: name, in: .today(space))
    }
    let source = ModelSidebarSource(sidebar: sidebar, now: { EngineWorld.now })
    let set = ShellWindowSet(engine: engine, sidebar: source, hostLookup: { [engine] in engine.host(of: $0) })
    set.littleArktReduceMotion = { false }
    set.littleArktConfigure = { $0.drivesDisplayLink = false }
    engine.windowHostProvider = { [unowned set] in set.host(for: $0) }
    sets.append(set)
    return Rig(set: set, engine: engine)
  }

  /// A private window with one page, the most recent main window.
  private func openPrivate(_ kind: ShellWindowSet.WindowKind, in rig: Rig) throws -> ShellWindowController {
    let window = rig.set.openWindow(opensFirstTab: false, kind: kind)
    window.openPrivately(URL(string: "https://example.org/private")!)
    NotificationCenter.default.post(name: NSWindow.didBecomeMainNotification, object: window.window)
    XCTAssertTrue(rig.set.primary === window, "the case under test")
    XCTAssertEqual(rig.pages(in: window), 1)
    return window
  }

  private func openIn(_ little: LittleArktWindowController) {
    little.openIn()
    little.flight?.runToEnd()
    little.finishMotion()
  }

  private func todayURLs(_ window: ShellWindowController) -> [URL] {
    guard let space = window.currentSpace else { return [] }
    return window.sidebar.children(of: .today(space)).compactMap { node in
      if case .tab(_, let url, _)? = window.sidebar.node(node) { return url }
      return nil
    }
  }

  // MARK: Little Arkt's Open in

  func testOpenInGoesToTheRegularWindowBehindAPrivateOne() throws {
    for kind in [ShellWindowSet.WindowKind.incognito, .blank] {
      let rig = try makeRig()
      let regular = rig.set.openWindow()
      let little = rig.set.openLittleArkt(url: page)
      let tab = try XCTUnwrap(little.shownTab)
      little.finishMotion()
      let hidden = try openPrivate(kind, in: rig)

      openIn(little)

      XCTAssertEqual(rig.engine.snapshot(of: tab)?.window, regular.engineWindow, "\(kind)")
      XCTAssertEqual(rig.pages(in: hidden), 1, "\(kind): its own page only")
      XCTAssertEqual(todayURLs(regular).first, page, "\(kind)")
      XCTAssertEqual(rig.set.sidebar.spaceOrder.count, 2, "\(kind): no Space is made for the page")
    }
  }

  func testOpenInWithOnlyAPrivateWindowOpensARegularOne() throws {
    let rig = try makeRig()
    let little = rig.set.openLittleArkt(url: page)
    let tab = try XCTUnwrap(little.shownTab)
    little.finishMotion()
    let hidden = try openPrivate(.incognito, in: rig)

    openIn(little)

    XCTAssertEqual(rig.pages(in: hidden), 1)
    let regular = try XCTUnwrap(rig.set.primaryRegular, "a regular window opens")
    XCTAssertEqual(rig.engine.snapshot(of: tab)?.window, regular.engineWindow)
  }

  /// The button names the Space of the window the page goes to.
  func testOpenInNamesTheRegularWindowsSpace() throws {
    let rig = try makeRig()
    let regular = rig.set.openWindow()
    let spaces = rig.set.sidebar.spaceOrder
    regular.sidebarController.showSpace(spaces[0])
    let little = rig.set.openLittleArkt(url: page)
    let hidden = try openPrivate(.incognito, in: rig)
    hidden.sidebarController.showSpace(spaces[1])

    XCTAssertEqual(little.targetSpace()?.id, spaces[0])
  }

  // MARK: Links and files from other apps

  func testALinkFromAnotherAppGoesToTheRegularWindow() throws {
    let rig = try makeRig()
    let regular = rig.set.openWindow()
    let hidden = try openPrivate(.incognito, in: rig)

    rig.set.openFromOtherApp([page])

    XCTAssertEqual(todayURLs(regular).first, page)
    XCTAssertEqual(rig.pages(in: hidden), 1)
    XCTAssertEqual(rig.set.controllers.count, 2)
  }

  // MARK: Rows of the shared sidebar

  /// Every way to a shared tab from a private window: a pick in its command bar, a keyboard command, and the rows the
  /// app shows itself.
  func testATabPickedInAPrivateWindowIsShownInTheRegularWindow() throws {
    let ways: [(String, @MainActor (ShellWindowController, NodeID) -> Void)] = [
      ("command bar", { $0.commandBar.onSwitch?($1) }),
      ("keyboard", { $0.activateByKeyboard($1) }),
      ("the app", { $0.activate(node: $1) }),
    ]
    for (name, pick) in ways {
      let rig = try makeRig()
      let regular = rig.set.openWindow()
      let node = try XCTUnwrap(regular.currentNode)
      let tab = try XCTUnwrap(regular.currentTab)
      let hidden = try openPrivate(.incognito, in: rig)
      let shown = hidden.currentTab

      pick(hidden, node)

      XCTAssertEqual(rig.engine.snapshot(of: tab)?.window, regular.engineWindow, name)
      XCTAssertEqual(regular.currentNode, node, name)
      XCTAssertEqual(rig.pages(in: hidden), 1, name)
      XCTAssertEqual(hidden.currentTab, shown, "\(name): the private page stays shown")
    }
  }

  /// Cmd-1 and Cmd-Opt-Down reach the Favorites from a private window too.
  func testAFavoriteReachedByKeyboardIsShownInTheRegularWindow() throws {
    let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    item.tag = 1
    let ways: [(String, @MainActor (ShellWindowController) -> Void)] = [
      ("Cmd-1", { $0.goToSidebarItem(item) }), ("Cmd-Opt-Down", { $0.nextSidebarTab(nil) }),
    ]
    for (name, press) in ways {
      let rig = try makeRig()
      let regular = rig.set.openWindow()
      let favorite = try rig.set.sidebar.addTab(url: page, title: "Favorite",
                                                in: .favorites(profile: regular.sidebarController.profile), at: 0)
      let hidden = try openPrivate(.incognito, in: rig)

      press(hidden)

      XCTAssertEqual(rig.pages(in: hidden), 1, name)
      XCTAssertEqual(regular.currentNode, favorite, name)
    }
  }

  func testATabPickedWithOnlyAPrivateWindowOpensARegularOne() throws {
    let rig = try makeRig()
    let hidden = try openPrivate(.blank, in: rig)
    let space = try XCTUnwrap(rig.set.sidebar.spaceOrder.first)
    let node = try XCTUnwrap(hidden.sidebar.children(of: .today(space)).first)

    hidden.commandBar.onSwitch?(node)

    XCTAssertEqual(rig.set.primaryRegular?.currentNode, node)
    XCTAssertEqual(rig.pages(in: hidden), 1)
  }
}
