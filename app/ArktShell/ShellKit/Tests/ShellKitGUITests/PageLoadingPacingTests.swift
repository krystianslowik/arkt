import AppKit
import CoreBridge
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// Frame-time gate for the page loading line (#649) during a load: a page of a real shell window starts to load, the
/// line shows and sweeps for a second, the load ends and the line fades. Core Animation runs the line, so the main
/// thread has no frame work for it. NOT-MEASURABLE below 120 Hz or under load; the hitch count is asserted only with
/// `ARKT_PACING_GATE=1` or when this class runs alone (`PacingEnvironment.checkFrameGate`).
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

  func testTheLineHoldsTheFrameRate() async throws {
    try PacingEnvironment.skipIfNotMeasurable(screen: controller.window?.screen)
    let root = controller.rootView, card = root.card
    let tab = try XCTUnwrap(controller.currentTab)
    engine.finishLoad(tab, title: "Example")
    card.removeLoadingEdge()
    _ = await StableFrames.wait(on: root, count: 10, threshold: FrameStats().hitchThreshold)
    let pacer = FramePacer()
    pacer.begin("loading-line", in: root)
    engine.navigate(tab, to: URL(string: "https://example.com/next")!)
    await frames(150, on: root)                            // the delay, then about a second of the sweep
    let isUp = card.loadingEdge?.isShown
    engine.finishLoad(tab, title: "Next")
    await frames(36, on: root)                             // the fade, and the line taken down
    let stats = try XCTUnwrap(pacer.end())
    XCTAssertEqual(isUp, true, "the load showed the line")
    XCTAssertEqual(card.loadingEdge?.container.isHidden, true, "its end took the line down")
    PacingEnvironment.checkFrameGate("page.loading", results: [("loading-line", stats)], details: pacer.hitchDetails,
                                     gate: Self.self, in: self,
                                     fps: controller.window?.screen?.maximumFramesPerSecond ?? 0)
  }

  private func frames(_ count: Int, on view: NSView) async {
    let ran = expectation(description: "\(count) display frames")
    _ = FrameScript(view: view, frames: count, step: { _ in }, done: { ran.fulfill() })
    await fulfillment(of: [ran], timeout: 10)
  }
}
