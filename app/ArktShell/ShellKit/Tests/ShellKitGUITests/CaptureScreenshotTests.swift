import AppKit
@testable import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// The states of design/capture/README.md for the pull request: `capture-<state>-<light|dark>.png`. Skipped unless
/// `ARKT_CAPTURE_SHOTS_DIR` names a folder. Each window is captured on its own (`screencapture -l`), never a screen
/// region. The page is the in-memory engine's plain one with drawn blocks.
@MainActor
final class CaptureScreenshotTests: XCTestCase {
  private var folder: URL!
  private var output: URL!

  override func setUp() async throws {
    guard let path = ProcessInfo.processInfo.environment["ARKT_CAPTURE_SHOTS_DIR"], !path.isEmpty else {
      throw XCTSkip("set ARKT_CAPTURE_SHOTS_DIR to write the capture screenshots")
    }
    output = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    folder = FileManager.default.temporaryDirectory.appending(path: "capture-shots-\(UUID())")
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    NSApp.activate()
  }

  override func tearDown() async throws {
    if let folder { try? FileManager.default.removeItem(at: folder) }
  }

  private func save(_ window: NSWindow, _ state: String, dark: Bool) async throws {
    window.contentView?.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    try await Task.sleep(for: .milliseconds(600))
    let shot = Process()
    shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    shot.arguments = ["-x", "-o", "-l", String(window.windowNumber),
                      output.appending(path: "capture-\(state)-\(dark ? "dark" : "light").png").path]
    try shot.run()
    shot.waitUntilExit()
    XCTAssertEqual(shot.terminationStatus, 0)
  }

  private func world() throws -> (SidebarModel.Sidebar, UUID, UUID) {
    var sidebar = SidebarModel.Sidebar()
    let space = sidebar.addSpace(title: "Work")
    let nodes = try ["Field guide", "Recipes", "Train times"].map { title in
      let host = title.lowercased().replacingOccurrences(of: " ", with: "")
      let url = try XCTUnwrap(URL(string: "https://\(host).example/"))
      return try sidebar.addTab(url: url, title: title, in: .today(space))
    }
    return (sidebar, space, nodes[0])
  }

  private func prepare(_ capture: CaptureController) {
    capture.folder = CaptureFolder(url: folder)
    capture.reveal = { _ in }
    capture.announce = { _ in }
  }

  private func fill(_ page: NSView, dark: Bool) {
    let blocks = PageBlocks(frame: page.bounds)
    blocks.dark = dark
    blocks.autoresizingMask = [.width, .height]
    page.addSubview(blocks)
  }

  func testTheStates() async throws {
    for dark in [false, true] {
      let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      for (state, size) in [("select", CGSize(width: 1080, height: 720)), ("small", CGSize(width: 640, height: 420))] {
        let engine = InMemoryEngine()
        engine.holdsFullPageParts = true
        engine.fullPageParts = 7
        let (sidebar, space, node) = try world()
        let harness = EngineHarnessWindow(sidebar, engine: engine)
        let family = SpaceThemeCatalog.defaultFamily
        harness.source.setTheme(space, to: dark ? family.dark : family.light)
        harness.controller.activate(node: node)
        let window = try XCTUnwrap(harness.controller.window)
        window.appearance = appearance
        window.setFrame(NSRect(x: 80, y: 80, width: size.width, height: size.height), display: true)
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        let tab = try XCTUnwrap(harness.controller.currentTab)
        engine.finishLoad(tab, title: "Field guide")
        let page = try XCTUnwrap(engine.contentView(for: tab))
        fill(page, dark: dark)
        let capture = harness.controller.capture
        prepare(capture)
        harness.controller.pasteboard = NSPasteboard(name: NSPasteboard.Name("capture-shots"))
        capture.start()
        if state == "select" { try await save(window, "start", dark: dark) }
        let overlay = try XCTUnwrap(capture.overlay)
        overlay.show(state == "select" ? CGRect(x: 120, y: 160, width: 400, height: 190)
                       : CGRect(x: 40, y: 90, width: 260, height: 150))
        try await save(window, state, dark: dark)
        if state == "small" {
          overlay.show(CGRect(x: 40, y: 150, width: 260, height: overlay.bounds.height - 160))
          try await save(window, "small-low", dark: dark)
        } else {
          capture.captureFullPage()
          await suspendUntil("the first part") { capture.overlay?.panel?.progress != nil }
          capture.overlay?.panel?.show(FullPageProgress(part: 3, count: 7))
          try await save(window, "fullpage", dark: dark)
          capture.cancel()
          capture.start()
          capture.capture()
          await capture.work?.value
          try await save(window, "result", dark: dark)
        }
        capture.cancel()
        harness.controller.close()
      }
      try await little(dark: dark, appearance)
    }
  }

  private func little(dark: Bool, _ appearance: NSAppearance?) async throws {
    let engine = InMemoryEngine()
    let source = ModelSidebarSource(sidebar: try EngineWorld.make().sidebar, now: { EngineWorld.now })
    let set = ShellWindowSet(engine: engine, sidebar: source)
    set.littleArktReduceMotion = { true }
    let little = set.openLittleArkt(url: EngineWorld.url("little"))
    little.window.appearance = appearance
    little.finishMotion()
    little.window.contentView?.layoutSubtreeIfNeeded()
    fill(try XCTUnwrap(engine.contentView(for: try XCTUnwrap(little.shownTab))), dark: dark)
    prepare(little.capture)
    little.capture.start()
    little.capture.overlay?.show(CGRect(x: 40, y: 90, width: 320, height: 190))
    try await save(little.window, "little", dark: dark)
    little.capture.cancel()
    little.window.close()
    set.closeAllForTesting()
  }
}

/// A drawn page: a heading, lines and a figure.
private final class PageBlocks: NSView {
  var dark = false
  override var isFlipped: Bool { true }

  override func draw(_ dirtyRect: NSRect) {
    (dark ? NSColor(white: 0.13, alpha: 1) : .white).setFill()
    bounds.fill()
    (dark ? NSColor(white: 0.3, alpha: 1) : NSColor(white: 0.86, alpha: 1)).setFill()
    for y in stride(from: 40.0, to: bounds.height, by: 22) where !(160...350).contains(y) {
      let inset = y.truncatingRemainder(dividingBy: 44) == 0 ? 220.0 : 120
      NSRect(x: 60, y: y, width: bounds.width - inset, height: 9).fill()
    }
    NSColor.systemTeal.withAlphaComponent(0.6).setFill()
    NSRect(x: 120, y: 160, width: 400, height: 190).fill()
  }
}
