import AppKit
@testable import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// What the shell draws at the top of a page (#1193): the find bar, the zoom pill and a split pane's close button start
/// below the infobar strip of the page they belong to, whenever the strip changes; and the text of both pills sits on
/// the middle of the pill.
@MainActor
final class PageTopControlsTests: XCTestCase {
  private var controllers: [ShellWindowController] = []

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  override func tearDown() async throws {
    for controller in controllers {
      controller.zoomPill.close()
      controller.close()
    }
    controllers = []
  }

  // MARK: Fixtures

  @MainActor
  private struct Rig {
    let controller: ShellWindowController
    let engine: InMemoryEngine
    let nodes: [NodeID]
    var card: ContentCardView { controller.rootView.card }
    func pane(_ index: Int) -> ContentCardView { controller.rootView.split.paneCards[index] }
    func tab(_ index: Int) throws -> TabID { try XCTUnwrap(controller.engineTab(of: nodes[index])) }
    func layOut() { controller.window?.contentView?.layoutSubtreeIfNeeded() }
  }

  /// A window over two pages, on two rows or as the panes of a split, with the first one active.
  private func makeRig(split: Bool = false, dark: Bool = false) throws -> Rig {
    var sidebar = SidebarModel.Sidebar()
    let space = sidebar.addSpace(title: "Work")
    let parent: Location = split
      ? .split(try sidebar.addSplit(orientation: .horizontal, widthFactors: [0.5, 0.5], in: .today(space)))
      : .today(space)
    let nodes = try ["a", "b"].map {
      try sidebar.addTab(url: URL(string: "https://example.com/\($0)")!, title: $0, in: parent)
    }
    let engine = InMemoryEngine()
    let controller = ShellWindowController(engine: engine, sidebar: ModelSidebarSource(sidebar: sidebar, now: { .now }))
    controllers.append(controller)
    controller.window?.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    controller.window?.setFrame(NSRect(x: 100, y: 100, width: 1200, height: 700), display: false)
    controller.showWindow(nil)
    controller.infobarStrips.reduceMotion = { true }
    controller.zoomPill.sleep = { _ in try await Task.sleep(for: .seconds(3600)) }       // closed in tearDown
    controller.rootView.card.zoomPillView?.pointerInWindow = { _ in nil }
    controller.rootView.card.zoomPillView?.postAnnouncement = { _ in }
    controller.activate(node: nodes[0])
    let rig = Rig(controller: controller, engine: engine, nodes: nodes)
    rig.layOut()
    return rig
  }

  private func openFind(_ rig: Rig) {
    XCTAssertTrue(rig.controller.engineHost.perform(.find, disposition: .currentTab))
  }

  /// How far the top of `view` is below the top of its card, after the window's next layout.
  private func top(of view: NSView?, in rig: Rig, file: StaticString = #filePath,
                   line: UInt = #line) throws -> CGFloat {
    rig.layOut()
    let view = try XCTUnwrap(view, file: file, line: line)
    let card = try XCTUnwrap(view.superview as? ContentCardView, file: file, line: line)
    XCTAssertFalse(view.isHidden, file: file, line: line)
    return card.bounds.maxY - view.frame.maxY
  }

  private func screenFrame(of view: NSView) throws -> CGRect {
    try XCTUnwrap(view.window).convertToScreen(view.convert(view.bounds, to: nil))
  }

  // MARK: Below the strip

