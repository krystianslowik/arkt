import AppKit
import CoreBridge
import EngineAPITestSupport
import Motion
import SidebarModel
import XCTest
@testable import ShellUI

/// Light and dark 2x shots of the shell window with the page loading line (#649), on the frame of the loop the design's
/// screens show. Skipped unless `ARKT_LOADING_SHOTS_DIR` names a folder; writes `loading-<state>-<light|dark>.png`
/// there. Synthetic pages, no engine and no network.
@MainActor
final class PageLoadingScreenshotTests: XCTestCase {
  private var folder: URL!
  private var controller: ShellWindowController?
  private var time = 0.0
  private var timers: [@MainActor () -> Void] = []

  override func setUp() async throws {
    guard let path = ProcessInfo.processInfo.environment["ARKT_LOADING_SHOTS_DIR"], !path.isEmpty else {
      throw XCTSkip("set ARKT_LOADING_SHOTS_DIR to write the page loading screenshots")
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
    for flavor in [ThemeFlavor.light, .dark] {
      try shot("card", flavor, NSSize(width: 1000, height: 640))
      try shot("small", flavor, NSSize(width: 720, height: 520))
      try shot("reduce-motion", flavor, NSSize(width: 1000, height: 640), reduceMotion: true)
      try shot("split", flavor, NSSize(width: 1000, height: 640), splits: true)
    }
  }

  private func shot(_ name: String, _ flavor: ThemeFlavor, _ size: NSSize, reduceMotion: Bool = false,
                    splits: Bool = false) throws {
    var sidebar = SidebarModel.Sidebar()
    let space = sidebar.addSpace(title: "Work")
    _ = try sidebar.addTab(url: URL(string: "https://example.com/tracker")!, title: "Release tracker",
                           in: .pinned(space))
    let guide = try sidebar.addTab(url: URL(string: "https://fieldguide.example/trails")!,
                                   title: "Field guide: North ridge", in: .today(space))
    let notes = try sidebar.addTab(url: URL(string: "https://example.com/notes")!, title: "Glossary of terms",
                                   in: .today(space))
    if splits { try sidebar.createSplit(of: [guide, notes], orientation: .horizontal) }
    let engine = InMemoryEngine()
    let source = ModelSidebarSource(sidebar: sidebar, now: { .now })
    source.setTheme(space, to: SpaceThemeCatalog.defaultFamily.theme(flavor))
    let controller = ShellWindowController(engine: engine, sidebar: source)
    self.controller?.close()
    self.controller = controller
    let window = try XCTUnwrap(controller.window)
    window.appearance = NSAppearance(named: flavor == .dark ? .darkAqua : .aqua)
    window.setContentSize(size)
    time = 0
    timers = []
    controller.pageLoading.now = { [unowned self] in time }
    controller.pageLoading.schedule = { [unowned self] _, fire in timers.append(fire); return {} }
    controller.pageLoading.reduceMotion = { reduceMotion }
    controller.pageLoading.announce = { _ in }
    controller.showWindow(nil)
    controller.activate(node: splits ? notes : guide)
    if splits { engine.finishLoad(try XCTUnwrap(controller.engineTab(of: notes)), title: "Glossary of terms") }
    time = 1
    for fire in timers { fire() }
    controller.rootView.layoutSubtreeIfNeeded()
    for node in splits ? [guide, notes] : [guide] {
      let page = try XCTUnwrap(engine.contentView(for: try XCTUnwrap(controller.engineTab(of: node))))
      page.wantsLayer = true
      page.layer?.backgroundColor = CGColor(gray: flavor == .dark ? 0.12 : 1, alpha: 1)
      addPlaceholderText(to: page, flavor)
    }
    controller.rootView.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.6))

    let card = splits ? controller.rootView.split.paneCards[0] : controller.rootView.card
    let edge = try XCTUnwrap(card.loadingEdge)
    XCTAssertTrue(edge.isShown)
    if splits { XCTAssertNotEqual(controller.rootView.split.paneCards[1].loadingEdge?.isShown, true) }
    if !reduceMotion {                                     // a rendered tree has the layers' own values, no animation
      let progress = MotionCurve(0.45, 0, 0.55, 1).value(at: 0.62 / LoadingEdgeView.sweepDuration)
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      edge.line.setAffineTransform(CGAffineTransform(translationX: edge.line.bounds.width * (4 * progress - 1), y: 0))
      CATransaction.commit()
    }
    try render(controller.rootView).write(
      to: folder.appendingPathComponent("loading-\(name)-\(flavor == .dark ? "dark" : "light").png"))
  }

  /// Grey bars where a page's text would be.
  private func addPlaceholderText(to page: NSView, _ flavor: ThemeFlavor) {
    for (row, width) in [240.0, 330, 310, 325, 230].enumerated() {
      let bar = CALayer()
      bar.backgroundColor = CGColor(gray: flavor == .dark ? 0.22 : 0.92, alpha: 1)
      bar.cornerRadius = 4
      bar.frame = CGRect(x: 40, y: page.bounds.height - 70 - Double(row) * 26, width: width, height: row == 0 ? 20 : 12)
      page.layer?.addSublayer(bar)
    }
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
