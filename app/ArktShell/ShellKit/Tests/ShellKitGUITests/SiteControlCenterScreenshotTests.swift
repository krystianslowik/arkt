import AppKit
import EngineAPI
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// The Site Control Center at true size in light and dark (#651). Skipped unless `ARKT_SITE_CONTROLS_SHOTS_DIR` names
/// a folder; writes `site-control-center-<state>-<light|dark>.png` there. Synthetic hosts only.
@MainActor
final class SiteControlCenterScreenshotTests: XCTestCase {
  func testShots() throws {
    guard let path = ProcessInfo.processInfo.environment["ARKT_SITE_CONTROLS_SHOTS_DIR"], !path.isEmpty else {
      throw XCTSkip("set ARKT_SITE_CONTROLS_SHOTS_DIR to write the Site Control Center screenshots")
    }
    let folder = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    let long = "xn--bergfhrer-verband-kartenarchiv-q2b.trails.and-huts.region-north.example"
    let pages = [("default", "https://fieldguide.example"), ("insecure", "http://old-mirror.fieldguide.example"),
                 ("long", "https://\(long)"), ("file", "file:///tmp/trail-notes.html"),
                 ("reset", "https://fieldguide.example"), ("reset-long", "https://\(long)"),
                 ("not-available", "https://fieldguide.example"), ("paused", "https://fieldguide.example")]
    for dark in [false, true] {
      for (state, origin) in pages {
        let engine = InMemoryEngine()
        engine.defaultAutoPictureInPicture = state == "not-available" ? nil : true
        let controller = ShellWindowController(engine: engine, sidebar: StubSidebar.sample(),
                                               toolbarSetting: .ephemeral())
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.setFrame(NSRect(x: 100, y: 100, width: 1000, height: 760), display: false)
        controller.showWindow(nil)
        controller.pageInfo.reduceMotion = { true }
        controller.pageInfo.deniedInMacOS = { [:] }
        let tab = try XCTUnwrap(controller.currentTab)
        engine.navigate(tab, to: try XCTUnwrap(URL(string: state == "file" ? origin : "\(origin)/")))
        engine.finishLoad(tab, title: "Page")
        engine.setSiteData(SiteData(cookies: 14, bytes: 2_400_000), forOrigin: origin)
        engine.setPermission(.camera, to: .block, forOrigin: origin, from: tab)
        engine.setPermission(.notifications, to: .allow, forOrigin: origin, from: tab)
        if state == "paused" { engine.pausePermission(.location, forOrigin: origin) }
        if state == "long" {
          for kind in SitePermissionKind.allCases.dropFirst(4) {
            engine.setPermission(kind, to: .block, forOrigin: origin, from: tab)
            engine.setPermission(kind, to: .allow, forOrigin: origin, from: tab)
          }
        }
        controller.urlBar.onPressSiteGlyph?()
        let panel = try XCTUnwrap(controller.pageInfo.panel)
        if state.hasPrefix("reset") { controller.pageInfo.contentView?.resetButton.performClick(nil) }
        panel.displayIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.6))
        let file = folder.appendingPathComponent("site-control-center-\(state)-\(dark ? "dark" : "light").png")
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        tool.arguments = ["-x", "-o", "-l", String(panel.windowNumber), file.path]
        try tool.run()
        tool.waitUntilExit()
        XCTAssertEqual(tool.terminationStatus, 0)
      }
    }
  }
}