  func testTheFindBarFollowsTheStripWhileItIsOpen() throws {
    let rig = try makeRig()
    let tab = try rig.tab(0)
    openFind(rig)
    XCTAssertEqual(try top(of: rig.card.findBarView, in: rig), 12)

    let first = try XCTUnwrap(rig.engine.raiseInfobar(in: tab, message: "One"))
    XCTAssertEqual(try top(of: rig.card.findBarView, in: rig), 52)
    let strip = try XCTUnwrap(rig.controller.infobarStrips.strip(for: tab)).panel.frame
    let bar = try screenFrame(of: XCTUnwrap(rig.card.findBarView))
    XCTAssertEqual(strip.minY - bar.maxY, 12, "12 pt below the strip on screen")

    let second = try XCTUnwrap(rig.engine.raiseInfobar(in: tab, message: "Two"))
    XCTAssertEqual(try top(of: rig.card.findBarView, in: rig), 92)
    rig.engine.act(on: first, action: .ok)
    XCTAssertEqual(try top(of: rig.card.findBarView, in: rig), 52)
    rig.engine.act(on: second, action: .ok)
    XCTAssertEqual(try top(of: rig.card.findBarView, in: rig), 12)
  }

  func testTheFindBarSitsBelowTheToolbarAndTheStrip() throws {
    let rig = try makeRig()
    rig.card.showsToolbar = true
    rig.engine.raiseInfobar(in: try rig.tab(0), message: "One")
    openFind(rig)
    XCTAssertEqual(try top(of: rig.card.findBarView, in: rig), ContentToolbarView.height + 52)
  }

  func testTheZoomPillSitsBelowTheStripAloneAndUnderTheFindBar() throws {
    let rig = try makeRig()
    let tab = try rig.tab(0)
    rig.engine.zoomIn(tab)
    XCTAssertEqual(try top(of: rig.card.zoomPillView, in: rig), 12)
    rig.engine.raiseInfobar(in: tab, message: "One")
    XCTAssertEqual(try top(of: rig.card.zoomPillView, in: rig), 52)
    openFind(rig)
    XCTAssertEqual(try top(of: rig.card.zoomPillView, in: rig), 52 + 36 + 8)
  }

  func testAnotherTabWithoutAnInfobarHasTheBarInTheCornerAgain() throws {
    let rig = try makeRig()
    rig.engine.raiseInfobar(in: try rig.tab(0), message: "One")
    openFind(rig)
    XCTAssertEqual(try top(of: rig.card.findBarView, in: rig), 52)
    rig.controller.activate(node: rig.nodes[1])
    openFind(rig)
    XCTAssertEqual(try top(of: rig.card.findBarView, in: rig), 12)
    rig.controller.activate(node: rig.nodes[0])
    XCTAssertEqual(try top(of: rig.card.findBarView, in: rig), 52)
  }

  func testHTMLFullscreenTakesTheStripAndItsRoomAway() throws {
    let rig = try makeRig()
    let tab = try rig.tab(0)
    rig.engine.raiseInfobar(in: tab, message: "One")
    openFind(rig)
    rig.engine.setTabFullscreen(tab, true)
    XCTAssertEqual(try top(of: rig.card.findBarView, in: rig), 12)
    rig.engine.setTabFullscreen(tab, false)
    XCTAssertEqual(try top(of: rig.card.findBarView, in: rig), 52)
  }

  /// Only the pane whose page has the infobar makes room: the bar there moves, and so does its close button, which the
  /// strip would cover.
  func testInASplitOnlyThePaneWithTheInfobarMakesRoom() throws {
    let rig = try makeRig(split: true)
    openFind(rig)
    rig.engine.raiseInfobar(in: try rig.tab(1), message: "For B")
    XCTAssertEqual(try top(of: rig.pane(0).findBarView, in: rig), 12, "the strip is on the other pane")
    XCTAssertEqual(try top(of: rig.pane(0).closeButton, in: rig), SplitPaneCloseButton.inset)
    XCTAssertEqual(try top(of: rig.pane(1).closeButton, in: rig), 40 + SplitPaneCloseButton.inset)

    rig.controller.activate(node: rig.nodes[1])
    XCTAssertEqual(try top(of: rig.pane(1).findBarView, in: rig), 52, "the bar came to the pane with the strip")
    rig.controller.activate(node: rig.nodes[0])
    XCTAssertEqual(try top(of: rig.pane(0).findBarView, in: rig), 12)
  }

