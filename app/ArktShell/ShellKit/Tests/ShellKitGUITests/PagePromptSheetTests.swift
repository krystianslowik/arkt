import AppKit
@testable import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// What a page asks for and waits on, as sheets over its page (#122): where they stand, what they answer, and that a
/// typed password never outlives its sheet.
@MainActor
final class PagePromptSheetTests: XCTestCase {
  private var window: NSWindow!
  private var page: NSView!
  private var engine: InMemoryEngine!
  private var tab: TabID!
  private var presenter: PagePromptPresenter!
  private var observation: EngineObservation?
  private var shown = true
  private var dialogIsUp = false
  private var now: TimeInterval = 100

  private let signIn = PagePrompt.Request.signIn(SignInPrompt(isSecure: true, userName: "robin"))
  private let saved = PagePrompt.Request.signIn(SignInPrompt(isSecure: true, userName: "robin", hasSavedPassword: true))
  private let certificates = PagePrompt.Request.certificate(["a", "b"].map {
    ClientCertificate(id: $0, name: "Certificate \($0)", issuer: "Example Station CA", expires: nil)
  })

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 700, height: 600), styleMask: [.titled],
                      backing: .buffered, defer: false)
    let root = NSView(frame: NSRect(x: 0, y: 0, width: 700, height: 600))
    page = NSView(frame: root.bounds)
    root.addSubview(page)
    window.contentView = root
    window.orderFront(nil)
    engine = InMemoryEngine()
    tab = engine.createTab(url: URL(string: "https://fieldguide.example/a")!,
                           in: engine.createWindow(host: StubWindowHost()))
    presenter = PagePromptPresenter(engine: engine, anchor: { [unowned self] _ in shown ? page : nil })
    presenter.reduceMotion = { true }
    presenter.clock = { [unowned self] in now }
    presenter.isOnScreen = { true }
    presenter.dimExitDuration = 0
    presenter.secondsSinceKey = { 60 }
    presenter.dialogIsUp = { [unowned self] _ in dialogIsUp }
    observation = engine.observe { [unowned self] in presenter.handle($0) }
  }

  // XCTest keeps each test case object until the run ends: release the windows too, not only hide them (#805).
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

  /// Raises `request` and lets its input protection run out.
  @discardableResult
  private func raise(_ request: PagePrompt.Request, pageSite: PromptSite? = nil) throws -> PagePromptSheet {
    _ = try XCTUnwrap(engine.raisePagePrompt(in: tab, request, pageSite: pageSite))
    let sheet = try XCTUnwrap(presenter.sheet(for: tab))
    now += 1
    return sheet
  }

  private func type(_ text: String, in field: PagePromptField?) throws {
    let field = try XCTUnwrap(field)
    field.field.stringValue = text
    field.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field.field))
  }

  private var answers: [PagePromptAnswer] { engine.promptState.answers.map(\.1) }

  // MARK: Place

  func testTheSheetHangsFromThePagesTopEdgeAndIsNamedAfterWhoAsks() throws {
    let sheet = try raise(signIn)
    let anchor = window.convertToScreen(page.convert(page.bounds, to: nil))
    XCTAssertTrue(window.childWindows?.contains(sheet.panel) == true)
    XCTAssertEqual(sheet.panel.frame.maxY, anchor.maxY)
    XCTAssertEqual(sheet.panel.frame.minX, anchor.minX + DialogPanel.anchorInset)
    XCTAssertEqual(sheet.panel.frame.width, PagePromptSheet.maxWidth)
    XCTAssertEqual(sheet.panel.accessibilityLabel(), "fieldguide.example. Sign in to continue")
  }

  func testInALowNarrowPageTheSheetScrollsAndStaysInside() throws {
    // With its buttons in a stack the sheet needs 267: the title, `leastMiddle` and the buttons always show.
    page.setFrameSize(NSSize(width: 300, height: 280))
    let many = PagePrompt.Request.certificate((0..<30).map {
      ClientCertificate(id: "\($0)", name: String(repeating: "Name ", count: 30), issuer: "CA", expires: nil)
    })
    let sheet = try raise(many)
    sheet.view.layoutSubtreeIfNeeded()
    XCTAssertEqual(sheet.panel.frame.width, 276)
    XCTAssertLessThanOrEqual(sheet.panel.frame.height, 280)
    XCTAssertTrue(sheet.view.bounds.contains(sheet.view.confirmButton.frame))
    XCTAssertTrue(sheet.view.bounds.contains(sheet.view.cancelButton.frame))
  }

  func testTheScrollingPartFadesWhileThereIsMoreBelow() throws {
    page.setFrameSize(NSSize(width: 300, height: 280))
    let many = PagePrompt.Request.certificate((0..<30).map {
      ClientCertificate(id: "\($0)", name: "Certificate \($0)", issuer: "CA", expires: nil)
    })
    let view = try raise(many).view
    view.layoutSubtreeIfNeeded()
    let scroll = view.scroll, document = try XCTUnwrap(scroll.documentView)
    let mask = try XCTUnwrap(scroll.layer?.mask as? CAGradientLayer)
    XCTAssertEqual(mask.frame, scroll.bounds)
    let edge = try XCTUnwrap(mask.locations?[1]).doubleValue * scroll.bounds.height
    XCTAssertEqual(edge, PagePromptMetrics.fade, accuracy: 0.01)
    // It is clear at the edge towards the buttons.
    let layer = try XCTUnwrap(scroll.layer), button = try XCTUnwrap(view.confirmButton.layer)
    let below = layer.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), from: button).y
    let clear = mask.startPoint.y * layer.bounds.height, solid = mask.endPoint.y * layer.bounds.height
    XCTAssertLessThan(abs(below - clear), abs(below - solid))
    // A row that the keyboard reaches stands clear of the fade.
    let row = try XCTUnwrap(view.list?.rows[10])
    XCTAssertTrue(view.window?.makeFirstResponder(row) == true)
    let place = row.convert(row.bounds, to: document)
    XCTAssertTrue(scroll.documentVisibleRect.contains(place))
    XCTAssertTrue(scroll.layer?.mask == nil
                    || place.maxY <= scroll.documentVisibleRect.maxY - PagePromptMetrics.fade + 0.5)
    document.scroll(NSPoint(x: 0, y: document.frame.maxY - scroll.documentVisibleRect.height))
    XCTAssertNil(scroll.layer?.mask, "nothing more below")
    document.scroll(.zero)
    XCTAssertNotNil(scroll.layer?.mask)
  }

  func testInALowPageTheFieldWithTheKeyboardShows() throws {
    page.setFrameSize(NSSize(width: 300, height: 200))
    let view = try raise(signIn).view
    view.layoutSubtreeIfNeeded()
    let scroll = view.scroll, document = try XCTUnwrap(scroll.documentView)
    for box in try [XCTUnwrap(view.passwordField), XCTUnwrap(view.userNameField), XCTUnwrap(view.passwordField)] {
      view.window?.makeFirstResponder(box.field)
      XCTAssertTrue(scroll.documentVisibleRect.contains(box.convert(box.bounds, to: document)))
    }
  }

  func testAFieldWithTheKeyboardStaysInSightWhenThePageGetsLower() throws {
    page.setFrameSize(NSSize(width: 700, height: 600))
    let sheet = try raise(signIn), view = sheet.view
    let box = try XCTUnwrap(view.passwordField), document = try XCTUnwrap(view.scroll.documentView)
    sheet.panel.makeFirstResponder(box.field)
    sheet.reposition(anchoredTo: NSRect(x: 200, y: 200, width: 700, height: 200))
    XCTAssertLessThan(view.scroll.frame.height, document.frame.height)
    XCTAssertTrue(view.scroll.documentVisibleRect.contains(box.convert(box.bounds, to: document)))
  }

  func testNothingFadesWhereAllOfItShows() throws {
    let view = try raise(certificates).view
    view.layoutSubtreeIfNeeded()
    XCTAssertNil(view.scroll.layer?.mask)
  }

  func testALongNameEndsWithDotsUntilItIsEdited() throws {
    let name = String(repeating: "robin.moss.", count: 12) + "end"
    let sheet = try raise(.signIn(SignInPrompt(isSecure: true, userName: name)))
    sheet.view.layoutSubtreeIfNeeded()
    let field = try XCTUnwrap(sheet.view.userNameField?.field)
    sheet.panel.makeFirstResponder(nil)
    XCTAssertEqual(field.cell?.lineBreakMode, .byTruncatingTail)
    XCTAssertEqual(field.cell?.isScrollable, false, "it would cut the name without a sign")
    // While it is edited the end of the name can be reached.
    sheet.panel.makeFirstResponder(field)
    let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
    editor.setSelectedRange(NSRange(location: name.utf16.count, length: 0))
    editor.scrollRangeToVisible(editor.selectedRange())
    XCTAssertGreaterThan(try XCTUnwrap(editor.superview as? NSClipView).bounds.minX, 0)
  }

  func testAPageThatAsksIsEmptyAndOneThatHangsIsNotDimmed() throws {
    XCTAssertEqual(try raise(signIn).pageDim?.hidesPage, true)
    engine.navigate(tab, to: URL(string: "https://fieldguide.example/b")!)
    let frame = try raise(.signIn(SignInPrompt(isForPage: false, isSecure: true)))
    XCTAssertEqual(frame.pageDim?.hidesPage, false)
    XCTAssertEqual(frame.pageDim?.blocksPage, true)
    engine.navigate(tab, to: URL(string: "https://fieldguide.example/c")!)
    XCTAssertNil(try raise(.unresponsive(UnresponsivePrompt())).pageDim)
  }

  // MARK: Answers

  func testATypedPasswordIsAnsweredOnceAndLeavesTheSheet() throws {
    let sheet = try raise(signIn)
    try type("moss-secret", in: sheet.view.passwordField)
    sheet.view.confirmButton.performClick(nil)
    sheet.view.confirmButton.performClick(nil)
    XCTAssertEqual(answers, [.signIn(SignInCredentials(userName: "robin", password: .typed("moss-secret")))])
    XCTAssertNil(presenter.sheet(for: tab))
    assertNoPassword(in: sheet)
  }

  /// No prompt leaves a window behind: ours go with their sheets, and macOS uses its one password window again.
  func testTenPasswordPromptsLeaveNoWindowEach() throws {
    let before = autoreleasepool { Set(NSApp.windows.map(ObjectIdentifier.init)) }
    for _ in 0..<10 {
      try autoreleasepool {
        let sheet = try raise(signIn)
        sheet.panel.makeKey()
        XCTAssertTrue(sheet.panel.makeFirstResponder(sheet.view.passwordField?.field))
        for _ in 0..<5 { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) }
        sheet.view.cancelButton.performClick(nil)
        XCTAssertNil(presenter.sheet(for: tab))
      }
    }
    waitUntil("the sheets' windows to go") {
      autoreleasepool { WindowLeakGuard.leftOpen(before: before, after: NSApp.windows).isEmpty }
    }
    let new = NSApp.windows.filter { !before.contains(ObjectIdentifier($0)) }
    XCTAssertLessThanOrEqual(new.filter { "\(type(of: $0))" == "SPRoundedWindow" }.count, 1, WindowLeakGuard.kinds(new))
  }

  private func assertNoPassword(in sheet: PagePromptSheet, _ why: String = "", line: UInt = #line) {
    XCTAssertEqual(sheet.view.passwordField?.field.stringValue, "", why, line: line)
    XCTAssertEqual(sheet.view.draft?.signIn?.password, .typed(""), why, line: line)
    XCTAssertEqual(sheet.view.passwordField?.field.isEditable, false, why, line: line)
    XCTAssertNil(sheet.panel.parent, why, line: line)
  }

  func testEveryOtherWayDownClearsThePasswordToo() throws {
    let ways: [(String, () -> Void)] = [
      ("the page went on", { [self] in engine.navigate(tab, to: URL(string: "https://fieldguide.example/b")!) }),
      ("the tab left the screen", { [self] in shown = false; presenter.refresh() }),
      ("a dialog came up", { [self] in dialogIsUp = true; presenter.refresh() }),
      ("the page went full screen", { [self] in engine.setTabFullscreen(tab, true) }),
      ("the page moved to another window", { [self] in presenter.release(tab) }),
      ("the window closed", { [self] in presenter.closeAll() }),
    ]
    for (why, go) in ways {
      let sheet = try raise(signIn)
      try type("moss-secret", in: sheet.view.passwordField)
      go()
      assertNoPassword(in: sheet, why)
      XCTAssertTrue(answers.isEmpty, why)
      engine.setTabFullscreen(tab, false)
      (shown, dialogIsUp) = (true, false)
      presenter.closeAll()
      engine.navigate(tab, to: URL(string: "https://fieldguide.example/again")!)
    }
  }

  func testTheUserNameComesBackWithTheSheetAndThePasswordDoesNot() throws {
    let sheet = try raise(signIn)
    try type("moss", in: sheet.view.userNameField)
    try type("moss-secret", in: sheet.view.passwordField)
    shown = false
    presenter.refresh()
    shown = true
    presenter.refresh()
    let again = try XCTUnwrap(presenter.sheet(for: tab))
    XCTAssertFalse(again === sheet)
    XCTAssertEqual(again.view.userNameField?.field.stringValue, "moss")
    XCTAssertEqual(again.view.passwordField?.field.stringValue, "")
  }

  func testEscapeAndCancelDismiss() throws {
    let sheet = try raise(signIn)
    now -= 1
    sheet.panel.cancelOperation(nil)
    XCTAssertTrue(answers.isEmpty, "Command-period in the first half second")
    now += 1
    sheet.panel.cancelOperation(nil)
    try raise(certificates).view.cancelButton.performClick(nil)
    XCTAssertEqual(answers, [.dismiss, .dismiss])
  }

  func testARowIsChosenBeforeItCanBeConfirmedOrShown() throws {
    let sheet = try raise(certificates)
    XCTAssertFalse(sheet.view.confirmButton.isEnabled || sheet.view.leadingButton.isEnabled)
    sheet.view.list?.rows[1].performClick(nil)
    XCTAssertEqual(sheet.view.list?.rows.map(\.isChosen), [false, true])
    sheet.view.leadingButton.performClick(nil)
    XCTAssertEqual(engine.promptState.shownCertificates.count, 1)
    XCTAssertNotNil(presenter.sheet(for: tab), "looking at it answers nothing")
    sheet.view.confirmButton.performClick(nil)
    XCTAssertEqual(answers, [.certificate("b")])
  }

  func testOnlyAMainButtonTakesReturn() throws {
    let account = AccountPrompt(service: nil, accounts: [SignInAccount(id: "a", name: "A", email: "")],
                                disclosure: nil, startedByUser: true)
    let cases: [(PagePrompt.Request, String)] = [
      (signIn, "\r"), (.account(account), "\r"), (certificates, ""), (.unresponsive(UnresponsivePrompt()), ""),
      (.openApp(OpenAppPrompt(appName: "Notes", scheme: "notes", mayRemember: true)), ""),
    ]
    for (request, key) in cases {
      XCTAssertEqual(try raise(request).view.confirmButton.keyEquivalent, key, "\(request)")
      engine.navigate(tab, to: URL(string: "https://fieldguide.example/next")!)
    }
  }

  func testTheCheckboxGoesWithTheAnswerAndIsMissingWhereItMayNotBeKept() throws {
    let sheet = try raise(.openApp(OpenAppPrompt(appName: "Notes", scheme: "notes", mayRemember: true)))
    XCTAssertEqual(sheet.view.checkbox?.isOn, false)
    XCTAssertEqual(sheet.view.checkbox?.accessibilityPerformPress(), true)
    sheet.view.confirmButton.performClick(nil)
    XCTAssertEqual(answers, [.openApp(remember: true)])
    let plain = try raise(.openApp(OpenAppPrompt(appName: "Notes", scheme: "notes", mayRemember: false)))
    XCTAssertEqual(plain.view.checkbox?.isHidden, true)
  }

  // MARK: The saved password

  func testTheSavedPasswordIsDotsThatAreNotItsText() throws {
    let sheet = try raise(saved)
    let field = try XCTUnwrap(sheet.view.passwordField)
    XCTAssertEqual(field.field.stringValue, "")
    XCTAssertEqual(field.field.placeholderAttributedString?.string, SignInForm.savedDots)
    XCTAssertEqual(field.field.cell?.accessibilityPlaceholderValue(), "Saved password")
    sheet.panel.makeFirstResponder(field.field)
    sheet.panel.makeFirstResponder(nil)
    sheet.view.confirmButton.performClick(nil)
    XCTAssertEqual(answers, [.signIn(SignInCredentials(userName: "robin", password: .saved))])
  }

  func testTypingOrDeletingReplacesTheSavedPasswordCompletely() throws {
    let sheet = try raise(saved)
    let field = try XCTUnwrap(sheet.view.passwordField)
    XCTAssertTrue(field.control(field.field, textView: NSTextView(),
                                doCommandBy: #selector(NSResponder.deleteBackward(_:))))
    XCTAssertFalse(field.showsSavedDots)
    XCTAssertEqual(field.field.placeholderAttributedString?.string, "")
    try type("m", in: field)
    sheet.view.confirmButton.performClick(nil)
    XCTAssertEqual(answers, [.signIn(SignInCredentials(userName: "robin", password: .typed("m")))])
  }

  func testVoiceOverNeverHearsThePasswordsLength() throws {
    let field = try XCTUnwrap(try raise(signIn).view.passwordField)
    try type("abc", in: field)
    let short = field.field.cell?.accessibilityValue() as? String
    try type("abcdefghijklmnop", in: field)
    XCTAssertEqual(field.field.cell?.accessibilityValue() as? String, short)
    XCTAssertEqual(field.field.cell?.accessibilityNumberOfCharacters(), 0)
  }

  // MARK: Input protection

  func testNothingAnswersInTheFirstHalfSecond() throws {
    _ = engine.raisePagePrompt(in: tab, certificates)
    let sheet = try XCTUnwrap(presenter.sheet(for: tab))
    XCTAssertTrue(sheet.isProtected)
    sheet.view.list?.rows[0].performClick(nil)
    sheet.view.cancelButton.performClick(nil)
    let inside = NSPoint(x: sheet.view.cancelButton.frame.midX, y: sheet.view.cancelButton.frame.midY)
    XCTAssertTrue(sheet.view.hitTest(sheet.view.convert(inside, to: sheet.view.superview)) === sheet.view)
    XCTAssertTrue(answers.isEmpty && sheet.view.draft?.chosen == nil)
    now += PagePromptSheet.inputProtection
    sheet.view.list?.rows[0].performClick(nil)
    XCTAssertEqual(sheet.view.draft?.chosen, "a")
  }

  /// The second click of a double click in what covered the sheet must not answer it, and typing goes on.
  func testASheetThatWasCoveredStartsItsHalfSecondAgainAndStillTakesKeys() throws {
    let sheet = try raise(saved)
    let keys = try XCTUnwrap(sheet.panel as? PagePromptWindow)
    func cover(_ frame: NSRect) -> NSWindow {
      let cover = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
      cover.isReleasedWhenClosed = false
      cover.level = .popUpMenu
      cover.orderFront(nil)
      return cover
    }
    let place = sheet.panel.frame
    XCTAssertFalse(sheet.isProtected)
    cover(NSRect(x: place.maxX + 40, y: place.minY, width: 80, height: 40)).close()
    XCTAssertFalse(sheet.isProtected, "it lay beside the sheet")

    cover(place).close()
    XCTAssertTrue(sheet.isProtected)
    XCTAssertFalse(keys.dropsKey(0), "typing goes on")
    sheet.view.confirmButton.performClick(nil)
    let enter = try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: keys.windowNumber, context: nil,
      characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    XCTAssertTrue(keys.performKeyEquivalent(with: enter), "Return is the main button's")
    XCTAssertTrue(answers.isEmpty, "nothing is answered")
    now += PagePromptSheet.inputProtection
    XCTAssertFalse(sheet.isProtected)

    NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: NSMenu())
    XCTAssertTrue(sheet.isProtected)
    now += PagePromptSheet.inputProtection
    sheet.view.confirmButton.performClick(nil)
    XCTAssertEqual(answers.count, 1, "it answers again")
    XCTAssertNotEqual(answers, [.dismiss])
  }

  /// However often the protection starts again, one can still get rid of the sheet.
  func testASheetThatIsCoveredAgainAndAgainCanStillBeDismissed() throws {
    for byEscape in [false, true] {
      let sheet = try raise(certificates)
      let keys = try XCTUnwrap(sheet.panel as? PagePromptWindow)
      sheet.view.list?.rows[0].performClick(nil)
      let count = answers.count
      for _ in 0..<10 {
        NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: NSMenu())
        now += 0.3
        sheet.view.confirmButton.performClick(nil)
        XCTAssertEqual(answers.count, count, "it says yes to nothing")
      }
      let cancel = sheet.view.cancelButton
      let middle = cancel.convert(NSPoint(x: cancel.bounds.midX, y: cancel.bounds.midY), to: sheet.view.superview)
      XCTAssertTrue(sheet.view.hitTest(middle)?.isDescendant(of: cancel) == true, "a click reaches Cancel")
      let confirm = sheet.view.confirmButton
      let other = confirm.convert(NSPoint(x: confirm.bounds.midX, y: confirm.bounds.midY), to: sheet.view.superview)
      XCTAssertTrue(sheet.view.hitTest(other) === sheet.view)
      XCTAssertFalse(keys.dropsKey(53))
      if byEscape { keys.cancelOperation(nil) } else { cancel.performClick(nil) }
      XCTAssertEqual(answers.count, count + 1)
      XCTAssertEqual(answers.last, .dismiss)
    }
  }

  func testAChangedSheetDropsKeysButNotEscape() throws {
    let sheet = try raise(certificates)
    let keys = try XCTUnwrap(sheet.panel as? PagePromptWindow)
    engine.changePagePrompt(sheet.prompt.id, to: .certificate([
      ClientCertificate(id: "n", name: "n", issuer: "", expires: nil)]))
    XCTAssertTrue(sheet.isProtected && keys.dropsKey(36))
    XCTAssertFalse(keys.dropsKey(53))
  }

  func testAChangeProtectsTheSheetAgainAndKeepsTheChoice() throws {
    let sheet = try raise(certificates)
    sheet.view.list?.rows[0].performClick(nil)
    engine.changePagePrompt(sheet.prompt.id, to: .certificate(["n", "a"].map {
      ClientCertificate(id: $0, name: $0, issuer: "", expires: nil)
    }))
    XCTAssertTrue(presenter.sheet(for: tab) === sheet)
    XCTAssertTrue(sheet.isProtected)
    XCTAssertEqual(sheet.view.list?.rows.map(\.isChosen), [false, true])
  }

  func testASavedNameThatArrivesWhileOneTypesSwallowsNoKeys() throws {
    let found = PagePrompt.Request.signIn(SignInPrompt(isSecure: true, userName: "robin", hasSavedPassword: true))
    let sheet = try raise(.signIn(SignInPrompt(isSecure: true)))
    try type("mo", in: sheet.view.userNameField)
    engine.changePagePrompt(sheet.prompt.id, to: found)
    XCTAssertFalse(sheet.isProtected)
    XCTAssertEqual(sheet.view.userNameField?.field.stringValue, "mo")
    engine.navigate(tab, to: URL(string: "https://fieldguide.example/b")!)
    let untouched = try raise(.signIn(SignInPrompt(isSecure: true)))
    engine.changePagePrompt(untouched.prompt.id, to: found)
    XCTAssertTrue(untouched.isProtected, "Return now signs in with something else")
    XCTAssertEqual(untouched.view.userNameField?.field.stringValue, "robin")
  }

  func testASavedNameThatArrivesWhileTheSheetIsAwayFillsIt() throws {
    let sheet = try raise(.signIn(SignInPrompt(isSecure: true)))
    engine.setTabFullscreen(tab, true)
    XCTAssertNil(presenter.sheet(for: tab))
    engine.changePagePrompt(sheet.prompt.id, to: saved)
    engine.setTabFullscreen(tab, false)
    let back = try XCTUnwrap(presenter.sheet(for: tab))
    XCTAssertEqual(back.view.userNameField?.field.stringValue, "robin")
    XCTAssertEqual(back.view.passwordField?.showsSavedDots, true)
  }

  func testReturnOnALinkOpensItAndTheSheetComesBackWithItsChoice() throws {
    var opened: [URL] = []
    presenter.openLink = { opened.append($0) }
    let privacy = try XCTUnwrap(URL(string: "https://fieldguide.example/privacy"))
    let sheet = try raise(.account(AccountPrompt(
      service: nil, accounts: [SignInAccount(id: "a", name: "Robin", email: "robin@mail.example")],
      disclosure: "Your name is shared.", privacyPolicy: privacy, startedByUser: true)))
    sheet.view.list?.rows[0].performClick(nil)
    let link = try XCTUnwrap(sheet.view.linkText.links.first)
    XCTAssertTrue(sheet.view.list?.rows[0].nextKeyView === link && link.nextKeyView === sheet.view.cancelButton)
    XCTAssertTrue(sheet.panel.makeFirstResponder(link))
    let key = try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: sheet.panel.windowNumber,
      context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: KeyCode.returnKey))
    XCTAssertTrue(sheet.panel.performKeyEquivalent(with: key))
    XCTAssertEqual(opened, [privacy])
    XCTAssertTrue(answers.isEmpty, "not Continue")
    shown = false
    presenter.refresh()
    shown = true
    presenter.refresh()
    XCTAssertEqual(presenter.sheet(for: tab)?.view.draft?.chosen, "a")
    XCTAssertEqual(presenter.sheet(for: tab)?.isProtected, true)
  }

  // MARK: Several at once

  func testASecondSheetWaitsForTheFirst() throws {
    let first = try raise(certificates)
    _ = engine.raisePagePrompt(in: tab, signIn)
    XCTAssertTrue(presenter.sheet(for: tab) === first)
    first.view.cancelButton.performClick(nil)
    let second = try XCTUnwrap(presenter.sheet(for: tab))
    XCTAssertNotNil(second.view.passwordField)
    XCTAssertTrue(second.isProtected)
  }

  func testTheSheetWaitsBehindADialogAndFullScreen() throws {
    dialogIsUp = true
    _ = engine.raisePagePrompt(in: tab, certificates)
    XCTAssertNil(presenter.sheet(for: tab))
    dialogIsUp = false
    presenter.handle(.dialogEnded(tab, DialogID()))
    XCTAssertNotNil(presenter.sheet(for: tab))
    engine.setTabFullscreen(tab, true)
    XCTAssertNil(presenter.sheet(for: tab))
    engine.setTabFullscreen(tab, false)
    XCTAssertNotNil(presenter.sheet(for: tab))
    XCTAssertTrue(answers.isEmpty)
  }

  /// The dialog takes the dim over from the sheet that was up.
  func testADialogOverASheetKeepsThePageDimmed() throws {
    let dialogs = JavaScriptDialogPresenter(engine: engine, anchor: { [unowned self] _ in page },
                                            windowIsVisible: { _ in true })
    dialogs.reduceMotion = { true }
    presenter.dialogIsUp = { dialogs.pending[$0] != nil }
    defer { dialogs.closeAll() }
    observation?.cancel()
    observation = engine.observe { [unowned self] event in          // the windows' order
      presenter.makeRoom(for: event)
      dialogs.handle(event)
      presenter.handle(event)
    }
    let sheet = try raise(signIn)
    let dialog = try XCTUnwrap(engine.raiseDialog(in: tab, kind: .alert, message: "Hello"))
    XCTAssertNil(presenter.sheet(for: tab))
    XCTAssertNil(sheet.pageDim)
    XCTAssertEqual(PageDimView.existing(over: page)?.isLeaving, false)
    engine.respond(to: dialog, accepted: true, userInput: nil)
    XCTAssertNotNil(presenter.sheet(for: tab))
    XCTAssertEqual(PageDimView.existing(over: page)?.isLeaving, false)
  }

  func testAPrivateWindowTakesNoSavedPasswordOverEither() throws {
    let id = try XCTUnwrap(engine.raisePagePrompt(
      in: tab, .savePassword(SavePasswordPrompt(isUpdate: false, userName: "robin"))))
    let prompts = presenter.release(tab)
    XCTAssertEqual(prompts.map(\.id), [id])
    presenter.isPrivate = { true }
    presenter.adopt(prompts)
    XCTAssertEqual(answers, [.dismiss])
    XCTAssertTrue(presenter.pending(tab).isEmpty)
  }

  func testAPrivateWindowTurnsSavingAPasswordDown() {
    presenter.isPrivate = { true }
    _ = engine.raisePagePrompt(in: tab, .savePassword(SavePasswordPrompt(isUpdate: false, userName: "robin")))
    XCTAssertEqual(answers, [.dismiss])
    XCTAssertTrue(presenter.pending(tab).isEmpty)
  }

  // MARK: Keyboard

  func testWhereTheKeyboardStarts() throws {
    let empty = try raise(.signIn(SignInPrompt(isSecure: true))).view
    XCTAssertTrue(empty.initialFocus === empty.userNameField?.field)
    engine.navigate(tab, to: URL(string: "https://fieldguide.example/b")!)
    let named = try raise(signIn).view
    XCTAssertTrue(named.initialFocus === named.passwordField?.field)
    engine.navigate(tab, to: URL(string: "https://fieldguide.example/c")!)
    let link = try raise(.openApp(OpenAppPrompt(appName: "Notes", scheme: "notes", mayRemember: true))).view
    XCTAssertTrue(link.initialFocus === link.cancelButton, "never on the way out of the browser")
  }

  func testTheKeyboardIsNotTakenFromSomeoneWhoTypes() throws {
    presenter.secondsSinceKey = { 0.2 }
    XCTAssertTrue(try raise(.signIn(SignInPrompt(isForPage: false, isSecure: true))).panel.firstResponder is NSWindow)
    engine.navigate(tab, to: URL(string: "https://fieldguide.example/b")!)
    XCTAssertTrue(try raise(signIn).panel.firstResponder is NSWindow, "the page went there by itself")
    engine.navigate(tab, to: URL(string: "https://fieldguide.example/own")!)
    let own = try raise(.signIn(SignInPrompt(startedByUser: true, isSecure: true, userName: "robin")))
    XCTAssertFalse(own.panel.firstResponder is NSWindow, "the address was just typed; the page is what it leads to")
    engine.navigate(tab, to: URL(string: "https://fieldguide.example/c")!)
    presenter.mayTakeKeyboard = { _ in false }
    XCTAssertTrue(try raise(signIn).panel.firstResponder is NSWindow)
  }

  // MARK: Windows

  /// A blank window's page can share a process with a normal one, whose sheet must not say what it is.
  func testAReloadNamesNoPageOfAPrivateWindow() throws {
    let world = try EngineWorld.make()
    let engine = InMemoryEngine()
    let set = ShellWindowSet(engine: engine, sidebar: ModelSidebarSource(sidebar: world.sidebar,
                                                                         now: { EngineWorld.now }))
    defer {
      for controller in set.controllers { controller.close() }
      set.closeAllForTesting()
    }
    let normal = set.openWindow(opensFirstTab: false)
    normal.window?.orderFront(nil)
    normal.pagePrompts.reduceMotion = { true }
    normal.activate(node: world.today[1])
    let sibling = try XCTUnwrap(normal.currentTab)
    normal.activate(node: world.today[0])
    let tab = try XCTUnwrap(normal.currentTab)
    normal.window?.contentView?.layoutSubtreeIfNeeded()            // else the sheet waits for the page's first layout
    let blank = set.openWindow(opensFirstTab: false)
    blank.makeBlank()
    blank.openPrivately(EngineWorld.url("private"))
    let hidden = try XCTUnwrap(blank.privateTabs.last)
    _ = engine.raisePagePrompt(in: tab, .unresponsive(UnresponsivePrompt(alsoReloads: [sibling, hidden, TabID()])))
    let text = try XCTUnwrap(normal.pagePrompts.sheet(for: tab)?.view.content.sentences.last?.text)
    let name = PromptText.clean(engine.snapshot(of: sibling)?.title ?? "", limit: 40)
    XCTAssertEqual(text, "This also reloads: \(name.isEmpty ? "Untitled page" : name), "
      + "A private page and A private page.")
  }

  func testTheSheetMovesWithItsTabAndThePasswordDoesNot() throws {
    let world = try EngineWorld.make()
    let engine = InMemoryEngine()
    let set = ShellWindowSet(engine: engine, sidebar: ModelSidebarSource(sidebar: world.sidebar,
                                                                         now: { EngineWorld.now }),
                             hostLookup: { [engine] in engine.host(of: $0) })
    defer {
      for controller in set.controllers { controller.close() }
      set.closeAllForTesting()
    }
    var now: TimeInterval = 100
    let windows = (0..<2).map { _ in set.openWindow(opensFirstTab: false) }
    for controller in windows {
      controller.window?.setFrame(NSRect(x: 100, y: 100, width: 1100, height: 800), display: false)
      controller.window?.orderFront(nil)
      controller.pagePrompts.reduceMotion = { true }
      controller.pagePrompts.isOnScreen = { true }
      controller.pagePrompts.clock = { now }
    }
    windows[0].activate(node: world.today[1])
    windows[0].activate(node: world.today[0])
    let tab = try XCTUnwrap(windows[0].currentTab)
    _ = engine.raisePagePrompt(in: tab, signIn)
    let old = try XCTUnwrap(windows[0].pagePrompts.sheet(for: tab))
    try type("moss-secret", in: old.view.passwordField)

    windows[1].activate(node: world.today[0])

    XCTAssertNil(windows[0].pagePrompts.sheet(for: tab))
    XCTAssertTrue(windows[0].pagePrompts.pending(tab).isEmpty)
    assertNoPassword(in: old)
    let moved = try XCTUnwrap(windows[1].pagePrompts.sheet(for: tab))
    XCTAssertEqual(moved.view.passwordField?.field.stringValue, "")
    now += 1
    moved.view.cancelButton.performClick(nil)
    XCTAssertEqual(engine.promptState.answers.map(\.1), [.dismiss], "answered once, from there")
  }
}
