import AppKit
@testable import CoreBridge
import EngineAPI
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// A window that closes takes everything it showed with it: the Peek over its page, its panes and its small windows,
/// each with the page inside, also when something was still moving. The engine and the window set live on, as they do
/// in the app, so a page that is still held here would go on using memory. Everything is made inside an autorelease
/// pool, and weak references are read once it has drained.
@MainActor
final class PageViewReleaseTests: XCTestCase {
  private static let link = URL(string: "https://atlas.example/lisbon")!

  /// What outlives the window in the app too.
  private var engine: InMemoryEngine!
  private var set: ShellWindowSet!

  private final class Probe {
    weak var object: AnyObject?
    let name: String
    init(_ object: AnyObject, _ name: String) {
      self.object = object
      self.name = name
    }
  }

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  // XCTest keeps each test case object until the run ends (#805).
  override func tearDown() async throws {
    set?.closeAllForTesting()
    set = nil
    engine = nil
  }

  private func makeWindow() throws -> (ShellWindowController, EngineWorld) {
    let world = try EngineWorld.make()
    return (try makeWindow(world), world)
  }

  private func makeWindow(_ world: EngineWorld) throws -> ShellWindowController {
    let engine = InMemoryEngine()
    let source = ModelSidebarSource(sidebar: world.sidebar, now: { EngineWorld.now })
    let set = ShellWindowSet(engine: engine, sidebar: source, hostLookup: { [weak engine] in engine?.host(of: $0) })
    engine.windowHostProvider = { [weak set] request in
      guard let set else { preconditionFailure("the set outlives the test") }
      return set.host(for: request)
    }
    self.engine = engine
    self.set = set
    let main = set.openWindow()
    main.window?.setFrame(NSRect(x: 0, y: 0, width: 1200, height: 800), display: false)
    main.window?.contentView?.layoutSubtreeIfNeeded()
    main.peek.linkSettings = { PeekLinkSettings() }
    main.peek.announce = { _, _ in }
    main.onArchive = { [source] in source.archive($0, reason: .manual, at: EngineWorld.now) }
    return main
  }

  private func probes(of main: ShellWindowController) throws -> [Probe] {
    [Probe(main, "controller"), Probe(try XCTUnwrap(main.window), "window"), Probe(main.rootView, "root view")]
  }

  private func openPeek(in main: ShellWindowController, _ world: EngineWorld) throws -> [Probe] {
    main.peek.reduceMotion = { false }
    main.activate(node: world.pinned)
    let source = try XCTUnwrap(main.engineTab(of: world.pinned))
    XCTAssertEqual(engine.simulateLinkActivation(in: source, url: Self.link, modifiers: [], disposition: .currentTab),
                   .cancel)
    waitUntil("the Peek opened") { main.peek.session != nil }
    let overlay = try XCTUnwrap(main.peek.overlay)
    return [Probe(main.peek, "Peek controller"), Probe(overlay, "overlay"), Probe(overlay.card, "card"),
            Probe(overlay.card.toolbar, "card toolbar"), Probe(try XCTUnwrap(overlay.card.page), "Peek's page")]
  }

  private func assertAllReleased(_ probes: [Probe], _ what: String, file: StaticString = #filePath,
                                 line: UInt = #line) {
    XCTAssertFalse(probes.isEmpty, "the test made no probes", file: file, line: line)
    let alive = probes.filter { $0.object != nil }.map(\.name)
    XCTAssertEqual(alive, [], "\(what): still alive after the close", file: file, line: line)
  }

  // MARK: Peek

  private enum Moment: CaseIterable { case opening, open, dragging, closing, expanding }

  private func bring(_ main: ShellWindowController, to moment: Moment) throws {
    let peek = main.peek
    let overlay = try XCTUnwrap(peek.overlay)
    if moment != .opening { peek.animator.settleNow() }
    switch moment {
    case .opening, .open: break
    case .dragging:
      overlay.dragHandle.onBegan?()
      overlay.dragHandle.onChanged?(40)
    case .closing: peek.close(.control)
    case .expanding: peek.openAsTab()
    }
    let phase: PeekSession.Phase = switch moment {
    case .opening: .opening
    case .open: .open
    case .dragging: .dragging
    case .closing: .closing
    case .expanding: .expanding
    }
    XCTAssertEqual(peek.session?.phase, phase)
  }

  /// The close button and Close Window: the engine closes the pages, then the window goes.
  func testAWindowTheUserClosedTakesItsPeekWithIt() throws {
    for moment in Moment.allCases {
      var probes: [Probe] = []
      try autoreleasepool {
        let (main, world) = try makeWindow()
        probes = try self.probes(of: main) + openPeek(in: main, world)
        try bring(main, to: moment)
        main.window?.performClose(nil)
        waitUntil("the window closed") { main.isClosed }        // never asks the set: nothing else may have to
        XCTAssertEqual(engine.tabIDs, [], "\(moment): the engine closed every page")
      }
      assertAllReleased(probes, "\(moment)")
    }
  }

