import AppKit
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@_spi(Smoke) @testable import ShellUI

/// The page of an empty Space and of a private window (#1198, design/look-2027/README.md, group 6), and what all pages
/// without a page share: the Space's theme, the picture, the keyboard.
@MainActor
final class PageNoticeWindowTests: XCTestCase {
  private var controller: ShellWindowController!
  private var engine: InMemoryEngine!
  private var source: StubSidebar!

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    engine = InMemoryEngine()
    source = StubSidebar()
  }

  override func tearDown() async throws {
    controller?.close()
    controller = nil
    engine = nil
    source = nil
  }

  private func makeController() {
    controller = ShellWindowController(engine: engine, sidebar: source)
    controller.window?.setFrame(NSRect(x: 100, y: 100, width: 1200, height: 800), display: false)
    controller.rootView.layoutSubtreeIfNeeded()
  }

  private var notice: PageNoticeView? { controller.rootView.card.pageOverlayView as? PageNoticeView }
  private let url = URL(string: "https://example.com/page")!

  // MARK: Empty Space

  func testAnEmptySpaceSaysSoFollowsItsNameAndGoesWithTheFirstPage() throws {
    let space = source.addSpace(title: "Work")
    makeController()
    let view = try XCTUnwrap(notice)
    XCTAssertEqual(view.titleLabel.stringValue, "Nothing open in Work")
    XCTAssertEqual(view.sentenceLabel.stringValue, "Open a page and it shows up here.")
    XCTAssertEqual(view.mainButton.title, "New Tab")
    XCTAssertEqual(view.subviews.filter { $0 is ArchivePillButton }, [view.mainButton], "no second button")
    XCTAssertEqual(view.accessibilityIdentifier(), AXID.EmptyPage.root)
    XCTAssertEqual(view.theme, controller.sidebarController.drawnSpace(space)?.theme)

    source.renameSpace(space, to: "Reading")
    XCTAssertTrue(notice === view)
    XCTAssertEqual(view.titleLabel.stringValue, "Nothing open in Reading")

    controller.commandBar.onOpen?(url, .newTab)
    XCTAssertNotNil(controller.currentTab)
    XCTAssertNil(notice, "the page took its place")

    controller.closeTab(nil)
    XCTAssertNil(controller.currentTab)
    XCTAssertEqual(notice?.titleLabel.stringValue, "Nothing open in Reading", "and it is back after the last page")
  }

  func testTheLastSpaceTakesItsEmptyPageWithIt() throws {
    let space = source.addSpace(title: "Work")
    makeController()
    XCTAssertNotNil(notice)
    source.removeSpace(space)
    XCTAssertTrue(controller.isShowingEmptyState)
    XCTAssertNil(notice, "nothing stays below the No Space page")
  }

  /// The page is not made and thrown away on the way to the first tab.
  func testAWindowThatOpensWithATabMakesNoEmptyPage() throws {
    source = StubSidebar.sample()
    makeController()
    XCTAssertNotNil(controller.currentTab, "fixture: the window opened with a tab")
    XCTAssertEqual(controller.emptyPagesMade, 0)
    controller.close()

    source = StubSidebar()
    _ = source.addSpace(title: "Work")
    makeController()
    XCTAssertEqual(controller.emptyPagesMade, 1, "once, though several things ask for it while the window is set up")
  }

  // MARK: The symbol's drawing

  func testTheSymbolIsDrawnOnceAndOnlyWhenItShows() async throws {
    _ = source.addSpace(title: "Work")
    makeController()
    let symbol = try XCTUnwrap(notice).symbolView
    XCTAssertFalse(symbol.isHidden)
    await symbol.pendingDrawing?.value
    XCTAssertTrue(symbol.hasPicture)

    let again = PageNoticeView(.emptySpace(name: "Work"), theme: try XCTUnwrap(notice?.theme))
    again.increaseContrast = { true }
    again.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
    controller.rootView.addSubview(again)
    again.layoutSubtreeIfNeeded()
    XCTAssertNil(again.symbolView.drawing, "hidden: nothing to draw")
    again.increaseContrast = { false }
    again.layoutSubtreeIfNeeded()
    XCTAssertEqual(again.symbolView.drawing, symbol.drawing)
    XCTAssertNil(again.symbolView.pendingDrawing, "the drawing made before is used")
    XCTAssertTrue(again.symbolView.hasPicture)
  }

  func testNewTabOpensTheCommandBar() throws {
    _ = source.addSpace(title: "Work")
    makeController()
    controller.showWindow(nil)
    try XCTUnwrap(notice).mainButton.performClick(nil)
    XCTAssertTrue(controller.commandBar.isVisible)
    controller.commandBar.hide()
  }

  // MARK: Shared rules

  func testOnlyTheButtonsTakeClicks() throws {
    _ = source.addSpace(title: "Work")
    makeController()
    let view = try XCTUnwrap(notice)
    view.layoutSubtreeIfNeeded()
    let clip = try XCTUnwrap(view.superview)
    func hit(_ point: NSPoint) -> NSView? { view.hitTest(view.convert(point, to: clip)) }
    let button = view.mainButton.frame
    XCTAssertTrue(hit(NSPoint(x: button.midX, y: button.midY)) === view.mainButton)
    XCTAssertTrue(hit(NSPoint(x: view.bounds.maxX - 60, y: 60)) === view, "the symbol")
    XCTAssertTrue(hit(NSPoint(x: 10, y: 10)) === view, "the color behind it does not drag the window")
    XCTAssertFalse(view.mouseDownCanMoveWindow)
  }

  func testIncreaseContrastTakesTheSymbolAwayButKeepsTheMark() throws {
    let theme = SpaceThemeCatalog.defaultFamily.light
    let crashed = PageNoticeView(.crashed(host: "example.com"), theme: theme)
    let welcome = PageNoticeView(.welcome(canImport: true), theme: theme)
    for view in [crashed, welcome] {
      view.increaseContrast = { false }
      view.frame = NSRect(x: 0, y: 0, width: 830, height: 620)
      view.layoutSubtreeIfNeeded()
    }
    XCTAssertFalse(crashed.symbolView.isHidden)
    XCTAssertEqual(welcome.markView?.isHidden, false)
    XCTAssertTrue(welcome.symbolView.isHidden)
    for view in [crashed, welcome] {
      view.increaseContrast = { true }
      view.layoutSubtreeIfNeeded()
    }
    XCTAssertTrue(crashed.symbolView.isHidden)
    XCTAssertEqual(welcome.markView?.isHidden, false, "the brand stays")
  }

  func testTheMainButtonIsLastAndStartsAtTheInsetWhenAlone() throws {
    let theme = SpaceThemeCatalog.defaultFamily.light
    let view = PageNoticeView(.welcome(canImport: true), theme: theme)
    view.frame = NSRect(x: 0, y: 0, width: 830, height: 620)
    view.layoutSubtreeIfNeeded()
    XCTAssertEqual(view.secondButton.frame.minX, 30)
    XCTAssertEqual(view.mainButton.frame.minX, view.secondButton.frame.maxX + ControlStyle.gap)
    XCTAssertEqual(view.mainButton.frame.maxY, 620 - 28)
    view.kind = .welcome(canImport: false)
    view.layoutSubtreeIfNeeded()
    XCTAssertEqual(view.mainButton.frame.minX, 30)
  }

  /// Little Arkt has no Space: its frame's surface, ordinary buttons, no main one ("Open in" is that window's).
  func testAPageWithoutAThemeHasOrdinaryButtons() {
    let view = PageNoticeView(.crashed(host: nil), theme: nil)
    XCTAssertNil(view.background)
    XCTAssertEqual(view.mainButton.style, .neutral)
    XCTAssertEqual(view.secondButton.style, .neutral)
    let themed = PageNoticeView(.crashed(host: nil), theme: SpaceThemeCatalog.defaultFamily.dark)
    XCTAssertEqual(themed.mainButton.style, .primary)
    XCTAssertEqual(themed.secondButton.style, .plate)
    XCTAssertEqual(themed.tone, .dark)
  }
}
