import AppKit
import XCTest
@testable import ShellUI

/// Settings > Advanced and its reset question in light and dark. Skipped unless `ARKT_ADVANCED_SHOTS_DIR` names a
/// folder; writes `advanced-<state>-<light|dark>.png` there. No real data is read.
@MainActor
final class SettingsAdvancedScreenshotTests: XCTestCase {
  func testShots() throws {
    guard let path = ProcessInfo.processInfo.environment["ARKT_ADVANCED_SHOTS_DIR"], !path.isEmpty else {
      throw XCTSkip("set ARKT_ADVANCED_SHOTS_DIR to write the pictures of Settings > Advanced")
    }
    let folder = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    let suite = "dev.arkt.tests.advancedShots.\(UUID().uuidString)"
    defer { UserDefaults().removePersistentDomain(forName: suite) }
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    for dark in [false, true] {
      for state in ["pane", "off", "reset"] {
        var services = SettingsServices()
        services.canImportBrowserData = { state != "off" }
        if state != "off" { services.showDataFolder = {} }
        let controller = SettingsWindowController(settings: AppSettings(defaults: defaults), services: services)
        let window = try XCTUnwrap(controller.window)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.stayUnderTheDesktop()
        controller.show(pane: .advanced)
        if state == "reset" { controller.askToResetSettings() }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.8))
        try window.writePicture(to: folder.appendingPathComponent("advanced-\(state)-\(dark ? "dark" : "light").png"))
        controller.resetSheet?.dismiss()
        window.close()
      }
    }
  }
}
