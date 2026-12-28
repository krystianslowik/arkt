import AppKit
import XCTest
@testable import ShellUI

/// Window screenshots of the quick lookup bar and its Settings row for the pull request (#354). Skipped unless
/// `ARKT_LOOKUP_SHOTS_DIR` names a folder; writes `lookup-<state>.png` there. Synthetic hosts only.
@MainActor
final class LittleArktLookupScreenshotTests: XCTestCase {
  private var folder: URL?

  override func setUp() async throws {
    guard let path = ProcessInfo.processInfo.environment["ARKT_LOOKUP_SHOTS_DIR"], !path.isEmpty else {
      throw XCTSkip("set ARKT_LOOKUP_SHOTS_DIR to write the lookup screenshots")
    }
    folder = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: URL(fileURLWithPath: path), withIntermediateDirectories: true)
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  private func settle(_ seconds: TimeInterval = 0.6) {
    RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
  }

  private func save(_ window: NSWindow, _ name: String) throws {
    settle()
    try window.writePicture(to: XCTUnwrap(folder).appendingPathComponent("\(name).png"))
  }

  private static let tabs = [
    ("Git - Branches in a Nutshell", "git-scm.com/book/en/v2"), ("acme/atlas: pull requests", "github.com/acme/atlas"),
    ("Layout and typography research for the redesign of the long reading view", "docs.example.com/git/layout"),
    ("\u{30EC}\u{30A4}\u{30A2}\u{30A6}\u{30C8}\u{8CC7}\u{6599} git", "layout.example.jp/git"),
    ("Release checklist", "git.example.com/acme/release"), ("Train times", "tram.example/lines"),
  ]

  /// The bar without `show`, which would take the keyboard and stand over everything. So its field has no caret.
  func testLookupBarShots() throws {
    let screen = try XCTUnwrap(NSScreen.main)
    for (name, solid) in [("light", false), ("dark", false), ("solid-light", true), ("solid-dark", true)] {
      let bar = LittleArktLookupController()
      bar.openTabsProvider = {
        Self.tabs.map { .init(node: NodeID(), title: $0.0, url: URL(string: "https://\($0.1)")!) }
      }
      let flavor = name.hasSuffix("dark") ? ThemeFlavor.dark : .light
      bar.panel.appearance = NSAppearance(named: flavor == .dark ? .darkAqua : .aqua)
      bar.barView.reduceTransparency = { solid }
      bar.barView.apply(flavor: flavor)
      bar.panel.stayUnderTheDesktop()
      bar.panel.isPresented = true
      for (state, query) in [("empty", ""), ("results", "git"), ("address", "git-scm.com/book"),
                             ("nothing", "sourdough")] {
        bar.setQueryForTesting(query)
        bar.panel.setFrame(LittleArktLookup.frame(in: screen.visibleFrame, rowCount: bar.results.count), display: true)
        bar.barView.needsLayout = true
        bar.panel.orderFrontRegardless()
        try save(bar.panel, "lookup-\(state)-\(name)")
      }
      bar.panel.isPresented = false
      bar.panel.orderOut(nil)
    }
  }

  /// The Settings > Links row, off, with the conflict line another app's combination produces.
  func testSettingsLinksShots() throws {
    let name = "dev.arkt.tests.lookupShots.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { UserDefaults().removePersistentDomain(forName: name) }
    let settings = AppSettings(defaults: defaults)
    for flavor in ["light", "dark"] {
      let controller = SettingsWindowController(settings: settings, services: SettingsServices())
      let window = try XCTUnwrap(controller.window)
      window.appearance = NSAppearance(named: flavor == "dark" ? .darkAqua : .aqua)
      window.stayUnderTheDesktop()
      settings.applyLittleArktHotKeyState(.off)
      controller.show(pane: .general)
      try save(window, "settings-links-\(flavor)")
      settings.applyLittleArktHotKeyState(.taken)
      try save(window, "settings-links-conflict-\(flavor)")
      controller.close()
    }
  }
}
