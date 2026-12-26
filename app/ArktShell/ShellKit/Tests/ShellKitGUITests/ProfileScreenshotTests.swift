import AppKit
import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// Light and dark 2x shots of a window whose Space has another profile (#101): the profile that does not open, and the
/// questions before a move. Skipped unless `ARKT_PROFILE_SHOTS_DIR` names a folder; writes `<state>-<light|dark>.png`
/// there. Invented pages, no engine and no network.
@MainActor
final class ProfileScreenshotTests: XCTestCase {
  private var folder: URL!
  private var controller: ShellWindowController?

  override func setUp() async throws {
    guard let path = ProcessInfo.processInfo.environment["ARKT_PROFILE_SHOTS_DIR"], !path.isEmpty else {
      throw XCTSkip("set ARKT_PROFILE_SHOTS_DIR to write the profile screenshots")
    }
    folder = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  override func tearDown() async throws {
    controller?.close()
    controller = nil
  }

  func testShots() throws {
    let long = "A profile with a very long name that has to wrap"
    for flavor in [ThemeFlavor.light, .dark] {
      try window("not-open", flavor, NSSize(width: 960, height: 600), profile: "Work")
      try window("not-open-small", flavor, NSSize(width: 640, height: 420), profile: long)
      try question("move", flavor, tabs: 1, isOpen: true)
      try question("move-many", flavor, tabs: 12, isOpen: true)
      try question("move-not-open", flavor, tabs: 1, isOpen: false)
      try question("move-long", flavor, tabs: 12, isOpen: true, destination: "Reading list for the whole year",
                   profile: long)
    }
  }

  private func window(_ name: String, _ flavor: ThemeFlavor, _ size: NSSize, profile: String) throws {
    var sidebar = SidebarModel.Sidebar()
    let id = try sidebar.addProfile(name: profile)
    let space = sidebar.addSpace(title: "Office", profile: id)
    let row = try sidebar.addTab(url: URL(string: "https://example.com/tracker")!, title: "Release tracker",
                                 in: .today(space))
    let engine = InMemoryEngine()
    engine.failingProfiles = [EngineProfileID(id)]
    let source = ModelSidebarSource(sidebar: sidebar, now: { .now })
    source.setTheme(space, to: SpaceThemeCatalog.defaultFamily.theme(flavor))
    let controller = ShellWindowController(engine: engine, sidebar: source)
    self.controller?.close()
    self.controller = controller
    let window = try XCTUnwrap(controller.window)
    window.appearance = NSAppearance(named: flavor == .dark ? .darkAqua : .aqua)
    window.setContentSize(size)
    controller.showWindow(nil)
    controller.activate(node: row)
    waitUntil("the notice shows") { controller.profileWait?.hasFailed == true }
    try write(controller.rootView, name, flavor)
  }

  private func question(_ name: String, _ flavor: ThemeFlavor, tabs: Int, isOpen: Bool,
                        destination: String = "Personal", profile: String = "Default") throws {
    let sheet = DialogSheet(content: ProfileMoveQuestion(tabs: tabs, destination: destination, profile: profile,
                                                         hasOpenPage: isOpen).content)
    let window = try XCTUnwrap(sheet.window)
    window.appearance = NSAppearance(named: flavor == .dark ? .darkAqua : .aqua)
    window.orderFront(nil)
    defer { window.close() }
    try write(try XCTUnwrap(window.contentView), name, flavor)
  }

  private func write(_ content: NSView, _ name: String, _ flavor: ThemeFlavor) throws {
    content.layoutSubtreeIfNeeded()
    content.window?.displayIfNeeded()
    let scale: CGFloat = 2, size = content.bounds.size
    let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale),
                                             pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
                                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    rep.size = size
    content.cacheDisplay(in: content.bounds, to: rep)
    try XCTUnwrap(rep.representation(using: .png, properties: [:]))
      .write(to: folder.appendingPathComponent("\(name)-\(flavor == .dark ? "dark" : "light").png"))
  }
}
