import AppKit
@testable import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// Light and dark window pictures of the Toolbar strip, the find bar and the zoom pill in the Peek card (#347), the
/// strip to compare with `peek-toolbar` in design/peek/screens. Skipped unless `ARKT_PEEK_SHOTS_DIR` names a folder;
/// writes `peek-toolbar-<state>-<light|dark>.png` there. Synthetic pages only.
@MainActor
final class PeekToolbarScreenshotTests: XCTestCase {
  private var folder: URL?

  override func setUp() async throws {
    guard let path = ProcessInfo.processInfo.environment["ARKT_PEEK_SHOTS_DIR"], !path.isEmpty else {
      throw XCTSkip("set ARKT_PEEK_SHOTS_DIR to write the Peek Toolbar screenshots")
    }
    let url = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    folder = url
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  func testPeekToolbarShots() throws {
    let long = "https://atlas.example/guides/lisbon/three-days?from=inbox&name=a-very-long-name#getting-around"
    for dark in [false, true] {
      try shot("card", dark: dark, width: 1280, address: "https://atlas.example/guides/lisbon/three-days")
      try shot("pane", dark: dark, width: 1520, address: long, split: true)
      try shot("narrow", dark: dark, width: 760, address: long)
      let words = InMemoryEngine.findPageURL(occurrences: 5, link: try XCTUnwrap(URL(string: "https://atlas.example/")))
      try shot("find-zoom", dark: dark, width: 1280, address: words.absoluteString, finding: true)
      try shot("find-zoom-pane", dark: dark, width: 1520, address: words.absoluteString, split: true, finding: true)
      try shot("find-zoom-narrow", dark: dark, width: 760, address: words.absoluteString, finding: true)
    }
  }

  private func shot(_ state: String, dark: Bool, width: CGFloat, address: String, split: Bool = false,
                    finding: Bool = false) throws {
    var model = SidebarModel.Sidebar()
    let space = model.addSpace(title: "Personal")
    let page = NSColor(white: dark ? 0.16 : 0.97, alpha: 1).cgColor
    var source = try model.addTab(url: try XCTUnwrap(URL(string: "https://mail.example.com/inbox")), title: "Inbox",
                                  in: .pinned(space))
    if split {
      let id = try model.addSplit(orientation: .horizontal, widthFactors: [0.5, 0.5], in: .today(space))
      let panes = try ["Inbox", "Calendar"].map {
        try model.addTab(url: try XCTUnwrap(URL(string: "https://\($0.lowercased()).example/")), title: $0,
                         in: .split(id))
      }
      source = panes[0]
    }
    let engine = InMemoryEngine()
    let setting = ToolbarSetting.ephemeral()
    setting.isVisible = true
    setting.showsFullURL = true
    let controller = ShellWindowController(engine: engine, sidebar: ModelSidebarSource(sidebar: model, now: { .now }),
                                           toolbarSetting: setting)
    defer { controller.close() }
    let window = try XCTUnwrap(controller.window)
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    controller.themeContextObserver?.notify()
    controller.sidebar.setTheme(space, to: SpaceThemeInfo(baseColors: [.srgb(hex: dark ? 0x1D1838 : 0xF6C6D3)],
                                                          isDark: dark))
    window.setFrame(NSRect(x: 60, y: 60, width: width, height: 760), display: false)
    controller.peek.reduceMotion = { true }
    controller.peek.animator.drivesDisplayLink = false
    controller.peek.announce = { _, _ in }
    controller.activate(node: source)
    controller.showWindow(nil)
    controller.peek.open(try XCTUnwrap(URL(string: "https://atlas.example/")),
                         from: try XCTUnwrap(controller.engineTab(of: source)))
    let tab = try XCTUnwrap(controller.peek.session).tab
    engine.navigate(tab, to: try XCTUnwrap(URL(string: address)))
    controller.peek.animator.settleNow()
    for tab in Array(controller.tabsByNode.values) + [tab] {
      let view = engine.contentView(for: tab)
      view?.wantsLayer = true
      view?.layer?.backgroundColor = page
    }
    if finding {
      controller.findBar.open()
      controller.findBar.setText("needle")
      controller.findBar.step(forward: true)
      engine.zoomIn(tab)
    }
    let view = try XCTUnwrap(window.contentView)
    view.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: rep)
    let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    try data.write(to: try XCTUnwrap(folder)
      .appendingPathComponent("peek-toolbar-\(state)-\(dark ? "dark" : "light").png"))
  }
}