  /// A window closed without asking the engine first: the engine has not closed the pages yet.
  func testAWindowClosedAtOnceLetsGoOfItsPeeksPage() throws {
    for moment in Moment.allCases {
      var probes: [Probe] = []
      try autoreleasepool {
        let (main, world) = try makeWindow()
        probes = try self.probes(of: main) + openPeek(in: main, world)
        try bring(main, to: moment)
        main.close()
        for id in engine.windowIDs { engine.closeWindow(id) }
      }
      assertAllReleased(probes, "\(moment)")
    }
  }

  /// A Peek that waits behind another tab ends with the window too, with no copy of it.
  func testAWindowTheUserClosedTakesItsHiddenPeekWithIt() throws {
    var probes: [Probe] = []
    try autoreleasepool {
      let (main, world) = try makeWindow()
      probes = try self.probes(of: main) + openPeek(in: main, world)
      main.peek.animator.settleNow()
      main.activate(node: world.today[0])
      XCTAssertEqual(main.peek.hiddenPeeks.count, 1)
      main.window?.performClose(nil)
      waitUntil("the window closed") { main.isClosed }
      XCTAssertEqual(engine.tabIDs, [], "the engine closed every page")
    }
    assertAllReleased(probes, "hidden")
  }

  // MARK: The other surfaces with a page

  func testAWindowClosedWhileItsPanesMoveTakesThemWithIt() throws {
    var probes: [Probe] = []
    try autoreleasepool {
      var world = try EngineWorld.make()
      let third = try world.sidebar.addTab(url: EngineWorld.url("third"), title: "Third", in: .split(world.split))
      let main = try makeWindow(world)
      main.activate(node: world.panes[0])
      main.window?.contentView?.layoutSubtreeIfNeeded()
      main.rootView.split.reduceMotion = { false }
      let cards = main.rootView.split.paneCards
      XCTAssertEqual(cards.count, 3)
      probes = try self.probes(of: main) + cards.map { Probe($0, "pane card") }
      for pane in world.panes + [third] {
        let tab = try XCTUnwrap(main.engineTab(of: pane))
        probes.append(Probe(try XCTUnwrap(engine.contentView(for: tab)), "pane's page"))
      }
      main.closePane(at: 2)
      waitUntil("the other two are on their way") { main.rootView.split.isReflowing }
      main.window?.performClose(nil)
      waitUntil("the window closed") { main.isClosed }
    }
    assertAllReleased(probes, "split")
  }

  func testAWindowClosedWhileSomethingMovesIsReleased() throws {
    let motions: [(String, (ShellWindowController) -> Bool)] = [
      ("the Space changes", { main in
        main.sidebarController.view.pager.reduceMotionForTesting = false
        main.nextSpace(nil)
        return main.sidebarController.view.pager.isSettling
      }),
      ("the command bar opens", { main in
        main.newTab(nil)
        return main.commandBar.isVisible
      })
    ]
    for (name, start) in motions {
      var probes: [Probe] = []
      try autoreleasepool {
        var world = try EngineWorld.make()
        _ = world.sidebar.addSpace(title: "Home")
        let main = try makeWindow(world)
        main.activate(node: world.today[0])
        probes = try self.probes(of: main)
        let tab = try XCTUnwrap(main.engineTab(of: world.today[0]))
        probes.append(Probe(try XCTUnwrap(engine.contentView(for: tab)), "page"))
        XCTAssertTrue(start(main), name)
        main.window?.performClose(nil)
        waitUntil("the window closed") { main.isClosed }
      }
      assertAllReleased(probes, name)
    }
  }

  func testALittleArktWindowClosedWhileItAppearsTakesItsPageWithIt() throws {
    var probes: [Probe] = []
    try autoreleasepool {
      let (main, _) = try makeWindow()
      set.littleArktReduceMotion = { false }
      let request = EngineWindowRequest(kind: .page, bounds: nil, profile: EngineProfileID("default"),
                                        initialURL: Self.link, isPopup: true)
      let id = try XCTUnwrap(engine.openEngineWindow(request))
      let little = try XCTUnwrap(set.littleArkts.first { $0.engineWindow == id })
      let tab = try XCTUnwrap(engine.activeTab(in: id))
      probes = [Probe(little, "Little Arkt controller"), Probe(little.window, "Little Arkt window"),
                Probe(little.rootView, "Little Arkt root view"),
                Probe(try XCTUnwrap(engine.contentView(for: tab)), "Little Arkt's page")]
      engine.closeWindow(id)
      waitUntil("the small window closed") { self.set.littleArkts.isEmpty }
      withExtendedLifetime(main) {}
    }
    assertAllReleased(probes, "Little Arkt")
  }
}
