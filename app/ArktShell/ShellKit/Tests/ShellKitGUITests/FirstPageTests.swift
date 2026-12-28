import AppKit
import EngineAPI
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// The page the first run ends on (#1050, design/first-page/README.md): the steps that were skipped, what their buttons
/// do, how long the page stays, and how it fits.
@MainActor
final class FirstPageTests: XCTestCase {
  private typealias Step = FirstPageState.Step
  private let schedule = ManualOnboardingSchedule()
  private var windows: [ShellWindowController] = []
  private var sidebar = StubSidebar()
  private var services: FakeOnboardingServices!
  private let page = URL(string: "https://example.com/page")!

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    sidebar = StubSidebar()
    services = FakeOnboardingServices(sidebar: sidebar, arcFound: true)
  }

  override func tearDown() async throws {
    services.answerDefaultPrompt()
    services.answerArcCheck()
    for window in windows { window.close() }
    windows = []
  }

  // MARK: Fixture

  private func start(mode: OnboardingMode = .firstRun, extensions: Bool = true, resume: OnboardingFlow.Snapshot? = nil,
                     over window: ShellWindowController? = nil) -> (ShellWindowController, OnboardingController) {
    let controller = window ?? ShellWindowController(engine: InMemoryEngine(), sidebar: sidebar)
    if window == nil { windows.append(controller) }
    controller.window?.setFrame(NSRect(x: 0, y: 0, width: 1120, height: 720), display: false)
    let onboarding = controller.presentOnboarding(
      services: services, options: .init(mode: mode, includesExtensions: extensions, resume: resume),
      stage: CoreAnimationOnboardingStage())
    schedule.install(on: onboarding)
    onboarding.confirmSkip = { answer in answer(true) }
    if !services.holdsArcCheck { XCTAssertTrue(spin { onboarding.flow.conditions.arc != .checking }) }
    return (controller, onboarding)
  }

  private func skipSetup(_ onboarding: OnboardingController) {
    onboarding.view.onSkipSetup?()
    schedule.runAll()
  }

  /// Setup skipped at once: the page with every step that applies.
  private func landed(extensions: Bool = true) -> ShellWindowController {
    let (window, onboarding) = start(extensions: extensions)
    skipSetup(onboarding)
    window.rootView.layoutSubtreeIfNeeded()
    return window
  }

  @discardableResult
  private func spin(until condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(3)
    while !condition(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    return condition()
  }

  private func notice(_ window: ShellWindowController) -> PageNoticeView? {
    window.rootView.card.pageOverlayView as? PageNoticeView
  }

  private func row(_ step: Step, _ window: ShellWindowController) throws -> FirstPageRowView {
    try XCTUnwrap(notice(window)?.stepList?.rowViews.first { $0.step == step })
  }

  private func steps(_ window: ShellWindowController) -> [Step] { notice(window)?.stepList?.rowViews.map(\.step) ?? [] }

  private func title(_ window: ShellWindowController) -> String? { notice(window)?.titleLabel.stringValue }

  private func outcome(_ spaces: [SpaceID], isPartial: Bool = false) -> BrowserDataImportOutcome {
    BrowserDataImportOutcome(importedAnything: true, importedSpaces: spaces, isPartial: isPartial)
  }

  // MARK: Which rows

  func testSkipSetupOffersEveryStepInOrderWithoutATab() throws {
    let window = landed()
    XCTAssertEqual(steps(window), [.importData, .defaultBrowser, .extensions])
    XCTAssertEqual(title(window), "Open a page, or finish setting up")
    XCTAssertEqual(notice(window)?.sentenceLabel.stringValue, "You can also do this later in Settings.")
    XCTAssertEqual(try row(.importData, window).button.title, "Import...")
    XCTAssertEqual(try row(.defaultBrowser, window).button.title, "Make Default")
    XCTAssertEqual(try row(.extensions, window).button.title, "Open Store")
    XCTAssertEqual(notice(window)?.mainButton.isHidden, true, "no New Tab while there are rows")
    XCTAssertEqual(notice(window)?.symbolView.isHidden, true)
    XCTAssertTrue(sidebar.children(of: .today(try XCTUnwrap(window.currentSpace))).isEmpty)
    XCTAssertTrue(window.commandBar.isVisible)
  }

  func testNoDataNoExtensionsAndAlreadyDefaultLeaveTheirRowsOut() {
    services.arcFound = false
    XCTAssertEqual(steps(landed(extensions: false)), [.defaultBrowser])
    services.isDefault = true
    XCTAssertEqual(steps(landed()), [.extensions])
  }

  func testNothingSkippedIsTheEmptySpacesOwnPageUnderTheOpenBar() {
    services.arcFound = false
    services.isDefault = true
    let window = landed(extensions: false)
    XCTAssertEqual(title(window), "Nothing open in Space 1")
    XCTAssertEqual(notice(window)?.mainButton.isHidden, false)
    XCTAssertNil(notice(window)?.stepList)
    XCTAssertTrue(window.commandBar.isVisible)
  }

  func testContinueOnTheExtensionsStepTakesItsRowAwayUntilSkipTakesItBack() {
    for skipsAfterwards in [false, true] {
      sidebar = StubSidebar()
      services = FakeOnboardingServices(sidebar: sidebar, arcFound: false)
      services.isDefault = true
      let (window, onboarding) = start()
      onboarding.performPrimary()                                         // Get started
      onboarding.performEscape()                                          // Skip Make it yours
      XCTAssertEqual(onboarding.flow.step, .extensions)
      onboarding.performPrimary()                                         // Continue, the option off
      if skipsAfterwards {
        onboarding.performBack()
        onboarding.performEscape()
      }
      XCTAssertEqual(services.saved.last?.isExtensionsDone, !skipsAfterwards, "saved with the progress")
      skipSetup(onboarding)
      XCTAssertEqual(steps(window), skipsAfterwards ? [.extensions] : [])
    }
  }

  /// The option is not saved: after a restart the store would not open, so the row has to be there.
  func testTheStoreOptionIsSavedAsAStepStillToDo() throws {
    services.arcFound = false
    services.isDefault = true
    let (_, onboarding) = start()
    onboarding.performPrimary()
    onboarding.performEscape()
    XCTAssertEqual(onboarding.flow.step, .extensions)
    onboarding.view.stepView?.option?.onToggle?(true)
    XCTAssertTrue(onboarding.webStoreOn)
    onboarding.performPrimary()
    XCTAssertEqual(services.saved.last?.isExtensionsDone, false)
  }

  func testAResumedRunKnowsItsExtensionsChoice() {
    services.arcFound = false
    services.isDefault = true
    var progress = OnboardingFlow.Snapshot(step: "tour-1", imported: false, importSkipped: 0)
    progress.isExtensionsDone = true
    let (window, onboarding) = start(resume: progress)
    skipSetup(onboarding)
    XCTAssertEqual(steps(window), [])
    XCTAssertEqual(title(window), "Nothing open in Space 1")
  }

  func testTheRealSettingDecidesAfterThePrompt() {
    for saysYes in [false, true] {
      sidebar = StubSidebar()
      services = FakeOnboardingServices(sidebar: sidebar, arcFound: false)
      let (window, onboarding) = start(extensions: false)
      onboarding.performPrimary()
      onboarding.performEscape()
      services.isDefault = saysYes
      onboarding.performPrimary()                                         // Make default, answered
      XCTAssertTrue(spin { onboarding.flow.step == .tour(tip: 1) })
      skipSetup(onboarding)
      XCTAssertEqual(steps(window), saysYes ? [] : [.defaultBrowser])
    }
  }

  func testDataFoundAfterTheEndComesOnTopAndTheOthersStay() throws {
    services.holdsArcCheck = true
    let window = landed()
    XCTAssertFalse(window.isShowingOnboarding, "setup is over and gone")
    XCTAssertEqual(steps(window), [.defaultBrowser, .extensions])
    let list = try XCTUnwrap(notice(window)?.stepList), view = try row(.defaultBrowser, window)
    let before = view.convert(view.bounds, to: nil)
    XCTAssertTrue(spin { services.arcChecks == 1 })

    services.answerArcCheck()
    XCTAssertTrue(spin { steps(window).count == 3 })
    window.rootView.layoutSubtreeIfNeeded()
    XCTAssertEqual(steps(window), [.importData, .defaultBrowser, .extensions])
    XCTAssertTrue(notice(window)?.stepList === list)
    XCTAssertTrue(try row(.defaultBrowser, window) === view)
    XCTAssertEqual(view.convert(view.bounds, to: nil), before, "the list grows upward")
    XCTAssertEqual(list.subviews.compactMap { ($0 as? FirstPageRowView)?.step },
                   [.importData, .defaultBrowser, .extensions], "Tab goes from top to bottom")
    XCTAssertNotNil(try row(.importData, window).layer?.animation(forKey: "opacity"), "it fades in")
  }

  func testDataFoundLateLeavesAPageWithoutRowsAlone() {
    services.holdsArcCheck = true
    services.isDefault = true
    let window = landed(extensions: false)
    XCTAssertTrue(spin { services.arcChecks == 1 })
    services.answerArcCheck()
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    XCTAssertEqual(title(window), "Nothing open in Space 1")
  }

  // MARK: How long it stays

  func testItGoesForGoodWhenAPageOpens() {
    let window = landed()
    window.commandBar.onOpen?(page, .newTab)
    XCTAssertNil(notice(window))
    window.closeTab(nil)
    XCTAssertEqual(title(window), "Nothing open in Space 1")
    XCTAssertNil(window.firstPage)
  }

  func testAnotherSpaceWithoutAPageShowsItInItsColor() throws {
    let window = landed()
    let other = sidebar.addSpace(title: "Reading", theme: SpaceThemeCatalog.families[3].dark)
    window.sidebarController.showSpace(other)
    XCTAssertEqual(title(window), "Open a page, or finish setting up")
    XCTAssertEqual(notice(window)?.theme, window.sidebarController.drawnSpace(other)?.theme)
    XCTAssertEqual(try row(.importData, window).tone, .dark)
  }

  func testHelpWelcomeNeverEndsOnIt() {
    let space = sidebar.addSpace(title: "Work")
    let (window, onboarding) = start(mode: .reentry)
    skipSetup(onboarding)
    XCTAssertEqual(window.currentSpace, space)
    XCTAssertNil(window.firstPage)
    XCTAssertEqual(title(window), "Nothing open in Work")
  }

  // MARK: Import

  func testImportFromThePageGoesToTheFirstImportedSpaceAndKeepsThePage() throws {
    let window = landed()
    var asked = 0
    window.onImportFromFirstPage = { asked += 1 }
    XCTAssertTrue(window.commandBar.isVisible)
    try row(.importData, window).button.performClick(nil)
    XCTAssertEqual(asked, 1)
    XCTAssertFalse(window.commandBar.isVisible, "one click closes the bar and runs the step")

    let imported = [sidebar.addSpace(title: "Personal"), sidebar.addSpace(title: "Work")]
    window.browserDataImportEnded(outcome(imported, isPartial: true), startedHere: true)
    XCTAssertEqual(window.currentSpace, imported[0])
    XCTAssertEqual(steps(window), [.importData, .defaultBrowser, .extensions], "nothing jumps")
    let done = try row(.importData, window)
    XCTAssertTrue(done.button.isHidden)
    XCTAssertFalse(done.doneLabel.isHidden)
    XCTAssertFalse(done.check.isHidden)
    XCTAssertEqual(window.firstPage?.announcements, ["Import browser data, done"])
    XCTAssertFalse(window.commandBar.isVisible, "it stays closed")
  }

  func testAnImportFromTheMenuMarksTheRowButKeepsTheSpace() throws {
    let window = landed()
    let before = window.currentSpace
    window.browserDataImportEnded(outcome([sidebar.addSpace(title: "Personal")]), startedHere: false)
    XCTAssertEqual(window.currentSpace, before)
    XCTAssertEqual(try row(.importData, window).phase, .done)
  }

  func testACancelledOrFailedImportChangesNothing() throws {
    let window = landed()
    for attempted in [false, true] {
      window.browserDataImportEnded(.init(importedAnything: false, attempted: attempted), startedHere: true)
      XCTAssertEqual(try row(.importData, window).phase, .offered)
      XCTAssertTrue(try row(.importData, window).button.isEnabled)
    }
  }

  func testImportIsOffWhileOneRunsWithoutDataUnderASheetAndBeforeSetupIsGone() throws {
    let (window, onboarding) = start()
    onboarding.view.onSkipSetup?()
    XCTAssertFalse(try row(.importData, window).button.isEnabled, "the app starts no import while setup is up")
    XCTAssertTrue(try row(.extensions, window).button.isEnabled)
    schedule.runAll()
    XCTAssertTrue(try row(.importData, window).button.isEnabled)

    window.browserDataImportRuns(true)
    XCTAssertFalse(try row(.importData, window).button.isEnabled)
    window.browserDataImportRuns(false)
    XCTAssertTrue(try row(.importData, window).button.isEnabled)

    window.isArcImportAvailable = true
    window.isArcImportAvailable = false
    XCTAssertFalse(try row(.importData, window).button.isEnabled, "the data is gone")
    window.isArcImportAvailable = true

    let host = try XCTUnwrap(window.window)
    NotificationCenter.default.post(name: NSWindow.willBeginSheetNotification, object: host)
    XCTAssertFalse(try row(.importData, window).button.isEnabled)
    NotificationCenter.default.post(name: NSWindow.didEndSheetNotification, object: host)
    XCTAssertTrue(try row(.importData, window).button.isEnabled)
  }

  func testImportIsOffWhileHelpWelcomeRunsInAnotherWindow() throws {
    let window = landed()
    var elsewhere = false
    window.isSetupShowingAnywhere = { elsewhere }
    for runs in [true, false] {
      elsewhere = runs
      NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window.window)
      XCTAssertEqual(try row(.importData, window).button.isEnabled, !runs)
    }
  }

  // MARK: Default browser

  func testMakeDefaultWaitsForMacOSAndTheSettingDecides() throws {
    let window = landed()
    services.holdsDefaultPrompt = true
    for isDefault in [false, true] {
      let view = try row(.defaultBrowser, window)
      view.button.performClick(nil)
      XCTAssertFalse(view.button.isEnabled)
      XCTAssertEqual(view.detailLabel.stringValue, "macOS is asking you to confirm")
      XCTAssertEqual(view.accessibilityLabel(), "Default browser, macOS is asking you to confirm")
      let calls = services.makeDefaultCalls
      XCTAssertTrue(spin { services.makeDefaultCalls == calls + 1 })
      services.isDefault = isDefault
      services.answerDefaultPrompt()
      XCTAssertTrue(spin { view.phase != .asking })
      XCTAssertEqual(view.phase, isDefault ? .done : .offered)
    }
    XCTAssertEqual(try row(.defaultBrowser, window).accessibilityLabel(), "Default browser, done")
    XCTAssertEqual(window.firstPage?.announcements, ["macOS is asking you to confirm", "macOS is asking you to confirm",
                                                     "Default browser, done"])
  }

  func testTheRowsAreCheckedAgainWhenArktBecomesActive() throws {
    let window = landed()
    func activate() { NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp) }
    services.isDefault = true
    activate()
    XCTAssertEqual(try row(.defaultBrowser, window).phase, .done)
    services.isDefault = false
    services.arcFound = false
    activate()
    XCTAssertEqual(try row(.defaultBrowser, window).phase, .offered, "the button is back")
    XCTAssertTrue(spin { (try? row(.importData, window).button.isEnabled) == false }, "the data is gone")
  }

  /// It happens all the time and nobody asked for it, so nothing of a browser is opened, not even a profile's name.
  func testBecomingActiveOnlyLooksWhetherABrowserIsThere() throws {
    let window = landed()
    let looks = services.arcChecks, checks = services.browserChecks
    for count in 1...2 {
      NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
      XCTAssertTrue(spin { services.browserChecks == checks + count })
      XCTAssertTrue(spin { window.firstPage?.isCheckingData == false })
    }
    XCTAssertEqual(services.arcChecks, looks)
    XCTAssertTrue(try row(.importData, window).button.isEnabled)
  }

  // MARK: Extensions, and all done

  func testOpenStoreOpensTheStoreAsATabAndThePageGoes() throws {
    let window = landed()
    try row(.extensions, window).button.performClick(nil)
    let space = try XCTUnwrap(window.currentSpace)
    let tabs = sidebar.children(of: .today(space))
    XCTAssertEqual(tabs.count, 1)
    guard case .tab(_, let url, _)? = tabs.first.flatMap(sidebar.node) else { return XCTFail("a tab") }
    XCTAssertEqual(url, OnboardingController.Options.chromeWebStore)
    XCTAssertNil(window.firstPage)
    XCTAssertNil(notice(window))
  }

  func testEveryStepDoneSaysSo() throws {
    let window = landed(extensions: false)
    window.browserDataImportEnded(outcome([]), startedHere: false)
    services.isDefault = true
    NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
    XCTAssertEqual(title(window), "Open a page")
    XCTAssertEqual(notice(window)?.sentenceLabel.stringValue, "Setup is finished.")
    XCTAssertEqual(steps(window), [.importData, .defaultBrowser])
  }

  // MARK: Clicks and keys

  /// The bar over the page is a panel with the keyboard: a click on the page is its window's first one.
  func testARowsButtonTakesTheFirstClickAndIsUnderThePointerWithTheBarOpen() throws {
    let window = landed()
    XCTAssertTrue(window.commandBar.isVisible)
    let content = try XCTUnwrap(window.window?.contentView)
    for step in Step.allCases {
      let button = try row(step, window).button
      XCTAssertTrue(button.acceptsFirstMouse(for: nil))
      let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
      XCTAssertTrue(content.hitTest(content.superview?.convert(point, from: nil) ?? point) === button, "\(step)")
    }
  }

  private func key(_ characters: String, code: UInt16, in window: NSWindow) throws -> NSEvent {
    try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
      characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
  }

  func testReturnDoesNothingByItselfAndPressesAFocusedButton() throws {
    let window = landed()
    window.commandBar.hide()
    let host = try XCTUnwrap(window.window), notice = try XCTUnwrap(notice(window))
    var asked = 0
    window.onImportFromFirstPage = { asked += 1 }
    host.makeFirstResponder(nil)
    XCTAssertFalse(notice.performKeyEquivalent(with: try key("\r", code: 36, in: host)))
    XCTAssertFalse(window.commandBar.isVisible)
    let button = try row(.importData, window).button
    host.makeFirstResponder(button)
    for characters in ["\r", " "] { button.keyDown(with: try key(characters, code: 36, in: host)) }
    XCTAssertEqual(asked, 2)
  }

  func testTheFocusGoesOnWhenItsRowIsDoneAndComesBackWhenItIsNot() throws {
    let window = landed()
    let host = try XCTUnwrap(window.window)
    services.holdsDefaultPrompt = true
    for (isDefault, next) in [(false, Step.defaultBrowser), (true, .extensions)] {
      let button = try row(.defaultBrowser, window).button
      host.makeFirstResponder(button)
      XCTAssertTrue(host.firstResponder === button)
      let calls = services.makeDefaultCalls
      button.performClick(nil)
      XCTAssertTrue(spin { services.makeDefaultCalls == calls + 1 })
      services.isDefault = isDefault
      services.answerDefaultPrompt()
      XCTAssertTrue(spin { (try? row(.defaultBrowser, window).phase) != .asking })
      XCTAssertTrue(host.firstResponder === (try row(next, window).button), "\(next)")
    }
  }

  /// In the app's order: the sheet goes, the result comes, and only then no import runs any more.
  func testAfterAnImportByKeyboardTheFocusGoesOnOrComesBack() throws {
    let window = landed()
    window.commandBar.hide()
    let host = try XCTUnwrap(window.window)
    let imported = outcome([sidebar.addSpace(title: "Personal")])
    for (outcome, next) in [(.init(importedAnything: false), Step.importData), (imported, .defaultBrowser)] {
      let button = try row(.importData, window).button
      host.makeFirstResponder(button)
      button.performClick(nil)
      window.browserDataImportRuns(true)
      NotificationCenter.default.post(name: NSWindow.willBeginSheetNotification, object: host)
      XCTAssertFalse(button.isEnabled)
      NotificationCenter.default.post(name: NSWindow.didEndSheetNotification, object: host)
      window.browserDataImportEnded(outcome, startedHere: true)
      window.browserDataImportRuns(false)
      XCTAssertTrue(host.firstResponder === (try row(next, window).button), "\(next)")
    }
  }

  func testTheFocusGoesToThePageAfterTheLastStep() throws {
    services.arcFound = false
    let window = landed(extensions: false)
    let host = try XCTUnwrap(window.window)
    services.isDefault = true
    host.makeFirstResponder(try row(.defaultBrowser, window).button)
    try row(.defaultBrowser, window).button.performClick(nil)
    XCTAssertTrue(spin { (try? row(.defaultBrowser, window).phase) == .done })
    XCTAssertTrue(host.firstResponder === host)
  }

  func testAFocusTheUserMovedStays() throws {
    let window = landed()
    let host = try XCTUnwrap(window.window)
    services.holdsDefaultPrompt = true
    let button = try row(.defaultBrowser, window).button
    host.makeFirstResponder(button)
    button.performClick(nil)
    XCTAssertTrue(spin { services.makeDefaultCalls == 1 })
    let elsewhere = NSTextView(frame: .zero)
    host.contentView?.addSubview(elsewhere)
    host.makeFirstResponder(elsewhere)
    services.isDefault = true
    services.answerDefaultPrompt()
    XCTAssertTrue(spin { (try? row(.defaultBrowser, window).phase) == .done })
    XCTAssertTrue(host.firstResponder === elsewhere)
    elsewhere.removeFromSuperview()
  }

  // MARK: VoiceOver

  func testVoiceOverReadsThePageAsGroups() throws {
    let window = landed()
    let notice = try XCTUnwrap(notice(window))
    XCTAssertEqual(notice.accessibilityLabel(), "Open a page, or finish setting up")
    XCTAssertEqual(notice.accessibilityHelp(), "You can also do this later in Settings.")
    XCTAssertEqual(notice.accessibilityIdentifier(), AXID.FirstPage.root)
    let view = try row(.defaultBrowser, window)
    XCTAssertEqual(view.accessibilityRole(), .group)
    XCTAssertEqual(view.accessibilityLabel(), "Default browser, Open links from other apps in Arkt")
    XCTAssertEqual(view.accessibilityIdentifier(), AXID.FirstPage.defaultRow)
    let children = NSAccessibility.unignoredChildren(from: view.accessibilityChildren() ?? [])
    XCTAssertEqual(children.count, 1, "only the button: the row says its texts")
    XCTAssertEqual((children.first as? any NSAccessibilityProtocol)?.accessibilityIdentifier(),
                   AXID.FirstPage.defaultButton)
  }

  // MARK: Layout

  private func makeNotice(_ size: NSSize, mirrored: Bool = false) -> PageNoticeView {
    let view = PageNoticeView(.firstPage(space: "Work", isFinished: false),
                              theme: SpaceThemeCatalog.defaultFamily.light)
    view.increaseContrast = { false }
    view.showSteps(FirstPageState(steps: Set(Step.allCases)), canImport: true, animated: false)
    if mirrored {
      func mirror(_ view: NSView) {
        view.userInterfaceLayoutDirection = .rightToLeft
        view.subviews.forEach(mirror)
      }
      mirror(view)
    }
    view.setFrameSize(size)
    view.layoutSubtreeIfNeeded()
    return view
  }

  func testTheMeasuresOfTheListAndItsRows() throws {
    let view = makeNotice(NSSize(width: 900, height: 700))
    let list = try XCTUnwrap(view.stepList)
    XCTAssertEqual(list.frame, NSRect(x: 30, y: 700 - 28 - 156, width: 440, height: 156))
    XCTAssertEqual(list.frame.minY - view.sentenceLabel.frame.maxY, 16)
    XCTAssertEqual(list.layer?.cornerRadius, 12)
    for (index, row) in list.rowViews.enumerated() {
      XCTAssertEqual(row.frame, NSRect(x: 0, y: CGFloat(index) * 52, width: 440, height: 52))
      XCTAssertEqual(row.icon.frame, NSRect(x: 12, y: 17, width: 18, height: 18))
      let button = row.button.convert(row.button.bounds, to: row)
      XCTAssertEqual(button.maxX, 428)
      XCTAssertEqual(button.height, 28)
      XCTAssertEqual(button.midY, 26)
      XCTAssertFalse(row.detailLabel.isHidden)
      XCTAssertEqual(row.titleLabel.frame.minX + 2, 42)
    }
    var state = FirstPageState(steps: Set(Step.allCases))
    state.send(.importFinished)
    list.show(state, canImport: true, animated: false)
    list.layoutSubtreeIfNeeded()
    let row = try XCTUnwrap(list.rowViews.first)
    XCTAssertEqual(row.doneLabel.convert(row.doneLabel.bounds, to: row).maxX - 2, 428, accuracy: 0.5,
                   "ends where the buttons end")
    XCTAssertEqual(row.doneLabel.frame.minX + 2 - row.check.frame.maxX, 6)
    let text = row.doneLabel.attributedStringValue.size().width
    XCTAssertGreaterThanOrEqual(row.doneLabel.frame.width, text + 4, "the last letter is whole")
  }

  func testRightToLeftMirrorsTheListAndItsRows() throws {
    let view = makeNotice(NSSize(width: 900, height: 700), mirrored: true)
    let list = try XCTUnwrap(view.stepList), row = try XCTUnwrap(list.rowViews.first)
    XCTAssertEqual(list.frame.maxX, 870)
    XCTAssertEqual(view.titleLabel.frame.maxX - 2, 870)
    XCTAssertEqual(row.icon.frame.maxX, 428)
    XCTAssertEqual(row.button.convert(row.button.bounds, to: row).minX, 12)
    XCTAssertEqual(row.titleLabel.frame.maxX - 2, 398)
    for label in [view.titleLabel, view.sentenceLabel, row.titleLabel, row.detailLabel] {
      XCTAssertEqual(label.alignment, .right, label.stringValue)
    }
    view.setFrameSize(NSSize(width: 337, height: 420))
    view.layoutSubtreeIfNeeded()
    XCTAssertTrue(list.isHidden)
    XCTAssertEqual([view.titleLabel.alignment, view.sentenceLabel.alignment], [.natural, .natural],
                   "as on a fresh page of an empty Space")
  }

  func testASecondLineThatDoesNotFitTakesThemAllAwayAndKeepsTheHeight() throws {
    let list = try XCTUnwrap(makeNotice(NSSize(width: 350, height: 420)).stepList)
    XCTAssertEqual(list.frame.width, 302)
    XCTAssertTrue(list.rowViews.allSatisfy { $0.detailLabel.isHidden && $0.frame.height == 52 })
    XCTAssertEqual(list.rowViews[1].accessibilityLabel(), "Default browser, Open links from other apps in Arkt")
  }

  func testTheTitlesLinesAreBalancedAndNeverCut() throws {
    let view = makeNotice(NSSize(width: 350, height: 420))
    XCTAssertEqual(view.titleLabel.frame.height, 58, "two lines")
    XCTAssertLessThan(view.titleLabel.frame.width, 260, "not one word alone on the second line")
    XCTAssertEqual(makeNotice(NSSize(width: 900, height: 700)).titleLabel.frame.height, 29)
  }

  func testACardTooSmallShowsTheEmptySpacesPageAndTheListComesBack() throws {
    let view = makeNotice(NSSize(width: 490, height: 400))
    let list = try XCTUnwrap(view.stepList)
    XCTAssertFalse(list.isHidden)
    let rest = list.frame.height + 16 + view.sentenceLabel.frame.height + 6 + 29 + 28
    view.setFrameSize(NSSize(width: 338, height: rest + 24))
    view.layoutSubtreeIfNeeded()
    XCTAssertTrue(list.isHidden, "290 wide, but the title needs two lines")
    view.setFrameSize(NSSize(width: 490, height: rest + 24))
    view.layoutSubtreeIfNeeded()
    XCTAssertFalse(list.isHidden, "the title 24 from the top")
    for small in [NSSize(width: 337, height: 420), NSSize(width: 490, height: rest + 23)] {
      view.setFrameSize(small)
      view.layoutSubtreeIfNeeded()
      XCTAssertTrue(list.isHidden, "\(small)")
      XCTAssertEqual(view.titleLabel.stringValue, "Nothing open in Work")
      XCTAssertFalse(view.mainButton.isHidden)
      XCTAssertEqual(view.accessibilityIdentifier(), AXID.EmptyPage.root)
      view.setFrameSize(NSSize(width: 490, height: 400))
      view.layoutSubtreeIfNeeded()
      XCTAssertFalse(list.isHidden)
      XCTAssertTrue(view.mainButton.isHidden)
      XCTAssertEqual(view.titleLabel.stringValue, "Open a page, or finish setting up")
    }
  }

  func testTheSmallestWindowHasRoomForEveryRow() throws {
    let window = landed()
    let host = try XCTUnwrap(window.window)
    host.setContentSize(NSSize(width: 640, height: 420))
    window.rootView.layoutSubtreeIfNeeded()
    XCTAssertEqual(notice(window)?.stepList?.isHidden, false)
    XCTAssertEqual(steps(window).count, 3)
  }

  func testIncreaseContrastGivesTheListAnEdge() throws {
    let view = makeNotice(NSSize(width: 900, height: 700))
    XCTAssertEqual(view.stepList?.layer?.borderWidth, 0)
    view.increaseContrast = { true }
    XCTAssertEqual(view.stepList?.layer?.borderWidth, 1)
  }

  func testAFinishedRowFadesAndANewPageDoesNot() throws {
    let view = makeNotice(NSSize(width: 900, height: 700))
    let row = try XCTUnwrap(view.stepList?.rowViews.first), slot = try XCTUnwrap(row.button.superview)
    XCTAssertEqual(slot.layer?.animationKeys() ?? [], [])
    XCTAssertNil(row.layer?.animation(forKey: "opacity"))
    var state = FirstPageState(steps: Set(Step.allCases))
    state.send(.importFinished)
    view.showSteps(state, canImport: true, animated: true)
    let fade = try XCTUnwrap(slot.layer?.animationKeys()?.first.flatMap { slot.layer?.animation(forKey: $0) })
    XCTAssertEqual(fade.duration, 0.2)
  }
}
