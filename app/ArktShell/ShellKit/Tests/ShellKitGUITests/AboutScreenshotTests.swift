import AppKit
import XCTest
@testable import ShellUI

/// The About window at true size, light and dark (#71). Skipped unless `ARKT_ABOUT_SHOTS_DIR` names a folder; writes
/// `about-<state>-<light|dark>.png` there.
@MainActor
final class AboutScreenshotTests: XCTestCase {
  func testEveryState() throws {
    guard let path = ProcessInfo.processInfo.environment["ARKT_ABOUT_SHOTS_DIR"], !path.isEmpty else {
      throw XCTSkip("set ARKT_ABOUT_SHOTS_DIR to write the pictures of the About window")
    }
    let folder = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    let noEngine = AboutInfo(infoDictionary: ["CFBundleShortVersionString": "0.1.0", "CFBundleVersion": "2"])
    for (state, info) in [("default", AboutInfo.example), ("no-engine", noEngine)] {
      for dark in [false, true] {
        let about = AboutWindowController(info: info, canOpenWebsite: { true }, openWebsite: { _ in })
        let window = try XCTUnwrap(about.window)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        about.show()
        defer { about.close() }
        window.displayIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
        let capture = Process()
        capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        capture.arguments = ["-x", "-o", "-l", String(window.windowNumber),
                             folder.appendingPathComponent("about-\(state)-\(dark ? "dark" : "light").png").path]
        try capture.run()
        capture.waitUntilExit()
        XCTAssertEqual(capture.terminationStatus, 0)
      }
    }
  }
}
