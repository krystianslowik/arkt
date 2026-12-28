import AppKit
import XCTest
import EngineAPI
import EngineAPITestSupport
@testable import ShellUI

/// What the Site Control Center (#651, `design/site-control-center`) adds to the page info panel: the Auto Picture in
/// Picture switch and Reset Site's question. In the shell window on InMemoryEngine; no synthetic input.
@MainActor
final class SiteControlCenterTests: XCTestCase {
  private static let origin = "https://fieldguide.example"
  private var engine: InMemoryEngine!
  private var controller: ShellWindowController!

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    engine = InMemoryEngine()
    engine.defaultAutoPictureInPicture = true
    controller = ShellWindowController(engine: engine, sidebar: StubSidebar.sample(), toolbarSetting: .ephemeral())
    controller.window?.setFrame(NSRect(x: 100, y: 100, width: 1200, height: 800), display: false)
    controller.showWindow(nil)
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    controller.pageInfo.reduceMotion = { true }
    controller.pageInfo.deniedInMacOS = { [:] }
  }

  override func tearDown() async throws {
    controller.pageInfo.hide(keyboard: true)
    controller.close()
    controller = nil
    engine = nil
  }

  private var panel: PageInfoPanelController { controller.pageInfo }
  private var isOn: Bool? { panel.tab.flatMap { engine.pageInfo(of: $0)?.autoPictureInPicture?.isOn } }

  @discardableResult
  private func openPanel(_ address: String = "https://fieldguide.example/trails") throws -> PageInfoPanelView {
    let tab = try XCTUnwrap(controller.currentTab)
    engine.navigate(tab, to: try XCTUnwrap(URL(string: address)))
    engine.finishLoad(tab, title: "Page")
    controller.urlBar.onPressSiteGlyph?()
    return try XCTUnwrap(panel.contentView)
  }

  /// Opens the panel with the camera blocked and presses Reset Site.
  private func ask() throws -> (view: PageInfoPanelView, question: PageInfoResetQuestion) {
    let tab = try XCTUnwrap(controller.currentTab)
    engine.setPermission(.camera, to: .block, forOrigin: Self.origin, from: tab)
    let view = try openPanel()
    view.resetButton.performClick(nil)
    return (view, try XCTUnwrap(view.resetQuestion))
  }

  private func camera() throws -> PermissionSetting? {
    engine.pageInfo(of: try XCTUnwrap(controller.currentTab))?.permissions.first { $0.kind == .camera }?.setting
  }

  // MARK: Paused

  /// The engine blocks a permission for a week (#629): the pop-up says "Paused" with no choice marked, and Block is a
  /// choice like the others.
  func testAPausedPermissionShowsNoChoiceUntilOneIsMade() throws {
    engine.pausePermission(.camera, forOrigin: Self.origin)
    let view = try openPanel()
    func row() throws -> PageInfoPermissionRow { try XCTUnwrap(view.rows.first { $0.kind == .camera }) }
    let paused = try row()
    XCTAssertNil(paused.selectedSetting)
    XCTAssertEqual(paused.popUp.cell?.accessibilityValue() as? String, "Paused")
    XCTAssertEqual(paused.popUp.itemTitles, ["Allow", "Ask", "Block"])
    XCTAssertFalse(paused.popUp.itemArray.contains { $0.state == .on })
    XCTAssertEqual(paused.note.stringValue, "Blocked for a week")
    XCTAssertGreaterThanOrEqual(paused.note.frame.width, paused.note.intrinsicContentSize.width, "the note fits")
    XCTAssertEqual(paused.toolTip, "Blocked for a week after several unanswered questions")
    XCTAssertTrue(view.resetButton.isEnabled)

    paused.popUp.selectItem(withTitle: "Block")
    paused.popUp.sendAction(paused.popUp.action, to: paused.popUp.target)
    let blocked = try row()
    XCTAssertEqual(blocked.selectedSetting, .block)
    XCTAssertEqual(blocked.popUp.cell?.accessibilityValue() as? String, "Block")
    XCTAssertTrue(blocked.note.isHidden)
    XCTAssertEqual(engine.sitesWithPermissions().first?.permissions.first?.isDefault, false, "it lasts")
  }

  // MARK: Auto Picture in Picture

  func testTheSwitchIsTheFirstRowAndTheFirstControl() throws {
    let view = try openPanel()
    let row = view.autoPictureInPictureRow
    XCTAssertFalse(row.isHidden)
    XCTAssertTrue(row.toggle.isOn)
    XCTAssertEqual(row.frame.maxY, view.siteDataRow.frame.minY, accuracy: 0.5, "right above Cookies and site data")
    XCTAssertEqual(row.toggle.frame.maxX, row.bounds.width - PopoverMetrics.lineInset, accuracy: 0.5)
    XCTAssertTrue(panel.panel?.firstResponder === row.toggle, "focus starts on the first control")
    XCTAssertEqual(panel.shell?.bodyFrame.height, view.preferredHeight(width: 330))
    XCTAssertFalse(view.listScrolls)
    XCTAssertEqual(try XCTUnwrap(view.rows.last).frame.maxY, try XCTUnwrap(view.scrollView.documentView).frame.height,
                   accuracy: 0.5, "the last row is whole")
    XCTAssertEqual(row.toggle.accessibilityLabel(), "Auto Picture in Picture")
    XCTAssertEqual(row.toggle.accessibilitySubrole(), .switch)
  }

  func testTheSwitchAppliesAtOnceAndIsKeptForTheSite() throws {
    var view = try openPanel()
    view.autoPictureInPictureRow.toggle.performClick(nil)
    XCTAssertEqual(isOn, false)
    XCTAssertTrue(panel.isShown)
    XCTAssertTrue(view.resetButton.isEnabled, "there is something to reset now")
    let tab = try XCTUnwrap(controller.currentTab)
    panel.hide(keyboard: true)
    XCTAssertTrue(engine.infobars(of: tab).isEmpty, "it needs no reload")

    view = try openPanel("https://other.example/")
    XCTAssertTrue(view.autoPictureInPictureRow.toggle.isOn, "another site")
    panel.hide(keyboard: true)
    view = try openPanel()
    XCTAssertFalse(view.autoPictureInPictureRow.toggle.isOn)
    engine.setAutoPictureInPicture(true, forOrigin: Self.origin, from: tab)
    XCTAssertTrue(view.autoPictureInPictureRow.toggle.isOn, "a change made elsewhere")
  }

  func testAnEngineWithoutItShowsNoRow() throws {
    engine.defaultAutoPictureInPicture = nil
    let view = try openPanel()
    XCTAssertTrue(view.autoPictureInPictureRow.isHidden)
    XCTAssertEqual(view.siteDataRow.frame.minY, PageInfoMetrics.hairlineBlock, accuracy: 0.5, "no gap where it was")
    XCTAssertTrue(panel.panel?.firstResponder === view.siteDataRow.button, "the first control now")
  }

  func testAPrivateWindowShowsTheSwitchOff() throws {
    controller.makeIncognito()
    controller.openPrivately(try XCTUnwrap(URL(string: "https://fieldguide.example/")))
    engine.finishLoad(try XCTUnwrap(controller.currentTab), title: "Page")
    controller.urlBar.onPressSiteGlyph?()
    let toggle = try XCTUnwrap(panel.contentView).autoPictureInPictureRow.toggle
    XCTAssertFalse(toggle.isEnabled)
    XCTAssertEqual(toggle.alphaValue, CGFloat(ControlStyle.offOpacity), accuracy: 0.01)
    toggle.onChange?(false)
    XCTAssertEqual(isOn, true, "nothing changes in a private window")
  }

  // MARK: Reset Site

  func testResetSiteAsksInThePanelWithFocusOnCancel() throws {
    let (view, question) = try ask()
    XCTAssertEqual(view.resetButton.title, "Reset Site...")
    XCTAssertEqual(question.sheet.content.title, "Reset settings for fieldguide.example?")
    XCTAssertEqual(question.accessibilityLabel(), "Reset settings for fieldguide.example?")
    XCTAssertEqual(question.accessibilitySubrole(), .dialog)
    XCTAssertFalse(question.sheet.isAccessibilityElement(), "the title is read once")
    XCTAssertEqual(question.frame, view.bounds, "the whole panel is dimmed")
    XCTAssertTrue(question.bounds.contains(question.card.frame), "the question fits in the panel")
    XCTAssertTrue(panel.panel?.firstResponder === question.sheet.cancelButton)
    XCTAssertEqual(question.sheet.primaryButton.keyEquivalent, "", "Return resets nothing")
    XCTAssertEqual(try camera(), .block, "nothing is reset yet")
  }

  func testThePanelUnderTheQuestionIsOutOfReach() throws {
    let (view, question) = try ask()
    let corner = NSPoint(x: view.resetButton.frame.midX, y: view.resetButton.frame.midY)
    let hit = try XCTUnwrap(view.hitTest(view.convert(corner, to: view.superview)))
    XCTAssertTrue(hit.isDescendant(of: question), "a click on the dimmed panel stays in the question")
    XCTAssertEqual(view.accessibilityChildren()?.count, 1)
    XCTAssertTrue(view.accessibilityChildren()?.first as AnyObject? === question, "VoiceOver finds only the question")

    panel.panel?.displayIfNeeded()
    XCTAssertEqual(panel.panel?.autorecalculatesKeyViewLoop, false)
    var next: NSView? = question.sheet.cancelButton
    for _ in 0..<4 {
      next = next?.nextKeyView
      XCTAssertTrue(next?.isDescendant(of: question) == true, "Tab stays in the question")
    }
  }

  func testResetPutsPermissionsAndTheSwitchBackAndKeepsThePanel() throws {
    engine.setSiteData(SiteData(cookies: 14, bytes: 2_400_000), forOrigin: Self.origin)
    engine.setAutoPictureInPicture(false, forOrigin: Self.origin, from: TabID())
    let (view, question) = try ask()

    question.sheet.primaryButton.performClick(nil)

    XCTAssertEqual(try camera(), .ask)
    XCTAssertEqual(isOn, true)
    XCTAssertTrue(view.autoPictureInPictureRow.toggle.isOn)
    XCTAssertEqual(engine.pageInfo(of: try XCTUnwrap(panel.tab))?.siteData?.cookies, 14, "cookies stay")
    XCTAssertTrue(panel.isShown)
    XCTAssertNil(view.resetQuestion)
    XCTAssertNil(question.superview)
    XCTAssertFalse(view.resetButton.isEnabled)
    XCTAssertTrue(panel.panel?.firstResponder === view.autoPictureInPictureRow.toggle, "Reset Site is off now")
    XCTAssertEqual(panel.panel?.autorecalculatesKeyViewLoop, true)
  }

  func testCancelKeepsEverythingAndGivesTheFocusBack() throws {
    let (view, question) = try ask()
    try XCTUnwrap(question.sheet.cancelButton).performClick(nil)
    XCTAssertNil(view.resetQuestion)
    XCTAssertEqual(try camera(), .block)
    XCTAssertTrue(panel.panel?.firstResponder === view.resetButton)
    XCTAssertNotEqual(view.accessibilityChildren()?.count, 1, "VoiceOver finds the panel again")
  }

  func testEscapeCancelsTheQuestionFirstThenClosesThePanel() throws {
    let (view, _) = try ask()
    try XCTUnwrap(panel.panel).cancelOperation(nil)
    XCTAssertNil(view.resetQuestion)
    XCTAssertTrue(panel.isShown)
    XCTAssertEqual(try camera(), .block)
    try XCTUnwrap(panel.panel).cancelOperation(nil)
    XCTAssertFalse(panel.isShown)
  }

  func testClosingThePanelWhileItAsksResetsNothing() throws {
    let (_, question) = try ask()
    panel.hide(keyboard: false)
    question.sheet.primaryButton.performClick(nil)
    XCTAssertEqual(try camera(), .block)
    XCTAssertNil(try openPanel().resetQuestion, "the next panel does not ask")
  }

  func testChangesWhileItAsksKeepTheQuestionUntilNothingIsLeftToReset() throws {
    let (view, question) = try ask()
    engine.setPermission(.popups, to: .allow, forOrigin: Self.origin, from: TabID())
    XCTAssertTrue(view.resetQuestion === question)
    XCTAssertEqual(question.frame, view.bounds, "it follows the panel's new height")
    XCTAssertTrue(view.subviews.last === question, "it stays on top")
    XCTAssertTrue(panel.panel?.firstResponder === question.sheet.cancelButton)

    engine.resetPermissions(forOrigin: Self.origin, from: TabID())
    XCTAssertNil(view.resetQuestion)
    XCTAssertTrue(panel.isShown)
    XCTAssertTrue(panel.panel?.firstResponder === view.autoPictureInPictureRow.toggle)
  }

  func testTheQuestionOnlyFadesIn() throws {
    let (_, question) = try ask()
    let fade = try XCTUnwrap(question.layer?.animation(forKey: PageInfoResetQuestion.fadeKey) as? CABasicAnimation)
    XCTAssertEqual(fade.keyPath, "opacity")
    XCTAssertEqual(fade.duration, 0.15)
    XCTAssertEqual(question.layer?.animationKeys(), [PageInfoResetQuestion.fadeKey], "nothing moves")
  }

  /// Without the switch, and with a row that goes with the reset: the focus stays on a control of the panel.
  func testTheFocusSurvivesAResetThatTakesARowAway() throws {
    engine.defaultAutoPictureInPicture = nil
    let tab = try XCTUnwrap(controller.currentTab)
    func allowPopups() { engine.setPermission(.popups, to: .allow, forOrigin: Self.origin, from: tab) }
    allowPopups()
    let (view, question) = try ask()
    let window = try XCTUnwrap(panel.panel)
    let count = view.rows.count
    question.sheet.primaryButton.performClick(nil)
    XCTAssertEqual(view.rows.count, count - 1, "the reset takes Pop-ups away")
    XCTAssertTrue(window.firstResponder === view.siteDataRow.button, "the answer Reset Site")

    allowPopups()
    view.resetButton.performClick(nil)
    XCTAssertNotNil(view.resetQuestion)
    engine.resetPermissions(forOrigin: Self.origin, from: tab)
    XCTAssertNil(view.resetQuestion)
    XCTAssertTrue(window.firstResponder === view.siteDataRow.button, "reset elsewhere while it asks")

    allowPopups()
    window.makeFirstResponder(try XCTUnwrap(view.rows.first { $0.kind == .popups }).popUp)
    engine.resetPermissions(forOrigin: Self.origin, from: tab)
    XCTAssertTrue(window.firstResponder === view.siteDataRow.button, "the focused row went away")

    let old = try XCTUnwrap(view.rows.first { $0.kind == .camera }).popUp
    window.makeFirstResponder(old)
    allowPopups()
    let new = try XCTUnwrap(view.rows.first { $0.kind == .camera }).popUp
    XCTAssertFalse(new === old, "the rows are built again")
    XCTAssertTrue(window.firstResponder === new, "the focus stays on Camera")
  }

  func testNoRowLightsUpUnderTheQuestion() throws {
    let view = try openPanel()
    let row = view.siteDataRow
    let event = try XCTUnwrap(NSEvent.enterExitEvent(
      with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: try XCTUnwrap(panel.panel).windowNumber, context: nil, eventNumber: 0, trackingNumber: 0,
      userData: nil))
    row.mouseEntered(with: event)
    XCTAssertTrue(row.isHovered)
    engine.setPermission(.camera, to: .block, forOrigin: Self.origin, from: TabID())
    view.resetButton.performClick(nil)
    XCTAssertFalse(row.isHovered, "the question takes the hover away")
    row.mouseEntered(with: event)
    XCTAssertFalse(row.isHovered)
    XCTAssertTrue(view.cancelReset())
    row.mouseEntered(with: event)
    XCTAssertTrue(row.isHovered)
  }

  /// The question covers only the content; the tail outside it takes the same dim with the same fade.
  func testTheTailIsDimmedWithThePanel() throws {
    let (view, question) = try ask()
    let body = try XCTUnwrap(panel.shell?.body)
    panel.panel?.displayIfNeeded()                          // the question takes its color when it is drawn
    let dim = try XCTUnwrap(body.surface.tailDim)
    let color = try XCTUnwrap(question.layer?.backgroundColor)
    XCTAssertEqual(dim.fillColor, color)
    let path = try XCTUnwrap(dim.path), tail = try XCTUnwrap(body.tail)
    XCTAssertEqual(tail.edge, .top)
    XCTAssertTrue(path.contains(CGPoint(x: tail.offset, y: -PopoverMetrics.tailHeight / 2)), "the tail")
    XCTAssertEqual(path.boundingBoxOfPath.maxY, 0, accuracy: 0.01, "the panel is not dimmed twice")
    let layers = try XCTUnwrap(body.layer?.sublayers)
    XCTAssertGreaterThan(try XCTUnwrap(layers.firstIndex(of: dim)),
                         try XCTUnwrap(layers.firstIndex(of: body.surface.edge)), "over the fill and the edge")
    let fade = try XCTUnwrap(dim.animation(forKey: "tailDim") as? CABasicAnimation)
    let other = try XCTUnwrap(question.layer?.animation(forKey: PageInfoResetQuestion.fadeKey) as? CABasicAnimation)
    XCTAssertEqual(fade.keyPath, other.keyPath)
    XCTAssertEqual(fade.duration, other.duration)
    XCTAssertEqual(try controlPoints(of: fade), try controlPoints(of: other))

    try XCTUnwrap(question.sheet.cancelButton).performClick(nil)
    XCTAssertNil(view.resetQuestion)
    XCTAssertNil(body.surface.tailDim)
    XCTAssertNil(dim.superlayer, "bright again")
  }

  /// Two timing functions with the same curve are not equal as objects.
  private func controlPoints(of animation: CAAnimation) throws -> [[Float]] {
    let function = try XCTUnwrap(animation.timingFunction)
    return [1, 2].map { index in
      var point: [Float] = [0, 0]
      function.getControlPoint(at: index, values: &point)
      return point
    }
  }

  /// An engine without the switch: the data row stands first and has the focus, its ring inside the hover fill.
  func testTheDataRowIsFirstWithoutTheSwitchAndShowsItsRing() throws {
    engine.defaultAutoPictureInPicture = nil
    let view = try openPanel()
    let window = try XCTUnwrap(panel.panel)
    let button = view.siteDataRow.button
    XCTAssertTrue(window.firstResponder === button)
    XCTAssertTrue(button.keyboardFocusRing.isFocused)
    XCTAssertEqual(button.frame, view.siteDataRow.bounds.insetBy(dx: PopoverMetrics.padding, dy: 0))
    XCTAssertTrue(button.bounds.contains(button.keyboardFocusRing.frame), "the list does not cut it")

    window.makeFirstResponder(try XCTUnwrap(view.popUps.first))
    XCTAssertFalse(button.keyboardFocusRing.isFocused, "the ring goes with the focus")
    window.makeFirstResponder(button)
    XCTAssertTrue(button.keyboardFocusRing.isFocused)

    window.recalculateKeyViewLoop()
    window.selectNextKeyView(nil)
    // Without Full Keyboard Access (the CI runners) macOS skips pop-ups and buttons: this row is the only stop.
    XCTAssertEqual(window.firstResponder === button, !NSApp.isFullKeyboardAccessEnabled)
    XCTAssertEqual(button.keyboardFocusRing.isFocused, !NSApp.isFullKeyboardAccessEnabled)
    window.selectPreviousKeyView(nil)
    XCTAssertTrue(window.firstResponder === button, "Shift-Tab comes back to it")
    XCTAssertTrue(button.keyboardFocusRing.isFocused)
  }

  func testAVeryLongHostStillFits() throws {
    let host = String(repeating: "trail.", count: 38) + "fieldguide.example"
    let tab = try XCTUnwrap(controller.currentTab)
    engine.setPermission(.camera, to: .block, forOrigin: "https://\(host)", from: tab)
    let view = try openPanel("https://\(host)/")
    view.resetButton.performClick(nil)
    let question = try XCTUnwrap(view.resetQuestion)
    XCTAssertTrue(question.bounds.contains(question.card.frame), "\(question.card.frame) in \(question.bounds)")

    question.frame.size.height = question.card.frame.height + 40             // a panel with few rows
    question.layoutSubtreeIfNeeded()
    XCTAssertTrue(question.bounds.contains(question.card.frame), "it moves up to fit in a lower panel")
  }
}
