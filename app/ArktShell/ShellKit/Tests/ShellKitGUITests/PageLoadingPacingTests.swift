import AppKit
import CoreBridge
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// Speed gate for the page loading line (#649) during a load: a page of a real shell window starts to load, the line
/// shows and sweeps for a second, the load ends and the line fades.
///
/// It asserts what the app controls: main-thread CPU time per run loop pass (`checkCPUGate`: only with
/// `ARKT_PACING_GATE=1` or when this class runs alone, and not under load), at most 3 ms between the start and the end
/// of the load, where only the line appears and sweeps, and one 120 Hz frame over all of it; and no layout or display
/// pass of the card while the line sweeps (always). The load ends with the title the page had, so that the sidebar's
/// work for a new title is not in it (#1179). Frame lengths are only reported, next to those of one plain layer that
/// moves in its own window: any moving layer gives single 20.83 ms frames with the main thread idle here (#1134).
/// NOT-MEASURABLE below 120 Hz or under load.
@MainActor
final class PageLoadingPacingTests: XCTestCase {
  private var controller: ShellWindowController!
  private var engine: InMemoryEngine!

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    var sidebar = SidebarModel.Sidebar()
    let space = sidebar.addSpace(title: "Work")
    let node = try sidebar.addTab(url: URL(string: "https://example.com")!, title: "Example", in: .today(space))
    engine = InMemoryEngine()
    controller = ShellWindowController(engine: engine, sidebar: ModelSidebarSource(sidebar: sidebar, now: { .now }))
    controller.pageLoading.reduceMotion = { false }
    controller.window?.setContentSize(NSSize(width: 1200, height: 800))
    controller.showWindow(nil)
    controller.activate(node: node)
    controller.rootView.layoutSubtreeIfNeeded()
  }

  // XCTest keeps each test case object until the run ends: release the window too, not only close it (#805).
  override func tearDown() async throws {
    controller.close()
    controller = nil
    engine = nil
  }

  func testTheLineCostsTheMainThreadNoFrame() async throws {
    try PacingEnvironment.skipIfNotMeasurable(screen: controller.window?.screen)
    let root = controller.rootView, card = root.card
    let tab = try XCTUnwrap(controller.currentTab)
    engine.finishLoad(tab, title: "Example")
    await untilTheLineIsGone(card)
    let passes = try countPasses(of: card)
    defer { passes.restore() }
    _ = await StableFrames.wait(on: root, count: 10, threshold: FrameStats().hitchThreshold)

    let pacer = FramePacer(), probe = MainThreadBusyProbe(capacity: 10_000)
    probe.start()
    pacer.begin("loading-line", in: root)
    engine.navigate(tab, to: URL(string: "https://example.com/next")!)
    let started = CACurrentMediaTime()
    await frames(30, on: root)                             // the 150 ms, and the line fades in
    let isUp = card.loadingEdge?.isShown
    passes.count = 0
    await frames(120, on: root)                            // about a second of the sweep
    let sweepPasses = passes.count
    let ending = CACurrentMediaTime()
    engine.finishLoad(tab, title: "Example")
    await frames(36, on: root)                             // the fade
    let line = try XCTUnwrap(pacer.end())
    probe.stop()
    let lineDetails = pacer.hitchDetails
    await untilTheLineIsGone(card)
    XCTAssertEqual(isUp, true, "the load showed the line")
    XCTAssertEqual(sweepPasses, 0, "layout and display passes of the card while the line sweeps")

    let plain = try await measurePlainLayer(with: pacer, frames: line.frameCount)
    let budget = line.designBudget
    let linePasses = probe.spans.filter { $0.start > started && $0.end < ending }
    PacingEnvironment.checkFrameGate("page.loading", results: [("loading-line", line), ("plain-layer", plain)],
                                     details: lineDetails + pacer.hitchDetails, gate: Self.self, in: self,
                                     fps: controller.window?.screen?.maximumFramesPerSecond ?? 0, informational: true)
    for (label, details) in [("loading-line", lineDetails), ("plain-layer", pacer.hitchDetails)] {
      let busy = details.filter { ($0.longest?.cpu ?? 0) > budget }.count
      print("page.loading.late label=\(label) busy=\(busy) idle=\(details.count - busy)")
    }
    PacingEnvironment.checkCPUGate("page.loading", [
      .init(label: "longest-pass", seconds: try XCTUnwrap(probe.spans.map(\.cpu).max()), budget: budget,
            failure: "a main-thread pass during the load takes a whole frame"),
      .init(label: "line-pass", seconds: try XCTUnwrap(linePasses.map(\.cpu).max()), budget: 0.003,
            failure: "the line costs the main thread too much while it appears or sweeps"),
    ], gate: Self.self, in: self)
  }

  /// The frame lengths while one plain layer moves in its own window, for comparison: none of the shell's code moves.
  private func measurePlainLayer(with pacer: FramePacer, frames count: Int) async throws -> FrameStats {
    let window = NSWindow(contentRect: NSRect(x: 300, y: 300, width: 1000, height: 40), styleMask: [.borderless],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.level = .floating
    defer { window.close() }
    let view = NSView()
    view.wantsLayer = true
    window.contentView = view
    let layer = CALayer()
    layer.backgroundColor = CGColor(gray: 0.3, alpha: 1)
    layer.frame = CGRect(x: 0, y: 20, width: 272, height: 2)
    view.layer?.addSublayer(layer)
    let move = CABasicAnimation(keyPath: "transform.translation.x")
    move.fromValue = -272
    move.toValue = 816
    move.duration = 1.4
    move.repeatCount = .infinity
    layer.add(move, forKey: "move")
    window.orderFront(nil)
    _ = await StableFrames.wait(on: view, count: 10, threshold: FrameStats().hitchThreshold)
    pacer.begin("plain-layer", in: view)
    await frames(count, on: view)
    return try XCTUnwrap(pacer.end())
  }

  /// Lets frames pass until the line is off the card. Its last timer is a real one, so this waits for the state and
  /// not for a number of frames.
  private func untilTheLineIsGone(_ card: ContentCardView) async {
    for _ in 0..<100 where card.loadingEdge?.container.isHidden == false { await frames(6, on: card) }
    XCTAssertNotEqual(card.loadingEdge?.container.isHidden, false, "the end of the load takes the line down")
  }

  /// Layout and display passes of one card, counted until `restore`.
  @MainActor
  private final class PassCounter {
    var count = 0
    var restore: @MainActor () -> Void = {}
  }

  private func countPasses(of card: ContentCardView) throws -> PassCounter {
    let counter = PassCounter()
    var originals: [(Method, IMP)] = []
    for selector in [#selector(NSView.layout), #selector(NSView.updateLayer)] {
      let method = try XCTUnwrap(class_getInstanceMethod(ContentCardView.self, selector))
      let original = method_getImplementation(method)
      typealias Pass = @convention(c) (NSView, Selector) -> Void
      let call = unsafeBitCast(original, to: Pass.self)
      let counting: @convention(block) (NSView) -> Void = { [weak card] view in
        MainActor.assumeIsolated {
          if view === card { counter.count += 1 }
          call(view, selector)
        }
      }
      method_setImplementation(method, imp_implementationWithBlock(counting))
      originals.append((method, original))
    }
    counter.restore = { for (method, original) in originals { method_setImplementation(method, original) } }
    return counter
  }

  private func frames(_ count: Int, on view: NSView) async {
    let ran = expectation(description: "\(count) display frames")
    _ = FrameScript(view: view, frames: count, step: { _ in }, done: { ran.fulfill() })
    await fulfillment(of: [ran], timeout: 10)
  }
}