  /// With the Toolbar on, the pane's close button is in the Toolbar, above the strip.
  func testAPanesCloseButtonInTheToolbarStays() throws {
    let rig = try makeRig(split: true)
    rig.pane(0).showsToolbar = true
    let before = try top(of: rig.pane(0).closeButton, in: rig)
    rig.engine.raiseInfobar(in: try rig.tab(0), message: "For A")
    XCTAssertEqual(try top(of: rig.pane(0).closeButton, in: rig), before)
  }

  /// The page with the infobar closes: no card on screen keeps its room.
  func testNoCardKeepsTheRoomOfAClosedPage() throws {
    let rig = try makeRig(split: true)
    rig.engine.raiseInfobar(in: try rig.tab(0), message: "For A")
    XCTAssertEqual(try top(of: rig.pane(0).closeButton, in: rig), 48)
    rig.engine.closeTab(try rig.tab(0))
    rig.layOut()
    let shown = rig.controller.rootView.showsSplit ? rig.controller.rootView.split.paneCards : [rig.card]
    for card in shown { XCTAssertEqual(card.infobarHeight, 0) }
  }

  /// A private page has no sidebar row, so it is not one of the window's shown nodes.
  func testAPrivateWindowsPageMakesRoomToo() throws {
    let engine = InMemoryEngine()
    let source = ModelSidebarSource(sidebar: SidebarModel.Sidebar(), now: { .now })
    let set = ShellWindowSet(engine: engine, sidebar: source, hostLookup: { [engine] in engine.host(of: $0) })
    engine.windowHostProvider = { [weak set] request in
      guard let set else { preconditionFailure("the set outlives the test") }
      return set.host(for: request)
    }
    let controller = set.openWindow(opensFirstTab: false)
    controllers.append(controller)
    controller.makeIncognito()
    controller.openPrivately(URL(string: "https://example.com/private")!, inNewPage: true)
    let rig = Rig(controller: controller, engine: engine, nodes: [])
    let tab = try XCTUnwrap(controller.currentTab)
    openFind(rig)
    engine.raiseInfobar(in: tab, message: "One")
    XCTAssertEqual(try top(of: rig.card.findBarView, in: rig), 52)
    withExtendedLifetime(set) {}
  }

  /// The strip has the card's rounded top corners only at the card's top; below the Toolbar the card's edges are
  /// straight, also when the Toolbar goes on or off under a strip that is up.
  func testTheStripsCornersFollowTheToolbar() throws {
    let rig = try makeRig()
    let tab = try rig.tab(0)
    rig.engine.raiseInfobar(in: tab, message: "One")
    rig.layOut()
    let strip = try XCTUnwrap(rig.controller.infobarStrips.strip(for: tab))
    let radius = try XCTUnwrap(rig.card.clipView.layer).cornerRadius
    XCTAssertGreaterThan(radius, 0)
    XCTAssertEqual(strip.stack.layer?.cornerRadius, radius, "Toolbar off")
    for (visible, expected) in [(true, 0), (false, radius)] {
      rig.card.showsToolbar = visible
      rig.layOut()
      XCTAssertTrue(rig.controller.infobarStrips.strip(for: tab) === strip, "the same strip")
      XCTAssertEqual(strip.stack.layer?.cornerRadius, expected, "Toolbar \(visible)")
    }
    rig.card.showsToolbar = true
    rig.layOut()
    rig.controller.activate(node: rig.nodes[1])
    rig.controller.activate(node: rig.nodes[0])
    rig.layOut()
    let fresh = try XCTUnwrap(rig.controller.infobarStrips.strip(for: tab))
    XCTAssertFalse(fresh === strip)
    XCTAssertEqual(fresh.stack.layer?.cornerRadius, 0, "a strip made with the Toolbar on")
  }

  // MARK: Text on the middle of the pill

  /// A window on a display of a given scale, whatever the display of the machine that runs the test.
  private final class ScaledWindow: NSWindow {
    var scale: CGFloat = 2
    override var backingScaleFactor: CGFloat { scale }
  }

