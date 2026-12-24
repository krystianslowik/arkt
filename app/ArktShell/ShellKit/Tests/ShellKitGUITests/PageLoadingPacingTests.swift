import AppKit
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// Frame-time gate for the page loading line (#649): it shows, sweeps for a second on the card of a real shell window
/// and fades. Core Animation runs the line, so the main thread has no frame work for it. NOT-MEASURABLE below 120 Hz or
/// under load; the hitch count is asserted only with `ARKT_PACING_GATE=1` or when this class runs alone
/// (`PacingEnvironment.checkFrameGate`).
@MainActor
final class PageLoadingPacingTests: XCTestCase {
  private var controller: ShellWindowController!

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    controller = ShellWindowController(engine: InMemoryEngine(), sidebar: StubSidebar.sample())
    controller.window?.setContentSize(NSSize(width: 1200, height: 800))
    controller.showWindow(nil)
    controller.rootView.layoutSubtreeIfNeeded()
  }

  // XCTest keeps each test case object until the run ends: release the window too, not only close it (#805).
  override func tearDown() async throws {
    controller.close()
    controller = nil
  }

  func testTheLineHoldsTheFrameRate() async throws {
    try PacingEnvironment.skipIfNotMeasurable(screen: controller.window?.screen)
    let root = controller.rootView, card = root.card
    _ = await StableFrames.wait(on: root, count: 10, threshold: FrameStats().hitchThreshold)
    let pacer = FramePacer()
    pacer.begin("loading-line", in: root)
    card.showLoadingEdge(reduceMotion: false)
    await frames(120, on: root)
    card.loadingEdge?.fadeOut()
    await frames(24, on: root)
    card.removeLoadingEdge()
    let stats = try XCTUnwrap(pacer.end())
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
