import AppKit
@testable import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// Window-modal sheets on a Little Arkt window start below its page's infobar rows (#950), by the rule of the shell
/// window (`ShellWindowSheetTests`), and one that is up follows the rows.
@MainActor
final class LittleArktSheetTests: XCTestCase {
  private var set: ShellWindowSet!
  private var engine: InMemoryEngine!
  private var little: LittleArktWindowController!
  private var tab: TabID!
  /// Above the page's top, as the rect AppKit passes: the full width, no height.
  private let defaultRect = NSRect(x: 0, y: 620, width: 480, height: 0)

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    engine = InMemoryEngine()
    let source = ModelSidebarSource(sidebar: try EngineWorld.make().sidebar, now: { EngineWorld.now })
    set = ShellWindowSet(engine: engine, sidebar: source, hostLookup: { [engine] in engine!.host(of: $0) })
    set.littleArktReduceMotion = { true }
    set.littleArktConfigure = { $0.drivesDisplayLink = false }
    engine.windowHostProvider = { [weak set] request in
      guard let set else { preconditionFailure("the set outlives the test") }
      return set.host(for: request)
    }
    let id = try XCTUnwrap(engine.openEngineWindow(EngineWindowRequest(
      kind: .page, bounds: nil, profile: EngineProfileID("default"), initialURL: URL(string: "https://popup.test/"),
      isPopup: true)))
    little = try XCTUnwrap(set.littleArkts.first { $0.engineWindow == id })
    tab = try XCTUnwrap(engine.activeTab(in: id))
    little.finishMotion()
    little.infobarStrips.reduceMotion = { true }
    little.window.setFrame(NSRect(x: 200, y: 150, width: 480, height: 620), display: false)
    little.window.contentView?.layoutSubtreeIfNeeded()
  }

  // XCTest keeps each test case object until the run ends: release the windows too, not only hide them (#805).
  override func tearDown() async throws {
    little.window.close()
    set.closeAllForTesting()
    little = nil
    set = nil
    engine = nil
  }

  private func makeSheet(height: CGFloat) -> NSWindow {
    let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: height), styleMask: [.titled],
                         backing: .buffered, defer: true)
    sheet.isReleasedWhenClosed = false
    return sheet
  }

  /// Ends the sheet and waits until the window has let it go, so no window outlives the class (#805).
  private func end(_ sheet: NSWindow) {
    little.window.endSheet(sheet)
    waitUntil("the sheet ended") { little.window.sheets.isEmpty }
    sheet.close()
  }

  /// Asks the window's delegate, as AppKit does.
  private func positionedRect() throws -> NSRect {
    let sheet = makeSheet(height: 100)
    defer { sheet.close() }
    return try XCTUnwrap(little.window.delegate?.window?(little.window, willPositionSheet: sheet, using: defaultRect),
                         "the Little Arkt window's delegate positions sheets")
  }

  private func pageTop() throws -> CGFloat {
    let page = try XCTUnwrap(engine.contentView(for: tab))
    return page.convert(page.bounds, to: nil).maxY
  }

  @discardableResult
  private func raise(_ rows: Int) throws -> [InfobarID] {
    try (0..<rows).map { try XCTUnwrap(engine.raiseInfobar(in: tab, message: "Row \($0 + 1)")) }
  }

  private func stripFrame() throws -> NSRect {
    try XCTUnwrap(little.infobarStrips.strip(for: tab), "fixture: the rows are on screen").panel.frame
  }

  /// Reaches the rows when centered, and fits below 3 of them.
  private func beginTallSheet(extraHeight: CGFloat = -40) throws -> NSWindow {
    let sheet = makeSheet(height: try pageTop() - 3 * InfobarMetrics.rowHeight + extraHeight)
    little.window.beginSheet(sheet)
    return sheet
  }

  // MARK: The rect the delegate returns

  private func assertRect(belowRows rows: Int, line: UInt = #line) throws {
    try raise(rows)
    let rect = try positionedRect()
    XCTAssertEqual(rect.maxY, try pageTop() - CGFloat(rows) * InfobarMetrics.rowHeight, accuracy: 0.5, line: line)
    XCTAssertEqual(rect.height, 0, line: line)
    XCTAssertEqual(rect.minX, defaultRect.minX, "the horizontal place stays AppKit's", line: line)
    XCTAssertEqual(rect.width, defaultRect.width, "the horizontal place stays AppKit's", line: line)
    guard rows > 0 else { return }
    XCTAssertEqual(rect.maxY, little.window.convertFromScreen(try stripFrame()).minY, accuracy: 0.5,
                   "the strip's bottom", line: line)
  }

  func testWithoutRowsASheetStartsAtThePagesTop() throws {
    XCTAssertLessThan(try pageTop(), defaultRect.maxY - 1, "fixture: the page starts below the top bar")
    try assertRect(belowRows: 0)
  }

  func testWithOneRowASheetStartsBelowIt() throws { try assertRect(belowRows: 1) }
  func testWithThreeRowsASheetStartsBelowThem() throws { try assertRect(belowRows: 3) }

  func testInHTMLFullscreenASheetStartsAtThePagesTop() throws {
    try raise(2)
    engine.setTabFullscreen(tab, true)
    XCTAssertEqual(try positionedRect().maxY, try pageTop(), accuracy: 0.5)

    engine.setTabFullscreen(tab, false)
    XCTAssertEqual(try positionedRect().maxY, try pageTop() - 2 * InfobarMetrics.rowHeight, accuracy: 0.5)
  }

  func testWithoutAPageASheetStartsAtTheCardsTop() throws {
    try raise(2)
    little.card.setContent(nil)

    let card = little.card
    XCTAssertEqual(try positionedRect().maxY, card.convert(card.bounds, to: nil).maxY, accuracy: 0.5)
  }

  func testTheRectIsNeverAboveTheOneAppKitPasses() throws {
    let low = NSRect(x: 0, y: 300, width: 480, height: 0)
    let sheet = makeSheet(height: 100)
    defer { sheet.close() }

    let rect = little.window.delegate?.window?(little.window, willPositionSheet: sheet, using: low)

    XCTAssertEqual(rect, low)
  }

  // MARK: A real sheet

  func testATallSheetBegunUnderThreeRowsStartsBelowThem() throws {
    try raise(3)
    let sheet = try beginTallSheet()
    defer { end(sheet) }

    XCTAssertEqual(sheet.frame.maxY, try stripFrame().minY, accuracy: 0.5, "the sheet's top at the rows' bottom")
  }

  func testASheetTooTallForTheRowsStaysInsideTheWindow() throws {
    try raise(3)
    let sheet = try beginTallSheet(extraHeight: 60)
    defer { end(sheet) }

    XCTAssertEqual(sheet.frame.minY, little.window.frame.minY, accuracy: 0.5, "as low as it can while it fits")
  }

  func testASheetThatIsUpMovesBelowRowsThatArriveAndBackWhenTheyLeave() throws {
    let sheet = try beginTallSheet()
    defer { end(sheet) }
    let begun = sheet.frame, windowFrame = little.window.frame

    let rows = try raise(3)
    XCTAssertGreaterThan(begun.maxY, try stripFrame().minY + 0.5, "fixture: where it began it would cover a row")
    XCTAssertEqual(sheet.frame.maxY, try stripFrame().minY, accuracy: 0.5, "the sheet's top at the rows' bottom")
    XCTAssertEqual(sheet.frame.size, begun.size, "it moves, it does not resize")

    for row in rows { engine.removeInfobar(row) }
    XCTAssertEqual(sheet.frame, begun, "back where it began once the rows are gone")
    XCTAssertEqual(little.window.frame, windowFrame, "the window itself never changed")
  }

  func testASheetThatIsUpMovesBackWhileThePageIsInHTMLFullscreen() throws {
    let sheet = try beginTallSheet()
    defer { end(sheet) }
    let begun = sheet.frame
    try raise(3)
    let below = sheet.frame
    XCTAssertLessThan(below.maxY, begun.maxY - 0.5, "fixture: the rows moved it")

    engine.setTabFullscreen(tab, true)
    XCTAssertEqual(sheet.frame, begun, "no rows on screen in HTML fullscreen")
    engine.setTabFullscreen(tab, false)
    XCTAssertEqual(sheet.frame, below, "below the rows again")
  }

  func testASheetThatIsUpAndTooTallForTheRowsStaysInsideTheWindow() throws {
    let sheet = try beginTallSheet(extraHeight: 60)
    defer { end(sheet) }
    let begun = sheet.frame

    try raise(3)

    XCTAssertLessThan(sheet.frame.maxY, begun.maxY - 0.5, "it moved down")
    XCTAssertEqual(sheet.frame.minY, little.window.frame.minY, accuracy: 0.5, "as low as it can while it fits")
  }

  /// Resizes the window and expects the sheet's top at the rows' bottom, compared once the window is laid out: before
  /// that the rows are still at their old place, where a sheet placed too early would match them.
  private func assertBelowRows(_ sheet: NSWindow, afterResizeTo size: NSSize, line: UInt = #line) throws {
    little.window.setFrame(NSRect(origin: little.window.frame.origin, size: size), display: true)
    little.window.contentView?.layoutSubtreeIfNeeded()
    XCTAssertEqual(little.window.frame.size, size, "fixture: the window took the size", line: line)
    XCTAssertEqual(sheet.frame.maxY, try stripFrame().minY, accuracy: 0.5, line: line)
    XCTAssertGreaterThanOrEqual(sheet.frame.minY, little.window.frame.minY - 0.5, "inside the window", line: line)
  }

  func testASheetThatIsUpStaysBelowTheRowsWhenTheWindowResizes() throws {
    try raise(3)
    let sheet = try beginTallSheet()
    defer { end(sheet) }

    try assertBelowRows(sheet, afterResizeTo: NSSize(width: 480, height: 600))
  }

  /// 180 pt fits below 3 rows in the smallest window, and centered it would reach them.
  func testASheetThatIsUpStaysBelowTheRowsInTheSmallestWindow() throws {
    try raise(3)
    let sheet = makeSheet(height: 180)
    little.window.beginSheet(sheet)
    defer { end(sheet) }

    try assertBelowRows(sheet, afterResizeTo: LittleArktLayout.minimumSize)
  }

  /// The page is no longer this window's to measure once the window closes: rows that still arrive move nothing.
  func testRowsThatArriveWhileTheWindowClosesLeaveTheSheetAlone() throws {
    let sheet = try beginTallSheet()
    defer { end(sheet) }
    let begun = sheet.frame

    little.requestClose()
    XCTAssertFalse(little.isOpen, "fixture: on its way out")
    XCTAssertFalse(little.isClosed, "fixture: not closed yet")
    try raise(3)

    XCTAssertEqual(sheet.frame, begun)
  }

  /// An extension brings another tab of the window to the front while a sheet is up (#1046).
  func testASheetThatIsUpFollowsTheRowsOfTheTabThatComesToTheFront() throws {
    let first = try XCTUnwrap(tab), id = try XCTUnwrap(little.engineWindow)
    let second = engine.createTab(url: URL(string: "https://popup.test/second"), in: id)
    engine.engineActivate(first)
    XCTAssertEqual(little.shownTab, first, "fixture")
    for index in 0..<3 { engine.raiseInfobar(in: second, message: "Row \(index + 1)") }
    let sheet = try beginTallSheet()
    defer { end(sheet) }
    let begun = sheet.frame

    engine.engineActivate(second)
    XCTAssertEqual(little.shownTab, second, "fixture")
    tab = second
    let top = little.window.convertPoint(toScreen: NSPoint(x: 0, y: try pageTop())).y
    XCTAssertEqual(sheet.frame.maxY, top - 3 * InfobarMetrics.rowHeight, accuracy: 0.5)

    engine.engineActivate(first)
    XCTAssertEqual(sheet.frame, begun, "the first tab has no rows")
  }

  func testAShortSheetStaysCenteredWhenRowsArrive() throws {
    let sheet = makeSheet(height: 100)
    little.window.beginSheet(sheet)
    defer { end(sheet) }
    let begun = sheet.frame

    try raise(3)

    XCTAssertEqual(sheet.frame, begun)
  }
}
