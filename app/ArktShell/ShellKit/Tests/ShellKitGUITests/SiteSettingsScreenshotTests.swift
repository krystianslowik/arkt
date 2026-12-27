import AppKit
import EngineAPI
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// Settings > Sites (#629) and the rows the engine keeps in Privacy and Appearance (#616, #628) at true size in light and
/// dark. Skipped unless `ARKT_SITES_SHOTS_DIR` names a folder; writes
/// `sites-<state>-<light|dark>.png` there. Synthetic data only.
@MainActor
final class SiteSettingsScreenshotTests: XCTestCase {
  private var folder: URL?
  private var suiteName = ""
  private var controller: SettingsWindowController?

  override func setUp() async throws {
    guard let path = ProcessInfo.processInfo.environment["ARKT_SITES_SHOTS_DIR"], !path.isEmpty else {
      throw XCTSkip("set ARKT_SITES_SHOTS_DIR to write the pictures of Settings > Sites")
    }
    let url = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    folder = url
    suiteName = "dev.arkt.tests.siteShots.\(UUID().uuidString)"
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  override func tearDown() async throws {
    controller?.resetSheet?.dismiss()
    controller?.window?.close()
    controller = nil
    if !suiteName.isEmpty { UserDefaults().removePersistentDomain(forName: suiteName) }
  }

  private static let long =
    "https://a-very-long-name-for-a-field-guide-with-many-words-and-one-more-label.archive.fieldguide.example"

  private static let longPlain =
    "http://an-old-site-with-a-long-name-that-nobody-moved.to-https-in-all-these-years.archive.tram.example:8443"

  private static func engine() -> InMemoryEngine {
    let engine = InMemoryEngine()
    let sites: [(String, [(SitePermissionKind, PermissionSetting)])] = [
      ("a-very-long-name-for-a-field-guide-with-many-words-and-one-more-label.archive.fieldguide.example",
       [(.camera, .allow), (.microphone, .allow), (.location, .allow), (.notifications, .allow), (.popups, .allow),
        (.clipboard, .allow)]),
      ("fieldguide.example", [(.camera, .allow), (.microphone, .allow), (.location, .block)]),
      ("meet.example", [(.camera, .allow), (.microphone, .allow), (.notifications, .allow)]),
      ("news.example", [(.notifications, .block)]),
      ("shop.example", [(.popups, .allow)]),
      ("tram.example", [(.location, .allow)]),
    ]
    for (host, permissions) in sites {
      for (kind, setting) in permissions { engine.setPermission(kind, to: setting, forOrigin: "https://\(host)") }
    }
    return engine
  }

  private static func ports() -> InMemoryEngine {
    let engine = InMemoryEngine()
    engine.setPermission(.camera, to: .allow, forOrigin: "https://fieldguide.example")
    engine.setPermission(.location, to: .allow, forOrigin: "http://localhost:3000")
    engine.setPermission(.camera, to: .allow, forOrigin: "https://localhost:8080")
    engine.setPermission(.notifications, to: .block, forOrigin: "https://localhost:8080")
    engine.setPermission(.camera, to: .allow, forOrigin: longPlain)
    engine.setOtherPermissions(forOrigin: "https://printer.example")
    engine.setPermission(.camera, to: .allow, forOrigin: "https://printer.example")
    return engine
  }

  private static func paused() -> InMemoryEngine {
    let engine = InMemoryEngine()
    engine.defaultAutoPictureInPicture = true
    engine.setPermission(.camera, to: .allow, forOrigin: "https://fieldguide.example")
    engine.pausePermission(.location, forOrigin: "https://fieldguide.example")
    engine.setAutoPictureInPicture(false, forOrigin: "https://fieldguide.example")
    engine.setAutoPictureInPicture(false, forOrigin: "https://videos.example")
    engine.pausePermission(.notifications, forOrigin: "https://news.example")
    return engine
  }

  /// `preferences` is what the engine offers; the two last states show other panes.
  func testShots() throws {
    let managed = InMemoryPreferences()
    managed.managedCookieBlocking = true
    managed.managedPermissions[.camera] = .block
    let states: [(String, InMemoryEngine, (SettingsWindowController) -> Void)] = [
      ("paused", Self.paused(), { Self.press("row.https://fieldguide.example", in: $0) }),
      ("paused-question", Self.paused(), {
        Self.press("row.https://fieldguide.example", in: $0)
        Self.press("reset", in: $0)
      }),
      ("managed", Self.engine(), { _ in }),
      ("privacy", Self.engine(), { $0.show(pane: .privacy) }),
      ("privacy-managed", Self.engine(), { $0.show(pane: .privacy) }),
      ("appearance", Self.engine(), { $0.show(pane: .appearance) }),
      ("list", Self.engine(), { _ in }),
      ("open", Self.engine(), { Self.press("row.https://fieldguide.example", in: $0) }),
      ("open-long", Self.engine(), { Self.press("row.\(Self.long)", in: $0) }),
      ("question-long", Self.engine(), {
        Self.press("row.\(Self.long)", in: $0)
        Self.press("reset", in: $0)
      }),
      ("ports", Self.ports(), { _ in }),
      ("others", Self.ports(), { Self.press("row.https://printer.example", in: $0) }),
      ("plain-question", Self.ports(), {
        Self.press("row.\(Self.longPlain)", in: $0)
        Self.press("reset", in: $0)
      }),
      ("ports-question", Self.ports(), {
        Self.press("row.https://localhost:8080", in: $0)
        Self.press("reset", in: $0)
      }),
      ("search", Self.engine(), { $0.siteSettingsView?.setSearch("fieldguide") }),
      ("no-match", Self.engine(), { $0.siteSettingsView?.setSearch("nothing") }),
      ("empty", InMemoryEngine(), { _ in }),
      ("question", Self.engine(), {
        Self.press("row.https://fieldguide.example", in: $0)
        Self.press("reset", in: $0)
      }),
    ]
    for dark in [false, true] {
      for (name, engine, act) in states {
        var services = SettingsServices()
        services.siteSettings = engine
        services.enginePreferences = name.hasSuffix("managed") ? managed : InMemoryPreferences()
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let controller = SettingsWindowController(settings: AppSettings(defaults: defaults), services: services)
        self.controller = controller
        let window = try XCTUnwrap(controller.window)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        controller.show(pane: .sites)
        act(controller)
        // The question is a window of its own, so it gets its own picture.
        try save(controller.resetSheet?.window ?? window, "sites-\(name)-\(dark ? "dark" : "light")")
        controller.resetSheet?.dismiss()
        window.close()
      }
    }
  }

  private static func press(_ name: String, in controller: SettingsWindowController) {
    func find(_ root: NSView) -> NSButton? {
      if root.accessibilityIdentifier() == SiteSettingsView.identifier(name) { return root as? NSButton }
      for child in root.subviews {
        if let hit = find(child) { return hit }
      }
      return nil
    }
    controller.siteSettingsView.flatMap(find)?.performClick(nil)
  }

  private func save(_ window: NSWindow, _ name: String) throws {
    window.contentView?.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.8))
    let file = try XCTUnwrap(folder).appendingPathComponent("\(name).png")
    let tool = Process()
    tool.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    tool.arguments = ["-x", "-o", "-l", String(window.windowNumber), file.path]
    try tool.run()
    tool.waitUntilExit()
    XCTAssertEqual(tool.terminationStatus, 0)
  }
}
