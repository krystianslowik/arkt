import AppKit
import CoreBridge
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// Where a press may drag the window (#114, BH-168): the top of the page itself, and nothing Arkt shows over it. The
/// drag is replaced, so no window moves.
@MainActor
final class PageTopDragWindowTests: XCTestCase {
  private var controller: ShellWindowController?
  private var drags = 0
  private var isOn = true

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  override func tearDown() async throws {
    controller?.close()
    controller = nil
  }

  private func show(_ orientation: SidebarModel.Orientation? = nil) throws -> ShellRootView {
    var sidebar = SidebarModel.Sidebar()
    let space = sidebar.addSpace(title: "Work")
    var place = SidebarModel.Location.today(space)
    if let orientation {
      place = .split(try sidebar.addSplit(orientation: orientation, widthFactors: [0.5, 0.5], in: .today(space)))
    }
    let tabs = try (0..<2).map {
      try sidebar.addTab(url: URL(string: "https://example.com/\($0)")!, title: "T\($0)", in: place)
    }
    let controller = ShellWindowController(engine: InMemoryEngine(), sidebar: ModelSidebarSource(sidebar: sidebar))
    self.controller = controller
    controller.window?.setFrame(NSRect(x: 0, y: 0, width: 1200, height: 800), display: false)
    controller.activate(node: tabs[0])
    controller.dragsWindowFromPages = { [unowned self] in isOn }
    controller.pageTopDrag.cursor = { .arrow }                      // not where the real pointer is
    controller.pageTopDrag.performDrag = { [unowned self] _ in drags += 1 }
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    return controller.rootView
  }

  /// Presses at `point` of the root view, moves 10 points and lets go. True when the window was dragged.
  private func dragged(at point: CGPoint, flags: NSEvent.ModifierFlags = []) throws -> Bool {
    let controller = try XCTUnwrap(controller)
    let window = try XCTUnwrap(controller.window as? ShellWindow)
    let handler = try XCTUnwrap(window.pageMouseHandler)
    let start = controller.rootView.convert(point, to: nil)
    let before = drags
    for (type, dx) in [(NSEvent.EventType.leftMouseDown, 0.0), (.leftMouseDragged, 10), (.leftMouseUp, 10)] {
      _ = handler(try XCTUnwrap(NSEvent.mouseEvent(
        with: type, location: NSPoint(x: start.x + dx, y: start.y), modifierFlags: flags, timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
    }
    return drags > before
  }

  func testTheTopOfThePageDragsTheWindow() throws {
    let card = try show().card.frame
    XCTAssertTrue(try dragged(at: CGPoint(x: card.midX, y: card.minY + 6)))
    XCTAssertFalse(try dragged(at: CGPoint(x: card.midX, y: card.minY + 40)), "further down it is the page's")
    XCTAssertFalse(try dragged(at: CGPoint(x: card.midX, y: card.minY + 6), flags: .command), "Command opts out")
    isOn = false
    XCTAssertFalse(try dragged(at: CGPoint(x: card.midX, y: card.minY + 6)), "switched off in Settings")
  }

  /// With the Toolbar on, the page starts below it.
  func testTheToolbarIsNotThePage() throws {
    let root = try show()
    controller?.toggleToolbar(nil)
    root.layoutSubtreeIfNeeded()
    let card = root.card.frame
    let page = try XCTUnwrap(root.card.contentView)
    let top = root.convert(page.bounds, from: page).minY
    XCTAssertGreaterThan(top, card.minY + 20, "fixture: the Toolbar shows")
    XCTAssertFalse(try dragged(at: CGPoint(x: card.minX + 200, y: card.minY + 6)))
    XCTAssertTrue(try dragged(at: CGPoint(x: card.midX, y: top + 6)))
  }

  func testOnlyPanesAtTheTopOfTheWindowDragIt() throws {
    let root = try show(.vertical)
    let panes = root.split.paneCards.map { root.convert($0.frame, from: root.split) }.sorted { $0.minY < $1.minY }
    XCTAssertEqual(panes.count, 2)
    XCTAssertTrue(try dragged(at: CGPoint(x: panes[0].midX, y: panes[0].minY + 6)))
    XCTAssertFalse(try dragged(at: CGPoint(x: panes[1].midX, y: panes[1].minY + 6)))
  }

  /// Records what reaches the page.
  private final class PageProbe: NSView {
    var events: [NSEvent] = []
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { events.append(event) }
    override func mouseDragged(with event: NSEvent) { events.append(event) }
    override func mouseUp(with event: NSEvent) { events.append(event) }
  }

  /// What the page gets, through the window: a click as it is; of a window drag one press and one release, which is no
  /// click for Blink (Control) and leaves the pointer's x.
  func testThePageGetsAClickWholeAndADragAsPressAndRelease() throws {
    let root = try show()
    let window = try XCTUnwrap(controller?.window)
    window.orderFront(nil)
    let page = try XCTUnwrap(root.card.contentView)
    let probe = PageProbe(frame: page.bounds)
    page.addSubview(probe)
    let start = root.convert(CGPoint(x: root.card.frame.midX, y: root.card.frame.minY + 6), to: nil)
    func send(_ type: NSEvent.EventType, _ dx: CGFloat) throws {
      window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
        with: type, location: NSPoint(x: start.x + dx, y: start.y), modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
    }
    try send(.leftMouseDown, 0)
    try send(.leftMouseUp, 0)
    XCTAssertEqual(probe.events.map(\.type), [.leftMouseDown, .leftMouseUp])
    XCTAssertFalse(try XCTUnwrap(probe.events.last).modifierFlags.contains(.control))
    XCTAssertEqual(drags, 0)

    probe.events = []
    try send(.leftMouseDown, 0)
    for dx in [3.0, 10, 40] { try send(.leftMouseDragged, dx) }
    try send(.leftMouseUp, 40)
    XCTAssertEqual(probe.events.map(\.type), [.leftMouseDown, .leftMouseUp])
    let release = try XCTUnwrap(probe.events.last)
    XCTAssertTrue(release.modifierFlags.contains(.control))
    XCTAssertEqual(release.locationInWindow.x, start.x)
    XCTAssertGreaterThan(release.locationInWindow.y, window.frame.height)
    XCTAssertEqual(drags, 1)
  }

  /// Something over the page takes the press.
  func testAViewOverThePageDoesNotDrag() throws {
    let root = try show()
    let card = root.card.frame
    let cover = NSView(frame: root.card.bounds)
    root.card.addSubview(cover)
    XCTAssertFalse(try dragged(at: CGPoint(x: card.midX, y: card.minY + 6)))
  }
}
