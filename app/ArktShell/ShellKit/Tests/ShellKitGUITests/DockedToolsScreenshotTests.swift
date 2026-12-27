import AppKit
@testable import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// Whole windows with docked Developer Tools (#996) in light and dark. The page and the tools are stand-ins: the engine
/// draws the real ones. Skipped unless `ARKT_DOCKED_TOOLS_SHOTS_DIR` names a folder; writes `<state>-<light|dark>.png`
/// there. Synthetic data only.
@MainActor
final class DockedToolsScreenshotTests: XCTestCase {
  private var folder: URL?

  override func setUp() async throws {
    guard let path = ProcessInfo.processInfo.environment["ARKT_DOCKED_TOOLS_SHOTS_DIR"], !path.isEmpty else {
      throw XCTSkip("set ARKT_DOCKED_TOOLS_SHOTS_DIR to write the screenshots")
    }
    let folder = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    self.folder = folder
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  /// A flat area with a caption, in place of a page or of the tools. The page covers most of the tools' area, so their
  /// caption stands in three corners: one is in sight at every side.
  private final class StandIn: NSView {
    private let caption: String
    private let color: NSColor
    private let inCorners: Bool

    init(_ caption: String, color: NSColor, inCorners: Bool = false, over view: NSView) {
      self.caption = caption
      self.color = color
      self.inCorners = inCorners
      super.init(frame: view.bounds)
      autoresizingMask = [.width, .height]
      view.addSubview(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
      color.setFill()
      bounds.fill()
      let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13),
                                                       .foregroundColor: NSColor.secondaryLabelColor]
      caption.draw(at: NSPoint(x: 16, y: 16), withAttributes: attributes)
      guard inCorners else { return }
      let size = caption.size(withAttributes: attributes)
      caption.draw(at: NSPoint(x: bounds.maxX - size.width - 16, y: 16), withAttributes: attributes)
      caption.draw(at: NSPoint(x: 16, y: bounds.maxY - size.height - 16), withAttributes: attributes)
    }
  }

  private func save(_ window: NSWindow, _ name: String, dark: Bool) throws {
    window.contentView?.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.8))
    let file = try XCTUnwrap(folder).appendingPathComponent("\(name)-\(dark ? "dark" : "light").png")
    let capture = Process()
    capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    capture.arguments = ["-x", "-o", "-l", String(window.windowNumber), file.path]
    try capture.run()
    capture.waitUntilExit()
    XCTAssertEqual(capture.terminationStatus, 0)
  }

  /// Clearly not the page's color, in light and dark.
  private static let toolsColor = NSColor(name: nil) { appearance in
    let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    return isDark ? NSColor(srgbRed: 0.17, green: 0.23, blue: 0.33, alpha: 1)
      : NSColor(srgbRed: 0.84, green: 0.89, blue: 0.97, alpha: 1)
  }

  func testShots() throws {
    for dark in [false, true] {
      let world = try EngineWorld.make()
      let harness = EngineHarnessWindow(world.sidebar)
      let (controller, engine) = (harness.controller, harness.engine)
      let window = try XCTUnwrap(controller.window)
      window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      controller.showWindow(nil)
      window.setFrame(NSRect(x: 40, y: 40, width: 1240, height: 780), display: true)
      controller.toolbarSetting.isVisible = true

      func fill(_ tab: TabID) throws {
        _ = StandIn("Page", color: .textBackgroundColor, over: try XCTUnwrap(engine.contentView(for: tab)))
      }
      func dock(_ tab: TabID, _ side: DockedToolsSide, _ length: CGFloat) throws {
        let isNew = engine.inMemoryTools(of: tab) == nil
        engine.dockTools(of: tab, side, length: length)
        if isNew, let view = engine.inMemoryTools(of: tab)?.view {
          _ = StandIn("Developer Tools", color: Self.toolsColor, inCorners: true, over: view)
        }
      }

      controller.activate(node: world.today[0])
      let tab = try XCTUnwrap(controller.currentTab)
      try fill(tab)
      try dock(tab, .right, 380)
      try save(window, "right", dark: dark)
      try dock(tab, .left, 380)
      try save(window, "left", dark: dark)
      try dock(tab, .bottom, 240)
      try save(window, "bottom", dark: dark)
      try dock(tab, .right, 380)
      window.setContentSize(NSSize(width: 640, height: 420))
      try save(window, "smallest-window", dark: dark)
      window.setContentSize(NSSize(width: 1240, height: 780))

      controller.activate(node: world.panes[0])
      for node in world.panes { try fill(try XCTUnwrap(controller.engineTab(of: node))) }
      try dock(try XCTUnwrap(controller.engineTab(of: world.panes[1])), .bottom, 240)
      try save(window, "split", dark: dark)
      // A page's part under 240 with the Toolbar hidden: the X stands on the page, not over the tools.
      controller.toolbarSetting.isVisible = false
      try dock(try XCTUnwrap(controller.engineTab(of: world.panes[1])), .right, 340)
      let card = controller.rootView.split.paneCards[1]
      card.mouseEntered(with: try XCTUnwrap(NSEvent.enterExitEvent(
        with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
        context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)))
      try save(window, "split-narrow-page", dark: dark)
      controller.close()
    }
  }
}