  /// `view` at `size` in a window on a display of `scale`, laid out.
  private func host(_ view: NSView, size: CGSize, scale: CGFloat) -> NSWindow {
    let window = ScaledWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.scale = scale
    window.contentView = NSView(frame: CGRect(origin: .zero, size: size))
    window.contentView?.addSubview(view)
    view.frame = CGRect(origin: .zero, size: size)
    view.isHidden = false
    view.needsLayout = true
    view.layoutSubtreeIfNeeded()
    return window
  }

  /// The bottom and top of the ink in the first `width` points of `control`, in points above the bottom of the pill, as
  /// a display of the control's window draws it: on that display's whole pixels. For text with flat ends (H, 1): round
  /// ones end in a faint row, and whether that counts depends on how the system smooths it.
  private func ink(of control: NSView, first width: CGFloat? = nil) throws -> (bottom: CGFloat, top: CGFloat) {
    let scale = try XCTUnwrap(control.window).backingScaleFactor
    let size = control.bounds.size
    let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale),
                                             pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
                                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    rep.size = size
    control.cacheDisplay(in: control.bounds, to: rep)
    let columns = min(rep.pixelsWide, width.map { Int($0 * scale) } ?? rep.pixelsWide)
    let rows = (0..<rep.pixelsHigh).filter { y in
      (0..<columns).contains { x in (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 }
    }
    let first = try XCTUnwrap(rows.first, "no ink"), last = try XCTUnwrap(rows.last)     // counted from the top
    let top = control.frame.minY + size.height
    return (top - CGFloat(last + 1) / scale, top - CGFloat(first) / scale)
  }

  /// Digits and capitals: their middle is the middle of the pill, within half a pixel of the display. No position is
  /// nearer for a glyph an odd number of pixels high in a pill an even number high, as the count at 1x.
  private func expectCentred(_ control: NSView, first width: CGFloat? = nil, _ what: String,
                             file: StaticString = #filePath, line: UInt = #line) throws {
    let ink = try self.ink(of: control, first: width)
    let halfPixel = try 0.5 / XCTUnwrap(control.window).backingScaleFactor
    XCTAssertEqual((ink.bottom + ink.top) / 2, 18, accuracy: halfPixel, what, file: file, line: line)
  }

  func testTheTextOfTheFindBarIsOnTheMiddleOfThePill() throws {
    for scale in [1, 2] as [CGFloat] {
      let presenter = FindBarPresenter(engine: InMemoryEngine())
      let bar = FindBarView(presenter: presenter)
      let size = CGSize(width: FindBarLayout.preferredWidth, height: FindBarLayout.height)
      let window = host(bar, size: size, scale: scale)
      defer { window.close() }
      try expectCentred(bar.field, first: 8, "placeholder at \(scale)x")
      bar.field.stringValue = "H"
      try expectCentred(bar.field, first: 8, "typed text at \(scale)x")
      XCTAssertTrue(window.makeFirstResponder(bar.field))
      try XCTUnwrap(bar.field.currentEditor()).selectedRange = NSRange(location: 1, length: 0)
      try expectCentred(bar.field, first: 8, "text being edited at \(scale)x")
      window.makeFirstResponder(nil)
      bar.countLabel.stringValue = "111"
      bar.refreshLayout()
      try expectCentred(bar.countLabel, "count at \(scale)x")
      XCTAssertEqual(try ink(of: bar.countLabel).bottom, try ink(of: bar.field, first: 8).bottom, accuracy: 0.01,
                     "the count and the query on one baseline at \(scale)x")
    }
  }

  func testTheTextOfTheZoomPillIsOnTheMiddleOfThePill() throws {
    for scale in [1, 2] as [CGFloat] {
      let presenter = ZoomPillPresenter(engine: InMemoryEngine())
      let pill = ZoomPillView(presenter: presenter)
      let size = CGSize(width: ZoomPillLayout.width(resetWidth: pill.resetWidth), height: ZoomPillLayout.height)
      pill.percentLabel.stringValue = "111"
      let window = host(pill, size: size, scale: scale)
      defer { window.close() }
      try expectCentred(pill.percentLabel, "percent at \(scale)x")
    }
  }

