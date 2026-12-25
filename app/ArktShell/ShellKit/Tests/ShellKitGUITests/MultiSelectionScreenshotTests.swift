import AppKit
import CoreBridge
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// 2x shots of the whole window with a multi-selection (#625) and with the pointer over the sidebar (#689), in light
/// and dark, on two Space themes. Skipped unless `ARKT_SIDEBAR_STATES_SHOTS_DIR` names a folder; writes
/// `<multi-selection|hover>-<theme>-<light|dark>.png` there. Synthetic pages, no engine and no network.
@MainActor
final class MultiSelectionScreenshotTests: XCTestCase {
  private var folder: URL!

  override func setUp() async throws {
    guard let path = ProcessInfo.processInfo.environment["ARKT_SIDEBAR_STATES_SHOTS_DIR"], !path.isEmpty else {
      throw XCTSkip("set ARKT_SIDEBAR_STATES_SHOTS_DIR to write the sidebar state screenshots")
    }
    folder = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  func testShots() throws {
    let families = [("default", SpaceThemeCatalog.defaultFamily), ("other", SpaceThemeCatalog.families[1])]
    for (name, family) in families {
      for flavor in [ThemeFlavor.light, .dark] { try shot(name, family.theme(flavor), flavor) }
    }
  }

  private func shot(_ name: String, _ theme: SpaceThemeInfo, _ flavor: ThemeFlavor) throws {
    var sidebar = SidebarModel.Sidebar()
    let space = sidebar.addSpace(title: "Work")
    func add(_ title: String, _ location: SidebarModel.Location) throws -> UUID {
      try sidebar.addTab(url: URL(string: "https://example.com/\(title.count)")!, title: title, in: location)
    }
    for title in ["Mail", "Calendar", "Maps"] { _ = try add(title, .favorites(profile: "default")) }
    _ = try add("Release tracker", .pinned(space))
    let recipes = try sidebar.addFolder(title: "Recipes", in: .pinned(space))
    let child = try add("Weekend bread", .folder(recipes))
    _ = try add("Soups for winter", .folder(recipes))
    let current = try add("Field guide: North ridge", .today(space))
    let selected = [try add("Glossary of terms", .today(space)), try add("Train times", .today(space))]
    _ = try add("Gallery opening hours", .today(space))
    let source = ModelSidebarSource(sidebar: sidebar, now: { .now })
    source.setTheme(space, to: theme)
    let controller = ShellWindowController(engine: InMemoryEngine(), sidebar: source)
    defer { controller.close() }
    let window = try XCTUnwrap(controller.window)
    window.appearance = NSAppearance(named: flavor == .dark ? .darkAqua : .aqua)
    window.setContentSize(NSSize(width: 1000, height: 640))
    controller.showWindow(nil)
    controller.activate(node: current)
    controller.sidebarController.setAllFolders(open: true)
    controller.rootView.layoutSubtreeIfNeeded()
    let outline = try XCTUnwrap(controller.sidebarController.currentPage?.outlineController)
    outline.folderMotion.settleNow()
    func save(_ shot: String) throws {
      window.displayIfNeeded()
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.6))
      try render(controller.rootView).write(
        to: folder.appendingPathComponent("\(shot)-\(name)-\(flavor == .dark ? "dark" : "light").png"))
    }
    let container = controller.sidebarController.view
    container.setPointerInside(true)
    try save("hover")
    container.setPointerInside(false)
    for node in [child] + selected {
      outline.handleClick(row: outline.row(for: node), modifiers: .command)
    }
    XCTAssertEqual(Set(outline.selectedNodes), Set([current, child] + selected))
    try save("multi-selection")
  }

  /// `content`'s layer tree drawn by Core Animation at 2x.
  private func render(_ content: NSView) throws -> Data {
    let scale: CGFloat = 2, size = content.bounds.size
    let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale),
                                             pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
                                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
    context.cgContext.translateBy(x: 0, y: size.height * scale)  // the root view is flipped
    context.cgContext.scaleBy(x: scale, y: -scale)
    try XCTUnwrap(content.layer).render(in: context.cgContext)
    return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
  }
}
