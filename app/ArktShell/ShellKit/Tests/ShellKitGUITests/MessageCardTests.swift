import AppKit
import EngineAPI
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// The message card, its queue and the status lines over a page (#1197, design/look-2027/README.md, group 4), with the
/// infobars drawn as cards, as they will be once the engine reserves no height for them.
@MainActor
final class MessageCardTests: XCTestCase {
  private var window: NSWindow!
  private var page: NSView!
  private var engine: InMemoryEngine!
  private var tab: TabID!
  private var presenter: MessagePresenter!
  private var observation: EngineObservation?
  private var now: TimeInterval = 100
  private var findBarShows = false
  private var pageFocused = 0
  private var pageEdges: [PageFocusEdge] = []
  private var announced: [String] = []

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    window = NSWindow(contentRect: NSRect(x: 60, y: 200, width: 980, height: 500), styleMask: [.titled],
                      backing: .buffered, defer: false)
    page = NSView(frame: NSRect(x: 0, y: 0, width: 980, height: 500))
    window.contentView = page
    window.orderFront(nil)
    engine = InMemoryEngine()
    let engineWindow = engine.createWindow(host: StubWindowHost())
    tab = engine.createTab(url: URL(string: "arkt-test://example.com/Cards")!, in: engineWindow)
    engine.activateTab(tab)
    presenter = MessagePresenter(engine: engine, showsInfobars: true, anchor: { [unowned self] _ in page },
                                 windowIsVisible: { _ in true })
    presenter.reduceMotion = { true }
    presenter.clock = { [unowned self] in now }
    presenter.isOnScreen = { true }
    presenter.findBarShows = { [unowned self] _ in findBarShows }
    presenter.announce = { [unowned self] _, message, _ in announced.append(message) }
    presenter.focusPage = { [unowned self] _ in pageFocused += 1 }
    presenter.focusPageAtEdge = { [unowned self] _, edge in pageEdges.append(edge) }
    observation = engine.observe { [unowned self] in presenter.handle($0) }
  }

  // Synchronous: inside an async tearDown the turns of the run loop never run the fade's completion.
  override func tearDown() {
    let window: NSWindow? = window
    waitUntil("the closed cards faded out") {
      !(window?.childWindows ?? []).contains { $0 is InfobarWindow && $0.contentView?.alphaValue == 0 }
    }
  }

  override func tearDown() async throws {
    observation?.cancel()
    presenter.closeAll()
    window.isReleasedWhenClosed = false
    window.close()
    presenter = nil
    page = nil
    window = nil
    engine = nil
  }

  private func panel() throws -> MessagePanel { try XCTUnwrap(presenter.panel(for: tab)) }

  private func press(_ keyCode: UInt16, shift: Bool = false) throws {
    let event = try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: shift ? [.shift] : [], timestamp: 0, windowNumber: 0,
      context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode))
    try panel().root.keyDown(with: event)
  }

  private func focused() throws -> String? { try panel().keyboardFocusedControl?.accessibilityLabel() }

  // MARK: Queue

  func testAQuestionReplacesAMessageWhichComesBackProtected() throws {
    let message = try XCTUnwrap(engine.raiseInfobar(in: tab, message: "Reload?"))
    engine.raiseInfobar(in: tab, message: "Second")
    let panel = try panel()
    XCTAssertEqual(panel.message?.infobar.id, message)
    XCTAssertEqual(panel.card?.countText, "1 of 2")
    XCTAssertEqual(panel.message?.accessibilityValue() as? String, "1 of 2")

    _ = try XCTUnwrap(engine.askPermission(in: tab, kinds: [.notifications]))
    XCTAssertTrue(try self.panel() === panel, "the same panel shows the next card")
    XCTAssertEqual(panel.question?.countText, "1 of 3")
    now += 0.51
    panel.question?.blockButton.performClick(nil)
    XCTAssertEqual(engine.permissionAnswers.map(\.choice), [.block])
    XCTAssertEqual(panel.message?.infobar.id, message, "the message comes back after the question")

    panel.message?.okButton?.performClick(nil)
    XCTAssertTrue(engine.infobarActions.isEmpty, "a click meant for the old card does not reach the new one")
    now += 0.51
    panel.message?.okButton?.performClick(nil)
    XCTAssertEqual(engine.infobarActions.map(\.0), [message])
    XCTAssertEqual(panel.message?.infobar.message, "Second")
    XCTAssertNil(panel.card?.countText)
    XCTAssertEqual(announced.filter { $0 == "Reload?" }.count, 1, "said once")
    XCTAssertEqual(announced.last, "Second", "a waiting message is said when its turn comes")
  }

  func testAnOpenQuestionStaysWhenAMessageComes() throws {
    let ask = try XCTUnwrap(engine.askPermission(in: tab, kinds: [.camera]))
    now += 1
    let card = try XCTUnwrap(try panel().question)
    engine.raiseInfobar(in: tab, message: "Later")
    XCTAssertTrue(try panel().question === card)
    XCTAssertFalse(try panel().isProtected, "the same card stays answerable")
    card.allowButton.performClick(nil)
    XCTAssertEqual(engine.permissionAnswers.map(\.id), [ask])
  }

  /// Two answers that just fit side by side stand one above the other once the count needs its room.
  func testACountThatStacksTheAnswersProtectsThemAgain() throws {
    let room = MessageMetrics.cardWidth - 2 * MessageMetrics.padding
    var title = "Allow"
    func width(_ title: String) -> CGFloat {
      let buttons = [title, "Block"].map { ArchivePillButton(style: .neutral, title: $0, metrics: .normal) }
      return ButtonGroup(cancel: buttons[1], action: buttons[0]).rowWidth
    }
    while width(title + "i") <= room { title += "i" }
    presenter.handle(.permissionRequested(PermissionRequest(
      id: PermissionRequestID(), tab: tab, origin: "a.example", kinds: [.notifications], title: "a.example wants to",
      items: ["Show notifications"], allowTitle: title, allowThisTimeTitle: nil, blockTitle: "Block")))
    let panel = try panel(), card = try XCTUnwrap(panel.question)
    XCTAssertEqual(card.allowButton.frame.minY, card.blockButton.frame.minY)
    now += 1
    XCTAssertFalse(panel.isProtected)
    engine.raiseInfobar(in: tab, message: "Later")
    XCTAssertNotEqual(card.allowButton.frame.minY, card.blockButton.frame.minY)
    XCTAssertTrue(panel.isProtected, "another answer may be under the pointer")
    now += 0.51
    XCTAssertFalse(panel.isProtected)
  }

  /// The second click of a double click in what covered the card must not answer it.
  func testACardThatWasCoveredStartsItsHalfSecondAgain() throws {
    _ = try XCTUnwrap(engine.askPermission(in: tab, kinds: [.camera]))
    let panel = try panel()
    let card = try XCTUnwrap(panel.question)
    let place = panel.panel.convertToScreen(card.convert(card.bounds, to: nil))
    func cover(_ frame: NSRect, ignoresMouse: Bool = false) -> NSWindow {
      let cover = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
      cover.isReleasedWhenClosed = false
      cover.level = .popUpMenu
      cover.ignoresMouseEvents = ignoresMouse
      cover.orderFront(nil)
      return cover
    }
    now += 0.51
    XCTAssertFalse(panel.isProtected)

    cover(NSRect(x: place.maxX + 40, y: place.minY, width: 80, height: 40)).close()
    XCTAssertFalse(panel.isProtected, "it lay beside the card")
    cover(place, ignoresMouse: true).close()
    XCTAssertFalse(panel.isProtected, "it took no clicks")

    cover(place).close()
    XCTAssertTrue(panel.isProtected)
    card.allowButton.performClick(nil)
    XCTAssertNotNil(presenter.pending[tab], "nothing is answered")
    now += 0.51
    XCTAssertFalse(panel.isProtected)

    NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: NSMenu())
    XCTAssertTrue(panel.isProtected)
    now += 0.51
    XCTAssertFalse(panel.isProtected)

    for parent in [ShellWindow(contentRect: place), LittleArktWindow(contentRect: place)] as [NSWindow] {
      parent.orderFront(nil)
      let list = cover(place)
      parent.addChildWindow(list, ordered: .above)
      list.orderOut(nil)
      XCTAssertTrue(panel.isProtected, "a list that is only ordered out")
      now += 0.51
      XCTAssertFalse(panel.isProtected)
      list.close()
      now += 0.51
      parent.close()
      now += 0.51
    }
    card.allowButton.performClick(nil)
    XCTAssertNil(presenter.pending[tab], "it answers again")
  }

  /// The command bar and the lookup bar only hide, and a sheet is ordered out: none of them closes.
  func testBarsAndSheetsOverTheCardStartItsHalfSecondAgainWhenTheyGo() throws {
    _ = try XCTUnwrap(engine.askPermission(in: tab, kinds: [.camera]))
    let panel = try panel()
    let card = try XCTUnwrap(panel.question)
    let place = panel.panel.convertToScreen(card.convert(card.bounds, to: nil))
    let bar = CommandBarController(parent: window)
    defer { bar.invalidate() }
    let lookup = LittleArktLookupPanel()
    defer { lookup.close() }
    let sheet = DialogSheet(content: .crashReportAsk)
    let covers: [(String, @MainActor () -> Void, @MainActor () -> Void)] = [
      ("command bar", { bar.show(.newTab); bar.panel.setFrame(place, display: false) }, { bar.hide() }),
      ("lookup bar", { lookup.setFrame(place, display: false); lookup.orderFront(nil); lookup.isPresented = true },
       { lookup.isPresented = false }),
      ("sheet", { [unowned self] in sheet.begin(on: window) }, { sheet.dismiss() }),
    ]
    for (name, show, hide) in covers {
      show()
      now += 0.51
      XCTAssertFalse(panel.isProtected, name)
      hide()
      XCTAssertTrue(panel.isProtected, name)
      card.allowButton.performClick(nil)
      XCTAssertNotNil(presenter.pending[tab], "\(name): nothing is answered")
    }
  }

  /// With Reduce Motion the card still fades out; only a key takes it down at once.
  func testAClickedAnswerFadesTheCardOutAlsoWithReduceMotion() throws {
    _ = try XCTUnwrap(engine.askPermission(in: tab, kinds: [.camera]))
    let panel = try panel()
    now += 0.51
    panel.question?.blockButton.performClick(nil)
    XCTAssertNotNil(panel.panel.parent, "it fades")
    XCTAssertNotNil(panel.root.layer?.animation(forKey: PopoverMotion.fadeKey))
    XCTAssertTrue(panel.isProtected)
    waitUntil("the card is gone") { panel.panel.parent == nil }
  }

  func testTheNextCardsEdgeShowsSevenBelow() throws {
    engine.raiseInfobar(in: tab, message: "One")
    let alone = try panel().panel.frame.height
    engine.raiseInfobar(in: tab, message: "Two")
    let panel = try panel()
    XCTAssertEqual(panel.panel.frame.maxY, window.convertToScreen(page.frame).maxY - 12, "the top stays")
    XCTAssertEqual(panel.panel.frame.height, alone + 7)
  }

  func testNothingShowsInHTMLFullscreenAndTheListIsKept() throws {
    engine.raiseInfobar(in: tab, message: "One")
    _ = try XCTUnwrap(engine.askPermission(in: tab, kinds: [.camera]))
    engine.setTabFullscreen(tab, true)
    XCTAssertNil(presenter.panel(for: tab))
    XCTAssertTrue(engine.permissionAnswers.isEmpty)
    engine.setTabFullscreen(tab, false)
    XCTAssertNotNil(try panel().question)
    XCTAssertTrue(try panel().isProtected)
    XCTAssertEqual(try panel().card?.countText, "1 of 2")
  }

  // MARK: Layout

  func testTwoAnswersThatFitStandSideBySide() throws {
    _ = try XCTUnwrap(engine.askPermission(in: tab, kinds: [.notifications]))
    let card = try XCTUnwrap(try panel().question)
    XCTAssertNil(card.allowThisTimeButton)
    XCTAssertEqual(card.allowButton.frame.maxX, card.bounds.width - 16)
    XCTAssertEqual(card.blockButton.frame.maxX, card.allowButton.frame.minX - 8)
    XCTAssertEqual(card.bounds.height, card.allowButton.frame.maxY + 16)
    XCTAssertEqual(card.keyboardControls, [card.blockButton, card.allowButton])
    for button in card.keyboardControls { XCTAssertEqual((button as? ArchivePillButton)?.style, .neutral) }
  }

  func testAMessageShowsItsWholeTextAndItsCloseButtonInTheCorner() throws {
    let text = String(repeating: "To apply your updated settings to this site, reload this page. ", count: 4)
    engine.raiseInfobar(in: tab, message: text, kind: .reload, okTitle: "Reload", cancelTitle: nil)
    let card = try XCTUnwrap(try panel().message)
    XCTAssertEqual(card.iconView.frame, NSRect(x: 16, y: 16, width: 20, height: 20))
    XCTAssertEqual(card.message.frame.minX, 46)
    XCTAssertGreaterThan(card.message.frame.height, 4 * 17 - 1)
    let close = try XCTUnwrap(card.closeButton), ok = try XCTUnwrap(card.okButton)
    XCTAssertEqual(close.frame.maxX, card.bounds.width - 8)
    XCTAssertEqual(close.frame.minY, 8)
    XCTAssertLessThanOrEqual(card.message.frame.maxX, close.frame.minX)
    XCTAssertEqual(ok.frame.minY, card.message.frame.maxY + 14)
    XCTAssertEqual(ok.frame.maxX, card.bounds.width - 16)
  }

  /// Tab sharing, with both buttons, at 480: the buttons take a second line rather than leave the text too little.
  func testTheSharingLineFitsANarrowPage() throws {
    window.setContentSize(NSSize(width: 480, height: 500))
    let long = "Sharing this tab to a-very-long-meeting-name.example"
    engine.raiseInfobar(in: tab, message: long, okTitle: "Stop sharing", cancelTitle: "Share this tab instead",
                        isCloseable: false)
    let line = try XCTUnwrap(try panel().statusLines.first)
    let ok = try XCTUnwrap(line.okButton), cancel = try XCTUnwrap(line.cancelButton)
    XCTAssertNil(try panel().card, "it is not a card")
    XCTAssertLessThanOrEqual(line.frame.width, 456)
    XCTAssertEqual(line.frame.height, 68)
    XCTAssertGreaterThanOrEqual(ok.frame.minY, 36)
    XCTAssertEqual(ok.frame.maxX, line.frame.width - 4)
    XCTAssertEqual(cancel.frame.maxX, ok.frame.minX - 8)
    XCTAssertGreaterThanOrEqual(cancel.frame.minX, 0)
    XCTAssertEqual(line.message.toolTip, long)
    XCTAssertEqual(ok.ringGap, 1)
  }

  func testAShortStatusLineIsAsWideAsItNeedsAndTwoStackAboveTheCard() throws {
    engine.raiseInfobar(in: tab, message: "Sharing", okTitle: "Stop", cancelTitle: nil, isCloseable: false)
    engine.raiseInfobar(in: tab, message: "Automated", kind: .automation, okTitle: nil, cancelTitle: nil)
    engine.raiseInfobar(in: tab, message: "Hello")
    let panel = try panel()
    XCTAssertEqual(panel.statusLines.map(\.infobar.message), ["Sharing", "Automated"])
    XCTAssertEqual(panel.statusLines.map(\.frame.height), [36, 36])
    for line in panel.statusLines {
      XCTAssertLessThan(line.frame.width, 320)
      XCTAssertGreaterThanOrEqual(line.message.frame.width, line.message.naturalWidth - 1, "the text is whole")
    }
    let tops = (panel.statusLines as [NSView] + [try XCTUnwrap(panel.message)])
      .map { $0.convert($0.bounds, to: panel.root).minY }
    XCTAssertEqual(tops, [0, 44, 88])
  }

  func testTheCardGoesBelowTheFindBarOnlyInANarrowPage() throws {
    _ = try XCTUnwrap(engine.askPermission(in: tab, kinds: [.notifications]))
    for (width, down) in [(480, 44), (535, 44), (655, 44), (980, 0)] as [(CGFloat, CGFloat)] {
      window.setContentSize(NSSize(width: width, height: 500))
      for shows in [true, false] {
        findBarShows = shows
        presenter.refresh()
        let anchor = window.convertToScreen(page.convert(page.bounds, to: nil))
        XCTAssertEqual(try panel().panel.frame.maxY, anchor.maxY - 12 - (shows ? down : 0), "\(width) \(shows)")
        XCTAssertEqual(try panel().panel.frame.minX, anchor.minX + 12)
      }
    }
  }

  // MARK: Keyboard

  func testF6StartsAtTheAnswerThatGrantsNothingAndTabWalksEverythingTopToBottom() throws {
    engine.raiseInfobar(in: tab, message: "Sharing", okTitle: "Stop", cancelTitle: nil, isCloseable: false)
    _ = try XCTUnwrap(engine.askPermission(in: tab, kinds: [.geolocation]))
    XCTAssertTrue(presenter.focusCard(of: tab, holding: nil))
    XCTAssertEqual(try focused(), "Never allow", "not an answer that allows")
    XCTAssertTrue(try panel().question?.blockButton.keyboardFocusRing.isFocused == true)
    try press(KeyCode.tab, shift: true)
    XCTAssertEqual(try focused(), "Allow this time")
    try press(KeyCode.tab, shift: true)
    XCTAssertEqual(try focused(), "Allow while visiting the site")
    try press(KeyCode.tab)
    try press(KeyCode.tab)
    XCTAssertEqual(try focused(), "Never allow")
    try press(KeyCode.tab)
    XCTAssertEqual(pageEdges, [.first], "past the last control: the page's first element")
    XCTAssertNil(try focused())

    XCTAssertTrue(presenter.focusCard(of: tab, at: .first))
    XCTAssertEqual(try focused(), "Stop", "the status line stands above the card")
    try press(KeyCode.tab, shift: true)
    XCTAssertEqual(pageEdges, [.first, .last])
    XCTAssertTrue(presenter.focusCard(of: tab, at: .last))
    try press(KeyCode.f6)
    XCTAssertEqual(pageFocused, 1)
    XCTAssertTrue(engine.permissionAnswers.isEmpty)
  }

  func testAKeyDoesNotAnswerDuringTheProtection() throws {
    _ = try XCTUnwrap(engine.askPermission(in: tab, kinds: [.geolocation]))
    XCTAssertTrue(presenter.focusCard(of: tab, holding: nil))
    for key in [KeyCode.returnKey, KeyCode.space, KeyCode.enter] { try press(key) }
    XCTAssertTrue(engine.permissionAnswers.isEmpty)
    now += 0.51
    try press(KeyCode.returnKey)
    XCTAssertEqual(engine.permissionAnswers.map(\.choice), [.block], "F6 and Return allow nothing")
    XCTAssertEqual(pageFocused, 1, "the page has the keyboard again")
  }

  func testEscapeEndsAQuestionAndOnlyLeavesAMessage() throws {
    engine.raiseInfobar(in: tab, message: "Hello")
    _ = try XCTUnwrap(engine.askPermission(in: tab, kinds: [.geolocation]))
    XCTAssertTrue(presenter.focusCard(of: tab, holding: nil))
    try press(KeyCode.escape)
    XCTAssertEqual(engine.permissionAnswers.map(\.choice), [.dismiss])
    XCTAssertEqual(try focused(), "OK", "the keyboard goes to the message that came back")
    try press(KeyCode.escape)
    XCTAssertEqual(pageFocused, 1)
    XCTAssertNotNil(try panel().message, "a message stays")
    XCTAssertTrue(engine.infobarActions.isEmpty)
  }

  func testVoiceOversOrderIsTheLayoutsOrder() throws {
    _ = try XCTUnwrap(engine.askPermission(in: tab, kinds: [.geolocation]))
    let card = try XCTUnwrap(try panel().question)
    let children = (card.accessibilityChildren() ?? []).map { $0 as AnyObject }
    let stack = [card.allowButton, try XCTUnwrap(card.allowThisTimeButton), card.blockButton]
    XCTAssertEqual(children.map(ObjectIdentifier.init),
                   stack.flatMap(\.listedAccessibilityElements).map { ObjectIdentifier($0 as AnyObject) })
  }

  /// The Captured Surface Control button (#931) stands before the answers of the sharing line, goes when the page is
  /// too narrow for all three, and asks the window for the page info.
  func testTheSharingLineHasTheSurfaceControlButtonWhereItFits() throws {
    var asked: [TabID] = []
    presenter.showSiteControls = { asked.append($0) }
    engine.raiseInfobar(in: tab, message: "Sharing this tab to meet.example", okTitle: "Stop sharing",
                        cancelTitle: "Share this tab instead", isCloseable: false,
                        surfaceControl: InfobarButton(title: "Scrolling and zooming"))
    let line = try XCTUnwrap(try panel().statusLines.first)
    let button = try XCTUnwrap(line.surfaceControlButton), cancel = try XCTUnwrap(line.cancelButton)
    XCTAssertFalse(button.isHidden)
    XCTAssertEqual(cancel.frame.minX, button.frame.maxX + 8)
    XCTAssertGreaterThanOrEqual(button.frame.minX, 0)
    button.performClick(nil)
    XCTAssertEqual(asked, [tab])
    XCTAssertTrue(engine.infobarActions.isEmpty)

    window.setContentSize(NSSize(width: 380, height: 500))
    presenter.refresh()
    XCTAssertTrue(button.isHidden)
    XCTAssertGreaterThanOrEqual(cancel.frame.minX, 0)
  }

  /// The keyboard is on the button when the page becomes too narrow for it: it goes to where the line starts, though a
  /// question is up too, and the keys still work.
  func testTheKeyboardStaysInTheSharingLineWhenItsButtonIsHidden() throws {
    engine.raiseInfobar(in: tab, message: "Sharing this tab to meet.example", okTitle: "Stop sharing",
                        cancelTitle: "Share this tab instead", isCloseable: false,
                        surfaceControl: InfobarButton(title: "Scrolling and zooming"))
    _ = try XCTUnwrap(engine.askPermission(in: tab, kinds: [.geolocation]))
    XCTAssertTrue(presenter.focusCard(of: tab, at: .first))
    XCTAssertEqual(try focused(), "Scrolling and zooming")

    window.setContentSize(NSSize(width: 380, height: 500))
    presenter.refresh()
    XCTAssertEqual(try focused(), "Stop sharing")
    try press(KeyCode.tab, shift: true)
    XCTAssertEqual(try focused(), "Share this tab instead")
    window.setContentSize(NSSize(width: 980, height: 500))
    presenter.refresh()
    XCTAssertEqual(try focused(), "Share this tab instead")
    try press(KeyCode.space)
    XCTAssertEqual(engine.infobarActions.map(\.action), [.cancel])
  }
}
