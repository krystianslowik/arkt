import AppKit
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// The "Spaces and profiles" step as it is drawn, light and dark. Writes only when ARKT_ONBOARDING_SHOTS_DIR names a
/// folder.
@MainActor
final class OnboardingProfilesScreenshotTests: XCTestCase {
  func testShots() throws {
    guard let path = ProcessInfo.processInfo.environment["ARKT_ONBOARDING_SHOTS_DIR"], !path.isEmpty else {
      throw XCTSkip("set ARKT_ONBOARDING_SHOTS_DIR to write the onboarding screenshots")
    }
    let folder = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    for (size, suffix) in [(NSSize(width: 1120, height: 720), ""), (NSSize(width: 1000, height: 680), "-small")] {
      for flavor in [ThemeFlavor.light, .dark] {
        let engine = InMemoryEngine()
        engine.offersProfiles = true
        let sidebar = StubSidebar()
        let controller = ShellWindowController(engine: engine, sidebar: sidebar)
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        window.appearance = NSAppearance(named: flavor == .dark ? .darkAqua : .aqua)
        window.setFrame(NSRect(origin: .zero, size: size), display: false)
        window.stayUnderTheDesktop()
        controller.showWindow(nil)
        let onboarding = controller.presentOnboarding(
          services: FakeOnboardingServices(sidebar: sidebar, arcFound: false),
          options: .init(mode: .firstRun, includesExtensions: false), stage: CoreAnimationOnboardingStage())
        let deadline = Date().addingTimeInterval(3)
        while onboarding.flow.conditions.arc == .checking, Date() < deadline {
          RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        onboarding.performPrimary()
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        try write(onboarding.view, "step-first-space\(suffix)", flavor, folder)
        onboarding.performPrimary()
        XCTAssertEqual(onboarding.flow.step, .spaceProfiles)
        // The step before this one leaves in 200 ms and the new one's buttons settle.
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        onboarding.view.stepView?.showAtRest()
        try write(onboarding.view, "step-profiles\(suffix)", flavor, folder)
      }
    }
  }

  private func write(_ view: OnboardingView, _ name: String, _ flavor: ThemeFlavor, _ folder: URL) throws {
    view.stepView?.showAtRest()
    view.layoutSubtreeIfNeeded()
    let size = view.bounds.size
    let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2),
                                                pixelsHigh: Int(size.height * 2), bitsPerSample: 8,
                                                samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    bitmap.size = size
    view.cacheDisplay(in: view.bounds, to: bitmap)
    try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
      .write(to: folder.appendingPathComponent("\(name)-\(flavor == .dark ? "dark" : "light").png"))
  }
}
