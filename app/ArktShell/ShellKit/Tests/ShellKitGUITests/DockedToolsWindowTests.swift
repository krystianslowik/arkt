import AppKit
import Carbon.HIToolbox
@testable import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// Developer Tools docked in the page's card (#996, design/docked-tools): the engine's view fills the card behind the
/// page and says where the page goes. No synthetic input: keys go to the handlers in the process.
@MainActor
final class DockedToolsWindowTests: XCTestCase {
  private var sets: [ShellWindowSet] = []
  private var engine: InMemoryEngine!
  private var source: ModelSidebarSource!
  private var world: EngineWorld!

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    world = try EngineWorld.make()
    engine = InMemoryEngine()
    source = ModelSidebarSource(sidebar: world.sidebar, now: { EngineWorld.now })
  }

  // XCTest keeps each test case object until the run ends: release the windows too, not only hide them (#805).
  override func tearDown() async throws {
    for set in sets { for controller in set.controllers { controller.close() } }
    sets = []
    engine = nil
    source = nil
    world = nil
  }

  private func makeSet() -> ShellWindowSet {
    let set = ShellWindowSet(engine: engine, sidebar: source, toolbarSetting: .ephemeral(),
                             hostLookup: { [engine] in engine?.host(of: $0) })
    sets.append(set)
    return set
  }

  private func makeWindow(in set: ShellWindowSet? = nil, width: CGFloat = 1200) -> ShellWindowController {
    let controller = (set ?? makeSet()).openWindow(opensFirstTab: false)
    // After showing: showing constrains the frame to the screen, which is small on a CI runner.
    controller.window?.setFrame(NSRect(x: 0, y: 0, width: width, height: 800), display: false)
    controller.rootView.split.reduceMotion = { true }
    controller.rootView.reduceMotion = { true }
    controller.peek.reduceMotion = { true }
    controller.messageCards.reduceMotion = { true }
    controller.messageCards.isOnScreen = { true }
    layout(controller)
    return controller
  }

  private func layout(_ controller: ShellWindowController) {
    controller.window?.contentView?.layoutSubtreeIfNeeded()
  }

  private func shown(_ controller: ShellWindowController, _ node: UUID) throws -> TabID {
    controller.activate(node: node)
    layout(controller)
    return try XCTUnwrap(controller.currentTab)
  }

  private func page(_ tab: TabID) throws -> NSView { try XCTUnwrap(engine.contentView(for: tab)) }

  private func key(_ code: Int, _ characters: String, _ flags: NSEvent.ModifierFlags = [],
                   in window: NSWindow) throws -> NSEvent {
    try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                   windowNumber: window.windowNumber, context: nil, characters: characters,
                                   charactersIgnoringModifiers: characters, isARepeat: false, keyCode: UInt16(code)))
  }

  /// The tools fill the page area behind the page, and the page lies inside it, clear of the Toolbar.
  private func assertFits(_ card: ContentCardView, _ tab: TabID, _ message: String, file: StaticString = #filePath,
                          line: UInt = #line) throws {
    let page = try page(tab)
    let clip = try XCTUnwrap(page.superview, file: file, line: line)
    let tools = try XCTUnwrap(card.dockedTools, message, file: file, line: line)
    XCTAssertTrue(tools.superview === clip, message, file: file, line: line)
    let order = clip.subviews
    XCTAssertLessThan(try XCTUnwrap(order.firstIndex(of: tools)), try XCTUnwrap(order.firstIndex(of: page)),
                      "the tools are behind the page", file: file, line: line)
    guard !page.isHidden else { return }
    XCTAssertTrue(clip.bounds.contains(page.frame), "\(message): \(page.frame) leaves the card", file: file, line: line)
    if card.showsToolbar {
      XCTAssertFalse(card.toolbar.frame.intersects(page.frame), "\(message): \(page.frame) covers the Toolbar",
                     file: file, line: line)
    }
  }

  // MARK: Places

  func testToolsDockAtEachSideAndGiveTheCardBack() throws {
    let controller = makeWindow()
    let tab = try shown(controller, world.today[0])
    let card = controller.rootView.card
    let whole = try page(tab).frame

    engine.dockTools(of: tab, .right, length: 300)
    try assertFits(card, tab, "right")
    XCTAssertEqual(try page(tab).frame, NSRect(x: 0, y: 0, width: whole.width - 300, height: whole.height))
    let view = try XCTUnwrap(engine.inMemoryTools(of: tab)).view

    engine.dockTools(of: tab, .left, length: 320)
    XCTAssertEqual(try page(tab).frame, NSRect(x: 320, y: 0, width: whole.width - 320, height: whole.height))
    engine.dockTools(of: tab, .bottom, length: 200)
    XCTAssertEqual(try page(tab).frame, NSRect(x: 0, y: 200, width: whole.width, height: whole.height - 200))
    XCTAssertTrue(card.dockedTools?.tools.view === view, "one view on every side")

    engine.undockTools(of: tab)
    XCTAssertNil(card.dockedTools)
    XCTAssertEqual(try page(tab).frame, whole)
    XCTAssertEqual(try page(tab).autoresizingMask, [.width, .height])
  }

  /// The team's rule: whatever the engine sends, the page never covers Arkt's bars and never leaves the card.
  func testABadRectangleNeverCoversTheToolbarOrLeavesTheCard() throws {
    let controller = makeWindow()
    controller.toolbarSetting.isVisible = true
    let tab = try shown(controller, world.today[0])
    let card = controller.rootView.card
    XCTAssertTrue(card.showsToolbar)
    let sent = [
      CGRect(x: 0, y: -200, width: 600, height: 400), CGRect(x: -500, y: 0, width: 5000, height: 5000),
      CGRect(x: 0, y: 0, width: 600, height: 100_000), CGRect(x: 90_000, y: 90_000, width: 10, height: 10),
      CGRect(origin: CGPoint(x: CGFloat.nan, y: 0), size: CGSize(width: 100, height: 100)),
      CGRect(origin: .zero, size: CGSize(width: CGFloat.infinity, height: 100)),
      CGRect(origin: .zero, size: CGSize(width: -300, height: -300)), .zero,
    ]
    for side in [DockedToolsSide.right, .left, .bottom] {
      engine.dockTools(of: tab, side)
      for rectangle in sent {
        engine.sendToolsLayout(DockedToolsLayout(page: rectangle), in: tab)
        try assertFits(card, tab, "\(rectangle) at \(side)")
      }
      for width in [660.0, 900, 1400] {
        controller.window?.setContentSize(NSSize(width: width, height: 460))
        layout(controller)
        try assertFits(card, tab, "\(side) in a window \(width) wide")
      }
      engine.sendToolsLayout(nil, in: tab)
    }
  }

  func testAHiddenPageComesBack() throws {
    let controller = makeWindow()
    let tab = try shown(controller, world.today[0])
    engine.dockTools(of: tab, .right)
    engine.setToolsHidePage(true, in: tab)
    XCTAssertTrue(try page(tab).isHidden)
    XCTAssertNotNil(controller.rootView.card.pageMessageAnchor, "messages use the card meanwhile")
    engine.setToolsHidePage(false, in: tab)
    XCTAssertFalse(try page(tab).isHidden)
    XCTAssertNil(controller.rootView.card.pageMessageAnchor)

    engine.setToolsHidePage(true, in: tab)
    engine.undockTools(of: tab)
    XCTAssertFalse(try page(tab).isHidden, "tools that go leave the page visible")
  }

  // MARK: Tabs

  func testEachTabHasItsOwnTools() throws {
    let controller = makeWindow()
    let first = try shown(controller, world.today[0])
    engine.dockTools(of: first, .right)
    let second = try shown(controller, world.today[1])
    let card = controller.rootView.card
    XCTAssertNil(card.dockedTools, "the other tab has none")
    XCTAssertNil(engine.inMemoryTools(of: first)?.view.superview)
    XCTAssertEqual(try page(second).frame.width, card.bounds.width)

    XCTAssertEqual(try shown(controller, world.today[0]), first)
    try assertFits(card, first, "back at the first tab")
  }

  func testAPageInFullScreenHasNoToolsBesideIt() throws {
    let controller = makeWindow()
    let tab = try shown(controller, world.today[0])
    engine.dockTools(of: tab, .right)
    engine.setTabFullscreen(tab, true)
    layout(controller)
    XCTAssertNil(controller.rootView.card.dockedTools)
    engine.setTabFullscreen(tab, false)
    layout(controller)
    try assertFits(controller.rootView.card, tab, "after full screen")
  }

  /// The team's rule: a tab that moves to another window takes its tools along.
  func testAMovedTabTakesItsToolsAlong() throws {
    let set = makeSet()
    let first = makeWindow(in: set)
    let second = makeWindow(in: set)
    let tab = try shown(first, world.today[0])
    engine.dockTools(of: tab, .right)
    let view = try XCTUnwrap(engine.inMemoryTools(of: tab)).view

    XCTAssertEqual(try shown(second, world.today[0]), tab, "the same page, moved")
    layout(first)
    XCTAssertNil(first.rootView.card.dockedTools, "nothing is left behind")
    XCTAssertTrue(view.window === second.window)
    try assertFits(second.rootView.card, tab, "in the second window")

    engine.undockTools(of: tab)
    XCTAssertNil(second.rootView.card.dockedTools)
    XCTAssertNil(view.superview)
  }

  /// An engine may close the tools of a moving tab instead: neither window keeps anything of them.
  func testAMovedTabWhoseToolsCloseLeavesNothing() throws {
    let set = makeSet()
    let first = makeWindow(in: set)
    let second = makeWindow(in: set)
    let tab = try shown(first, world.today[0])
    engine.dockTools(of: tab, .left)
    let view = try XCTUnwrap(engine.inMemoryTools(of: tab)).view
    engine.undockTools(of: tab)
    XCTAssertEqual(try shown(second, world.today[0]), tab)
    layout(first)
    XCTAssertNil(view.superview)
    XCTAssertNil(first.rootView.card.dockedTools)
    XCTAssertNil(second.rootView.card.dockedTools)
    XCTAssertEqual(try page(tab).frame.width, second.rootView.card.bounds.width)
  }

  func testClosingTheTabTakesItsToolsAway() throws {
    let controller = makeWindow()
    let tab = try shown(controller, world.today[0])
    engine.dockTools(of: tab, .right)
    let view = try XCTUnwrap(engine.inMemoryTools(of: tab)).view
    engine.closeTab(tab)
    layout(controller)
    XCTAssertNil(view.superview)
    XCTAssertTrue(controller.pageCards.allSatisfy { $0.dockedTools == nil })
  }

  // MARK: Split View

  /// Each pane has its own tools; leaving the split takes them to the single card.
  func testPanesHaveTheirOwnToolsAndTakeThemAlong() throws {
    let controller = makeWindow(width: 1700)
    _ = try shown(controller, world.panes[0])
    let left = try XCTUnwrap(controller.engineTab(of: world.panes[0]))
    let right = try XCTUnwrap(controller.engineTab(of: world.panes[1]))
    engine.dockTools(of: right, .right)
    layout(controller)
    let cards = controller.rootView.split.paneCards
    XCTAssertEqual(cards.count, 2)
    XCTAssertNil(cards[0].dockedTools)
    try assertFits(cards[1], right, "the right pane")
    engine.dockTools(of: left, .bottom)
    try assertFits(cards[0], left, "the left pane")
    XCTAssertFalse(engine.inMemoryTools(of: left)?.view === engine.inMemoryTools(of: right)?.view)

    _ = try shown(controller, world.today[0])
    XCTAssertTrue(controller.pageCards.allSatisfy { $0.dockedTools == nil }, "both went off screen with their pages")
    _ = try shown(controller, world.panes[1])
    try assertFits(controller.rootView.split.paneCards[1], right, "the right pane again")
  }

  /// A pane dragged to the other side of the split takes its tools along.
  func testADraggedPaneTakesItsToolsAlong() throws {
    let controller = makeWindow(width: 1700)
    _ = try shown(controller, world.panes[0])
    let tab = try XCTUnwrap(controller.engineTab(of: world.panes[0]))
    let other = try XCTUnwrap(controller.engineTab(of: world.panes[1]))
    engine.dockTools(of: tab, .bottom)
    let view = try XCTUnwrap(engine.inMemoryTools(of: tab)).view
    let outline = try XCTUnwrap(controller.sidebarController.currentPage?.outlineController)
    outline.draggingSessionWillBegin(items: [outline.item(for: world.panes[0])])
    let overlay = try XCTUnwrap(controller.splitState.dropOverlay)
    let right = CGPoint(x: overlay.bounds.minX + overlay.bounds.width * 0.9, y: overlay.bounds.midY)
    XCTAssertTrue(overlay.drop(node: world.panes[0], at: right))
    outline.draggingSessionEnded()
    waitUntil("the moved pane is the second") { controller.splitState.panes == [world.panes[1], world.panes[0]] }
    layout(controller)
    let cards = controller.rootView.split.paneCards
    XCTAssertNil(cards[0].dockedTools)
    XCTAssertTrue(cards[0].contentView === (try page(other)))
    try assertFits(cards[1], tab, "the moved pane")
    XCTAssertTrue(cards[1].dockedTools?.tools.view === view)
  }

  /// The pane's X keeps to the page's part, also a narrow one, and never lies over the tools for the pointer. VoiceOver
  /// and the keyboard still reach it.
  func testThePanesCloseButtonNeverCoversTheTools() throws {
    let controller = makeWindow(width: 1700)
    controller.toolbarSetting.isVisible = false
    _ = try shown(controller, world.panes[0])
    let tab = try XCTUnwrap(controller.engineTab(of: world.panes[0]))
    let card = controller.rootView.split.paneCards[0]
    let button = try XCTUnwrap(card.closeButton)
    button.reducesMotion = { true }
    let window = try XCTUnwrap(controller.window)
    func hover(_ type: NSEvent.EventType) throws {
      let event = try XCTUnwrap(NSEvent.enterExitEvent(
        with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
        eventNumber: 0, trackingNumber: 0, userData: nil))
      if type == .mouseEntered { card.mouseEntered(with: event) } else { card.mouseExited(with: event) }
    }
    engine.dockTools(of: tab, .right, length: 5000)
    let part = try page(tab).frame
    XCTAssertLessThan(part.width, 240)
    XCTAssertTrue(part.contains(button.frame), "\(button.frame) leaves the page's part \(part)")
    try hover(.mouseEntered)
    XCTAssertTrue(button.isRevealed)

    engine.setToolsHidePage(true, in: tab)
    XCTAssertFalse(button.isRevealed, "no room: the pointer does not show it")
    XCTAssertNil(button.hitTest(button.frame.origin), "clicks go to the tools")
    XCTAssertFalse(button.isHidden, "VoiceOver still finds it")
    XCTAssertTrue(card.bounds.contains(button.frame))
    button.onFocusChange?(true)
    XCTAssertTrue(button.isRevealed, "keyboard focus shows it")
    button.onFocusChange?(false)
    XCTAssertFalse(button.isRevealed)

    engine.setToolsHidePage(false, in: tab)
    XCTAssertTrue(button.isRevealed, "the pointer is still over the pane")
    try hover(.mouseExited)
    XCTAssertFalse(button.isRevealed)
  }

  /// A pane with tools beside its page stops at 490 when the gap is dragged; without them at 240.
  func testDraggingTheGapKeepsRoomForTheTools() throws {
    let controller = makeWindow(width: 1700)
    _ = try shown(controller, world.panes[0])
    let split = controller.rootView.split
    let tab = try XCTUnwrap(controller.engineTab(of: world.panes[0]))
    func dragToTheLeftEnd() -> CGFloat {
      split.beginDividerDrag(0)
      split.dragDivider(0, to: 0)
      split.endDividerDrag(0)
      layout(controller)
      return split.paneCards[0].frame.width
    }
    func center() {
      split.beginDividerDrag(0)
      split.dragDivider(0, to: split.bounds.midX)
      split.endDividerDrag(0)
      layout(controller)
    }
    try XCTSkipIf(split.bounds.width < 1000, "the screen is too small for two panes with tools")
    engine.dockTools(of: tab, .right)
    XCTAssertEqual(dragToTheLeftEnd(), 490, accuracy: 1)
    center()
    engine.dockTools(of: tab, .bottom)
    XCTAssertEqual(dragToTheLeftEnd(), 240, accuracy: 1)
  }

  // MARK: Peek and private windows

  /// A Peek's tools never dock: its tab may not, and may again once it is a tab of its own.
  func testAPeeksToolsDoNotDock() throws {
    let controller = makeWindow()
    controller.peek.animator.drivesDisplayLink = false
    let source = try shown(controller, world.pinned)
    engine.dockTools(of: source, .right)
    controller.peek.open(EngineWorld.url("peeked"), from: source)
    controller.peek.animator.settleNow()
    let peek = try XCTUnwrap(controller.peek.session).tab
    XCTAssertTrue(engine.dockingRefused.contains(peek))
    engine.dockTools(of: peek, .right)
    XCTAssertNil(engine.inMemoryTools(of: peek))
    XCTAssertFalse(engine.dockingRefused.contains(source))
    XCTAssertNotNil(controller.card(showing: source)?.dockedTools, "the page below keeps its own")
  }

  /// Private pages dock like others, and nothing about them reaches the sidebar.
  func testAPrivatePageDocksAndWritesNothing() throws {
    let controller = makeWindow()
    controller.makeIncognito()
    controller.sidebarController.view.privatePages.reduceMotion = { true }
    controller.openPrivately(EngineWorld.url("private"))
    layout(controller)
    var saves = 0
    source.onDidChange = { _ in saves += 1 }
    let before = source.sidebar
    let defaults = Set(UserDefaults.standard.dictionaryRepresentation().keys)
    let tab = try XCTUnwrap(controller.currentTab)

    engine.dockTools(of: tab, .right)
    try assertFits(controller.rootView.card, tab, "a private page")
    engine.dockTools(of: tab, .bottom, length: 180)
    engine.undockTools(of: tab)
    XCTAssertNil(controller.rootView.card.dockedTools)
    XCTAssertEqual(saves, 0)
    XCTAssertEqual(source.sidebar, before)
    let written = Set(UserDefaults.standard.dictionaryRepresentation().keys).subtracting(defaults)
    XCTAssertEqual(written.filter { $0.localizedCaseInsensitiveContains("tools") }, [])
  }

  // MARK: Over the page

  /// A permission question points at the page's part, and at the whole card when that part is too small for it.
  func testAPermissionQuestionStaysOnThePagesPart() throws {
    let controller = makeWindow()
    let tab = try shown(controller, world.today[0])
    engine.dockTools(of: tab, .left, length: 300)
    _ = try XCTUnwrap(engine.askPermission(in: tab, kinds: [.notifications]))
    let window = try XCTUnwrap(controller.window)
    let card = controller.rootView.card
    let panel = try XCTUnwrap(controller.messageCards.panel(for: tab)).panel
    func onScreen(_ view: NSView) -> NSRect { window.convertToScreen(view.convert(view.bounds, to: nil)) }
    XCTAssertGreaterThanOrEqual(panel.frame.minX, onScreen(try page(tab)).minX)
    XCTAssertTrue(controller.pageMessageAnchor(of: tab) === (try page(tab)))

    engine.dockTools(of: tab, .left, length: 5000)
    XCTAssertLessThan(try page(tab).frame.width, 240)
    let anchor = try XCTUnwrap(controller.pageMessageAnchor(of: tab))
    XCTAssertFalse(anchor === (try page(tab)))
    XCTAssertEqual(onScreen(anchor), onScreen(card))
    XCTAssertNotNil(controller.messageCards.panel(for: tab), "the question stays up")
  }

  // MARK: Keyboard and VoiceOver

  func testNewToolsTakeTheKeyboardAndGiveItBackToThePage() throws {
    let controller = makeWindow()
    let tab = try shown(controller, world.today[0])
    let window = try XCTUnwrap(controller.window)
    engine.focusPage(of: tab)
    engine.dockTools(of: tab, .right)
    let tools = try XCTUnwrap(engine.inMemoryTools(of: tab))
    XCTAssertTrue(window.firstResponder === tools.view)
    engine.dockTools(of: tab, .bottom)
    XCTAssertEqual(tools.focusCount, 1, "moving them does not ask again")
    engine.undockTools(of: tab)
    XCTAssertTrue(window.firstResponder === (try page(tab)))
  }

  func testF6GoesFromThePageToTheToolsAndBack() throws {
    let controller = makeWindow()
    let tab = try shown(controller, world.today[0])
    let window = try XCTUnwrap(controller.window)
    engine.dockTools(of: tab, .right)
    let tools = try XCTUnwrap(engine.inMemoryTools(of: tab))
    engine.focusPage(of: tab)
    let f6 = try key(kVK_F6, "\u{F709}", in: window)
    XCTAssertTrue(controller.engineHost.handleUnhandledKeyDown(f6, in: tab))
    XCTAssertTrue(window.firstResponder === tools.view)
    XCTAssertTrue(controller.engineHost.handleUnhandledKeyDown(f6, in: tab))
    XCTAssertTrue(window.firstResponder === (try page(tab)))
  }

  /// Records that the menu got Cmd-Shift-D.
  private final class MenuTarget: NSObject {
    var count = 0
    @objc func chosen(_ sender: Any?) { count += 1 }
  }

  /// Cmd-Shift-D reaches the tools before the menu while they have the keyboard, also when it is reserved for the menu
  /// (a user gave it to another command), and the menu otherwise.
  func testTheToolsGetTheirDockShortcutFirst() throws {
    let controller = makeWindow()
    let tab = try shown(controller, world.today[0])
    let window = try XCTUnwrap(controller.window as? ShellWindow)
    let target = MenuTarget()
    let menu = NSMenu(), submenu = NSMenu()
    menu.addItem(withTitle: "View", action: nil, keyEquivalent: "").submenu = submenu
    let item = submenu.addItem(withTitle: "Other", action: #selector(MenuTarget.chosen(_:)), keyEquivalent: "d")
    item.keyEquivalentModifierMask = [.command, .shift]
    item.target = target
    let saved = NSApp.mainMenu
    NSApp.mainMenu = menu
    defer { NSApp.mainMenu = saved }
    window.reservedKeys = ReservedKeys([.init(keyCode: kVK_ANSI_D, character: "d", modifiers: [.command, .shift])])

    engine.dockTools(of: tab, .right)
    let placeholder = try XCTUnwrap(engine.inMemoryTools(of: tab)).placeholder
    placeholder.usedKeys = ["d"]
    let shortcut = try key(kVK_ANSI_D, "d", [.command, .shift], in: window)
    XCTAssertTrue(window.performKeyEquivalent(with: shortcut))
    XCTAssertEqual(placeholder.takenKeys, ["d"])
    XCTAssertEqual(target.count, 0)
    engine.focusPage(of: tab)
    XCTAssertTrue(window.performKeyEquivalent(with: shortcut))
    XCTAssertEqual(placeholder.takenKeys, ["d"])
    XCTAssertEqual(target.count, 1)
  }

  func testVoiceOverReadsTheToolsAsAGroup() throws {
    let controller = makeWindow()
    let tab = try shown(controller, world.today[0])
    engine.dockTools(of: tab, .right)
    let tools = try XCTUnwrap(controller.rootView.card.dockedTools)
    XCTAssertTrue(tools.isAccessibilityElement())
    XCTAssertEqual(tools.accessibilityRole(), .group)
    XCTAssertEqual(tools.accessibilityLabel(), "Developer Tools")
    XCTAssertEqual(tools.accessibilityIdentifier(), AXID.Content.dockedTools)
  }

  /// An engine without docked tools changes nothing.
  func testAnEngineWithoutDockedToolsShowsNone() throws {
    engine.offersDockedTools = false
    let controller = makeWindow()
    let tab = try shown(controller, world.today[0])
    engine.dockTools(of: tab, .right)
    XCTAssertNil(controller.rootView.card.dockedTools)
    XCTAssertEqual(try page(tab).frame.width, controller.rootView.card.bounds.width)
  }
}
