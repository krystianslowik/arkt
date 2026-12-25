import AppKit
import Archive
@testable import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// A site's permission request in the shell window (#400): the window's tab events reach the presenter, the panel sits
/// over the tab that is shown and follows the tab switching as Chromium does (ended on switch-away, asked again on
/// return), an answer reaches the engine, and closing the window leaves nothing behind.
@MainActor
final class PermissionWindowTests: XCTestCase {
  private var engine: InMemoryEngine!
  private var controller: ShellWindowController!
  private var first: NodeID!
  private var second: NodeID!
  private var now: TimeInterval = 50

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    var sidebar = SidebarModel.Sidebar()
    let space = sidebar.addSpace(title: "Work")
    first = try sidebar.addTab(url: URL(string: "https://example.com/a")!, title: "A", in: .today(space))
    second = try sidebar.addTab(url: URL(string: "https://example.com/b")!, title: "B", in: .today(space))
    engine = InMemoryEngine()
    controller = ShellWindowController(engine: engine,
                                       sidebar: ModelSidebarSource(sidebar: sidebar, now: { .now }))
    controller.window?.setFrame(NSRect(x: 100, y: 100, width: 1200, height: 800), display: false)
    controller.showWindow(nil)
    controller.messageCards.reduceMotion = { true }
    controller.messageCards.clock = { [unowned self] in now }
    controller.messageCards.isOnScreen = { true }          // an unfocused test window reports no occlusion state
  }

  // XCTest keeps each test case object until the run ends: release the windows too, not only hide them (#805).
  override func tearDown() async throws {
    controller.close()
    controller = nil
    engine = nil
  }

  func testTheShownTabsAskGetsAPanelOverTheWindowAndAnAnswerReachesTheEngine() throws {
    controller.activate(node: first)
    let tab = try XCTUnwrap(controller.currentTab)

    let id = try XCTUnwrap(engine.askPermission(in: tab, kinds: [.notifications]))

    let panel = try XCTUnwrap(controller.messageCards.panel(for: tab))
    XCTAssertTrue(controller.window?.childWindows?.contains(panel.panel) == true)
    now += 1
    panel.question?.allowButton.performClick(nil)
    XCTAssertEqual(engine.permissionAnswers.map(\.id), [id])
    XCTAssertEqual(engine.permissionAnswers.first?.choice, .allow)
    XCTAssertNil(controller.messageCards.panel(for: tab))
  }

  func testSwitchingTabsEndsThePromptWithoutAnsweringAndShowingTheTabAsksAgain() throws {
    controller.activate(node: first)
    let tab = try XCTUnwrap(controller.currentTab)
    let id = try XCTUnwrap(engine.askPermission(in: tab, kinds: [.geolocation]))
    XCTAssertNotNil(controller.messageCards.panel(for: tab))

    controller.activate(node: second)
    XCTAssertNil(controller.messageCards.panel(for: tab), "the page is off screen: no panel")
    XCTAssertNil(controller.messageCards.pending[tab], "Chromium deletes the prompt of a hidden tab")
    XCTAssertTrue(engine.permissionAnswers.isEmpty)

    controller.activate(node: first)
    let back = try XCTUnwrap(controller.messageCards.pending[tab])
    XCTAssertNotEqual(back.id, id)
    XCTAssertNotNil(controller.messageCards.panel(for: tab))
  }

  private func key(_ code: UInt16, shift: Bool = false) throws -> NSEvent {
    try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: shift ? [.shift] : [], timestamp: 0, windowNumber: 0,
      context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code))
  }

  /// F6 reaches the question; with a strip over the same page Tab goes strip, card, page, and Shift-Tab back (#1197).
  func testTheKeyboardGoesThroughTheStripAndTheCard() throws {
    controller.activate(node: first)
    let tab = try XCTUnwrap(controller.currentTab)
    let window = try XCTUnwrap(controller.window), page = try XCTUnwrap(engine.contentView(for: tab))
    controller.infobarStrips.reduceMotion = { true }
    engine.raiseInfobar(in: tab, message: "One", okTitle: "OK", cancelTitle: nil, isCloseable: false)
    _ = try XCTUnwrap(engine.askPermission(in: tab, kinds: [.notifications]))
    let strip = try XCTUnwrap(controller.infobarStrips.strip(for: tab))
    let card = try XCTUnwrap(controller.messageCards.panel(for: tab))

    XCTAssertTrue(controller.focusInfobarStrip(try key(KeyCode.f6), in: tab))
    XCTAssertEqual(card.keyboardFocusedControl?.accessibilityLabel(), "Block", "F6: the answer that grants nothing")
    card.root.keyDown(with: try key(KeyCode.f6))
    XCTAssertNil(card.keyboardFocusedControl)

    window.selectNextKeyView(page)
    XCTAssertEqual(strip.keyboardFocusedControl?.accessibilityLabel(), "OK")
    strip.stack.keyDown(with: try key(KeyCode.tab))
    XCTAssertNil(strip.keyboardFocusedControl)
    XCTAssertEqual(card.keyboardFocusedControl?.accessibilityLabel(), "Block", "the card stands below the strip")
    card.root.keyDown(with: try key(KeyCode.tab, shift: true))
    XCTAssertEqual(strip.keyboardFocusedControl?.accessibilityLabel(), "OK", "and back")
    strip.stack.keyDown(with: try key(KeyCode.tab))
    card.root.keyDown(with: try key(KeyCode.tab))
    card.root.keyDown(with: try key(KeyCode.tab))
    XCTAssertNil(card.keyboardFocusedControl)
    XCTAssertTrue(window.firstResponder === page)
    XCTAssertTrue(engine.permissionAnswers.isEmpty)
  }

  /// The find bar opened after the card moves it down in a narrow page, and closing it moves it back; the bar stays.
  func testTheFindBarMovesTheCardInANarrowPage() throws {
    controller.activate(node: first)
    let tab = try XCTUnwrap(controller.currentTab)
    _ = try XCTUnwrap(engine.askPermission(in: tab, kinds: [.notifications]))
    let card = try XCTUnwrap(controller.messageCards.panel(for: tab))
    let window = try XCTUnwrap(controller.window), page = try XCTUnwrap(engine.contentView(for: tab))
    window.setContentSize(NSSize(width: window.frame.width - page.bounds.width + 660, height: 700))
    window.contentView?.layoutSubtreeIfNeeded()
    XCTAssertLessThan(page.bounds.width, 728)
    let before = card.panel.frame

    XCTAssertTrue(controller.engineHost.perform(.find, disposition: .currentTab))
    window.contentView?.layoutSubtreeIfNeeded()
    let bar = try XCTUnwrap(controller.rootView.card.findBarView)
    let barFrame = window.convertToScreen(bar.convert(bar.bounds, to: nil))
    XCTAssertEqual(card.panel.frame.maxY, before.maxY - 44)
    XCTAssertEqual(card.panel.frame.maxY, barFrame.minY - 8, accuracy: 0.5)
    controller.findBar.close()
    XCTAssertEqual(card.panel.frame, before)
  }

  /// `move` puts the open question's answers elsewhere in the window: for half a second neither a click nor a key
  /// answers, so what was meant for one answer does not land on another.
  private func assertProtectedAgain(_ what: String, _ tab: TabID, _ card: MessagePanel, after move: () throws -> Void)
    throws {
    let question = try XCTUnwrap(card.question, what), before = card.panel.frame
    now += 1
    XCTAssertFalse(card.isProtected, "\(what): answerable before")
    try move()
    XCTAssertTrue(controller.messageCards.panel(for: tab) === card && card.question === question, "\(what): still up")
    XCTAssertNotEqual(card.panel.frame, before, "\(what): it moved")
    let answered = engine.permissionAnswers.count
    now += 0.49
    question.allowButton.performClick(nil)
    XCTAssertTrue(card.focusKeyboard(), what)
    card.root.keyDown(with: try key(KeyCode.returnKey))
    card.endKeyboard(returningToPage: false)
    XCTAssertEqual(engine.permissionAnswers.count, answered, "\(what): too soon")
    now += 0.02
    XCTAssertFalse(card.isProtected, "\(what): answerable again")
  }

  func testAStripThatMovesAnOpenQuestionProtectsItAgain() throws {
    controller.activate(node: first)
    controller.infobarStrips.reduceMotion = { true }
    let tab = try XCTUnwrap(controller.currentTab)
    let id = try XCTUnwrap(engine.askPermission(in: tab, kinds: [.geolocation]))
    let card = try XCTUnwrap(controller.messageCards.panel(for: tab))
    var strip: InfobarID?
    try assertProtectedAgain("a strip comes", tab, card) {
      strip = try XCTUnwrap(engine.raiseInfobar(in: tab, message: "One", okTitle: "OK", cancelTitle: nil))
    }
    try assertProtectedAgain("and goes", tab, card) { engine.removeInfobar(try XCTUnwrap(strip)) }
    card.question?.blockButton.performClick(nil)
    XCTAssertEqual(engine.permissionAnswers.map(\.id), [id])
  }

  func testTheFindBarThatMovesAnOpenQuestionProtectsItAgain() throws {
    controller.activate(node: first)
    let tab = try XCTUnwrap(controller.currentTab)
    _ = try XCTUnwrap(engine.askPermission(in: tab, kinds: [.geolocation]))
    let card = try XCTUnwrap(controller.messageCards.panel(for: tab))
    let window = try XCTUnwrap(controller.window), page = try XCTUnwrap(engine.contentView(for: tab))
    window.setContentSize(NSSize(width: window.frame.width - page.bounds.width + 660, height: 700))
    window.contentView?.layoutSubtreeIfNeeded()
    try assertProtectedAgain("the find bar comes", tab, card) {
      XCTAssertTrue(controller.engineHost.perform(.find, disposition: .currentTab))
      window.contentView?.layoutSubtreeIfNeeded()
    }
    try assertProtectedAgain("and goes", tab, card) { controller.findBar.close() }
  }

  /// A window that moves takes the answers along, and a refresh that changes nothing costs no click.
  func testAMovedWindowDoesNotProtectAnOpenQuestionAgain() throws {
    controller.activate(node: first)
    let tab = try XCTUnwrap(controller.currentTab)
    _ = try XCTUnwrap(engine.askPermission(in: tab, kinds: [.geolocation]))
    let card = try XCTUnwrap(controller.messageCards.panel(for: tab)), window = try XCTUnwrap(controller.window)
    now += 1
    window.setFrameOrigin(NSPoint(x: window.frame.minX + 40, y: window.frame.minY - 30))
    controller.messageCards.refresh()
    XCTAssertFalse(card.isProtected)
  }

  /// The card looks like its window, and its text starts where its stacked buttons do.
  func testTheCardFollowsItsWindowAndItsTextLinesUpWithTheButtons() throws {
    controller.window?.appearance = NSAppearance(named: .darkAqua)
    controller.activate(node: first)
    let tab = try XCTUnwrap(controller.currentTab)
    _ = try XCTUnwrap(engine.askPermission(in: tab, kinds: [.camera, .microphone]))
    let card = try XCTUnwrap(controller.messageCards.panel(for: tab)), question = try XCTUnwrap(card.question)
    XCTAssertEqual(card.root.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), .darkAqua)
    question.layoutSubtreeIfNeeded()
    let texts = question.subviews.compactMap { $0 as? NSTextField }.filter { !$0.isHidden && !$0.stringValue.isEmpty }
    XCTAssertFalse(texts.isEmpty)
    for text in texts {
      XCTAssertEqual(text.frame.minX + DialogSheetView.labelTextInset, MessageMetrics.padding, text.stringValue)
    }
    XCTAssertEqual(question.blockButton.convert(question.blockButton.bounds, to: question).minX, MessageMetrics.padding)
  }

  /// A page's dialog lies above the card, whichever came first.
  func testAPagesDialogLiesAboveTheCard() throws {
    controller.activate(node: first)
    let tab = try XCTUnwrap(controller.currentTab)
    controller.javaScriptDialogs.reduceMotion = { true }
    func assertDialogAbove(_ message: String) throws {
      let card = try XCTUnwrap(controller.messageCards.panel(for: tab)).panel
      let dialog = try XCTUnwrap(controller.javaScriptDialogs.panel(for: tab)).panel
      let order = (NSWindow.windowNumbers(options: []) ?? []).compactMap { number in
        number.intValue == card.windowNumber ? "card" : number.intValue == dialog.windowNumber ? "dialog" : nil
      }
      XCTAssertEqual(order, ["dialog", "card"], message)
    }
    _ = try XCTUnwrap(engine.askPermission(in: tab, kinds: [.camera]))
    engine.raiseDialog(in: tab, kind: .confirm, message: "Sure?")
    try assertDialogAbove("the card came first")
    engine.withdrawPermission(in: tab)
    _ = try XCTUnwrap(engine.askPermission(in: tab, kinds: [.camera]))
    try assertDialogAbove("the dialog came first")
  }

  func testAClosingWindowTakesItsPanelsDown() throws {
    controller.activate(node: first)
    let tab = try XCTUnwrap(controller.currentTab)
    _ = engine.askPermission(in: tab, kinds: [.camera])
    let panel = try XCTUnwrap(controller.messageCards.panel(for: tab))

    controller.window?.close()

    XCTAssertNil(panel.panel.parent)
    XCTAssertNil(controller.messageCards.panel(for: tab))
  }

  // MARK: Split View and Peek

  private func ask(_ tab: TabID, _ host: String) -> EngineEvent {
    .permissionRequested(PermissionRequest(
      id: PermissionRequestID(), tab: tab, origin: host, kinds: [.notifications], title: "\(host) wants to",
      items: ["Show notifications"], allowTitle: "Allow", allowThisTimeTitle: nil, blockTitle: "Block"))
  }

  private func screenFrame(of tab: TabID) throws -> NSRect {
    let page = try XCTUnwrap(engine.contentView(for: tab))
    return try XCTUnwrap(page.window).convertToScreen(page.convert(page.bounds, to: nil))
  }

  /// Each pane's question stands in its own pane, and F6 in a pane goes to that pane's.
  func testEachSplitPaneHasItsOwnQuestion() throws {
    var sidebar = SidebarModel.Sidebar()
    let space = sidebar.addSpace(title: "Work")
    let split = try sidebar.addSplit(orientation: .horizontal, widthFactors: [0.5, 0.5], in: .today(space))
    let panes = try ["a", "b"].map {
      try sidebar.addTab(url: URL(string: "https://example.com/\($0)")!, title: $0, in: .split(split))
    }
    controller.close()
    controller = ShellWindowController(engine: engine, sidebar: ModelSidebarSource(sidebar: sidebar, now: { .now }))
    controller.window?.setFrame(NSRect(x: 100, y: 100, width: 1200, height: 800), display: false)
    controller.showWindow(nil)
    controller.messageCards.reduceMotion = { true }
    controller.activate(node: panes[0])
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    let tabs = try panes.map { try XCTUnwrap(controller.engineTab(of: $0)) }
    for (tab, host) in zip(tabs, ["a.example", "b.example"]) { controller.messageCards.handle(ask(tab, host)) }

    let cards = try tabs.map { try XCTUnwrap(controller.messageCards.panel(for: $0)) }
    for (tab, card) in zip(tabs, cards) {
      XCTAssertTrue(try screenFrame(of: tab).contains(card.panel.frame), "inside its own pane")
    }
    XCTAssertTrue(controller.focusInfobarStrip(try key(KeyCode.f6), in: tabs[1]))
    XCTAssertNotNil(cards[1].keyboardFocusedControl)
    XCTAssertNil(cards[0].keyboardFocusedControl)
  }

  /// A Peek covers the page it came from: that page's question waits, the Peek's own shows inside the Peek, and the
  /// first comes back when the Peek closes.
  func testThePageUnderAPeekKeepsItsQuestionBack() throws {
    controller.activate(node: first)
    let source = try XCTUnwrap(controller.currentTab)
    controller.peek.reduceMotion = { true }
    controller.peek.animator.drivesDisplayLink = false
    controller.peek.open(URL(string: "https://peeked.example/")!, from: source)
    controller.peek.animator.settleNow()
    let peeked = try XCTUnwrap(controller.peek.session?.tab)
    controller.window?.contentView?.layoutSubtreeIfNeeded()

    controller.messageCards.handle(ask(source, "source.example"))
    XCTAssertNil(controller.messageCards.panel(for: source), "nothing over the Peek that is not the Peek's")
    controller.messageCards.handle(ask(peeked, "peeked.example"))
    let card = try XCTUnwrap(controller.messageCards.panel(for: peeked))
    XCTAssertTrue(try screenFrame(of: peeked).contains(card.panel.frame), "inside the Peek")
    XCTAssertTrue(controller.focusInfobarStrip(try key(KeyCode.f6), in: peeked))
    XCTAssertNotNil(card.keyboardFocusedControl)

    controller.peek.close(.control)
    XCTAssertNil(controller.messageCards.panel(for: peeked), "gone as the Peek starts to close")
    controller.peek.animator.settleNow()
    XCTAssertNil(controller.peek.session)
    XCTAssertNil(controller.messageCards.panel(for: peeked), "and stays gone")
    XCTAssertEqual(controller.messageCards.panel(for: source)?.question?.request.origin, "source.example")
  }

  /// A page that is showing its question when the Peek opens takes it down.
  func testAPeekTakesTheQuestionUnderItDown() throws {
    controller.activate(node: first)
    let source = try XCTUnwrap(controller.currentTab)
    controller.messageCards.handle(ask(source, "source.example"))
    XCTAssertNotNil(controller.messageCards.panel(for: source))
    controller.peek.open(URL(string: "https://peeked.example/")!, from: source)
    XCTAssertNil(controller.messageCards.panel(for: source))
  }
}