  /// A window dragged to a display of another scale: the text is placed for the new one.
  func testTheTextFollowsTheWindowToADisplayOfAnotherScale() throws {
    let bar = FindBarView(presenter: FindBarPresenter(engine: InMemoryEngine()))
    let pill = ZoomPillView(presenter: ZoomPillPresenter(engine: InMemoryEngine()))
    bar.countLabel.stringValue = "111"
    for (view, controls) in [(bar, [bar.field, bar.countLabel]), (pill, [pill.percentLabel])]
      as [(NSView, [NSTextField])] {
      let size = CGSize(width: FindBarLayout.preferredWidth, height: FindBarLayout.height)
      let window = try XCTUnwrap(host(view, size: size, scale: 1) as? ScaledWindow)
      defer { window.close() }
      let atOne = controls.map(\.frame.minY)
      for (scale, moved) in [(2, 0.5), (1, 0)] as [(CGFloat, CGFloat)] {
        window.scale = scale
        view.viewDidChangeBackingProperties()                       // AppKit's call after such a move
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(controls.map(\.frame.minY), atOne.map { $0 + moved }, "at \(scale)x")
      }
    }
  }

  // MARK: Pictures

  /// `ARKT_PILL_SHOTS_DIR` names a folder; writes `pills-<state>-<light|dark>.png` there: the top trailing part of the
  /// window with its infobar strip.
  func testPillShots() throws {
    guard let path = ProcessInfo.processInfo.environment["ARKT_PILL_SHOTS_DIR"], !path.isEmpty else {
      throw XCTSkip("set ARKT_PILL_SHOTS_DIR to write the find bar and zoom pill screenshots")
    }
    let folder = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for dark in [false, true] {
      let suffix = dark ? "dark" : "light"
      for (state, split) in [("page", false), ("split", true)] {
        let rig = try makeRig(split: split, dark: dark)
        rig.controller.activate(node: rig.nodes[1])
        openFind(rig)
        let card = split ? rig.pane(1) : rig.card
        let bar = try XCTUnwrap(card.findBarView)
        bar.field.stringValue = "Harbour"
        bar.countLabel.stringValue = "3 of 12"
        bar.refreshLayout()
        rig.engine.zoomIn(try rig.tab(1))
        try save(rig, to: folder.appendingPathComponent("pills-\(state)-\(suffix).png"))
        rig.engine.raiseInfobar(in: try rig.tab(1), message: "Example wants to open this page again")
        try save(rig, to: folder.appendingPathComponent("pills-\(state)-infobar-\(suffix).png"))
        card.showsToolbar = true
        try save(rig, to: folder.appendingPathComponent("pills-\(state)-toolbar-\(suffix).png"))
      }
    }
  }

  private func save(_ rig: Rig, to file: URL) throws {
    rig.layOut()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
    let window = try XCTUnwrap(rig.controller.window)
    let part = file.deletingPathExtension().appendingPathExtension("part.png")
    let capture = Process()
    capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    capture.arguments = ["-x", "-o", "-l", String(window.windowNumber), part.path]     // with its child windows
    try capture.run()
    capture.waitUntilExit()
    let image = try XCTUnwrap(NSImage(contentsOf: part))
    try FileManager.default.removeItem(at: part)
    let size = NSSize(width: 640, height: 200)
    let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1280, pixelsHigh: 400, bitsPerSample: 8,
                                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    rep.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    image.draw(in: NSRect(x: size.width - window.frame.width, y: size.height - window.frame.height,
                          width: window.frame.width, height: window.frame.height))
    NSGraphicsContext.restoreGraphicsState()
    try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: file)
  }
}
