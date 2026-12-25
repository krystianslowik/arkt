import AppKit
import EngineAPI
import EngineAPITestSupport
import XCTest
@_spi(Smoke) @testable import ShellUI

/// Pictures of whole windows for #1198 in light and dark, to compare with design/look-2027/screens: the pages without
/// a page, the first run and the Settings panes with a "Coming later" line. Skipped unless
/// `ARKT_PAGE_NOTICE_SHOTS_DIR` names a folder; writes `<state>-<light|dark>.png` there. Synthetic names only.
@MainActor
final class PageNoticeScreenshotTests: XCTestCase {
  private var folder: URL?
  private var windows: [NSWindowController] = []
  private var suite = ""

  override func setUp() async throws {
    guard let path = ProcessInfo.processInfo.environment["ARKT_PAGE_NOTICE_SHOTS_DIR"], !path.isEmpty else {
      throw XCTSkip("set ARKT_PAGE_NOTICE_SHOTS_DIR to write the pictures")
    }
    let url = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    folder = url
    suite = "PageNoticeScreenshotTests.\(UUID().uuidString)"
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  override func tearDown() async throws {
    for controller in windows { controller.close() }
    windows = []
    if !suite.isEmpty { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
  }

  private static func theme(dark: Bool) -> SpaceThemeInfo {
    dark ? SpaceThemeCatalog.defaultFamily.dark : SpaceThemeCatalog.defaultFamily.light
  }

  private func makeWindow(_ engine: InMemoryEngine, _ source: StubSidebar, dark: Bool,
                          size: NSSize) throws -> ShellWindowController {
    let controller = ShellWindowController(engine: engine, sidebar: source)
    windows.append(controller)
    try dress(controller, dark: dark)
    controller.window?.setFrame(NSRect(origin: NSPoint(x: 80, y: 80), size: size), display: true)
    controller.themeContextObserver?.notify()
    controller.rootView.layoutSubtreeIfNeeded()
    return controller
  }

  private func dress(_ controller: NSWindowController, dark: Bool) throws {
    try XCTUnwrap(controller.window).appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
  }

  private func save(_ window: NSWindow?, _ name: String, dark: Bool, after seconds: TimeInterval = 0.8) throws {
    RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
    let folder = try XCTUnwrap(folder)
    let view = try XCTUnwrap(window?.contentView?.superview ?? window?.contentView)
    let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: rep)
    let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    try data.write(to: folder.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
  }

  func testPagesWithoutAPage() throws {
    for dark in [false, true] {
      for (name, size) in [("", NSSize(width: 1120, height: 720)), ("-small", NSSize(width: 640, height: 420))] {
        let engine = InMemoryEngine(), source = StubSidebar()
        _ = source.addSpace(title: "Work", theme: Self.theme(dark: dark))
        let controller = try makeWindow(engine, source, dark: dark, size: size)
        controller.showWindow(nil)
        try save(controller.window, "empty-space\(name)", dark: dark)
        controller.commandBar.onOpen?(try XCTUnwrap(URL(string: "https://example.com/page")), .newTab)
        engine.crash(try XCTUnwrap(controller.currentTab), status: .crashed)
        try save(controller.window, "crashed\(name)", dark: dark)

        let welcome = try makeWindow(InMemoryEngine(), StubSidebar(), dark: dark, size: size)
        welcome.showWindow(nil)
        try save(welcome.window, "no-space\(name)", dark: dark)

        let secret = try makeWindow(InMemoryEngine(), StubSidebar(), dark: dark, size: size)
        secret.makeIncognito()
        secret.showWindow(nil)
        try save(secret.window, "private\(name)", dark: dark)
      }
    }
  }

  func testFirstRun() throws {
    for dark in [false, true] {
      let source = StubSidebar()
      let controller = try makeWindow(InMemoryEngine(), source, dark: dark, size: NSSize(width: 1120, height: 720))
      controller.showWindow(nil)
      let onboarding = controller.presentOnboarding(
        services: FakeOnboardingServices(sidebar: source, arcFound: false),
        options: .init(mode: .firstRun, includesExtensions: true))
      try save(controller.window, "first-run-welcome", dark: dark, after: 2)
      onboarding.performPrimary()
      try save(controller.window, "first-run-theme", dark: dark, after: 2)
      onboarding.view.onSkipSetup?()
      let dialog = try XCTUnwrap(onboarding.skipSheet)
      try save(dialog.window, "first-run-skip", dark: dark)
      try XCTUnwrap(dialog.view.cancelButton).performClick(nil)
      while onboarding.flow.step != .extensions, onboarding.flow.step != .done {
        let step = onboarding.flow.step
        onboarding.performEscape()
        guard onboarding.flow.step != step else { break }
      }
      try save(controller.window, "first-run-extensions", dark: dark, after: 2)
    }
  }

  func testSettings() throws {
    for dark in [false, true] {
      let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
      let controller = SettingsWindowController(settings: AppSettings(defaults: defaults), services: SettingsServices())
      windows.append(controller)
      try dress(controller, dark: dark)
      for pane in SettingsPane.allCases {
        controller.show(pane: pane)
        try save(controller.window, "settings-\(pane)", dark: dark)
      }
    }
  }
}
