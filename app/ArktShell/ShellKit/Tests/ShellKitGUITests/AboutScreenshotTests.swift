import AppKit
import XCTest
@testable import ShellUI

/// The About window at true size, light and dark (#71). Skipped unless `ARKT_ABOUT_SHOTS_DIR` names a folder; writes
/// `about-<state>-<light|dark>.png` there, and the moments of the mark's motions.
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
        about.content.markView.stop()
        try capture(window, folder.appendingPathComponent("about-\(state)-\(dark ? "dark" : "light").png"))
      }
    }
  }

  /// Five moments of the mark's motions, `about-<motion>-<milliseconds>-<light|dark>.png`.
  func testTheMotions() async throws {
    guard let path = ProcessInfo.processInfo.environment["ARKT_ABOUT_SHOTS_DIR"], !path.isEmpty else {
      throw XCTSkip("set ARKT_ABOUT_SHOTS_DIR to write the pictures of the About window")
    }
    let folder = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    let about = AboutWindowController(info: .example, canOpenWebsite: { true }, openWebsite: { _ in })
    let window = try XCTUnwrap(about.window), mark = about.content.markView
    mark.drivesDisplayLink = false
    mark.reduceMotion = { false }
    mark.canBeSeen = { _ in true }
    defer { about.close() }
    about.show()
    for _ in 0..<500 where mark.renderer == nil { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertNotNil(mark.renderer)
    for dark in [false, true] {
      window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      for (motion, milliseconds) in [("close", 100), ("close", 160), ("close", 220), ("press", 70), ("press", 140)] {
        mark.stop()
        if motion == "close" { mark.playClose() } else { mark.playPress() }
        mark.step(by: Double(milliseconds) / 1000)
        try capture(window, folder.appendingPathComponent(
          "about-\(motion)-\(milliseconds)-\(dark ? "dark" : "light").png"))
      }
    }
  }

  private func capture(_ window: NSWindow, _ file: URL) throws {
    window.displayIfNeeded()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
    let capture = Process()
    capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    capture.arguments = ["-x", "-o", "-l", String(window.windowNumber), file.path]
    try capture.run()
    capture.waitUntilExit()
    XCTAssertEqual(capture.terminationStatus, 0)
  }
}
