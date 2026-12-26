import AppKit
import EngineAPI
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// Pictures of the first page after setup (#1050) in whole windows, to compare with design/first-page/screens. Skipped
/// unless `ARKT_FIRST_PAGE_SHOTS_DIR` names a folder; writes `<state>-<light|dark>.png` there. Synthetic names only.
@MainActor
final class FirstPageScreenshotTests: XCTestCase {
  private var folder: URL?
  private var windows: [ShellWindowController] = []

  override func setUp() async throws {
    guard let path = ProcessInfo.processInfo.environment["ARKT_FIRST_PAGE_SHOTS_DIR"], !path.isEmpty else {
      throw XCTSkip("set ARKT_FIRST_PAGE_SHOTS_DIR to write the pictures")
    }
    let url = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    folder = url
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  override func tearDown() async throws {
    for controller in windows { controller.close() }
    windows = []
  }

  private func save(_ window: NSWindow?, _ name: String) throws {
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.8))
    let view = try XCTUnwrap(window?.contentView?.superview)
    let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: rep)
    let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    try data.write(to: try XCTUnwrap(folder).appendingPathComponent("\(name).png"))
  }

  private func makeWindow(_ sidebar: StubSidebar, dark: Bool, size: NSSize = NSSize(width: 1120, height: 720)) throws
    -> (ShellWindowController, FakeOnboardingServices) {
    let family = SpaceThemeCatalog.defaultFamily
    _ = sidebar.addSpace(title: "Home", theme: dark ? family.dark : family.light)
    let controller = ShellWindowController(engine: InMemoryEngine(), sidebar: sidebar)
    windows.append(controller)
    let window = try XCTUnwrap(controller.window)
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.setFrame(NSRect(origin: NSPoint(x: 80, y: 80), size: size), display: true)
    controller.themeContextObserver?.notify()
    controller.showWindow(nil)
    let services = FakeOnboardingServices(sidebar: sidebar, arcFound: true)
    controller.showFirstPage(steps: Set(FirstPageState.Step.allCases), services: services,
                             webStoreURL: OnboardingController.Options.chromeWebStore)
    controller.rootView.layoutSubtreeIfNeeded()
    return (controller, services)
  }

  func testTheFirstPage() throws {
    for dark in [false, true] {
      let tone = dark ? "dark" : "light"
      let sidebar = StubSidebar()
      let (controller, services) = try makeWindow(sidebar, dark: dark)
      try save(controller.window, "first-page-closed-\(tone)")

      services.holdsDefaultPrompt = true
      controller.firstPage?.press(.defaultBrowser)
      try save(controller.window, "first-page-waiting-\(tone)")
      services.answerDefaultPrompt()

      let theme = SpaceThemeCatalog.families[2].theme(dark ? .dark : .light)
      let reading = sidebar.addSpace(title: "Reading", theme: theme)
      let page = try XCTUnwrap(URL(string: "https://example.com/"))
      sidebar.addTab(url: page, title: "Field guide to lichens", in: .pinned(reading))
      sidebar.addTab(url: page, title: "Atlas of mosses", in: .today(reading))
      controller.browserDataImportEnded(.init(importedAnything: true, importedSpaces: [reading]), startedHere: true)
      try save(controller.window, "first-page-done-\(tone)")

      let (small, _) = try makeWindow(StubSidebar(), dark: dark, size: NSSize(width: 640, height: 420))
      try save(small.window, "first-page-small-\(tone)")

      let (contrast, _) = try makeWindow(StubSidebar(), dark: dark)
      (contrast.rootView.card.pageOverlayView as? PageNoticeView)?.increaseContrast = { true }
      try save(contrast.window, "first-page-contrast-\(tone)")

      let (none, noneServices) = try makeWindow(StubSidebar(), dark: dark)
      none.showFirstPage(steps: [], services: noneServices, webStoreURL: OnboardingController.Options.chromeWebStore)
      try save(none.window, "first-page-none-\(tone)")
    }
  }

  /// The card alone: narrow, right to left, and with every step done.
  func testTheCardAlone() throws {
    for (name, size, mirrored, finished) in [
      ("first-page-narrow", NSSize(width: 350, height: 400), false, false),
      ("first-page-rtl", NSSize(width: 700, height: 500), true, false),
      ("first-page-all-done", NSSize(width: 700, height: 500), false, true),
    ] {
      let view = PageNoticeView(.firstPage(space: "Home", isFinished: finished),
                                theme: SpaceThemeCatalog.defaultFamily.light)
      var state = FirstPageState(steps: finished ? [.importData, .defaultBrowser] : Set(FirstPageState.Step.allCases))
      if finished {
        state.send(.importFinished)
        state.send(.defaultChecked(isDefault: true))
      }
      view.showSteps(state, canImport: true, animated: false)
      func mirror(_ view: NSView) {
        view.userInterfaceLayoutDirection = .rightToLeft
        view.subviews.forEach(mirror)
      }
      if mirrored { mirror(view) }
      let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: 80, y: 80), size: size), styleMask: [.borderless],
                            backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = NSView(frame: NSRect(origin: .zero, size: size))
      view.frame = NSRect(origin: .zero, size: size)
      window.contentView?.addSubview(view)
      window.orderFrontRegardless()
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
      let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
      view.cacheDisplay(in: view.bounds, to: rep)
      try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        .write(to: try XCTUnwrap(folder).appendingPathComponent("\(name)-light.png"))
      window.close()
    }
  }
}
