import AppKit
import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// The page loading line in the shell window (#649, design/page-loading/README.md, direction A): the engine's loading
/// state drives it on a manual clock, so nothing here waits for time to pass.
@MainActor
final class PageLoadingWindowTests: XCTestCase {
  /// A clock the test moves by hand; timers fire in order as it passes them.
  @MainActor
  private final class ManualClock {
    private(set) var time: TimeInterval = 1_000
    private var timers: [(id: Int, due: TimeInterval, fire: @MainActor () -> Void)] = []
    private var nextID = 0
    var pendingCount: Int { timers.count }

    func schedule(_ delay: TimeInterval, _ fire: @escaping @MainActor () -> Void) -> @MainActor () -> Void {
      nextID += 1
      let id = nextID
      timers.append((id, time + delay, fire))
      return { [weak self] in self?.timers.removeAll { $0.id == id } }
    }

    func advance(by seconds: TimeInterval) {
      let target = time + seconds
      while let next = timers.filter({ $0.due <= target }).min(by: { $0.due < $1.due }) {
        timers.removeAll { $0.id == next.id }
        time = max(time, next.due)
        next.fire()
      }
      time = target
    }
  }

  private static let page = URL(string: "https://example.com/next")!

  private var engine: InMemoryEngine!
  private var controller: ShellWindowController!
  private var clock: ManualClock!
  private var first: NodeID!
  private var second: NodeID!
  private var split: NodeID!
  private var left: NodeID!
  private var right: NodeID!
  private var spoken: [String] = []
  private var reducesMotion = false
  private var increased = false

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    var sidebar = SidebarModel.Sidebar()
    let space = sidebar.addSpace(title: "Work")
    func tab(_ name: String) throws -> NodeID {
      try sidebar.addTab(url: URL(string: "https://example.com/\(name)")!, title: name, in: .today(space))
    }
    first = try tab("a")
    second = try tab("b")
    left = try tab("left")
    right = try tab("right")
    split = try sidebar.createSplit(of: [left, right], orientation: .horizontal)
    engine = InMemoryEngine()
    controller = ShellWindowController(engine: engine,
                                       sidebar: ModelSidebarSource(sidebar: sidebar, now: { .now }))
    controller.window?.setFrame(NSRect(x: 100, y: 100, width: 1200, height: 800), display: false)
    controller.showWindow(nil)
    clock = ManualClock()
    spoken = []
    reducesMotion = false
    let presenter = controller.pageLoading
    presenter.now = { [clock] in clock!.time }
    presenter.schedule = { [clock] delay, fire in clock!.schedule(delay, fire) }
    presenter.reduceMotion = { [unowned self] in reducesMotion }
    presenter.announce = { [unowned self] in spoken.append($0) }
  }

  // XCTest keeps each test case object until the run ends: release the windows too, not only hide them (#805).
  override func tearDown() async throws {
    controller.close()
    controller = nil
    engine = nil
  }

  private var card: ContentCardView { controller.rootView.card }
  private func edge(_ card: ContentCardView) throws -> LoadingEdgeView { try XCTUnwrap(card.loadingEdge) }
  private func isUp(_ card: ContentCardView) -> Bool { card.loadingEdge?.isShown ?? false }

  /// Shows `node` with its first load finished and nothing on the card.
  private func showLoaded(_ node: NodeID) throws -> TabID {
    controller.activate(node: node)
    let tab = try XCTUnwrap(controller.currentTab)
    engine.finishLoad(tab, title: "Loaded")
    clock.advance(by: 2)
    controller.rootView.layoutSubtreeIfNeeded()
    XCTAssertFalse(isUp(card))
    spoken = []
    return tab
  }

  // MARK: When it shows

  func testALoadShowsTheLineAfterTheDelayAndTakesItDownAfterTheFade() throws {
    let tab = try showLoaded(first)
    engine.navigate(tab, to: Self.page)
    clock.advance(by: 0.149)
    XCTAssertFalse(isUp(card), "no flash")
    clock.advance(by: 0.001)
    XCTAssertTrue(isUp(card))
    clock.advance(by: 5)
    XCTAssertTrue(isUp(card), "as long as the page loads")
    engine.finishLoad(tab, title: "Next")
    XCTAssertFalse(isUp(card), "fading")
    XCTAssertFalse(try edge(card).container.isHidden)
    clock.advance(by: 0.2)
    XCTAssertTrue(try edge(card).container.isHidden)
    XCTAssertNil(try edge(card).line.animationKeys(), "nothing runs on an idle card")
    XCTAssertEqual(clock.pendingCount, 0)
  }

  func testAFastLoadShowsNothing() throws {
    let tab = try showLoaded(first)
    engine.navigate(tab, to: Self.page)
    clock.advance(by: 0.1)
    engine.finishLoad(tab, title: "Next")
    clock.advance(by: 5)
    XCTAssertFalse(isUp(card))
    XCTAssertEqual(spoken, [])
    XCTAssertEqual(clock.pendingCount, 0)
  }

  func testALineStaysFourTenthsOfASecond() throws {
    let tab = try showLoaded(first)
    engine.navigate(tab, to: Self.page)
    clock.advance(by: 0.15)
    engine.finishLoad(tab, title: "Next")
    clock.advance(by: 0.39)
    XCTAssertTrue(isUp(card))
    clock.advance(by: 0.011)
    XCTAssertFalse(isUp(card))
  }

  /// A navigation during the fade: the sweep runs on and only the opacity turns back.
  func testANavigationDuringTheFadeKeepsTheSweepRunning() throws {
    let tab = try showLoaded(first)
    engine.navigate(tab, to: Self.page)
    clock.advance(by: 1)
    let sweep = try XCTUnwrap(try edge(card).line.animation(forKey: LoadingEdgeView.loopKey))
    engine.finishLoad(tab, title: "Next")
    clock.advance(by: 0.1)
    engine.navigate(tab, to: Self.page)
    XCTAssertTrue(isUp(card), "at once, with no new delay")
    XCTAssertEqual(try edge(card).line.animation(forKey: LoadingEdgeView.loopKey)?.beginTime, sweep.beginTime)
    XCTAssertEqual(spoken, ["Loading"], "the line never left, so it is not announced again")
  }

  // MARK: Which card

  func testABackgroundLoadShowsNothingUntilItsTabIsShown() throws {
    let background = try showLoaded(second)
    _ = try showLoaded(first)
    engine.navigate(background, to: Self.page)
    clock.advance(by: 3)
    XCTAssertFalse(isUp(card))
    XCTAssertEqual(spoken, [])
    controller.activate(node: second)
    XCTAssertTrue(isUp(card), "it has been loading for longer than the delay")
    controller.activate(node: first)
    XCTAssertFalse(isUp(card))
    XCTAssertTrue(try edge(card).container.isHidden, "no fade over a page that is not loading")
  }

  func testEachSplitPaneHasItsOwnLine() throws {
    controller.activate(node: left)
    let panes = controller.rootView.split.paneCards
    let leftTab = try XCTUnwrap(controller.engineTab(of: left))
    let rightTab = try XCTUnwrap(controller.engineTab(of: right))
    engine.finishLoad(leftTab, title: "Left")
    engine.finishLoad(rightTab, title: "Right")
    clock.advance(by: 2)
    engine.navigate(rightTab, to: Self.page)
    clock.advance(by: 1)
    XCTAssertFalse(isUp(panes[0]))
    XCTAssertTrue(isUp(panes[1]), "the pane without focus shows its own load")
    XCTAssertFalse(isUp(card))
    engine.navigate(leftTab, to: Self.page)
    clock.advance(by: 1)
    engine.finishLoad(rightTab, title: "Right")
    XCTAssertTrue(isUp(panes[0]))
    XCTAssertFalse(isUp(panes[1]))
  }

  func testACrashTakesTheLineDown() throws {
    let tab = try showLoaded(first)
    engine.navigate(tab, to: Self.page)
    clock.advance(by: 1)
    engine.crash(tab, status: .crashed)
    clock.advance(by: 0.2)
    XCTAssertTrue(try edge(card).container.isHidden)
  }

  func testACardThatLosesItsPageDropsTheLine() throws {
    let tab = try showLoaded(first)
    engine.navigate(tab, to: Self.page)
    clock.advance(by: 1)
    XCTAssertTrue(isUp(card))
    controller.showEmptySpace()
    XCTAssertTrue(try edge(card).container.isHidden)
  }

  func testClosingTheWindowStopsTheTimers() throws {
    let tab = try showLoaded(first)
    engine.navigate(tab, to: Self.page)
    XCTAssertEqual(clock.pendingCount, 1)
    controller.close()
    XCTAssertEqual(clock.pendingCount, 0)

    engine.navigate(tab, to: URL(string: "https://example.com/late")!)
    controller.pageLoading.handle(.loadingChanged(tab, isLoading: true))
    controller.pageLoading.refresh()
    XCTAssertEqual(clock.pendingCount, 0, "a late event starts nothing in a closed window")
  }

  /// The end of a load goes to the window that has the tab: the window it left must not keep the old start.
  func testATabThatFinishedInAnotherWindowWaitsTheWholeDelayWhenItIsBack() throws {
    var sidebar = SidebarModel.Sidebar()
    let space = sidebar.addSpace(title: "Work")
    let node = try sidebar.addTab(url: URL(string: "https://example.com/a")!, title: "a", in: .today(space))
    let engine = InMemoryEngine()
    let set = ShellWindowSet(engine: engine, sidebar: ModelSidebarSource(sidebar: sidebar, now: { .now }),
                             hostLookup: { [engine] in engine.host(of: $0) })
    let windows = [set.openWindow(opensFirstTab: false), set.openWindow(opensFirstTab: false)]
    defer { for window in windows { window.close() } }
    for window in windows {
      window.pageLoading.now = { [clock] in clock!.time }
      window.pageLoading.schedule = { [clock] delay, fire in clock!.schedule(delay, fire) }
      window.pageLoading.announce = { _ in }
    }
    windows[0].activate(node: node)
    let tab = try XCTUnwrap(windows[0].currentTab)
    engine.finishLoad(tab, title: "a")
    engine.navigate(tab, to: Self.page)
    windows[1].activate(node: node)
    XCTAssertEqual(windows[1].currentTab, tab, "the same page moved")
    engine.finishLoad(tab, title: "a")
    clock.advance(by: 5)
    windows[0].activate(node: node)
    XCTAssertEqual(windows[0].currentTab, tab)

    engine.navigate(tab, to: URL(string: "https://example.com/again")!)
    clock.advance(by: 0.149)
    XCTAssertFalse(isUp(windows[0].rootView.card))
    clock.advance(by: 0.002)
    XCTAssertTrue(isUp(windows[0].rootView.card))
  }

  // MARK: Shape and motion

  func testTheLineSweepsAlongTheTopEdgeInsideTheCardsCorners() throws {
    let tab = try showLoaded(first)
    engine.navigate(tab, to: Self.page)
    clock.advance(by: 1)
    controller.rootView.layoutSubtreeIfNeeded()
    let edge = try edge(card), width = card.bounds.width
    XCTAssertTrue(edge.superview === card.clipView, "under the card's corner mask")
    XCTAssertEqual(edge.frame, CGRect(x: 0, y: card.bounds.maxY - 2, width: width, height: 2))
    XCTAssertEqual(edge.container.frame, edge.bounds)
    XCTAssertEqual(edge.line.bounds.size.width, width * 0.34, accuracy: 0.001)
    XCTAssertEqual(edge.line.cornerRadius, 1)
    let sweep = try XCTUnwrap(edge.line.animation(forKey: LoadingEdgeView.loopKey) as? CABasicAnimation)
    XCTAssertEqual(sweep.preferredFrameRateRange, CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60))
    XCTAssertEqual(sweep.keyPath, "transform.translation.x")
    XCTAssertEqual(try XCTUnwrap(sweep.fromValue as? CGFloat), -width * 0.34, accuracy: 0.001)
    XCTAssertEqual(try XCTUnwrap(sweep.toValue as? CGFloat), 3 * width * 0.34, accuracy: 0.001)
    XCTAssertEqual(sweep.duration, 1.4)
    XCTAssertEqual(sweep.repeatCount, .infinity)
  }

  /// The drawn card: the line over the page's top two points, the page below it, and clicks that reach the page.
  func testTheLineIsDrawnOverThePageAndLetsClicksThrough() throws {
    reducesMotion = true                                   // still and full width
    let tab = try showLoaded(first)
    let page = try XCTUnwrap(engine.contentView(for: tab))
    page.wantsLayer = true
    page.layer?.backgroundColor = CGColor(gray: 1, alpha: 1)
    controller.window?.appearance = NSAppearance(named: .aqua)
    engine.navigate(tab, to: Self.page)
    clock.advance(by: 1)
    controller.rootView.layoutSubtreeIfNeeded()
    controller.window?.displayIfNeeded()
    let width = Int(card.bounds.width), height = Int(card.bounds.height)
    let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    try XCTUnwrap(card.clipView.layer).render(in: context)
    let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
    func red(row: Int) -> UInt8 { pixels[(row * width + width / 2) * 4] }
    XCTAssertLessThan(red(row: 1), 160, "ink over the page")
    XCTAssertEqual(red(row: 3), 255, "the page")

    let point = card.clipView.convert(NSPoint(x: card.bounds.midX, y: card.bounds.maxY - 1), to: card.superview)
    XCTAssertFalse(card.hitTest(point) is LoadingEdgeView)
    XCTAssertTrue(card.hitTest(point)?.isDescendant(of: page) ?? false)
  }

  /// Another card width changes how far the line travels, not where in its loop it is.
  func testAResizeKeepsTheSweepsPlaceInItsLoop() throws {
    let tab = try showLoaded(first)
    engine.navigate(tab, to: Self.page)
    clock.advance(by: 1)
    let edge = try edge(card)
    let before = try XCTUnwrap(edge.line.animation(forKey: LoadingEdgeView.loopKey) as? CABasicAnimation)
    controller.window?.setFrame(NSRect(x: 100, y: 100, width: 900, height: 700), display: false)
    controller.rootView.layoutSubtreeIfNeeded()
    let after = try XCTUnwrap(edge.line.animation(forKey: LoadingEdgeView.loopKey) as? CABasicAnimation)
    XCTAssertNotEqual(after.toValue as? CGFloat, before.toValue as? CGFloat)
    XCTAssertEqual(try XCTUnwrap(after.toValue as? CGFloat), 3 * card.bounds.width * 0.34, accuracy: 0.001)
    XCTAssertEqual(after.beginTime, before.beginTime)
  }

  func testReduceMotionShowsAStillFullLineThatBreathes() throws {
    reducesMotion = true
    let tab = try showLoaded(first)
    engine.navigate(tab, to: Self.page)
    clock.advance(by: 1)
    controller.rootView.layoutSubtreeIfNeeded()
    let edge = try edge(card)
    XCTAssertEqual(edge.line.bounds.width, card.bounds.width)
    XCTAssertEqual(edge.line.animationKeys(), [LoadingEdgeView.loopKey])
    let breathe = try XCTUnwrap(edge.line.animation(forKey: LoadingEdgeView.loopKey) as? CABasicAnimation)
    XCTAssertEqual(breathe.keyPath, "opacity")
    XCTAssertEqual(breathe.fromValue as? Float, 0.35)
    XCTAssertEqual(breathe.toValue as? Float, 1)
    XCTAssertTrue(breathe.autoreverses)
    XCTAssertEqual(breathe.duration, 0.8, "there and back in 1.6 s")
    XCTAssertEqual(breathe.preferredFrameRateRange, CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60))
  }

  /// While the line runs, the main thread does nothing for it: no layout, no redraw, no timer.
  func testARunningLineCostsNoLayoutAndNoTimer() throws {
    let tab = try showLoaded(first)
    engine.navigate(tab, to: Self.page)
    clock.advance(by: 1)
    controller.rootView.layoutSubtreeIfNeeded()
    card.displayIfNeeded()
    let animations = try edge(card).loopsStartedForTesting
    clock.advance(by: 60)
    XCTAssertEqual(clock.pendingCount, 0)
    XCTAssertFalse(card.needsLayout)
    XCTAssertFalse(card.needsDisplay)
    XCTAssertEqual(try edge(card).loopsStartedForTesting, animations)
  }

  func testTheColorFollowsTheAppearanceAndIncreaseContrast() throws {
    let tab = try showLoaded(first)
    engine.navigate(tab, to: Self.page)
    clock.advance(by: 1)
    card.increaseContrast = { [unowned self] in increased }
    for (name, flavor) in [(NSAppearance.Name.aqua, ThemeFlavor.light), (.darkAqua, .dark)] {
      controller.window?.appearance = NSAppearance(named: name)
      for value in [false, true] {
        increased = value
        NSWorkspace.shared.notificationCenter.post(
          name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        card.updateLayer()
        let token = value ? ShellTokens.loadingEdgeIncreasedContrast : ShellTokens.loadingEdge
        XCTAssertEqual(try edge(card).line.backgroundColor, token.resolve(flavor).cgColor, "\(flavor) \(value)")
      }
    }
  }

  // MARK: VoiceOver

  func testTheCardSaysLoadingOnceWhileTheLineShows() throws {
    let tab = try showLoaded(first)
    XCTAssertNil(card.accessibilityValue())
    engine.navigate(tab, to: Self.page)
    XCTAssertEqual(spoken, [])
    clock.advance(by: 10)
    controller.pageLoading.refresh()                       // the window changed something else
    XCTAssertEqual(spoken, ["Loading"])
    XCTAssertEqual(card.accessibilityValue() as? String, "Loading")
    engine.finishLoad(tab, title: "Next")
    clock.advance(by: 1)
    XCTAssertEqual(spoken, ["Loading"], "the end is not announced")
    XCTAssertNil(card.accessibilityValue())
  }
}
