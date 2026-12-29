import AppKit
import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// Closes a test's window once its Boost panels are gone: they fade, and their windows live until that has ended
/// (#805).
@MainActor
private func closeAfterFades(_ controller: ShellWindowController?) {
  controller?.boosts?.closeAll()
  waitUntil("the Boost panels faded out") {
    !(controller?.window?.childWindows ?? []).contains { $0 is DialogWindow }
  }
  controller?.close()
}

/// Boosts (#645) in a shell window, on InMemoryEngine's Boosts: where the way in shows, the panel, the picker and the
/// code pane, what each does to the engine, what closes them, VoiceOver and Reduce Motion. No synthetic input: presses
/// go through the views' own actions.
@MainActor
final class BoostsWindowTests: XCTestCase {
  private var engine: InMemoryEngine!
  private var center: BoostsCenter!
  private var controller: ShellWindowController!
  private var tab: TabID!
  private var said: [String] = []

  private let banner = BoostElement(selector: "#banner", name: "Newsletter banner",
                                    frame: CGRect(x: 120, y: 200, width: 300, height: 80))
  private let footer = BoostElement(selector: "footer.site", name: "Footer",
                                    frame: CGRect(x: 0, y: 500, width: 900, height: 160))

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    said = []
    engine = InMemoryEngine()
    engine.offersBoosts = true
    center = try XCTUnwrap(BoostsCenter(engine: engine, boosts: []))
    try makeWindow()
  }

  // Synchronous: inside an async tearDown the turns of the run loop never run the fade's completion.
  override func tearDown() {
    closeAfterFades(controller)
    controller = nil
    center = nil
    engine = nil
  }

  private func closeWindow() {
    closeAfterFades(controller)
    controller = nil
  }

  private func makeWindow(width: CGFloat = 1200, height: CGFloat = 800, offers: Bool = true) throws {
    closeWindow()
    controller = ShellWindowController(engine: engine, sidebar: StubSidebar.sample(), toolbarSetting: .ephemeral())
    if offers { controller.boosts = WindowBoosts(center: center, owner: controller) }
    controller.boosts?.reduceMotion = { true }
    controller.boosts?.announce = { [weak self] in self?.said.append($0) }
    controller.window?.setFrame(NSRect(x: 100, y: 100, width: width, height: height), display: false)
    controller.showWindow(nil)
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    tab = try XCTUnwrap(controller.currentTab)
    try open("https://fieldguide.example/trails")
  }

  private func open(_ address: String) throws {
    engine.navigate(tab, to: try XCTUnwrap(URL(string: address)))
    engine.finishLoad(tab, title: "Page")
  }

  private var boosts: WindowBoosts { controller.boosts! }
  private var css: String {
    engine.inMemoryBoosts.applied.first.map { $0.generatedCSS + $0.css } ?? ""
  }
  private var stored: SiteBoost? { center.boost(of: "fieldguide.example") }

  private func openPanel() throws -> BoostPanelView {
    controller.toggleBoostPanel()
    let view = try XCTUnwrap(boosts.panel.view)
    view.layoutSubtreeIfNeeded()
    return view
  }

  private func menuTitles() -> [String] { controller.urlBar.contextMenu().items.map(\.title) }

  // MARK: The way in

  func testTheMenuOffersABoostOnlyWhereOneRuns() throws {
    XCTAssertTrue(controller.canBoost)
    XCTAssertEqual(menuTitles().first, "Boost This Site")
    try open("chrome://settings/")
    XCTAssertFalse(controller.canBoost)
    XCTAssertFalse(menuTitles().contains("Boost This Site"))
    try open("file:///tmp/notes.html")
    XCTAssertFalse(controller.canBoost)
  }

  /// These windows may be on a normal profile (#557): the engine must know them before their first page.
  func testAPrivateWindowGetsNoStoredBoostAndNorDoesWhatItOpens() throws {
    center.change("fieldguide.example") { boost in
      boost.pageColor = .paper
      boost.script = "run()"
      boost.scriptSchemes = ["https"]
    }
    XCTAssertEqual(engine.inMemoryBoosts.content(for: tab)?.script, "run()")
    let hidden = ShellWindowController(engine: engine, sidebar: StubSidebar.sample(), toolbarSetting: .ephemeral())
    defer { hidden.close() }
    hidden.boosts = WindowBoosts(center: center, owner: hidden)
    hidden.makeIncognito()
    hidden.showWindow(nil)
    var early: [TabID] = []
    let watch = engine.observe { [engine] event in
      if case .tabCreated(let tab) = event, engine!.inMemoryBoosts.site(of: tab) != nil { early.append(tab) }
    }
    hidden.openPrivately(try XCTUnwrap(URL(string: "https://fieldguide.example/")))
    let page = try XCTUnwrap(hidden.currentTab)
    XCTAssertNil(engine.inMemoryBoosts.content(for: page))
    XCTAssertFalse(hidden.canBoost)
    hidden.toggleBoostPanel()
    XCTAssertEqual(hidden.boosts?.panel.isShown, false)

    let opener = try XCTUnwrap(engine.snapshot(of: page)?.window)
    engine.windowHostProvider = { _ in StubWindowHost() }
    let opened = try XCTUnwrap(engine.openEngineWindow(EngineWindowRequest(
      kind: .page, openerWindow: opener, profile: EngineProfileID("Default"),
      initialURL: URL(string: "https://fieldguide.example/"))))
    let popup = try XCTUnwrap(engine.activeTab(in: opened))
    XCTAssertNil(engine.inMemoryBoosts.content(for: popup))
    XCTAssertEqual(early, [])
    XCTAssertNotNil(engine.inMemoryBoosts.content(for: tab), "the other window keeps its own")
    withExtendedLifetime(watch) {}
  }

  func testThePanelStandsAtTheWindowsEdgeWithItsTailAtTheSitesGlyph() throws {
    for size in [NSSize(width: 1200, height: 800), NSSize(width: 640, height: 420)] {
      try makeWindow(width: size.width, height: size.height)
      _ = try openPanel()
      let body = try XCTUnwrap(boosts.panel.shell).body, window = try XCTUnwrap(controller.window)
      let onScreen = try XCTUnwrap(body.window).convertToScreen(body.convert(body.bounds, to: nil))
      XCTAssertEqual(onScreen.minX - window.frame.minX, PopoverMetrics.windowMargin, "\(size)")
    }
  }

  func testAWindowWithoutACenterOffersNone() throws {
    try makeWindow(offers: false)
    XCTAssertFalse(controller.canBoost)
    XCTAssertFalse(menuTitles().contains("Boost This Site"))
    controller.toggleBoostPanel()
    XCTAssertNil(controller.boosts)
  }

  func testAnEngineWithoutBoostsGetsNoCenter() {
    XCTAssertNil(BoostsCenter(engine: InMemoryEngine(), boosts: []))
  }

  func testTheMenuItemOpensThePanel() throws {
    let item = try XCTUnwrap(controller.urlBar.contextMenu().items.first)
    XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
    XCTAssertTrue(boosts.panel.isShown)
  }

  func testVoiceOverHasTheWayInAsAnAction() throws {
    let bar = controller.urlBar
    let action = try XCTUnwrap(bar.accessibilityCustomActions()?.first { $0.name == "Boost This Site" })
    XCTAssertEqual(action.handler?(), true)
    XCTAssertTrue(boosts.panel.isShown)
    try open("chrome://settings/")
    XCTAssertFalse((bar.accessibilityCustomActions() ?? []).contains { $0.name == "Boost This Site" })
  }

  // MARK: The panel

  func testOpeningThePanelMakesNoBoost() throws {
    let view = try openPanel()
    XCTAssertNil(stored)
    XCTAssertFalse(view.deleteButton.isEnabled)
    XCTAssertFalse(view.onSwitch.isEnabled)
    XCTAssertEqual(view.siteLabel.stringValue, "fieldguide.example")
    XCTAssertEqual(boosts.panel.shell?.panel.accessibilityLabel(), "Boost for fieldguide.example")
    XCTAssertTrue(boosts.panel.shell?.panel.firstResponder === view.colors.choices[0])
  }

  func testColorAndFontReachThePageAtOnceAndGoAgain() throws {
    let view = try openPanel()
    view.colors.choices[1].performClick(nil)
    XCTAssertEqual(stored?.pageColor, .paper)
    XCTAssertFalse(css.isEmpty)
    XCTAssertEqual(view.colors.chosen, 1)
    XCTAssertTrue(view.deleteButton.isEnabled)
    view.fonts.choices[2].performClick(nil)
    XCTAssertEqual(stored?.font, .serif)
    view.colors.choices[0].performClick(nil)
    view.fonts.choices[0].performClick(nil)
    XCTAssertNil(stored, "nothing is left of it")
    XCTAssertEqual(engine.inMemoryBoosts.applied, [])
  }

  func testTurningOffKeepsTheBoostAndAsksNothing() throws {
    let view = try openPanel()
    view.colors.choices[3].performClick(nil)
    view.onSwitched?(false)
    XCTAssertEqual(stored?.pageColor, .sky)
    XCTAssertEqual(stored?.isOn, false)
    XCTAssertEqual(engine.inMemoryBoosts.applied, [])
    XCTAssertNil(boosts.deleteSheet)
    view.onSwitched?(true)
    XCTAssertFalse(css.isEmpty)
  }

  func testTheArrowKeysMoveTheChoiceAndTabStopsOnceInAGroup() throws {
    let view = try openPanel()
    XCTAssertEqual(view.colors.choices.filter(\.acceptsFirstResponder).count, 1)
    view.colors.choices[0].onStep?(-1)
    XCTAssertEqual(view.colors.chosen, view.colors.choices.count - 1, "around the end")
    XCTAssertEqual(stored?.pageColor, .night)
    XCTAssertTrue(boosts.panel.shell?.panel.firstResponder === view.colors.choices.last)
    XCTAssertEqual(view.colors.choices.filter(\.acceptsFirstResponder).count, 1)
  }

  func testVoiceOverReadsTheGroupsAsRadioGroups() throws {
    let view = try openPanel()
    XCTAssertEqual(view.colors.accessibilityRole(), .radioGroup)
    XCTAssertEqual(view.colors.accessibilityLabel(), "Page color")
    let swatch = view.colors.choices[1]
    XCTAssertEqual(swatch.cell?.accessibilityRole(), .radioButton)
    XCTAssertEqual(swatch.cell?.accessibilityLabel(), "Paper")
    XCTAssertEqual(swatch.cell?.accessibilityValue() as? NSNumber, 0)
    swatch.performClick(nil)
    XCTAssertEqual(swatch.cell?.accessibilityValue() as? NSNumber, 1)
  }

  func testShowBringsAHiddenElementBackAndKeepsTheKeyboard() throws {
    center.hide(banner, on: "fieldguide.example")
    center.hide(footer, on: "fieldguide.example")
    let view = try openPanel()
    XCTAssertEqual(view.rows.map(\.label.stringValue), ["Newsletter banner", "Footer"])
    boosts.panel.shell?.panel.makeFirstResponder(view.rows[0].showButton)
    view.rows[0].showButton.performClick(nil)
    XCTAssertEqual(stored?.hidden.map(\.selector), ["footer.site"])
    XCTAssertTrue(boosts.panel.shell?.panel.firstResponder === view.rows[0].showButton)
    view.rows[0].showButton.performClick(nil)
    XCTAssertNil(stored)
    XCTAssertTrue(boosts.panel.shell?.panel.firstResponder === view.hideButton)
  }

  func testEveryControlLiesInsideThePanelAlsoWithManyRowsInALowWindow() throws {
    for index in 0..<30 {
      center.hide(BoostElement(selector: "#e\(index)", name: String(repeating: "A long name ", count: 8), frame: .zero),
                  on: "fieldguide.example")
    }
    try makeWindow(width: 760, height: 480)
    let view = try openPanel()
    let window = try XCTUnwrap(controller.window)
    XCTAssertTrue(window.frame.contains(try XCTUnwrap(boosts.panel.shell).panel.frame))
    XCTAssertEqual(view.codeButton.frame.maxX - view.codeButton.metrics.padding, view.rows[0].frame.maxX, accuracy: 1,
                   "Code... ends where Show does")
    for button in [view.doneButton, view.deleteButton] {
      XCTAssertTrue(view.bounds.contains(button.frame))
      XCTAssertGreaterThanOrEqual(button.frame.minY, view.scrollView.frame.maxY)
      XCTAssertLessThanOrEqual(button.frame.maxY, view.bounds.maxY)
    }
    XCTAssertGreaterThan(view.scrollView.documentView!.frame.height, view.scrollView.frame.height)
    XCTAssertNotNil(view.scrollView.layer?.mask, "more below fades out")
    for row in view.rows {
      row.layoutSubtreeIfNeeded()
      XCTAssertLessThanOrEqual(row.label.frame.maxX, row.showButton.frame.minX)
    }
  }

  func testAnotherSiteOrTabClosesThePanelAndThePagesOwnMoveDoesNot() throws {
    _ = try openPanel()
    try open("https://fieldguide.example/other")
    XCTAssertTrue(boosts.panel.isShown)
    try open("https://elsewhere.example/")
    XCTAssertFalse(boosts.panel.isShown)
  }

  func testDeleteAsksFirst() throws {
    center.change("fieldguide.example") { $0.css = "a { color: red }" }
    let view = try openPanel()
    view.deleteButton.performClick(nil)
    let sheet = try XCTUnwrap(boosts.deleteSheet)
    XCTAssertFalse(boosts.panel.isShown)
    XCTAssertTrue(WindowBoosts.deleteQuestion(stored!).paragraphs[0].text.contains("The code you wrote"))
    XCTAssertNotNil(stored)
    try XCTUnwrap(sheet.view.cancelButton).performClick(nil)
    XCTAssertNotNil(stored)
    XCTAssertNil(boosts.deleteSheet)
    let again = try openPanel()
    again.deleteButton.performClick(nil)
    try XCTUnwrap(boosts.deleteSheet).view.primaryButton.performClick(nil)
    XCTAssertNil(stored)
    XCTAssertNil(boosts.deleteSheet)
    XCTAssertEqual(engine.inMemoryBoosts.applied, [])
  }

  /// Nothing keeps the question's window once it is answered (#805).
  func testTheDeleteQuestionGoesWithItsAnswer() throws {
    center.change("fieldguide.example") { $0.css = "a { color: red }" }
    weak var window: NSWindow?
    try autoreleasepool {
      try openPanel().deleteButton.performClick(nil)
      let sheet = try XCTUnwrap(boosts.deleteSheet)
      window = sheet.window
      XCTAssertNotNil(window?.sheetParent)
      sheet.view.primaryButton.performClick(nil)
    }
    waitUntil("the question's window to go") { autoreleasepool { window == nil } }
  }

  // MARK: Picking

  private func startPicking() throws -> BoostPickerView {
    try openPanel().hideButton.performClick(nil)
    let picker = try XCTUnwrap(boosts.picker)
    picker.isPointerOnLabel = { false }
    picker.layoutSubtreeIfNeeded()
    return picker
  }

  func testACaptureEndsPicking() throws {
    controller.capture.announce = { _ in }
    engine.holdsFullPageParts = true
    let capture = controller.capture
    for start in [{ capture.start() }, { capture.captureFullPage() }] {
      _ = try startPicking()
      start()
      XCTAssertTrue(capture.isCapturing, "fixture: a capture")
      XCTAssertNil(boosts.picker)
      capture.cancel()
    }
  }

  func testPickingEndsACapture() throws {
    controller.capture.announce = { _ in }
    engine.holdsFullPageParts = true
    controller.capture.captureFullPage()
    XCTAssertTrue(controller.capture.isCapturing, "fixture: a capture")
    let picker = try startPicking()
    XCTAssertFalse(controller.capture.isCapturing)
    XCTAssertTrue(controller.window?.firstResponder === picker.doneButton, "Escape is the picker's")
  }

  func testADialogOfThePageEndsPicking() throws {
    _ = try startPicking()
    let dialog = try XCTUnwrap(engine.raiseDialog(in: tab, kind: .confirm, message: "Really?"))
    XCTAssertNil(boosts.picker)
    engine.respond(to: dialog, accepted: false, userInput: nil)
  }

  func testAPromptSheetOfThePageEndsPicking() throws {
    _ = try startPicking()
    let prompt = try XCTUnwrap(
      engine.raisePagePrompt(in: tab, .signIn(SignInPrompt(isSecure: true, userName: "robin"))))
    XCTAssertNil(boosts.picker)
    engine.pagePrompts?.respond(toPagePrompt: prompt, .dismiss)
  }

  func testEscapeWhilePickingKeepsFullScreen() throws {
    XCTAssertFalse(controller.fullScreen.isEscapeTaken(), "fixture: nothing else takes it")
    _ = try startPicking()
    XCTAssertTrue(controller.fullScreen.isEscapeTaken())
  }

  /// None of them ends in an ellipsis.
  private func assertWhole(_ labels: [NSTextField], line: UInt = #line) {
    for label in labels {
      let hidden = label.cell?.expansionFrame(withFrame: label.bounds, in: label)
      XCTAssertEqual(hidden, .zero, label.stringValue, line: line)
    }
  }

  func testHideAnElementPicksOnThePageAndGivesThePanelBack() throws {
    let picker = try startPicking()
    let fake = engine.inMemoryBoosts
    XCTAssertFalse(boosts.panel.isShown)
    XCTAssertTrue(fake.isPicking(in: tab))
    assertWhole([picker.promptLabel])
    XCTAssertEqual(said, ["Picking. Click an element to hide it"])
    XCTAssertTrue(controller.window?.firstResponder === picker.doneButton)

    fake.hover(banner, in: tab)
    XCTAssertFalse(picker.details.isHidden)
    XCTAssertEqual(picker.nameLabel.stringValue, "Newsletter banner")
    assertWhole([picker.nameLabel, picker.selectorLabel])
    XCTAssertEqual(picker.outline.path?.boundingBox, banner.frame.insetBy(dx: -3, dy: -3))
    XCTAssertEqual(picker.details.frame.maxY, banner.frame.minY, "the pointer gets there without leaving the element")

    fake.click(banner, in: tab)
    XCTAssertEqual(stored?.hidden, [.init(selector: "#banner", name: "Newsletter banner")])
    XCTAssertTrue(css.contains("#banner"))
    XCTAssertEqual(picker.countLabel.stringValue, "1 hidden")
    picker.layoutSubtreeIfNeeded()
    assertWhole([picker.promptLabel, picker.countLabel])
    XCTAssertTrue(picker.details.isHidden)
    XCTAssertTrue(controller.window?.firstResponder === picker.doneButton)

    picker.doneButton.performClick(nil)
    XCTAssertNil(boosts.picker)
    XCTAssertNil(picker.superview)
    XCTAssertFalse(fake.isPicking(in: tab))
    XCTAssertTrue(boosts.panel.isShown)
  }

  /// Only the user's press turns a Boost on, and never with its script.
  func testHideAnElementTurnsTheBoostOnWithoutItsScriptAndAnEventDoesNot() throws {
    center.change("fieldguide.example") { boost in
      boost.script = "run()"
      boost.scriptSchemes = ["https"]
      boost.isOn = false
    }
    _ = try startPicking()
    XCTAssertEqual(stored?.isOn, true)
    XCTAssertEqual(engine.inMemoryBoosts.applied, [], "the script waits")
    XCTAssertEqual(stored?.script, "run()")
    center.setOn(false, for: "fieldguide.example")          // in the Library, while picking goes on
    engine.inMemoryBoosts.click(banner, in: tab)
    XCTAssertEqual(stored?.hidden.count, 1)
    XCTAssertEqual(stored?.isOn, false)
    XCTAssertEqual(engine.inMemoryBoosts.applied, [])
  }

  func testWhatThePageNamesIsCleanedAndAFrameThatIsNoneIsDropped() throws {
    let picker = try startPicking(), fake = engine.inMemoryBoosts
    fake.hover(BoostElement(selector: "#a", name: "One\ntwo\u{202E}", frame: banner.frame), in: tab)
    XCTAssertEqual(picker.nameLabel.stringValue, "One two")
    let broken = BoostElement(selector: "#b", name: "b", frame: CGRect(x: CGFloat.nan, y: 0, width: 1, height: 1))
    fake.hover(broken, in: tab)
    XCTAssertNil(picker.element)
    fake.click(broken, in: tab)
    XCTAssertNil(stored)
    fake.click(BoostElement(selector: "#c", name: String(repeating: "x", count: 900), frame: .zero), in: tab)
    XCTAssertEqual(stored?.hidden.first?.name.count, 100)
  }

  func testUndoShowsTheLastHiddenElement() throws {
    let picker = try startPicking()
    XCTAssertFalse(picker.undoButton.isEnabled)
    engine.inMemoryBoosts.click(banner, in: tab)
    engine.inMemoryBoosts.click(footer, in: tab)
    picker.undoButton.performClick(nil)
    XCTAssertEqual(stored?.hidden.map(\.name), ["Newsletter banner"])
    XCTAssertEqual(said.last, "Footer shown")
    picker.undoButton.performClick(nil)
    XCTAssertNil(stored)
    XCTAssertFalse(picker.undoButton.isEnabled)
    XCTAssertTrue(controller.window?.firstResponder === picker.doneButton)
  }

  func testUndoLeavesWhatWasHiddenBefore() throws {
    center.hide(banner, on: "fieldguide.example")
    let picker = try startPicking()
    engine.inMemoryBoosts.click(banner, in: tab)
    XCTAssertFalse(picker.undoButton.isEnabled)
    XCTAssertEqual(stored?.hidden.count, 1)
  }

  func testOnlyTheBarAndTheLabelTakeThePointer() throws {
    let picker = try startPicking()
    engine.inMemoryBoosts.hover(banner, in: tab)
    let host = try XCTUnwrap(picker.superview)
    func hit(_ point: NSPoint) -> NSView? { picker.hitTest(picker.convert(point, to: host)) }
    XCTAssertNil(hit(NSPoint(x: 140, y: 230)))
    XCTAssertNotNil(hit(NSPoint(x: picker.bar.frame.midX, y: picker.bar.frame.midY)))
    XCTAssertNotNil(hit(NSPoint(x: picker.details.frame.midX, y: picker.details.frame.midY)))
  }

  func testUnderThePointerOnTheLabelTheElementStays() throws {
    let picker = try startPicking()
    engine.inMemoryBoosts.hover(banner, in: tab)
    picker.isPointerOnLabel = { true }
    engine.inMemoryBoosts.hover(footer, in: tab)
    XCTAssertEqual(picker.element, banner)
    picker.hideButton.performClick(nil)
    XCTAssertEqual(stored?.hidden.map(\.selector), ["#banner"])
  }

  func testWhateverIsNoSelectorIsNotHidden() throws {
    _ = try startPicking()
    engine.inMemoryBoosts.click(BoostElement(selector: "a{} body", name: "Trick", frame: .zero), in: tab)
    XCTAssertNil(stored)
    XCTAssertEqual(said.last, "Trick cannot be hidden")
  }

  func testPickingEndsWithThePageAndWithEscape() throws {
    var picker = try startPicking()
    engine.navigate(tab, to: URL(string: "https://fieldguide.example/next")!)
    XCTAssertNil(boosts.picker)
    XCTAssertFalse(boosts.panel.isShown)
    engine.finishLoad(tab, title: "Next")
    picker = try startPicking()
    picker.cancelOperation(nil)
    XCTAssertNil(boosts.picker)
    XCTAssertFalse(engine.inMemoryBoosts.isPicking(in: tab))
  }

  func testTheBarFitsASmallWindow() throws {
    try makeWindow(width: 520, height: 400)
    let picker = try startPicking()
    picker.showCount(12)
    picker.layoutSubtreeIfNeeded()
    XCTAssertGreaterThanOrEqual(picker.bar.frame.minX, 0)
    XCTAssertLessThanOrEqual(picker.bar.frame.maxX, picker.bounds.maxX)
    XCTAssertLessThanOrEqual(picker.promptLabel.frame.maxX, picker.countLabel.frame.minX)
    XCTAssertLessThanOrEqual(picker.countLabel.frame.maxX, picker.undoButton.frame.minX)
    XCTAssertLessThanOrEqual(picker.undoButton.frame.maxX, picker.doneButton.frame.minX)
  }

  // MARK: Code

  private func openCode() throws -> BoostCodePane {
    try openPanel().codeButton.performClick(nil)
    let pane = try XCTUnwrap(boosts.codePane)
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    pane.layoutSubtreeIfNeeded()
    return pane
  }

  private func type(_ text: String, in pane: BoostCodePane) {
    let editor = pane.editor
    editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
  }

  func testTheCodePaneStandsBesideThePage() throws {
    let page = try XCTUnwrap(engine.contentView(for: tab))
    let before = page.frame
    let pane = try openCode()
    XCTAssertEqual(pane.frame.width, BoostCodePane.width)
    XCTAssertEqual(pane.frame.height, before.height)
    XCTAssertEqual(page.frame.width, before.width - BoostCodePane.width)
    XCTAssertTrue(controller.window?.firstResponder === pane.editor)
    pane.doneButton.performClick(nil)
    XCTAssertNil(pane.superview)
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    XCTAssertEqual(page.frame, before)
  }

  func testWhatLiesOverThePageStaysBesideTheCode() throws {
    let card = controller.rootView.card, pane = try openCode()
    engine.zoomIn(tab)
    controller.findBar.open()
    let pill = card.ensureStatusPill()
    pill.isHidden = false
    card.needsLayout = true
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    let left = pane.convert(pane.bounds, to: card).minX
    for (name, view) in [("find bar", card.findBarView), ("zoom pill", card.zoomPillView), ("status pill", pill)]
      as [(String, NSView?)] {
      let view = try XCTUnwrap(view, name)
      XCTAssertFalse(view.isHidden, name)
      XCTAssertLessThanOrEqual(view.frame.maxX, left, name)
    }
    XCTAssertLessThanOrEqual(StatusPillGeometry.frame(corner: .trailing, width: 200, in: card.messageBounds).maxX, left)
  }

  func testDockedToolsAndTheCodePaneShareTheCard() throws {
    let card = controller.rootView.card, page = try XCTUnwrap(engine.contentView(for: tab))
    let whole = page.frame, pane = try openCode()
    engine.dockTools(of: tab, .right, length: 260)
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    let tools = try XCTUnwrap(card.dockedTools)
    XCTAssertEqual(pane.frame.width, BoostCodePane.width)
    XCTAssertEqual(tools.frame.maxX, pane.frame.minX, "the tools end where the code starts")
    XCTAssertEqual(page.frame.width, whole.width - BoostCodePane.width - 260)
    XCTAssertLessThanOrEqual(card.messageBounds.maxX, pane.frame.minX)
    pane.doneButton.performClick(nil)
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    XCTAssertEqual(tools.frame.maxX, whole.maxX, "the tools take the code's place")
    XCTAssertEqual(page.frame.width, whole.width - 260)
  }

  func testThePickerCoversOnlyThePageBesideDockedToolsAndEscapeEndsIt() throws {
    let card = controller.rootView.card, page = try XCTUnwrap(engine.contentView(for: tab))
    engine.dockTools(of: tab, .bottom, length: 200)
    let picker = try startPicking()
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    XCTAssertTrue(card.pageToolView === picker)
    XCTAssertEqual(picker.frame, page.frame)
    let holder = try XCTUnwrap(controller.window?.firstResponder)
    XCTAssertTrue(holder === picker.doneButton)
    XCTAssertTrue(holder.tryToPerform(#selector(NSResponder.cancelOperation(_:)), with: nil))
    XCTAssertNil(boosts.picker)
    XCTAssertFalse(engine.inMemoryBoosts.isPicking(in: tab))
  }

  func testPickingEndsWhenDockedToolsHideThePage() throws {
    let card = controller.rootView.card
    engine.dockTools(of: tab, .bottom, length: 200)
    _ = try startPicking()
    engine.setToolsHidePage(true, in: tab)
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    XCTAssertNil(boosts.picker)
    XCTAssertNil(card.pageToolView)
    XCTAssertFalse(engine.inMemoryBoosts.isPicking(in: tab))
    XCTAssertEqual(card.dockedTools?.holdsKeyboard, true, "the tools get the picker's keyboard")
    boosts.startPicking()
    XCTAssertNil(boosts.picker, "there is no page to pick on")
    engine.setToolsHidePage(false, in: tab)
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    XCTAssertNil(boosts.picker, "it does not come back with the page")
    _ = try startPicking()
  }

  func testPickingEndsWhenTheCardGetsTooNarrowForThePage() throws {
    let card = controller.rootView.card
    engine.dockTools(of: tab, .right, length: 300)
    _ = try startPicking()
    var width = card.frame.width
    while !card.toolsHidePage, width > 200 {
      width -= 20
      card.setFrameSize(NSSize(width: width, height: card.frame.height))
      card.layoutSubtreeIfNeeded()
    }
    XCTAssertTrue(card.toolsHidePage, "the card never got too narrow for the page")
    XCTAssertNil(boosts.picker)
    XCTAssertFalse(engine.inMemoryBoosts.isPicking(in: tab))
    XCTAssertEqual(card.dockedTools?.holdsKeyboard, true)
  }

  /// The code pane takes the room the page would have beside the tools: Hide an Element closes it first.
  func testHideAnElementClosesTheCodePaneToMakeRoomForThePage() throws {
    let card = controller.rootView.card
    _ = try openCode()
    engine.dockTools(of: tab, .right, length: 300)
    var width = card.frame.width
    while !card.toolsHidePage, width > 300 {
      width -= 20
      card.setFrameSize(NSSize(width: width, height: card.frame.height))
      card.layoutSubtreeIfNeeded()
    }
    XCTAssertTrue(card.toolsHidePage, "fixture: no room for the page beside the code")
    let panel = try openPanel()
    XCTAssertTrue(panel.hideButton.isEnabled, "closing the code may make room")
    panel.hideButton.performClick(nil)
    XCTAssertNil(boosts.codePane)
    XCTAssertNotNil(boosts.picker)
    XCTAssertFalse(card.toolsHidePage)
  }

  func testHideAnElementIsOffWhileDockedToolsHideThePage() throws {
    engine.dockTools(of: tab, .bottom, length: 200)
    let panel = try openPanel()
    XCTAssertTrue(panel.hideButton.isEnabled)
    engine.setToolsHidePage(true, in: tab)
    XCTAssertFalse(panel.hideButton.isEnabled, "there is no page to pick on")
    engine.setToolsHidePage(false, in: tab)
    XCTAssertTrue(panel.hideButton.isEnabled)
  }

  /// The room is checked without the code pane, which then stays open.
  func testHideAnElementWithNoPageEvenWithoutTheCodeKeepsThePanel() throws {
    _ = try openCode()
    engine.dockTools(of: tab, .bottom, length: 200)
    engine.setToolsHidePage(true, in: tab)
    let panel = try openPanel()
    XCTAssertFalse(panel.hideButton.isEnabled, "closing the code would make no room")
    boosts.startPicking()                                   // a press that was on its way
    XCTAssertNil(boosts.picker)
    XCTAssertNotNil(boosts.codePane)
    XCTAssertTrue(boosts.panel.isShown)
  }

  func testCSSAppliesWhileTyping() throws {
    let pane = try openCode()
    XCTAssertEqual(pane.status, "")
    type("h1 { color: teal }", in: pane)
    XCTAssertTrue(css.contains("h1 { color: teal }"))
    XCTAssertEqual(pane.status, "Applied")
    center.setOn(false, for: "fieldguide.example")
    XCTAssertEqual(pane.statusLabel.stringValue, "Boost is off")
  }

  func testAScriptRunsOnlyAfterRunAndReload() throws {
    let pane = try openCode()
    pane.show(.script)
    type("document.title = 'x'", in: pane)
    XCTAssertEqual(engine.inMemoryBoosts.applied, [])
    XCTAssertEqual(stored?.script, "")
    XCTAssertEqual(pane.status, "Not run yet")
    XCTAssertTrue(pane.runButton.isEnabled)
    pane.runButton.performClick(nil)
    XCTAssertEqual(engine.inMemoryBoosts.applied.first?.script, "document.title = 'x'")
    XCTAssertEqual(engine.snapshot(of: tab)?.isLoading, true, "it reloads")
    XCTAssertEqual(pane.status, "Applied")
    XCTAssertFalse(pane.runButton.isEnabled)
    XCTAssertTrue(boosts.codePane === pane, "a reload of the same site keeps the pane")
    XCTAssertEqual(stored?.scriptSchemes, ["https"])
  }

  func testAScriptLetRunOnHTTPSWaitsOnHTTP() throws {
    center.change("fieldguide.example") { boost in
      boost.script = "run()"
      boost.scriptSchemes = ["https"]
    }
    let pane = try openCode()
    pane.show(.script)
    XCTAssertEqual(pane.status, "Applied")
    XCTAssertFalse(pane.runButton.isEnabled)
    try open("http://fieldguide.example/")
    XCTAssertTrue(boosts.codePane === pane, "the site is the same")
    XCTAssertEqual(engine.inMemoryBoosts.content(for: tab)?.script, "")
    XCTAssertEqual(pane.statusLabel.stringValue, "Not run on http")
    pane.layoutSubtreeIfNeeded()
    assertWhole([pane.statusLabel])
    XCTAssertTrue(pane.runButton.isEnabled)
    pane.runButton.performClick(nil)
    XCTAssertEqual(engine.inMemoryBoosts.content(for: tab)?.script, "run()")
    XCTAssertEqual(stored?.scriptSchemes, ["http", "https"])
  }

  func testAnEmptiedScriptStopsWithDone() throws {
    center.change("fieldguide.example") { boost in
      boost.css = "a {}"
      boost.script = "run()"
      boost.scriptSchemes = ["https"]
    }
    let pane = try openCode()
    pane.show(.script)
    type("", in: pane)
    XCTAssertEqual(pane.status, "")
    XCTAssertFalse(pane.runButton.isEnabled)
    XCTAssertEqual(engine.inMemoryBoosts.applied.map(\.script), [""])
    pane.doneButton.performClick(nil)
    XCTAssertEqual(stored?.shownScript, "")
    XCTAssertFalse(try openPanel().reloadButton.isHidden, "the open page still has it")
  }

  func testDoneKeepsWhatWasTypedWithoutRunningIt() throws {
    let pane = try openCode()
    pane.show(.script)
    type("later()", in: pane)
    pane.doneButton.performClick(nil)
    XCTAssertEqual(stored?.scriptDraft, "later()")
    XCTAssertEqual(engine.inMemoryBoosts.applied, [])
    let again = try openCode()
    again.show(.script)
    XCTAssertEqual(again.editor.string, "later()")
  }

  func testAnEngineWithoutScriptsShowsCSSAlone() throws {
    engine.inMemoryBoosts.runsScripts = false
    let pane = try openCode()
    XCTAssertNil(pane.languagePicker)
    XCTAssertTrue(pane.runButton.isHidden)
  }

  func testTheEditorCorrectsNothingAndEscapeCloses() throws {
    let editor = try openCode().editor
    XCTAssertFalse(editor.isAutomaticQuoteSubstitutionEnabled)
    XCTAssertFalse(editor.isAutomaticDashSubstitutionEnabled)
    XCTAssertFalse(editor.isAutomaticTextReplacementEnabled)
    XCTAssertFalse(editor.isAutomaticSpellingCorrectionEnabled)
    XCTAssertFalse(editor.isRichText)
    XCTAssertEqual(editor.accessibilityLabel(), "CSS for fieldguide.example")
    editor.cancelOperation(nil)
    XCTAssertNil(boosts.codePane)
  }

  func testUndoStaysInItsOwnLanguage() throws {
    let pane = try openCode()
    type("a {}", in: pane)
    pane.show(.script)
    XCTAssertEqual(pane.editor.undoManager?.canUndo, false)
    pane.show(.css)
    XCTAssertEqual(pane.editor.undoManager?.canUndo, true)
  }

  func testUndoStepsGoWithATextChangedElsewhere() throws {
    let pane = try openCode()
    pane.show(.script)
    type("a long script()", in: pane)
    pane.show(.css)
    center.change("fieldguide.example") { $0.typeScript("b()") }
    pane.show(.script)
    XCTAssertEqual(pane.editor.string, "b()")
    XCTAssertEqual(pane.editor.undoManager?.canUndo, false)
    type("c {}", in: pane)
    pane.show(.css)
    center.remove("fieldguide.example")
    pane.show(.script)
    XCTAssertEqual(pane.editor.undoManager?.canUndo, false)
  }

  func testTheGutterNumbersTheLinesInView() throws {
    let pane = try openCode()
    XCTAssertEqual(pane.gutter.visibleLines().numbers, 1..<2)
    type((1...400).map { "/* \($0) */" }.joined(separator: "\n"), in: pane)
    pane.scrollView.contentView.scroll(to: NSPoint(x: 0, y: BoostEditor.inset.height + 100 * pane.editor.lineHeight))
    let lines = pane.gutter.visibleLines()
    XCTAssertEqual(lines.numbers.lowerBound, 101)
    XCTAssertEqual(lines.top, 0, accuracy: 0.5)
    XCTAssertLessThan(lines.numbers.count, 80)
  }

  func testAnotherSiteClosesTheCode() throws {
    let pane = try openCode()
    try open("https://elsewhere.example/")
    XCTAssertNil(boosts.codePane)
    XCTAssertNil(pane.superview)
  }

  func testThePanelOffersAReloadForAnotherScript() throws {
    center.change("fieldguide.example") { $0.script = "a()"; $0.scriptSchemes = ["https"] }
    var said: [String] = []
    boosts.panel.announce = { said.append($0) }
    let view = try openPanel()
    XCTAssertFalse(view.reloadButton.isHidden)
    center.change("fieldguide.example") { $0.font = .serif }
    XCTAssertEqual(said, ["JavaScript changes after a reload."], "once, not with every change")
    view.reloadButton.performClick(nil)
    XCTAssertTrue(view.reloadButton.isHidden)
    center.change("fieldguide.example") { $0.script = "b()" }
    XCTAssertEqual(said.count, 2, "the line came again")
    XCTAssertEqual(engine.snapshot(of: tab)?.isLoading, true)
  }

  // MARK: A page that comes later than its address

  private let elsewhere = URL(string: "https://elsewhere.example/")!

  /// In a new tab the address is there first: the way in comes with the page.
  func testTheWayInComesWithThePageNotWithItsAddress() throws {
    try open("chrome://settings/")
    engine.holdsCommits = true
    engine.navigate(tab, to: elsewhere)
    XCTAssertEqual(engine.snapshot(of: tab)?.url, elsewhere)
    XCTAssertFalse(controller.canBoost)
    XCTAssertFalse(menuTitles().contains("Boost This Site"))
    engine.commitLoad(tab)
    XCTAssertTrue(controller.canBoost)
    XCTAssertEqual(menuTitles().first, "Boost This Site")
  }

  func testThePanelAndTheCodeStayUntilAnotherSitesPageIsThere() throws {
    engine.holdsCommits = true
    for isCode in [false, true] {
      if isCode { _ = try openCode() } else { _ = try openPanel() }
      let isOpen = { [self] in isCode ? boosts.codePane != nil : boosts.panel.isShown }
      engine.navigate(tab, to: elsewhere)
      XCTAssertTrue(isOpen(), "code: \(isCode)")
      engine.commitLoad(tab)
      XCTAssertFalse(isOpen(), "code: \(isCode)")
      try open("https://fieldguide.example/trails")
    }
  }

  /// A click on a download starts a load too, and the page stays as it is.
  func testALoadThatLeavesThePageLeavesTheReloadNoticeAndPicking() throws {
    engine.holdsCommits = true
    center.change("fieldguide.example") { $0.script = "a()"; $0.scriptSchemes = ["https"] }
    XCTAssertEqual(boosts.tabsToReload, [tab])
    _ = try startPicking()
    engine.navigate(tab, to: elsewhere)
    engine.cancelLoad(tab)
    XCTAssertEqual(boosts.tabsToReload, [tab])
    XCTAssertNotNil(boosts.picker)
    XCTAssertTrue(engine.inMemoryBoosts.isPicking(in: tab))
    engine.reload(tab)
    XCTAssertEqual(boosts.tabsToReload, [tab])
    engine.commitLoad(tab)
    XCTAssertEqual(boosts.tabsToReload, [])
    XCTAssertNil(boosts.picker)
  }

  func testMotionMovesFromTheEdgeAndFadesUnderReduceMotion() throws {
    let pane = BoostCodePane(site: "a.example", center: center)
    pane.animateIn(reduceMotion: false)
    XCTAssertEqual(Set(pane.layer?.animationKeys() ?? []), ["opacity", "transform.translation.x"])
    let still = BoostCodePane(site: "a.example", center: center)
    still.animateIn(reduceMotion: true)
    XCTAssertEqual(still.layer?.animationKeys(), ["opacity"])
    XCTAssertEqual(still.layer?.animation(forKey: "opacity")?.duration, BoostCodePane.reducedDuration)
  }

  /// Nothing of the panel, the picker or the code pane keeps the closed window.
  func testClosingTheWindowEndsAllAndLetsGo() throws {
    for open in [startPicking, openCode, openPanel] as [() throws -> NSView] {
      weak var gone: ShellWindowController?
      weak var goneBoosts: WindowBoosts?
      try autoreleasepool {                              // made in here too, or the test's own pool keeps it
        try makeWindow()
        _ = try open()
        // A panel that is still fading out keeps its window until it has gone (#805).
        waitUntil("the panel left") { boosts.panel.isShown || controller.window?.childWindows?.isEmpty != false }
        gone = controller
        goneBoosts = controller.boosts
        closeWindow()
      }
      XCTAssertFalse(engine.inMemoryBoosts.isPicking(in: tab))
      waitUntil("the window is released") { gone == nil && goneBoosts == nil }
    }
  }
}

/// Boosts in a Split View (#645): each pane's bar has its own site's way in, and the code pane and the picker stand in
/// the pane they belong to.
@MainActor
final class BoostsInSplitTests: XCTestCase {
  private var engine: InMemoryEngine!
  private var controller: ShellWindowController!

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    engine = InMemoryEngine()
    engine.offersBoosts = true
    var sidebar = SidebarModel.Sidebar()
    let space = sidebar.addSpace(title: "Work")
    let split = try sidebar.addSplit(orientation: .horizontal, widthFactors: [0.5, 0.5], in: .today(space))
    let panes = try ["https://left.example/", "https://right.example/"].map {
      try sidebar.addTab(url: try XCTUnwrap(URL(string: $0)), title: "Page", in: .split(split))
    }
    controller = ShellWindowController(engine: engine, sidebar: ModelSidebarSource(sidebar: sidebar, now: { .now }),
                                       toolbarSetting: .ephemeral())
    let boosts = WindowBoosts(center: try XCTUnwrap(BoostsCenter(engine: engine, boosts: [])), owner: controller)
    boosts.reduceMotion = { true }
    boosts.announce = { _ in }
    controller.boosts = boosts
    controller.showWindow(nil)
    controller.window?.setFrame(NSRect(x: 100, y: 100, width: 1200, height: 800), display: false)
    controller.rootView.split.reduceMotion = { true }
    controller.rootView.reduceMotion = { true }
    controller.toolbarSetting.isVisible = true
    controller.activate(node: panes[0])
    for pane in panes { engine.finishLoad(try XCTUnwrap(controller.engineTab(of: pane)), title: "Page") }
    controller.window?.contentView?.layoutSubtreeIfNeeded()
  }

  override func tearDown() {
    closeAfterFades(controller)
    controller = nil
    engine = nil
  }

  private func bar(_ index: Int) -> URLBarView { controller.rootView.split.paneCards[index].toolbar.urlBar }

  func testAPanesBarOpensThePanelForItsOwnSite() throws {
    let boosts = try XCTUnwrap(controller.boosts)
    XCTAssertEqual(bar(1).contextMenu().items.first?.title, "Boost This Site")
    try XCTUnwrap(bar(1).onBoost)()
    XCTAssertEqual(boosts.panel.site, "right.example")
    let body = try XCTUnwrap(boosts.panel.shell).panel.frame
    let pane = try XCTUnwrap(controller.window).convertToScreen(bar(1).convert(bar(1).bounds, to: nil))
    XCTAssertTrue(body.minX < pane.maxX && body.maxX > pane.minX, "below the pane's own bar")
  }

  func testTheCodeStandsInTheFocusedPaneAndGoesWithTheFocus() throws {
    let boosts = try XCTUnwrap(controller.boosts)
    try XCTUnwrap(bar(1).onBoost)()
    boosts.showCode()
    let pane = try XCTUnwrap(boosts.codePane)
    XCTAssertTrue(pane.isDescendant(of: controller.rootView.split.paneCards[1]))
    XCTAssertNil(controller.rootView.split.paneCards[0].sidePaneView)
    XCTAssertNotNil(controller.focusPaneForToolbar(0))
    XCTAssertNil(boosts.codePane)
    XCTAssertNil(controller.rootView.split.paneCards[1].sidePaneView)
  }
}
