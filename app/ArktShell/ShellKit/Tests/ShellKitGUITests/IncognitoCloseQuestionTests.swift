import AppKit
import EngineAPI
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// The question before the last Incognito window stops downloads (#557). The windows, the downloads and the restart
/// banner are wired as in the app. No waits: every step is a synchronous call on the main actor.
@MainActor
final class IncognitoCloseQuestionTests: XCTestCase {
  private var folder: URL!
  private var engine: InMemoryEngine!
  private var powerOff: NotificationCenter!
  private var windows: ShellWindowSet!
  private var question: IncognitoCloseQuestion { windows.incognitoClose }

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    folder = FileManager.default.temporaryDirectory.appending(path: "arkt-incognito-\(UUID().uuidString)")
    engine = InMemoryEngine(downloadFolder: folder)
    powerOff = NotificationCenter()
    windows = ShellWindowSet(engine: engine, sidebar: StubSidebar.sample(),
                             hostLookup: { [weak engine] in engine?.host(of: $0) })
    engine.windowHostProvider = { [weak windows] request in
      guard let windows else { preconditionFailure("the set outlives the test") }
      return windows.host(for: request)
    }
    windows.incognitoClose = IncognitoCloseQuestion(powerOff: powerOff)
    windows.downloads = DownloadsCenter(engine: engine, settings: AppSettings.ephemeral())
    windows.downloads?.announce = { _ in }
  }

  override func tearDown() async throws {
    question.withdraw()
    for id in engine.windowIDs { engine.closeWindow(id) }
    for controller in windows.controllers { controller.close() }
    try? FileManager.default.removeItem(at: folder)
    windows = nil
    engine = nil
  }

  private func incognito(withPage: Bool = true) -> ShellWindowController {
    let window = windows.openWindow(opensFirstTab: false)
    window.makeIncognito()
    if withPage { window.openPrivately(EngineWorld.url("private")) }
    return window
  }

  @discardableResult
  private func start(_ name: String = "one.pdf", isOffTheRecord: Bool = true) -> DownloadID {
    engine.beginDownload(url: EngineWorld.url(name), filename: name, totalBytes: 1_000, isOffTheRecord: isOffTheRecord)
  }

  /// The close button's path; `performClose` beeps instead where AppKit finds no enabled button.
  private func pressClose(_ controller: ShellWindowController) throws {
    let window = try XCTUnwrap(controller.window)
    if controller.windowShouldClose(window) { window.close() }
  }

  private func assertClosesUnasked(_ controller: ShellWindowController, _ message: String,
                                   line: UInt = #line) throws {
    try pressClose(controller)
    XCTAssertNil(question.sheet, message, line: line)
    XCTAssertTrue(controller.isClosed, message, line: line)
  }

  // MARK: When it asks

  func testTheLastIncognitoWindowAsksAndStaysOpenMeanwhile() throws {
    let window = incognito()
    start()
    engine.perform(.pause, on: start("two.pdf"))
    try pressClose(window)
    let sheet = try XCTUnwrap(question.sheet)
    XCTAssertEqual(sheet.content, .closeIncognito(stoppingDownloads: 2))
    XCTAssertTrue(sheet.window?.sheetParent === window.window)
    XCTAssertEqual(sheet.window?.preventsApplicationTerminationWhenModal, false, "a quit still reaches Arkt")
    XCTAssertFalse(window.isClosed)
    XCTAssertEqual(window.lifecycle.phase, .open)
  }

  func testOnlyIncognitoDownloadsThatRunAreAskedAbout() throws {
    let window = incognito()
    start("normal.pdf", isOffTheRecord: false)
    engine.deliverDownloadBytes(start("done.pdf"), 1_000)
    engine.markDownloadDangerous(start("held.dmg"), .dangerousFile)
    try assertClosesUnasked(window, "nothing in Incognito would stop")
  }

  func testNormalAndBlankWindowsAskNothing() throws {
    start()
    let blank = windows.openWindow(opensFirstTab: false)
    blank.makeBlank()
    blank.openPrivately(EngineWorld.url("blank"))
    try assertClosesUnasked(blank, "a blank window")
    try assertClosesUnasked(windows.openWindow(), "a normal window")
  }

  func testOnlyTheLastOneWithAPageAsks() throws {
    let first = incognito(), second = incognito()
    _ = incognito(withPage: false)
    start()
    try assertClosesUnasked(first, "another one keeps the downloads")
    try pressClose(second)
    XCTAssertNotNil(question.sheet, "an Incognito window without a page keeps nothing")
  }

  /// Cmd-W and a row's close button close one page; on the last one they close the window, so it asks.
  func testClosingTheLastPageAsks() throws {
    let ways: [(String, @MainActor (ShellWindowController, TabID) -> Void)] = [
      ("Cmd-W", { window, _ in window.closeTab(nil) }),
      ("the row", { window, page in window.closePrivatePageFromRow(page) }),
    ]
    start()
    for (name, close) in ways {
      let window = incognito()
      window.openPrivately(EngineWorld.url("second"), inNewPage: true)
      close(window, try XCTUnwrap(window.currentTab))
      XCTAssertNil(question.sheet, name)
      XCTAssertEqual(window.privatePageOrder.pages.count, 1, name)
      close(window, try XCTUnwrap(window.currentTab))
      XCTAssertNotNil(question.sheet, name)
      XCTAssertFalse(window.isClosed, name)
      question.withdraw()
      window.close()
    }
  }

  /// One page waits at its own prompt: once it leaves, the window goes, so closing the other page asks first.
  func testClosingThePageBesideOneThatMayLeaveAsks() throws {
    let window = incognito()
    let held = try XCTUnwrap(window.currentTab)
    window.openPrivately(EngineWorld.url("second"), inNewPage: true)
    let second = try XCTUnwrap(window.currentTab)
    start()
    engine.holdClose(held)
    window.closePrivatePageFromRow(held)
    XCTAssertNil(question.sheet, "the second page keeps the downloads")
    XCTAssertEqual(engine.snapshot(of: held)?.isClosing, true)

    window.closePrivatePageFromRow(second)
    try XCTUnwrap(question.sheet).view.cancelButton?.performClick(nil)
    XCTAssertEqual(window.privatePageOrder.pages, [held, second], "Keep leaves both")

    window.closePrivatePageFromRow(second)
    try XCTUnwrap(question.sheet).view.primaryButton.performClick(nil)
    XCTAssertNil(question.sheet)
    XCTAssertEqual(window.privatePageOrder.pages, [held], "Close takes only that page")
    XCTAssertFalse(window.isClosed)
  }

  /// The only page of the first window waits at its prompt after Cmd-W on it alone: the window is not closing itself.
  func testAWindowWhoseLastPageMayLeaveDoesNotCount() throws {
    let first = incognito()
    let held = try XCTUnwrap(first.currentTab)
    first.openPrivately(EngineWorld.url("second"), inNewPage: true)
    let second = incognito()
    start()
    engine.holdClose(held)
    first.closePrivatePageFromRow(held)
    first.closeTab(nil)
    XCTAssertNil(question.sheet, "the other window keeps the downloads")
    XCTAssertEqual(first.privatePageOrder.pages, [held])
    XCTAssertEqual(first.lifecycle.phase, .open)
    try pressClose(second)
    XCTAssertTrue(question.sheet?.window?.sheetParent === second.window)
  }

  /// The first window waits at its page's own prompt and may still close, so the second one asks already.
  func testAWindowThatWaitsAtItsPageDoesNotCount() throws {
    let first = incognito(), second = incognito()
    start()
    engine.holdClose(try XCTUnwrap(first.currentTab))
    try pressClose(first)
    XCTAssertNil(question.sheet)
    XCTAssertEqual(first.lifecycle.phase, .closeRequested)
    try pressClose(second)
    XCTAssertTrue(question.sheet?.window?.sheetParent === second.window)
  }

  // MARK: Profiles (#101)

  /// Only the engine opens an Incognito window of another profile (an extension's `chrome.windows.create`).
  private func incognito(in profile: EngineProfileID) async throws -> ShellWindowController {
    let isOpen = await engine.openProfile(profile)
    XCTAssertTrue(isOpen)
    let id = try XCTUnwrap(engine.openEngineWindow(EngineWindowRequest(
      kind: .extension, profile: profile, initialURL: EngineWorld.url("private"), isOffTheRecord: true)))
    XCTAssertEqual(engine.profile(of: id), profile)
    return try XCTUnwrap(windows.controllers.first { $0.engineWindow == id })
  }

  private func start(_ name: String, in profile: EngineProfileID) {
    engine.addScriptedDownload(DownloadItem(id: DownloadID(), url: EngineWorld.url(name), filename: name,
                                            profile: profile, isOffTheRecord: true))
  }

  /// Each profile's private session ends with its own last window, whatever another profile has open.
  func testTheLastIncognitoWindowOfEachProfileAsksForItsOwnDownloads() async throws {
    let work = EngineProfileID("work")
    let home = incognito(), office = try await incognito(in: work)
    start("home.pdf", in: .default)
    start("one.pdf", in: work)
    start("two.pdf", in: work)
    try pressClose(office)
    XCTAssertTrue(question.sheet?.window?.sheetParent === office.window, "home's window does not keep work's downloads")
    XCTAssertEqual(question.sheet?.content, .closeIncognito(stoppingDownloads: 2, ofOneProfile: true))
    try XCTUnwrap(question.sheet).view.primaryButton.performClick(nil)
    XCTAssertTrue(office.isClosed)
    XCTAssertFalse(home.isClosed)
    try pressClose(home)
    XCTAssertEqual(question.sheet?.content, .closeIncognito(stoppingDownloads: 1), "no other one is open now")
  }

  func testAnotherProfilesDownloadsAreNotAskedAbout() async throws {
    let home = incognito()
    _ = try await incognito(in: EngineProfileID("work"))
    start("one.pdf", in: EngineProfileID("work"))
    try assertClosesUnasked(home, "it stops nothing of its own profile")
  }

  func testAnotherWindowOfTheSameProfileKeepsItsDownloads() async throws {
    let work = EngineProfileID("work")
    let first = try await incognito(in: work), second = try await incognito(in: work)
    start("one.pdf", in: work)
    try assertClosesUnasked(first, "the second window keeps them")
    try pressClose(second)
    XCTAssertEqual(question.sheet?.content, .closeIncognito(stoppingDownloads: 1))
  }

  /// Two profiles can each have a last window. The newer question replaces the older one, whose window stays.
  func testOnlyOneProfilesQuestionIsOpen() async throws {
    let work = EngineProfileID("work")
    let home = incognito(), office = try await incognito(in: work)
    start("home.pdf", in: .default)
    start("one.pdf", in: work)
    try pressClose(home)
    try pressClose(office)
    XCTAssertNil(home.window?.attachedSheet)
    XCTAssertFalse(home.isClosed)
    XCTAssertTrue(question.sheet?.window?.sheetParent === office.window)
    question.withdraw()
    XCTAssertNil(office.window?.attachedSheet, "a quit finds no question left")
  }

  // MARK: Answers

  func testKeepLeavesTheWindowAndItsDownloadsAndTheNextCloseAsksAgain() throws {
    let window = incognito(), download = start()
    try pressClose(window)
    try XCTUnwrap(question.sheet).view.cancelButton?.performClick(nil)
    XCTAssertNil(question.sheet)
    XCTAssertFalse(window.isClosed)
    XCTAssertEqual(engine.download(download)?.state, .inProgress)
    try pressClose(window)
    XCTAssertNotNil(question.sheet)
  }

  func testCloseClosesTheWindowAndAsksOnce() throws {
    let window = incognito()
    start()
    try pressClose(window)
    try XCTUnwrap(question.sheet).view.primaryButton.performClick(nil)
    XCTAssertNil(question.sheet)
    XCTAssertTrue(window.isClosed)
  }

  /// The page may still ask to stay after Close; then everything is as before.
  func testAPageCanStillKeepTheWindowAfterClose() throws {
    let window = incognito()
    let page = try XCTUnwrap(window.currentTab)
    start()
    engine.holdClose(page)
    try pressClose(window)
    try XCTUnwrap(question.sheet).view.primaryButton.performClick(nil)
    XCTAssertEqual(window.lifecycle.phase, .closeRequested)
    try pressClose(window)
    XCTAssertNil(question.sheet, "the page asks now, not Arkt again")
    XCTAssertTrue(engine.answerDialog(page, accept: false))
    XCTAssertFalse(window.isClosed)
    try pressClose(window)
    XCTAssertNotNil(question.sheet, "after Stay the next close asks again")
  }

  // MARK: Only one question

  func testAQuitTakesItAwayAndTheWindowStays() throws {
    let window = incognito(), gate = QuitWarningGate(powerOff: NotificationCenter())
    gate.withdrawCloseQuestion = { [question] in question.withdraw() }
    start()
    try pressClose(window)
    XCTAssertEqual(gate.begin(.init(downloads: { [windows] in windows?.runningDownloadCount ?? 0 })),
                   .ask(.downloads(1)))
    XCTAssertNil(question.sheet)
    XCTAssertNil(window.window?.attachedSheet)
    XCTAssertFalse(window.isClosed)
  }

  func testWhileAQuitIsDecidedTheWindowWaitsWithoutAQuestion() throws {
    let window = incognito()
    start()
    question.isQuitAsking = { true }
    try pressClose(window)
    XCTAssertNil(question.sheet)
    XCTAssertFalse(window.isClosed)
  }

  func testRestartAndThisQuestionAreNeverOpenTogether() throws {
    let model = SidebarBannerModel(source: ManualSidebarNoticeSource(notices: [.update(version: "1.4.2")]),
                                   dismissals: .ephemeral()) { _, _ in }
    model.reduceMotion = { true }
    let center = SidebarBannerCenter(model: model, powerOff: powerOff)
    center.activate = { XCTFail("only a quit takes the front") }
    windows.sidebarBanner = center
    defer { center.withdraw() }
    let normal = windows.openWindow(), window = incognito()
    start()
    try pressClose(window)
    XCTAssertNotNil(question.sheet)
    normal.sidebarController.view.banner.restartButton.performClick(nil)
    XCTAssertNil(question.sheet)
    XCTAssertNotNil(center.restartSheet)
    try pressClose(window)
    XCTAssertNil(question.sheet)
    XCTAssertFalse(window.isClosed)
  }

  func testALogoutTakesItAway() throws {
    let window = incognito()
    start()
    try pressClose(window)
    powerOff.post(name: NSWorkspace.willPowerOffNotification, object: nil)
    XCTAssertNil(question.sheet)
    XCTAssertNil(window.window?.attachedSheet)
    XCTAssertFalse(window.isClosed)
  }

  func testItGoesWithAWindowTheEngineCloses() throws {
    let window = incognito()
    start()
    try pressClose(window)
    engine.engineCloseWindow(try XCTUnwrap(window.engineWindow), reason: .userClose)
    XCTAssertTrue(window.isClosed)
    XCTAssertNil(question.sheet)
  }
}
