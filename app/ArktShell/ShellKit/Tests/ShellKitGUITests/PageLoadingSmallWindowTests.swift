import AppKit
@testable import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// The page loading line on the Peek's card and in Little Arkt windows (#1173, design/page-loading/README.md): the main
/// window's line with its timing. The line's clock, the Peek's motion and the small window's motion are stepped by
/// hand, so nothing here waits for time to pass.
@MainActor
final class PageLoadingSmallWindowTests: XCTestCase {
  private static let atlas = URL(string: "https://atlas.example/lisbon")!
  private static let porto = URL(string: "https://atlas.example/porto")!

  private var engine: InMemoryEngine!
  private var world: EngineWorld!
  private var set: ShellWindowSet!
  private var clock: LoadingLineClock!
  /// What the main windows and the small windows said.
  private var spoken: [String] = []
  private var reducesMotion = false

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    engine = InMemoryEngine()
    world = try EngineWorld.make()
    clock = LoadingLineClock()
    spoken = []
    reducesMotion = false
    set = ShellWindowSet(engine: engine, sidebar: ModelSidebarSource(sidebar: world.sidebar, now: { EngineWorld.now }),
                         hostLookup: { [engine] in engine!.host(of: $0) })
    set.littleArktReduceMotion = { [unowned self] in reducesMotion }
    set.littleArktConfigure = { [unowned self] little in
      little.drivesDisplayLink = false
      drive(little.pageLoading)
    }
  }

  // XCTest keeps each test case object until the run ends: release the windows too, not only hide them (#805).
  override func tearDown() async throws {
    for controller in set.controllers { controller.close() }
    for little in set.littleArkts {
      little.flight?.abort(.closeRequested)
      little.window.close()
    }
    set.closeAllForTesting()
    set = nil
    engine = nil
  }

  private func drive(_ presenter: PageLoadingPresenter) {
    clock.drive(presenter)
    presenter.reduceMotion = { [unowned self] in reducesMotion }
    presenter.announce = { [unowned self] in spoken.append($0) }
  }

  private func isUp(_ card: any LoadingEdgeHost) -> Bool { card.loadingEdge?.isShown ?? false }
  private func isGone(_ card: any LoadingEdgeHost) -> Bool { card.loadingEdge?.container.isHidden ?? true }

  // MARK: Fixtures

  /// A main window on its pinned tab, loaded, with the line on the test's clock.
  private func openMain() throws -> ShellWindowController {
    let main = set.openWindow(opensFirstTab: false)
    drive(main.pageLoading)
    main.peek.reduceMotion = { [unowned self] in reducesMotion }
    main.peek.animator.drivesDisplayLink = false
    main.peek.announce = { _, _ in }
    main.peek.scheduleClosedToast = { _, _ in }
    main.activate(node: world.pinned)
    engine.finishLoad(try XCTUnwrap(main.currentTab), title: "Pinned")
    clock.advance(by: 2)
    main.window?.contentView?.layoutSubtreeIfNeeded()
    XCTAssertFalse(isUp(main.rootView.card), "fixture")
    spoken = []
    return main
  }

  /// A Peek at rest whose page has just begun to load.
  private func openPeek(in main: ShellWindowController) throws -> (tab: TabID, card: PeekCardView) {
    main.peek.open(Self.atlas, from: try XCTUnwrap(main.currentTab))
    main.peek.animator.settleNow()
    main.window?.contentView?.layoutSubtreeIfNeeded()
    let tab = try XCTUnwrap(main.peek.session).tab
    XCTAssertEqual(engine.snapshot(of: tab)?.isLoading, true, "fixture")
    return (tab, try XCTUnwrap(main.peek.overlay).card)
  }

  /// A Little Arkt window at rest whose page has just begun to load.
  private func openLittle() throws -> (little: LittleArktWindowController, tab: TabID) {
    let little = set.openLittleArkt(url: Self.atlas)
    little.finishMotion()
    little.window.contentView?.layoutSubtreeIfNeeded()
    let tab = try XCTUnwrap(little.shownTab)
    XCTAssertEqual(engine.snapshot(of: tab)?.isLoading, true, "fixture")
    return (little, tab)
  }

  /// A card with a page that loads, on each surface.
  private func bothSurfaces() throws -> [(name: String, card: any LoadingEdgeHost, tab: TabID)] {
    let peek = try openPeek(in: openMain())
    let (little, tab) = try openLittle()
    return [("Peek", peek.card, peek.tab), ("Little Arkt", little.card, tab)]
  }

  // MARK: When it shows

  func testTheLineShowsAfterTheDelayAndGoesAfterTheFade() throws {
    for (name, card, tab) in try bothSurfaces() {
      clock.advance(by: 2)
      engine.finishLoad(tab, title: "Lisbon")
      clock.advance(by: 2)
      XCTAssertTrue(isGone(card), name)

      engine.navigate(tab, to: Self.porto)
      clock.advance(by: 0.149)
      XCTAssertFalse(isUp(card), "\(name): no flash")
      clock.advance(by: 0.002)
      XCTAssertTrue(isUp(card), name)
      engine.finishLoad(tab, title: "Porto")
      clock.advance(by: 0.39)
      XCTAssertTrue(isUp(card), "\(name): at least 0.4 s")
      clock.advance(by: 0.01)
      XCTAssertFalse(isUp(card), "\(name): fading")
      XCTAssertFalse(isGone(card), name)
      clock.advance(by: 0.2)
      XCTAssertTrue(isGone(card), name)
      XCTAssertNil(card.loadingEdge?.line.animationKeys(), "\(name): nothing runs on an idle card")
    }
    XCTAssertEqual(clock.pendingCount, 0)
  }

  func testAFirstPageThatLoadsFastShowsNothing() throws {
    let surfaces = try bothSurfaces()
    clock.advance(by: 0.1)
    for surface in surfaces { engine.finishLoad(surface.tab, title: "Lisbon") }
    clock.advance(by: 5)
    for surface in surfaces { XCTAssertNil(surface.card.loadingEdge, surface.name) }
    XCTAssertEqual(spoken, [])
    XCTAssertEqual(clock.pendingCount, 0)
    for surface in surfaces { engine.navigate(surface.tab, to: Self.porto) }
    clock.advance(by: 1)
    for surface in surfaces { XCTAssertTrue(isUp(surface.card), "\(surface.name): a slow one does") }
  }

  func testAFailedOrStoppedLoadACrashAndAReload() throws {
    for (name, card, tab) in try bothSurfaces() {
      engine.finishLoad(tab, title: "Lisbon")
      clock.advance(by: 2)
      engine.holdsCommits = true
      engine.navigate(tab, to: Self.porto)
      clock.advance(by: 1)
      XCTAssertTrue(isUp(card), name)
      engine.cancelLoad(tab)
      clock.advance(by: 0.2)
      XCTAssertTrue(isGone(card), "\(name): the load failed or was stopped")
      engine.holdsCommits = false

      engine.reload(tab)
      clock.advance(by: 1)
      XCTAssertTrue(isUp(card), "\(name): a reload")
      engine.crash(tab, status: .crashed)
      clock.advance(by: 0.2)
      XCTAssertTrue(isGone(card), "\(name): a crash")
    }
    XCTAssertEqual(clock.pendingCount, 0)
  }

  // MARK: Shape, color, VoiceOver

  /// The drawn card with the still, full-width line: ink on the top two points, the page below, nothing in the corner.
  func testTheLineIsDrawnOnTheCardsTopEdgeInsideItsCorners() throws {
    reducesMotion = true
    let surfaces = try bothSurfaces()
    for surface in surfaces {
      surface.card.window?.appearance = NSAppearance(named: .aqua)
      (surface.card as? PeekCardView)?.flavor = .light
    }
    clock.advance(by: 1)
    for (name, card, tab) in surfaces {
      let page = try XCTUnwrap(engine.contentView(for: tab))
      page.wantsLayer = true
      page.layer?.backgroundColor = CGColor(gray: 1, alpha: 1)
      card.window?.contentView?.layoutSubtreeIfNeeded()
      card.window?.displayIfNeeded()
      let edge = try XCTUnwrap(card.loadingEdge), clip = card.loadingEdgeClip
      XCTAssertEqual(edge.line.bounds.width, card.bounds.width, name)
      XCTAssertEqual((edge.line.animation(forKey: LoadingEdgeView.loopKey) as? CABasicAnimation)?.keyPath, "opacity")

      let width = Int(clip.bounds.width), height = Int(clip.bounds.height)
      let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                            bytesPerRow: width * 4,
                                            space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      try XCTUnwrap(clip.layer).render(in: context)
      let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
      func pixel(_ x: Int, _ row: Int) -> (red: UInt8, alpha: UInt8) {
        let at = (row * width + x) * 4
        return (pixels[at], pixels[at + 3])
      }
      XCTAssertLessThan(pixel(width / 2, 1).red, 160, "\(name): ink on the edge")
      XCTAssertEqual(pixel(width / 2, 3).red, 255, "\(name): the page below it")
      XCTAssertEqual(pixel(0, 0).alpha, 0, "\(name): clipped by the corner")

      let top = clip.convert(NSPoint(x: clip.bounds.midX, y: clip.bounds.maxY - 1), to: card.superview)
      XCTAssertFalse(card.hitTest(top) is LoadingEdgeView, "\(name): clicks go through")
    }
  }

  func testTheLineSweepsAThirdOfTheCardAndFollowsAResize() throws {
    let surfaces = try bothSurfaces()
    clock.advance(by: 1)
    for (name, card, _) in surfaces {
      let edge = try XCTUnwrap(card.loadingEdge)
      func sweep() throws -> CABasicAnimation {
        try XCTUnwrap(edge.line.animation(forKey: LoadingEdgeView.loopKey) as? CABasicAnimation)
      }
      let before = try sweep()
      XCTAssertEqual(before.keyPath, "transform.translation.x", name)
      XCTAssertEqual(edge.line.bounds.width, card.bounds.width * 0.34, accuracy: 0.001, name)
      let window = try XCTUnwrap(card.window)
      let old = card.bounds.width
      window.setFrame(window.frame.insetBy(dx: -40, dy: 0), display: false)
      window.contentView?.layoutSubtreeIfNeeded()
      XCTAssertNotEqual(card.bounds.width, old, "\(name): fixture")
      XCTAssertEqual(edge.line.bounds.width, card.bounds.width * 0.34, accuracy: 0.001, name)
      XCTAssertEqual(try sweep().beginTime, before.beginTime, "\(name): it does not jump back")
    }
  }

  func testTheColorFollowsTheCardAndIncreaseContrast() throws {
    let surfaces = try bothSurfaces()
    clock.advance(by: 1)
    for increased in [false, true] {
      for flavor in [ThemeFlavor.light, .dark] {
        for (name, card, _) in surfaces {
          card.window?.appearance = NSAppearance(named: flavor == .dark ? .darkAqua : .aqua)
          (card as? PeekCardView)?.increaseContrast = { increased }
          (card as? ContentCardView)?.increaseContrast = { increased }
          (card as? PeekCardView)?.flavor = flavor
          NSWorkspace.shared.notificationCenter.post(
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
          (card as? ContentCardView)?.updateLayer()
          let token = increased ? ShellTokens.loadingEdgeIncreasedContrast : ShellTokens.loadingEdge
          XCTAssertEqual(card.loadingEdge?.line.backgroundColor, token.resolve(flavor).cgColor,
                         "\(name) \(flavor) \(increased)")
        }
      }
    }
  }

  func testVoiceOverHearsLoadingOncePerCard() throws {
    let surfaces = try bothSurfaces()
    for surface in surfaces { XCTAssertNil(surface.card.accessibilityValue(), surface.name) }
    clock.advance(by: 10)
    XCTAssertEqual(spoken, ["Loading", "Loading"], "one each")
    for (name, card, tab) in surfaces {
      XCTAssertEqual(card.accessibilityValue() as? String, "Loading", name)
      engine.finishLoad(tab, title: "Lisbon")
      XCTAssertNil(card.accessibilityValue(), name)
    }
    clock.advance(by: 5)
    XCTAssertEqual(spoken.count, 2, "the end is not announced")
  }

  // MARK: Peek: closing, and moving into a tab

  func testAPeekThatClosesTakesItsLineAlong() throws {
    let main = try openMain()
    let (tab, card) = try openPeek(in: main)
    clock.advance(by: 1)
    XCTAssertTrue(isUp(card))
    main.peek.close(.control)
    XCTAssertFalse(isUp(card), "fading with the card")
    XCTAssertFalse(isGone(card))

    XCTAssertTrue(main.peek.reverseClose())
    XCTAssertTrue(isUp(card), "it turned back, and the page still loads")
    XCTAssertEqual(spoken, ["Loading"], "the same line")

    main.peek.close(.control)
    main.peek.animator.settleNow()
    XCTAssertNil(engine.snapshot(of: tab), "fixture: closed")
    XCTAssertTrue(isGone(card))
    XCTAssertFalse(isUp(main.rootView.card), "nothing on the page under it")
    XCTAssertEqual(clock.pendingCount, 0)
  }

  func testAPeekThatClosesBeforeTheDelayNeverShowsALine() throws {
    let main = try openMain()
    let (_, card) = try openPeek(in: main)
    clock.advance(by: 0.1)
    main.peek.close(.control)
    XCTAssertEqual(clock.pendingCount, 0)
    clock.advance(by: 1)
    XCTAssertNil(card.loadingEdge)
    XCTAssertEqual(spoken, [])
  }

  func testOpenAsTabGivesTheTabTheLineWithoutANewDelay() throws {
    let main = try openMain()
    let (tab, card) = try openPeek(in: main)
    clock.advance(by: 1)
    XCTAssertTrue(isUp(card))
    main.peek.openAsTab()
    XCTAssertFalse(isUp(card), "fading while the card grows")
    main.peek.animator.settleNow()
    XCTAssertEqual(main.currentTab, tab, "fixture")
    XCTAssertTrue(isGone(card))
    XCTAssertTrue(isUp(main.rootView.card), "at once")
    engine.finishLoad(tab, title: "Lisbon")
    clock.advance(by: 2)
    XCTAssertTrue(isGone(main.rootView.card))
    XCTAssertEqual(clock.pendingCount, 0)
  }

  func testAPeekThatTurnsBackOnItsWayIntoATabHasItsLineAgain() throws {
    let main = try openMain()
    let (tab, card) = try openPeek(in: main)
    clock.advance(by: 1)
    main.peek.openAsTab()
    XCTAssertFalse(isUp(card))
    XCTAssertTrue(main.peek.handleEscape(in: tab))
    XCTAssertTrue(isUp(card))
    main.peek.animator.settleNow()
    let edge = try XCTUnwrap(card.loadingEdge)
    XCTAssertEqual(edge.frame, CGRect(x: 0, y: card.bounds.height - 2, width: card.bounds.width, height: 2))
    XCTAssertFalse(isUp(main.rootView.card))
    XCTAssertEqual(spoken, ["Loading"], "the same line")
  }

  func testAddToSplitViewGivesThePaneTheLine() throws {
    let main = try openMain()
    let (tab, card) = try openPeek(in: main)
    clock.advance(by: 1)
    XCTAssertTrue(isUp(card))
    main.peek.addToSplitView()
    main.peek.animator.settleNow()
    let panes = main.rootView.split.paneCards
    XCTAssertEqual(panes.count, 2, "fixture")
    XCTAssertTrue(isUp(panes[1]), "the Peek's page")
    XCTAssertFalse(isUp(panes[0]))
    XCTAssertEqual(engine.snapshot(of: tab)?.isLoading, true, "fixture")
  }

  func testAPeekThatComesBackWithItsSourceHasItsLine() throws {
    let main = try openMain()
    let (tab, card) = try openPeek(in: main)
    clock.advance(by: 1)
    main.activate(node: world.today[0])
    engine.finishLoad(try XCTUnwrap(main.currentTab), title: "T0")
    XCTAssertNil(main.peek.session, "fixture: hidden")
    XCTAssertTrue(isGone(card))
    clock.advance(by: 2)
    XCTAssertFalse(isUp(main.rootView.card))
    main.activate(node: world.pinned)
    XCTAssertEqual(main.peek.session?.tab, tab, "fixture: back")
    XCTAssertTrue(isUp(try XCTUnwrap(main.peek.overlay).card), "it has been loading all the time")
  }

  // MARK: Little Arkt: closing, and moving into the main window

  func testALittleArktWindowThatClosesStopsItsLine() throws {
    let (little, _) = try openLittle()
    clock.advance(by: 1)
    XCTAssertTrue(isUp(little.card))
    little.requestClose()
    XCTAssertFalse(isUp(little.card), "fading with the window")
    XCTAssertEqual(clock.pendingCount, 0)
    little.finishMotion()
    XCTAssertTrue(little.isClosed, "fixture")
    XCTAssertTrue(isGone(little.card))
    little.pageLoading.refresh()
    clock.advance(by: 5)
    XCTAssertTrue(isGone(little.card), "a late event starts nothing")
  }

  func testAPageThatClosesItselfLeavesNoLineOnTheEmptyCard() throws {
    let (little, tab) = try openLittle()
    clock.advance(by: 1)
    XCTAssertTrue(isUp(little.card))
    engine.closeTab(tab, mode: .skipUnloadHandlers)
    XCTAssertTrue(isGone(little.card))
    XCTAssertEqual(clock.pendingCount, 0)
  }

  /// With the flight and, under Reduce Motion, without it.
  func testOpenInGivesTheMainWindowsCardTheLine() throws {
    for reduced in [false, true] {
      reducesMotion = reduced
      let main = try openMain()
      let (little, tab) = try openLittle()
      clock.advance(by: 1)
      XCTAssertTrue(isUp(little.card))
      spoken = []
      little.openIn()
      XCTAssertEqual(little.flight == nil, reduced, "fixture")
      XCTAssertFalse(isUp(little.card), "fading with the window")
      little.flight?.runToEnd()
      little.finishMotion()
      XCTAssertEqual(main.currentTab, tab, "fixture: the page moved, \(reduced)")
      XCTAssertEqual(engine.snapshot(of: tab)?.isLoading, true, "fixture")
      XCTAssertTrue(isGone(little.card))
      clock.advance(by: 0.15)
      XCTAssertTrue(isUp(main.rootView.card), "\(reduced)")
      XCTAssertEqual(spoken, ["Loading"])
      engine.finishLoad(tab, title: "Lisbon")
      clock.advance(by: 2)
      XCTAssertTrue(isGone(main.rootView.card))
      XCTAssertEqual(clock.pendingCount, 0)
      main.close()
    }
  }

  func testAPageThatCouldNotMoveGetsItsLineBack() throws {
    reducesMotion = true                                      // no flight: the window fades, then the page moves
    let (little, tab) = try openLittle()
    clock.advance(by: 1)
    little.onOpenIn = { _, _, _ in false }
    little.openIn()
    little.finishMotion()
    XCTAssertEqual(little.phaseName, .open, "fixture: the page stayed")
    XCTAssertTrue(isUp(little.card))
    engine.finishLoad(tab, title: "Lisbon")
    clock.advance(by: 2)
    XCTAssertTrue(isGone(little.card))
  }

  func testEachLittleArktWindowHasItsOwnLine() throws {
    let (one, first) = try openLittle()
    let (two, second) = try openLittle()
    clock.advance(by: 1)
    XCTAssertTrue(isUp(one.card))
    XCTAssertTrue(isUp(two.card))
    engine.finishLoad(first, title: "Lisbon")
    XCTAssertFalse(isUp(one.card))
    XCTAssertTrue(isUp(two.card))
    one.requestClose()
    one.finishMotion()
    XCTAssertTrue(isUp(two.card), "the other window's close changes nothing")
    engine.finishLoad(second, title: "Lisbon")
    clock.advance(by: 1)
    XCTAssertTrue(isGone(two.card))
    XCTAssertEqual(clock.pendingCount, 0)
  }
}
