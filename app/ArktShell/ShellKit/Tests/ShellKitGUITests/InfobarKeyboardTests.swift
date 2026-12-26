import AppKit
import EngineAPI
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// F6 into a tab's infobar strip (#478, maintainer decision 2026-11-13): F6 from the page puts the keyboard on the
/// strip's OK button; Tab and Shift-Tab go through every control of every row, Left and Right along the row, Up and
/// Down between rows; Return, Enter and Space press; Esc and F6 give the keyboard back to the page. The strip never
/// takes the keyboard on its own, and its keys go to the strip, not to a focused field. Tab past the page's last element
/// reaches the strip's first control and Shift-Tab before its first element the strip's last; Tab or Shift-Tab off an
/// end of the strip enters the page at its first or last element (#930). Keys are delivered to the strip's stack view in
/// the process; nothing is posted to the system.
/// A browser window stand-in that records the window commands instead of closing, minimizing, zooming or going full
/// screen, and enables them for the menu.
@MainActor
private final class RecordingWindow: NSWindow {
  var actions: [Selector] = []
  var validated: [Selector] = []
  override func performClose(_ sender: Any?) { actions.append(#selector(performClose(_:))) }
  override func performMiniaturize(_ sender: Any?) { actions.append(#selector(performMiniaturize(_:))) }
  override func performZoom(_ sender: Any?) { actions.append(#selector(performZoom(_:))) }
  override func toggleFullScreen(_ sender: Any?) { actions.append(#selector(toggleFullScreen(_:))) }
  override func validateMenuItem(_ item: NSMenuItem) -> Bool {
    if let action = item.action { validated.append(action) }
    return true
  }
}

/// A view the window's key view loop can select, as a page's view can.
private final class KeyView: NSView {
  override var acceptsFirstResponder: Bool { true }
  override var canBecomeKeyView: Bool { true }
}

@MainActor
private final class Sent {
  var actions: [InfobarAction] = []
}

@MainActor
final class InfobarKeyboardTests: XCTestCase {
  private var window: RecordingWindow!
  private var page: NSView!
  private var field: NSTextField!
  private var engine: InMemoryEngine!
  private var tab: TabID!
  private var presenter: InfobarPresenter!
  private var observation: EngineObservation?
  /// The tabs whose page the presenter gave the keyboard back to, in order.
  private var pageFocused: [TabID] = []
  /// The tabs whose page the presenter entered at an end by Tab or Shift-Tab (#930), in order.
  private var pageEdges: [(TabID, PageFocusEdge)] = []

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    window = RecordingWindow(contentRect: NSRect(x: 200, y: 200, width: 700, height: 500), styleMask: [.titled],
                      backing: .buffered, defer: false)
    page = NSView(frame: NSRect(x: 0, y: 0, width: 700, height: 500))
    field = NSTextField(frame: NSRect(x: 20, y: 20, width: 200, height: 24))
    page.addSubview(field)
    window.contentView = page
    window.orderFront(nil)
    engine = InMemoryEngine()
    let engineWindow = engine.createWindow(host: StubWindowHost())
    tab = engine.createTab(url: URL(string: "arkt-test://example.com/Keyboard")!, in: engineWindow)
    engine.activateTab(tab)
    presenter = InfobarPresenter(engine: engine, anchor: { [unowned self] _ in page }, windowIsVisible: { _ in true })
    presenter.reduceMotion = { true }
    presenter.announce = { _, _ in }
    presenter.focusPage = { [unowned self] tab in pageFocused.append(tab) }
    presenter.focusPageAtEdge = { [unowned self] tab, edge in pageEdges.append((tab, edge)) }
    observation = engine.observe { [unowned self] in presenter.handle($0) }
  }

  // XCTest keeps each test case object until the run ends: release the windows too, not only hide them (#805).
  override func tearDown() async throws {
    observation?.cancel()
    presenter.closeAll()
    window.isReleasedWhenClosed = false
    window.close()
    presenter = nil
    field = nil
    page = nil
    window = nil
    engine = nil
  }

  private func strip() throws -> InfobarPanel { try XCTUnwrap(presenter.strip(for: tab)) }

  /// A key down for the strip, delivered the way the strip's window delivers it to its first responder.
  private func press(_ keyCode: UInt16, _ characters: String = "", shift: Bool = false) throws {
    let event = try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: shift ? [.shift] : [], timestamp: 0,
      windowNumber: try strip().panel.windowNumber, context: nil, characters: characters,
      charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
    try strip().stack.keyDown(with: event)
  }

  private enum Key {
    static let tab: UInt16 = 48, returnKey: UInt16 = 36, enter: UInt16 = 76, space: UInt16 = 49
    static let escape: UInt16 = 53, f6: UInt16 = 97
    static let left: UInt16 = 123, right: UInt16 = 124, down: UInt16 = 125, up: UInt16 = 126
  }

  /// The title or label of the control the keyboard is on.
  private func focused() throws -> String? {
    guard let control = try strip().keyboardFocusedControl else { return nil }
    return control.accessibilityLabel()
  }

  /// The controls whose focus ring is on, by label, across the strip.
  private func rings() throws -> [String] {
    try strip().rows.flatMap { row in
      [row.linkButton, row.okButton, row.cancelButton, row.closeButton].compactMap { $0 }
        .filter { InfobarRowView.ring(of: $0)?.isFocused == true }
        .compactMap { $0.accessibilityLabel() }
    }
  }

  // MARK: In and out

  func testTheStripTakesNoKeyboardUntilF6() throws {
    engine.raiseInfobar(in: tab, message: "One")
    XCTAssertNil(try strip().keyboardFocus)
    XCTAssertFalse(try strip().stack.acceptsFirstResponder, "the stack refuses the keyboard on its own")
    XCTAssertEqual(try rings(), [])
  }

  func testF6PutsTheKeyboardOnOKAndOnlyThereIsARing() throws {
    engine.raiseInfobar(in: tab, message: "One")
    XCTAssertTrue(presenter.focusStrip(of: tab, holding: nil))
    XCTAssertEqual(try focused(), "OK")
    XCTAssertEqual(try rings(), ["OK"])
    XCTAssertTrue(try strip().panel.firstResponder === (try strip().stack), "keys go to the strip's controller")
  }

  func testEscGivesTheKeyboardBackToThePage() throws {
    engine.raiseInfobar(in: tab, message: "One")
    presenter.focusStrip(of: tab, holding: nil)
    try press(Key.escape, "\u{1b}")
    XCTAssertNil(try strip().keyboardFocus)
    XCTAssertEqual(try rings(), [])
    XCTAssertEqual(pageFocused, [tab])
    XCTAssertFalse(try strip().stack.acceptsFirstResponder)
  }

  func testF6AgainGivesTheKeyboardBackToThePage() throws {
    engine.raiseInfobar(in: tab, message: "One")
    presenter.focusStrip(of: tab, holding: nil)
    try press(Key.f6)
    XCTAssertNil(try strip().keyboardFocus)
    XCTAssertEqual(pageFocused, [tab])
  }

  func testWithoutANamedTabTheTabWhosePageHoldsTheKeyboardIsFound() throws {
    engine.raiseInfobar(in: tab, message: "One")
    XCTAssertFalse(presenter.focusStrip(of: nil, holding: window), "the keyboard is not in a page: nothing")
    XCTAssertNil(try strip().keyboardFocus)
    XCTAssertTrue(presenter.focusStrip(of: nil, holding: field), "a field inside the page counts as the page")
    XCTAssertEqual(try focused(), "OK")
  }

  func testATabWithoutAStripOrWithNothingToReachKeepsTheKeyboard() throws {
    XCTAssertFalse(presenter.focusStrip(of: tab, holding: nil), "no infobar")
    engine.raiseInfobar(in: tab, message: "Note", okTitle: nil, cancelTitle: nil, isCloseable: false)
    XCTAssertFalse(presenter.focusStrip(of: tab, holding: nil), "an infobar with no control")
    XCTAssertNil(try strip().keyboardFocus)
  }

  // MARK: Moving

  func testTabAndShiftTabGoThroughEveryControlOfEveryRow() throws {
    engine.raiseInfobar(in: tab, message: "One")
    engine.raiseInfobar(in: tab, message: "Two", cancelTitle: nil)
    presenter.focusStrip(leaving: field, reverse: false)
    var order: [String?] = [try focused()]
    for _ in 0..<4 {
      try press(Key.tab, "\t")
      order.append(try focused())
    }
    XCTAssertEqual(order, ["Cancel", "OK", "Close", "OK", "Close"], "row one, then row two")
    XCTAssertEqual(try strip().keyboardFocus?.id, try strip().rows[1].infobar.id)
    try press(Key.tab, "\t", shift: true)
    XCTAssertEqual(try focused(), "OK")
    try press(Key.tab, "\t", shift: true)
    XCTAssertEqual(try focused(), "Close")
    XCTAssertEqual(try strip().keyboardFocus?.id, try strip().rows[0].infobar.id, "Shift-Tab goes back a row")
    XCTAssertEqual(try rings(), ["Close"])
  }

  // MARK: Tab between the page and the strip (#930)

  func testTabPastThePagesLastElementPutsTheKeyboardOnTheStripsFirstControl() throws {
    engine.raiseInfobar(in: tab, message: "One")
    engine.raiseInfobar(in: tab, message: "Two", cancelTitle: nil)
    XCTAssertTrue(presenter.focusStrip(leaving: field, reverse: false))
    XCTAssertEqual(try focused(), "Cancel")
    XCTAssertEqual(try strip().keyboardFocus?.id, try strip().rows[0].infobar.id)
    XCTAssertEqual(try rings(), ["Cancel"])
    XCTAssertTrue(try strip().panel.firstResponder === (try strip().stack), "keys go to the strip's controller")
  }

  func testShiftTabBeforeThePagesFirstElementPutsTheKeyboardOnTheStripsLastControl() throws {
    engine.raiseInfobar(in: tab, message: "One")
    engine.raiseInfobar(in: tab, message: "Two", cancelTitle: nil)
    XCTAssertTrue(presenter.focusStrip(leaving: page, reverse: true))
    XCTAssertEqual(try focused(), "Close")
    XCTAssertEqual(try strip().keyboardFocus?.id, try strip().rows[1].infobar.id)
    XCTAssertEqual(try rings(), ["Close"])
  }

  func testTabOutOfAPageWithoutAStripKeepsTodaysBehaviour() throws {
    XCTAssertFalse(presenter.focusStrip(leaving: field, reverse: false), "no infobar: the window's key view loop")
    engine.raiseInfobar(in: tab, message: "Note", okTitle: nil, cancelTitle: nil, isCloseable: false)
    XCTAssertFalse(presenter.focusStrip(leaving: field, reverse: true), "an infobar with no control")
    XCTAssertNil(try strip().keyboardFocus)
    XCTAssertEqual(pageEdges.count, 0)
  }

  func testTabFromOutsideAnyPageIsNotTheStrips() throws {
    engine.raiseInfobar(in: tab, message: "One")
    let outside = NSView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
    window.contentView?.superview?.addSubview(outside)
    XCTAssertFalse(presenter.focusStrip(leaving: outside, reverse: false))
    XCTAssertNil(try strip().keyboardFocus)
  }

  func testTabPastTheStripsLastControlEntersThePageAtItsFirstElement() throws {
    engine.raiseInfobar(in: tab, message: "One")
    engine.raiseInfobar(in: tab, message: "Two", cancelTitle: nil)
    presenter.focusStrip(leaving: field, reverse: false)
    for _ in 0..<4 { try press(Key.tab, "\t") }
    XCTAssertEqual(try focused(), "Close", "the last control")
    try press(Key.tab, "\t")
    XCTAssertNil(try strip().keyboardFocus)
    XCTAssertEqual(try rings(), [])
    XCTAssertEqual(pageEdges.map(\.0), [tab])
    XCTAssertEqual(pageEdges.map(\.1), [.first])
    XCTAssertEqual(pageFocused, [], "not the page's last focus, as Esc and F6 give it")
  }

  func testShiftTabBeforeTheStripsFirstControlEntersThePageAtItsLastElement() throws {
    engine.raiseInfobar(in: tab, message: "One")
    presenter.focusStrip(leaving: field, reverse: false)
    XCTAssertEqual(try focused(), "Cancel")
    try press(Key.tab, "\t", shift: true)
    XCTAssertNil(try strip().keyboardFocus)
    XCTAssertEqual(pageEdges.map(\.1), [.last])
    XCTAssertEqual(pageFocused, [])
  }

  func testWithoutAnEdgeHandlerTheStripFallsBackToThePagesLastFocus() throws {
    presenter.focusPageAtEdge = nil
    engine.raiseInfobar(in: tab, message: "One")
    presenter.focusStrip(leaving: field, reverse: false)
    try press(Key.tab, "\t", shift: true)
    XCTAssertEqual(pageFocused, [tab])
  }

  // MARK: VoiceOver (#941)

  /// The controls VoiceOver was told the keyboard moved to, by label, in order.
  private func recordFocusChanges() throws -> () -> [String?] {
    var posted: [String?] = []
    try strip().postFocusChange = { posted.append($0.accessibilityLabel()) }
    return { posted }
  }

  /// What accessibility reports as focused in the strip while its stack holds the keyboard.
  private func accessibilityFocus() throws -> String? {
    (try strip().stack.accessibilityFocusedUIElement as? NSButtonCell)?.accessibilityLabel()
  }

  /// The same, resolved from the strip's window, the way VoiceOver asks the key window for its focused element.
  private func windowAccessibilityFocus() throws -> String? {
    (try strip().panel.accessibilityFocusedUIElement as? NSButtonCell)?.accessibilityLabel()
  }

  func testF6IntoTheStripTellsVoiceOverWhichControlHasTheKeyboard() throws {
    engine.raiseInfobar(in: tab, message: "One")
    let posted = try recordFocusChanges()
    presenter.focusStrip(of: tab, holding: nil)
    XCTAssertEqual(posted(), ["OK"])
    XCTAssertEqual(try accessibilityFocus(), "OK", "the stack reports the control, not itself")
    XCTAssertEqual(try windowAccessibilityFocus(), "OK", "and the strip's window resolves to it")
  }

  /// A new list that leaves the keyboard on the same control (another infobar arrives, a row's values refresh) tells
  /// VoiceOver nothing again (#943 review): only a move to another control is posted.
  func testAListChangeThatKeepsTheFocusedControlTellsVoiceOverNothingAgain() throws {
    let first = try XCTUnwrap(engine.raiseInfobar(in: tab, message: "One"))
    let posted = try recordFocusChanges()
    presenter.focusStrip(of: tab, holding: nil)
    XCTAssertEqual(posted(), ["OK"])
    engine.raiseInfobar(in: tab, message: "Two")
    XCTAssertEqual(try strip().rows.count, 2)
    let refreshed = Infobar(id: first, tab: tab, message: "One, refreshed", ok: InfobarButton(title: "OK"),
                            cancel: InfobarButton(title: "Cancel"), closeLabel: "Close")
    presenter.handle(.infobarsChanged(tab, [refreshed] + Array(try strip().infobars.dropFirst())))
    XCTAssertEqual(try strip().rows.first?.infobar.message, "One, refreshed")
    XCTAssertEqual(try focused(), "OK")
    XCTAssertEqual(posted(), ["OK"], "the same control: no second announcement")
  }

  /// A refresh of the focused row's own infobar that gives the focused control another label is a different control to
  /// VoiceOver: it is told again (#944). The label is part of what the strip remembers it announced.
  func testRefreshingTheFocusedRowWithAnotherLabelTellsVoiceOverTheNewLabel() throws {
    let first = try XCTUnwrap(engine.raiseInfobar(in: tab, message: "One"))
    let posted = try recordFocusChanges()
    presenter.focusStrip(of: tab, holding: nil)
    XCTAssertEqual(posted(), ["OK"])
    let refreshed = Infobar(id: first, tab: tab, message: "One", ok: InfobarButton(title: "Allow"),
                            cancel: InfobarButton(title: "Cancel"), closeLabel: "Close")
    presenter.handle(.infobarsChanged(tab, [refreshed]))
    XCTAssertEqual(try focused(), "Allow")
    XCTAssertEqual(posted(), ["OK", "Allow"])
  }

  /// A refresh that changes only titles, tooltips or enabled states keeps the row's buttons (#944): the control the
  /// keyboard and VoiceOver's cursor sit on is not destroyed. A refresh that changes the set of controls makes them
  /// again.
  func testARefreshThatChangesOnlyValuesKeepsTheRowsButtons() throws {
    let first = try XCTUnwrap(engine.raiseInfobar(in: tab, message: "One"))
    presenter.focusStrip(of: tab, holding: nil)
    let row = try XCTUnwrap(try strip().rows.first)
    let ok = try XCTUnwrap(row.okButton)
    let cancel = try XCTUnwrap(row.cancelButton)
    let close = try XCTUnwrap(row.closeButton)
    let valuesOnly = Infobar(id: first, tab: tab, message: "One", ok: InfobarButton(title: "Allow", tooltip: "Allow it"),
                             cancel: InfobarButton(title: "Cancel", isEnabled: false), closeLabel: "Dismiss")
    presenter.handle(.infobarsChanged(tab, [valuesOnly]))
    XCTAssertTrue(row.okButton === ok)
    XCTAssertTrue(row.cancelButton === cancel)
    XCTAssertTrue(row.closeButton === close)
    XCTAssertEqual(ok.title, "Allow")
    XCTAssertEqual(ok.toolTip, "Allow it")
    XCTAssertFalse(cancel.isEnabled)
    XCTAssertEqual(close.accessibilityLabel(), "Dismiss")
    XCTAssertEqual(row.keyboardControls.count, 2, "the disabled Cancel is skipped")
    let fewer = Infobar(id: first, tab: tab, message: "One", ok: InfobarButton(title: "Allow"), closeLabel: "Dismiss")
    presenter.handle(.infobarsChanged(tab, [fewer]))
    XCTAssertNil(row.cancelButton, "a control that is gone is removed")
    XCTAssertFalse(row.okButton === ok, "the set of controls changed: the buttons are made again")
  }

  /// A kept link button follows its infobar's accessibility label: set, then gone, then the title speaks (#944).
  func testARefreshThatDropsTheLinksAccessibilityLabelResetsIt() throws {
    let first = try XCTUnwrap(engine.raiseInfobar(in: tab, message: "One"))
    func infobar(label: String?) -> Infobar {
      Infobar(id: first, tab: tab, message: "One", linkTitle: "Learn more", linkAccessibilityLabel: label,
              ok: InfobarButton(title: "OK"), closeLabel: "Close")
    }
    presenter.handle(.infobarsChanged(tab, [infobar(label: "Learn more about this prompt")]))
    let row = try XCTUnwrap(try strip().rows.first)
    let link = try XCTUnwrap(row.linkButton)
    XCTAssertEqual(link.accessibilityLabel(), "Learn more about this prompt")
    presenter.handle(.infobarsChanged(tab, [infobar(label: nil)]))
    XCTAssertTrue(row.linkButton === link, "the link button is kept")
    XCTAssertEqual(link.accessibilityLabel(), "Learn more")
    XCTAssertEqual(link.cell?.accessibilityLabel(), "Learn more")
  }

  /// Left and Right on a row with one control go around to that same control: nothing new to tell.
  func testLeftAndRightOnAOneControlRowTellVoiceOverNothingAgain() throws {
    engine.raiseInfobar(in: tab, message: "Note", okTitle: nil, cancelTitle: nil)
    let posted = try recordFocusChanges()
    presenter.focusStrip(of: tab, holding: nil)
    XCTAssertEqual(try focused(), "Close")
    try press(Key.right)
    try press(Key.left)
    XCTAssertEqual(try focused(), "Close")
    XCTAssertEqual(posted(), ["Close"])
  }

  func testTabFromThePageTellsVoiceOverWhereItLands() throws {
    engine.raiseInfobar(in: tab, message: "One")
    let posted = try recordFocusChanges()
    presenter.focusStrip(leaving: page, reverse: true)
    XCTAssertEqual(posted(), ["Close"])
    XCTAssertEqual(try accessibilityFocus(), "Close")
    XCTAssertEqual(try windowAccessibilityFocus(), "Close")
  }

  func testEveryMoveInsideTheStripIsToldAndLeavingItIsNot() throws {
    engine.raiseInfobar(in: tab, message: "One")
    engine.raiseInfobar(in: tab, message: "Two", cancelTitle: nil)
    let posted = try recordFocusChanges()
    presenter.focusStrip(of: tab, holding: nil)
    try press(Key.tab, "\t")
    try press(Key.right)
    try press(Key.down)
    try press(Key.down)
    XCTAssertEqual(posted(), ["OK", "Close", "Cancel", "OK"], "Down past the last row moves nothing: no repeat")
    try press(Key.escape, "\u{1b}")
    XCTAssertEqual(posted().count, 4, "leaving for the page tells nothing more")
    XCTAssertNil(try accessibilityFocus(), "the stack no longer points at a control")
  }

  func testWhenTheFocusedRowGoesVoiceOverIsToldWhereTheKeyboardWent() throws {
    engine.raiseInfobar(in: tab, message: "One")
    let second = try XCTUnwrap(engine.raiseInfobar(in: tab, message: "Two"))
    let posted = try recordFocusChanges()
    presenter.focusStrip(leaving: page, reverse: true)
    XCTAssertEqual(posted(), ["Close"])
    engine.removeInfobar(second)
    XCTAssertEqual(try strip().keyboardFocus?.index, 1, "the row that is left, where F6 starts")
    XCTAssertEqual(posted(), ["Close", "OK"])
    XCTAssertEqual(try accessibilityFocus(), "OK")
  }

  func testAShellWindowHandsTabOutOfThePageToItsHandlerFirst() throws {
    let shell = ShellWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200))
    defer { shell.close() }
    checkKeyViewHandoff(shell) { shell.keyViewHandoff = $0 }
  }

  func testALittleArktWindowHandsTabOutOfThePageToItsHandlerFirst() throws {
    let little = LittleArktWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200))
    defer { little.close() }
    checkKeyViewHandoff(little) { little.keyViewHandoff = $0 }
  }

  /// The window asks its handler before its own key view loop, in both directions, with the view the loop moves on
  /// from; a handler that takes the keyboard stops the loop, one that declines lets it run.
  private func checkKeyViewHandoff(_ window: NSWindow,
                                   set: (@escaping @MainActor (NSView, Bool) -> Bool) -> Void,
                                   file: StaticString = #filePath, line: UInt = #line) {
    let first = KeyView(frame: NSRect(x: 10, y: 10, width: 100, height: 24))
    let second = KeyView(frame: NSRect(x: 10, y: 50, width: 100, height: 24))
    window.contentView?.addSubview(first)
    window.contentView?.addSubview(second)
    first.nextKeyView = second
    second.nextKeyView = first
    var asked: [(NSView, Bool)] = []
    var takes = true
    set { view, reverse in
      asked.append((view, reverse))
      return takes
    }
    window.makeFirstResponder(first)
    window.selectNextKeyView(first)
    XCTAssertTrue(window.firstResponder === first, "the handler took it: AppKit's loop does not run",
                  file: file, line: line)
    window.selectPreviousKeyView(first)
    XCTAssertEqual(asked.map(\.1), [false, true], file: file, line: line)
    XCTAssertTrue(asked.allSatisfy { $0.0 === first }, file: file, line: line)
    takes = false
    window.selectNextKeyView(first)
    XCTAssertTrue(window.firstResponder === second, "declined: the window's own key view loop moves on",
                  file: file, line: line)
  }


  func testLeftAndRightGoAlongTheRowAndUpAndDownBetweenRows() throws {
    engine.raiseInfobar(in: tab, message: "One")
    engine.raiseInfobar(in: tab, message: "Two")
    presenter.focusStrip(of: tab, holding: nil)
    try press(Key.left)
    XCTAssertEqual(try focused(), "Cancel")
    try press(Key.down)
    XCTAssertEqual(try strip().keyboardFocus?.id, try strip().rows[1].infobar.id)
    XCTAssertEqual(try focused(), "Cancel", "the same control in the next row")
    try press(Key.down)
    XCTAssertEqual(try strip().keyboardFocus?.id, try strip().rows[1].infobar.id, "the last row stays")
    try press(Key.left)
    XCTAssertEqual(try focused(), "Close", "Left goes around within the row")
    try press(Key.up)
    XCTAssertEqual(try strip().keyboardFocus?.id, try strip().rows[0].infobar.id)
    XCTAssertEqual(try focused(), "Close")
  }

  func testRightToLeftMirrorsLeftAndRight() throws {
    engine.raiseInfobar(in: tab, message: "One")
    try strip().stack.userInterfaceLayoutDirection = .rightToLeft
    presenter.focusStrip(of: tab, holding: nil)
    try press(Key.left)
    XCTAssertEqual(try focused(), "Close", "Left moves on, as reading goes right to left")
    try press(Key.right)
    XCTAssertEqual(try focused(), "OK")
  }

  func testADisabledControlIsSkipped() throws {
    let infobar = Infobar(id: InfobarID(), tab: tab, message: "One", ok: InfobarButton(title: "OK", isEnabled: false),
                          cancel: InfobarButton(title: "Cancel"), closeLabel: "Close")
    presenter.handle(.infobarsChanged(tab, [infobar]))
    presenter.focusStrip(of: tab, holding: nil)
    XCTAssertEqual(try focused(), "Cancel")
    try press(Key.tab, "\t")
    XCTAssertEqual(try focused(), "Close")
    try press(Key.tab, "\t", shift: true)
    XCTAssertEqual(try focused(), "Cancel", "Shift-Tab skips it too")
    try press(Key.tab, "\t", shift: true)
    XCTAssertNil(try focused(), "the disabled OK is not the first control: Shift-Tab leaves for the page")
    XCTAssertEqual(pageEdges.map(\.1), [.last])
  }

  func testTheTrailingLinkIsReachedInReadingOrder() throws {
    let after = Infobar(id: InfobarID(), tab: tab, message: "One", linkTitle: "Learn more",
                        ok: InfobarButton(title: "OK"), closeLabel: "Close")
    let before = Infobar(id: InfobarID(), tab: tab, message: "Two", linkTitle: "Details", linkBeforeButtons: true,
                         ok: InfobarButton(title: "Allow"))
    presenter.handle(.infobarsChanged(tab, [after, before]))
    presenter.focusStrip(leaving: field, reverse: false)
    var order: [String?] = [try focused()]
    for _ in 0..<4 {
      try press(Key.tab, "\t")
      order.append(try focused())
    }
    XCTAssertEqual(order, ["Learn more", "OK", "Close", "Details", "Allow"])
  }

  func testOtherKeysAndShortcutsAreNotTheStrips() throws {
    engine.raiseInfobar(in: tab, message: "One")
    presenter.focusStrip(of: tab, holding: nil)
    let strip = try strip()
    let letter = try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: strip.panel.windowNumber,
      context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
    XCTAssertEqual(strip.stack.keyHandler?(letter), false)
    let commandTab = try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0, windowNumber: strip.panel.windowNumber,
      context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: Key.tab))
    XCTAssertEqual(strip.stack.keyHandler?(commandTab), false, "a shortcut with Command goes on to the menu")
    XCTAssertEqual(try focused(), "OK")
  }

  // MARK: Pressing

  func testReturnEnterAndSpacePressTheControl() throws {
    for (key, characters, expected) in [(Key.returnKey, "\r", InfobarAction.ok), (Key.enter, "\u{3}", .cancel),
                                        (Key.space, " ", .close)] {
      let id = try XCTUnwrap(engine.raiseInfobar(in: tab, message: "Row"))
      presenter.focusStrip(of: tab, holding: nil)
      if expected == .cancel { try press(Key.left) }
      if expected == .close { try press(Key.right) }
      try press(key, characters)
      XCTAssertEqual(engine.infobarActions.last?.id, id)
      XCTAssertEqual(engine.infobarActions.last?.action, expected)
    }
    XCTAssertEqual(engine.infobarActions.count, 3)
  }

  // MARK: Tab sharing, whose Cancel shares another tab

  private func sharingBar(_ id: InfobarID, switches: Bool) -> Infobar {
    Infobar(id: id, tab: tab, message: "Sharing a tab", ok: InfobarButton(title: "Stop"),
            cancel: switches ? InfobarButton(title: "Share this tab instead") : nil)
  }

  func testF6ThenReturnStopsSharingAndNeverSharesAnotherTab() throws {
    let sent = Sent()
    presenter.handle(.infobarsChanged(tab, [sharingBar(InfobarID(), switches: true)]))
    try strip().onAction = { sent.actions.append($1) }
    XCTAssertEqual(try strip().rows[0].keyboardControls.map { $0.accessibilityLabel() },
                   ["Share this tab instead", "Stop"], "as they stand in the row")
    presenter.focusStrip(of: tab, holding: nil)
    XCTAssertEqual(try focused(), "Stop")
    try press(Key.returnKey, "\r")
    XCTAssertEqual(sent.actions, [.ok])
  }

  /// The second button comes before the one the keyboard is on: the keyboard stays on Stop.
  func testAButtonThatComesLaterDoesNotTakeTheKeyboardFromStop() throws {
    let id = InfobarID(), sent = Sent()
    presenter.handle(.infobarsChanged(tab, [sharingBar(id, switches: false)]))
    try strip().onAction = { sent.actions.append($1) }
    presenter.focusStrip(of: tab, holding: nil)
    presenter.handle(.infobarsChanged(tab, [sharingBar(id, switches: true)]))
    XCTAssertEqual(try focused(), "Stop")
    presenter.handle(.infobarsChanged(tab, [sharingBar(InfobarID(), switches: true)]))
    XCTAssertEqual(try focused(), "Stop", "a new bar in its place")
    try press(Key.returnKey, "\r")
    XCTAssertEqual(sent.actions, [.ok])
  }

  // MARK: The list changes under the keyboard

  func testWhenTheFocusedRowGoesTheKeyboardMovesToTheRowThatIsLeft() throws {
    engine.raiseInfobar(in: tab, message: "One")
    let second = try XCTUnwrap(engine.raiseInfobar(in: tab, message: "Two"))
    presenter.focusStrip(of: tab, holding: nil)
    try press(Key.returnKey, "\r")                               // OK on row one: the engine removes it
    XCTAssertEqual(try strip().rows.map(\.infobar.message), ["Two"])
    XCTAssertEqual(try strip().keyboardFocus?.id, second)
    XCTAssertEqual(try focused(), "OK")
    XCTAssertEqual(try rings(), ["OK"])
    XCTAssertEqual(pageFocused, [], "the strip still holds the keyboard")
  }

  func testWhenTheLastRowGoesThePageGetsTheKeyboardBack() throws {
    engine.raiseInfobar(in: tab, message: "One")
    presenter.focusStrip(of: tab, holding: nil)
    try press(Key.returnKey, "\r")
    XCTAssertNil(presenter.strip(for: tab))
    XCTAssertEqual(pageFocused, [tab])
  }

  func testATabThatLeavesTheScreenDoesNotTakeTheKeyboardBack() throws {
    var shown = true
    presenter = InfobarPresenter(engine: engine, anchor: { [unowned self] _ in shown ? page : nil },
                                 windowIsVisible: { _ in true })
    presenter.reduceMotion = { true }
    presenter.announce = { _, _ in }
    presenter.focusPage = { [unowned self] tab in pageFocused.append(tab) }
    presenter.focusPageAtEdge = { [unowned self] tab, edge in pageEdges.append((tab, edge)) }
    observation?.cancel()
    observation = engine.observe { [unowned self] in presenter.handle($0) }
    engine.raiseInfobar(in: tab, message: "One")
    presenter.focusStrip(of: tab, holding: nil)
    shown = false
    presenter.refresh()
    XCTAssertNil(presenter.strip(for: tab))
    XCTAssertEqual(pageFocused, [], "the tab is off screen: its page does not take the keyboard")
  }

  // MARK: The browser window's commands while the strip holds the keyboard (#478 review)

  private static let windowCommands: [Selector] = [
    #selector(NSWindow.performClose(_:)), #selector(NSWindow.performMiniaturize(_:)),
    #selector(NSWindow.performZoom(_:)), #selector(NSWindow.toggleFullScreen(_:)),
  ]

  func testCloseMinimizeZoomAndFullScreenReachTheBrowserWindowNotTheStrip() throws {
    engine.raiseInfobar(in: tab, message: "One")
    presenter.focusStrip(of: tab, holding: nil)
    let panel = try strip().panel
    XCTAssertTrue(panel.parent === window)
    for action in Self.windowCommands {
      let item = NSMenuItem(title: "", action: action, keyEquivalent: "")
      XCTAssertTrue(panel.validateMenuItem(item), "\(action) is enabled as the browser window says")
      XCTAssertTrue(NSApp.sendAction(action, to: panel, from: item), "\(action) is taken")
    }
    XCTAssertEqual(window.validated, Self.windowCommands, "the browser window validated each item")
    XCTAssertEqual(window.actions, Self.windowCommands, "and ran each command")
    XCTAssertTrue(panel.isVisible, "the strip itself did not close")
  }

  func testOtherMenuItemsAreStillValidatedByTheStripItself() throws {
    engine.raiseInfobar(in: tab, message: "One")
    let panel = try strip().panel
    let item = NSMenuItem(title: "", action: #selector(NSWindow.makeKeyAndOrderFront(_:)), keyEquivalent: "")
    _ = panel.validateMenuItem(item)
    XCTAssertEqual(window.validated, [], "only the window commands go to the browser window")
  }

  // MARK: Losing the keyboard to another window

  func testAnotherWindowTakingTheKeyboardDropsTheRingAndLeavesThePageAlone() throws {
    engine.raiseInfobar(in: tab, message: "One")
    presenter.focusStrip(of: tab, holding: nil)
    try strip().panel.resignKey()
    XCTAssertNil(try strip().keyboardFocus)
    XCTAssertEqual(try rings(), [])
    XCTAssertFalse(try strip().stack.acceptsFirstResponder)
    XCTAssertEqual(pageFocused, [], "the window that took the keyboard keeps it")
  }

  // MARK: The shortcut

  func testOnlyAPlainF6IsTheStripShortcut() throws {
    func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
      try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                     windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                     isARepeat: false, keyCode: code))
    }
    XCTAssertTrue(InfobarPanel.isStripShortcut(try key(Key.f6, [])))
    XCTAssertTrue(InfobarPanel.isStripShortcut(try key(Key.f6, [.function])), "Fn-F6 on a Mac keyboard")
    for flags: NSEvent.ModifierFlags in [.command, .control, .option, .shift] {
      XCTAssertFalse(InfobarPanel.isStripShortcut(try key(Key.f6, flags)), "\(flags)")
    }
    XCTAssertFalse(InfobarPanel.isStripShortcut(try key(Key.escape, [])))
  }

  // MARK: The Captured Surface Control button (#931)

  /// Tab reaches the button before the answers, F6 still starts at OK, and Space presses it. A new list that brings the
  /// button leaves the keyboard on the control it was on.
  func testTheKeyboardReachesTheSurfaceControlButton() throws {
    window.setContentSize(NSSize(width: 900, height: 500))
    var asked: [TabID] = []
    presenter.showSiteControls = { asked.append($0) }
    engine.raiseInfobar(in: tab, message: "Sharing", okTitle: "Stop", cancelTitle: "Share this tab instead",
                        isCloseable: false, surfaceControl: InfobarButton(title: "Scrolling and zooming"))
    try strip().stack.layoutSubtreeIfNeeded()
    XCTAssertTrue(try strip().focusKeyboard())
    XCTAssertEqual(try focused(), "Stop")
    XCTAssertTrue(try strip().focusKeyboard(at: .first))
    XCTAssertEqual(try focused(), "Scrolling and zooming")
    let button = try XCTUnwrap(try strip().rows[0].surfaceControlButton)
    XCTAssertEqual(InfobarRowView.ring(of: button)?.isFocused, true)
    try press(Key.space, " ")
    XCTAssertEqual(asked, [tab])

    var infobar = try strip().rows[0].infobar
    infobar.surfaceControl = nil
    try strip().update([infobar])
    XCTAssertEqual(try focused(), "Stop", "the button is gone: where the row starts")
    infobar.surfaceControl = InfobarButton(title: "Scrolling and zooming")
    try strip().update([infobar])
    XCTAssertEqual(try focused(), "Stop", "the keyboard stays on its control")
  }

  /// A width that hides the button or brings it back leaves the keyboard on its control, and tells VoiceOver nothing.
  func testAWidthThatHidesTheSurfaceControlButtonKeepsTheKeyboardOnItsControl() throws {
    window.setContentSize(NSSize(width: 900, height: 500))
    let id = try XCTUnwrap(engine.raiseInfobar(
      in: tab, message: "Sharing a tab with a very long name that never ends", okTitle: "Stop sharing",
      cancelTitle: "Share this tab instead", isCloseable: false,
      surfaceControl: InfobarButton(title: "Scrolling and zooming")))
    let strip = try strip(), button = try XCTUnwrap(strip.rows[0].surfaceControlButton)
    strip.stack.layoutSubtreeIfNeeded()
    XCTAssertFalse(button.isHidden)
    XCTAssertTrue(strip.focusKeyboard(at: .first))
    try press(Key.tab, "\t")
    XCTAssertEqual(try focused(), "Share this tab instead")
    var posted: [String?] = []
    strip.postFocusChange = { posted.append($0.accessibilityLabel()) }
    for width in [420, 900] as [CGFloat] {
      window.setContentSize(NSSize(width: width, height: 500))
      presenter.refresh()
      XCTAssertEqual(button.isHidden, width == 420)
      XCTAssertEqual(try focused(), "Share this tab instead", "\(width)")
      XCTAssertEqual(try rings(), ["Share this tab instead"])
    }
    XCTAssertEqual(posted, [], "the keyboard did not move")

    XCTAssertTrue(strip.focusKeyboard(at: .first))
    XCTAssertEqual(try focused(), "Scrolling and zooming")
    window.setContentSize(NSSize(width: 420, height: 500))
    presenter.refresh()
    XCTAssertEqual(try focused(), "Stop sharing", "the button is hidden: where the row starts")
    try press(Key.left)
    XCTAssertEqual(try focused(), "Share this tab instead")
    window.setContentSize(NSSize(width: 900, height: 500))
    presenter.refresh()
    try press(Key.space, " ")
    XCTAssertEqual(engine.infobarActions.filter { $0.id == id }.map(\.action), [.cancel])
  }

  /// The same with the narrow page last: Space presses Cancel, not Stop.
  func testSpaceAfterThePageNarrowedPressesTheControlTheKeyboardWasOn() throws {
    window.setContentSize(NSSize(width: 900, height: 500))
    engine.raiseInfobar(in: tab, message: "Sharing a tab with a very long name that never ends",
                        okTitle: "Stop sharing", cancelTitle: "Share this tab instead", isCloseable: false,
                        surfaceControl: InfobarButton(title: "Scrolling and zooming"))
    try strip().stack.layoutSubtreeIfNeeded()
    XCTAssertTrue(try strip().focusKeyboard(at: .first))
    try press(Key.tab, "\t")
    window.setContentSize(NSSize(width: 420, height: 500))
    presenter.refresh()
    try press(Key.space, " ")
    XCTAssertEqual(engine.infobarActions.map(\.action), [.cancel])
  }
}
