import AppKit
import CoreBridge
import EngineAPITestSupport
import Motion
import SidebarModel
import XCTest
@testable import ShellUI

/// Light and dark 2x shots of the shell window with the page loading line (#649), on the frame of the loop the design's
/// screens show. Skipped unless `ARKT_LOADING_SHOTS_DIR` names a folder; writes `loading-<state>-<light|dark>.png`
/// there. Synthetic pages, no engine and no network. The Peek and the Little Arkt window too (#1173).
@MainActor
final class PageLoadingScreenshotTests: XCTestCase {
  private var folder: URL!
  private var controller: ShellWindowController?
  private var set: ShellWindowSet?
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
    for little in set?.littleArkts ?? [] { little.window.close() }
    set?.closeAllForTesting()
    set = nil
  }

  func testShots() throws {
    for flavor in [ThemeFlavor.light, .dark] {
      try shot("card", flavor, NSSize(width: 1000, height: 640))
      try shot("small", flavor, NSSize(width: 720, height: 520))
      try shot("reduce-motion", flavor, NSSize(width: 1000, height: 640), reduceMotion: true)
      try shot("split", flavor, NSSize(width: 1000, height: 640), splits: true)
    }
  }

  func testPeekShots() throws {
    for flavor in [ThemeFlavor.light, .dark] {
      try shot("peek", flavor, NSSize(width: 1000, height: 640), peek: true)
      try shot("peek-reduce-motion", flavor, NSSize(width: 1000, height: 640), reduceMotion: true, peek: true)
      try shot("peek-small", flavor, NSSize(width: 720, height: 520), reduceMotion: true, peek: true)
    }
  }

  func testLittleArktShots() throws {
    for flavor in [ThemeFlavor.light, .dark] {
      try littleShot("little-arkt", flavor)
      try littleShot("little-arkt-reduce-motion", flavor, reduceMotion: true)
    }
  }

  private func littleShot(_ name: String, _ flavor: ThemeFlavor, reduceMotion: Bool = false) throws {
    var sidebar = SidebarModel.Sidebar()
    _ = sidebar.addSpace(title: "Personal")
    let engine = InMemoryEngine()
    let set = ShellWindowSet(engine: engine, sidebar: ModelSidebarSource(sidebar: sidebar, now: { .now }),
                             hostLookup: { [engine] in engine.host(of: $0) })
    self.set?.closeAllForTesting()
    self.set = set
    set.littleArktConfigure = { [unowned self] little in
      little.drivesDisplayLink = false
      little.window.appearance = NSAppearance(named: flavor == .dark ? .darkAqua : .aqua)
      drive(little.pageLoading, reduceMotion: reduceMotion)
    }
    _ = set.openWindow(opensFirstTab: false)
    let little = set.openLittleArkt(url: try XCTUnwrap(URL(string: "https://atlas.example/three-days")))
    little.finishMotion()
    let page = try XCTUnwrap(engine.contentView(for: try XCTUnwrap(little.shownTab)))
    little.rootView.layoutSubtreeIfNeeded()
    paint(page, flavor)
    let image = try showLine(on: little.card, reduceMotion: reduceMotion) {
      try render(try XCTUnwrap(little.window.contentView?.superview), margin: 24,
                 desk: CGColor(gray: flavor == .dark ? 0.3 : 0.78, alpha: 1))
    }
    try write(image, name, flavor)
    little.window.close()
  }

  private func drive(_ presenter: PageLoadingPresenter, reduceMotion: Bool) {
    time = 0
    timers = []
    presenter.now = { [unowned self] in time }
    presenter.schedule = { [unowned self] _, fire in timers.append(fire); return {} }
    presenter.reduceMotion = { reduceMotion }
    presenter.announce = { _ in }
  }

  private func paint(_ page: NSView, _ flavor: ThemeFlavor) {
    page.wantsLayer = true
    page.layer?.backgroundColor = CGColor(gray: flavor == .dark ? 0.12 : 1, alpha: 1)
    addPlaceholderText(to: page, flavor)
  }

  /// Lets the load outlast the delay, holds the line on the design's frame, and draws.
  private func showLine(on card: any LoadingEdgeHost, reduceMotion: Bool, draw: () throws -> Data) throws -> Data {
    time = 1
    for fire in timers { fire() }
    card.window?.contentView?.layoutSubtreeIfNeeded()
    card.window?.displayIfNeeded()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.6))
    let edge = try XCTUnwrap(card.loadingEdge)
    XCTAssertTrue(edge.isShown)
    if !reduceMotion { hold(edge) }
    return try draw()
  }

  /// A rendered tree has the layers' own values, no animation.
  private func hold(_ edge: LoadingEdgeView) {
    let progress = MotionCurve(0.45, 0, 0.55, 1).value(at: 0.62 / LoadingEdgeView.sweepDuration)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    edge.line.setAffineTransform(CGAffineTransform(translationX: edge.line.bounds.width * (4 * progress - 1), y: 0))
    CATransaction.commit()
  }

  private func write(_ image: Data, _ name: String, _ flavor: ThemeFlavor) throws {
    try image.write(to: folder.appendingPathComponent("loading-\(name)-\(flavor == .dark ? "dark" : "light").png"))
  }

  private func shot(_ name: String, _ flavor: ThemeFlavor, _ size: NSSize, reduceMotion: Bool = false,
                    splits: Bool = false, peek: Bool = false) throws {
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
    drive(controller.pageLoading, reduceMotion: reduceMotion)
    controller.showWindow(nil)
    controller.activate(node: splits ? notes : guide)
    if splits { engine.finishLoad(try XCTUnwrap(controller.engineTab(of: notes)), title: "Glossary of terms") }
    if peek {
      let source = try XCTUnwrap(controller.currentTab)
      engine.finishLoad(source, title: "Field guide: North ridge")
      controller.peek.animator.drivesDisplayLink = false
      controller.peek.announce = { _, _ in }
      controller.peek.open(try XCTUnwrap(URL(string: "https://atlas.example/three-days")), from: source)
      controller.peek.animator.settleNow()
      controller.rootView.layoutSubtreeIfNeeded()
      for tab in [source, try XCTUnwrap(controller.peek.session).tab] {
        paint(try XCTUnwrap(engine.contentView(for: tab)), flavor)
      }
      let card = try XCTUnwrap(controller.peek.overlay).card
      return try write(showLine(on: card, reduceMotion: reduceMotion) { try render(controller.rootView) }, name, flavor)
    }
    time = 1
    for fire in timers { fire() }
    controller.rootView.layoutSubtreeIfNeeded()
    for node in splits ? [guide, notes] : [guide] {
      let page = try XCTUnwrap(engine.contentView(for: try XCTUnwrap(controller.engineTab(of: node))))
      paint(page, flavor)
    }
    controller.rootView.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.6))

    let card = splits ? controller.rootView.split.paneCards[0] : controller.rootView.card
    let edge = try XCTUnwrap(card.loadingEdge)
    XCTAssertTrue(edge.isShown)
    if splits { XCTAssertNotEqual(controller.rootView.split.paneCards[1].loadingEdge?.isShown, true) }
    if !reduceMotion { hold(edge) }
    try write(render(controller.rootView), name, flavor)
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

  /// `content`'s layer tree drawn by Core Animation at 2x, on a plain `desk` that shows `margin` points around it.
  private func render(_ content: NSView, margin: CGFloat = 0, desk: CGColor? = nil) throws -> Data {
    let scale: CGFloat = 2
    let size = CGSize(width: content.bounds.width + 2 * margin, height: content.bounds.height + 2 * margin)
    let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale),
                                             pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
                                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
    if let desk {
      context.cgContext.setFillColor(desk)
      context.cgContext.fill(CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale))
    }
    if content.isFlipped {
      context.cgContext.translateBy(x: 0, y: size.height * scale)
      context.cgContext.scaleBy(x: scale, y: -scale)
    } else {
      context.cgContext.scaleBy(x: scale, y: scale)
    }
    context.cgContext.translateBy(x: margin, y: margin)
    try XCTUnwrap(content.layer).render(in: context.cgContext)
    return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
  }
}
