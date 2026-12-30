import AppKit
import Carbon.HIToolbox
import EngineAPI
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// Restart in the sidebar banner while downloads run (#722, design/restart-downloads): one question for the whole app,
/// on the window whose banner was clicked. The windows, the downloads and the banner are wired as in the app. No waits:
/// every step is a synchronous call on the main actor.
@MainActor
final class RestartWithDownloadsTests: XCTestCase {
  private static let update = SidebarNotice.update(version: "1.4.2")

  private var folder: URL!
  private var engine: InMemoryEngine!
  private var source: ManualSidebarNoticeSource!
  private var model: SidebarBannerModel!
  private var center: SidebarBannerCenter!
  private var powerOff: NotificationCenter!
  private var set: ShellWindowSet!

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    folder = FileManager.default.temporaryDirectory.appending(path: "arkt-restart-\(UUID().uuidString)")
    engine = InMemoryEngine(downloadFolder: folder)
    source = ManualSidebarNoticeSource(notices: [Self.update])
    model = SidebarBannerModel(source: source, dismissals: .ephemeral()) { _, _ in }
    model.reduceMotion = { true }
    powerOff = NotificationCenter()
    center = SidebarBannerCenter(model: model, powerOff: powerOff)
    center.activate = {}
    set = ShellWindowSet(engine: engine, sidebar: StubSidebar.sample())
    set.downloads = DownloadsCenter(engine: engine, settings: AppSettings.ephemeral())
    set.downloads?.announce = { _ in }
    set.sidebarBanner = center
  }

  override func tearDown() async throws {
    center.withdraw()
    for controller in set.controllers { controller.close() }
    for id in engine.windowIDs { engine.closeWindow(id) }
    try? FileManager.default.removeItem(at: folder)
    set = nil
    center = nil
    model = nil
    source = nil
    engine = nil
  }

  private func openWindow() -> ShellWindowController { set.openWindow() }

  private func pressRestart(in controller: ShellWindowController) {
    controller.sidebarController.view.banner.restartButton.performClick(nil)
  }

  @discardableResult
  private func start(_ name: String) -> DownloadID {
    engine.beginDownload(url: URL(string: "https://files.example/\(name)")!, filename: name, totalBytes: 1_000)
  }

  private func question() throws -> DialogSheet { try XCTUnwrap(center.restartSheet) }

  // MARK: When it asks

  func testWithoutADownloadRestartAsksNothing() {
    let window = openWindow()
    pressRestart(in: window)
    XCTAssertNil(center.restartSheet)
    XCTAssertEqual(source.performed, [Self.update])
  }

  func testFinishedAndFailedDownloadsAskNothing() {
    let window = openWindow()
    engine.deliverDownloadBytes(start("done.pdf"), 1_000)
    engine.interruptDownload(start("failed.pdf"), reason: .networkFailed)
    pressRestart(in: window)
    XCTAssertNil(center.restartSheet)
    XCTAssertEqual(source.performed, [Self.update])
  }

  func testOneDownloadAsksOnTheWindowAndRestartsNothingYet() throws {
    let window = openWindow()
    start("one.pdf")
    pressRestart(in: window)
    let sheet = try question()
    XCTAssertEqual(sheet.content, .restart(losing: RestartLoss(downloads: 1)))
    XCTAssertTrue(sheet.window?.sheetParent === window.window)
    XCTAssertTrue(source.performed.isEmpty)
  }

  /// The question appears without taking the front from another app; a quit that waits for its answer brings it there.
  func testTheQuestionComesForwardOnlyForAQuit() throws {
    var activations = 0
    center.activate = { activations += 1 }
    let window = openWindow()
    start("one.pdf")
    pressRestart(in: window)
    _ = try question()
    XCTAssertTrue(center.bringForward(forQuit: false))
    XCTAssertEqual(activations, 0)

    let gate = QuitWarningGate(powerOff: NotificationCenter())
    gate.restart = center
    XCTAssertEqual(gate.begin(.init(warns: true)), .stop)
    XCTAssertEqual(activations, 1)
  }

  func testSeveralDownloadsAreCountedWithThePausedOnes() throws {
    let window = openWindow()
    start("one.pdf")
    engine.perform(.pause, on: start("two.pdf"))
    start("three.pdf")
    engine.deliverDownloadBytes(start("done.pdf"), 1_000)
    pressRestart(in: window)
    XCTAssertEqual(try question().content.title, "Stop 3 downloads and restart?")
  }

  // MARK: Private windows, camera and microphone (#126)

  func testPrivateWindowsWithAPageAreAskedAboutAndEmptyOnesAreNot() throws {
    let window = openWindow()
    let empty = set.openWindow(opensFirstTab: false, kind: .incognito)
    pressRestart(in: window)
    XCTAssertNil(center.restartSheet)
    XCTAssertEqual(source.performed.count, 1)
    empty.openPrivately(URL(string: "https://private.example/")!)
    set.openWindow(opensFirstTab: false, kind: .blank).openPrivately(URL(string: "https://blank.example/")!)
    XCTAssertEqual(set.restartLoss, RestartLoss(incognitoWindows: 1, blankWindows: 1))
    pressRestart(in: window)
    XCTAssertEqual(try question().content, .restart(losing: RestartLoss(incognitoWindows: 1, blankWindows: 1)))
  }

  func testAPrivateLittleArktIsAskedAboutAndANormalOneIsNot() throws {
    let window = openWindow()
    let little = set.openLittleArkt(url: URL(string: "https://little.example/")!)
    defer { little.window.close() }
    XCTAssertTrue(set.restartLoss.isEmpty)
    little.isPrivate = true
    XCTAssertEqual(set.restartLoss, RestartLoss(incognitoWindows: 1))
    pressRestart(in: window)
    XCTAssertEqual(try question().content, .restart(losing: RestartLoss(incognitoWindows: 1)))
    XCTAssertTrue(source.performed.isEmpty)
  }

  func testAPageThatUsesTheCameraIsNamedOncePerSite() throws {
    let window = openWindow()
    let engineWindow = try XCTUnwrap(window.engineWindow)
    let meet = URL(string: "https://meet.example/room")!
    let tabs = [meet, meet, URL(string: "https://quiet.example/")!].map { engine.createTab(url: $0, in: engineWindow) }
    engine.setMediaUse(tabs[0], .camera)
    engine.setMediaUse(tabs[1], .microphone)
    XCTAssertEqual(set.restartLoss, RestartLoss(sites: [.init(host: "meet.example", use: [.camera, .microphone])]))
    pressRestart(in: window)
    XCTAssertEqual(try question().content.title, "Stop the camera and restart?")
    try question().view.primaryButton.performClick(nil)
    XCTAssertEqual(source.performed, [Self.update])
  }

  // MARK: Restart in Settings (#126)

  private func settingsWindow() -> NSWindow {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled, .closable],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.orderFront(nil)
    addTeardownBlock { @MainActor in window.close() }
    return window
  }

  func testRestartInSettingsWorksAlthoughTheBannerWasDismissed() throws {
    model.dismiss()
    XCTAssertNil(model.current)
    let window = settingsWindow()
    center.restartToUpdate(from: window)
    XCTAssertEqual(source.performed, [Self.update])

    start("one.pdf")
    center.restartToUpdate(from: window)
    let sheet = try question()
    XCTAssertTrue(sheet.window?.sheetParent === window)
    center.restartToUpdate(from: window)
    XCTAssertTrue(center.restartSheet === sheet, "one question for the whole app")
    sheet.view.primaryButton.performClick(nil)
    XCTAssertEqual(source.performed, [Self.update, Self.update])
  }

  /// The banner has nothing to show, and changes anyway while the question is open.
  func testTheQuestionInSettingsStaysWhenTheBannerChanges() throws {
    model.dismiss()
    start("one.pdf")
    center.restartToUpdate(from: settingsWindow())
    let sheet = try question()
    source.notices = [Self.update]
    XCTAssertTrue(center.restartSheet === sheet)
    model.isSaveFailing = true
    model.isSaveFailing = false
    XCTAssertTrue(center.restartSheet === sheet)
    XCTAssertNotNil(sheet.window?.sheetParent)
    sheet.view.primaryButton.performClick(nil)
    XCTAssertEqual(source.performed, [Self.update])
  }

  func testTheQuestionInSettingsGoesWithItsUpdate() throws {
    model.dismiss()
    start("one.pdf")
    center.restartToUpdate(from: settingsWindow())
    XCTAssertNotNil(center.restartSheet)
    source.notices = []
    XCTAssertNil(center.restartSheet)
    center.restartToUpdate(from: settingsWindow())
    XCTAssertTrue(source.performed.isEmpty)
  }

  // MARK: Answers

  func testRestartInTheQuestionRestartsOnce() throws {
    let window = openWindow()
    start("one.pdf")
    pressRestart(in: window)
    let sheet = try question()
    sheet.view.primaryButton.performClick(nil)
    sheet.view.primaryButton.performClick(nil)
    XCTAssertEqual(source.performed, [Self.update])
    XCTAssertNil(center.restartSheet)
    XCTAssertNil(window.window?.attachedSheet)
  }

  func testCancelReturnAndEscapeRestartNothingAndKeepTheBanner() throws {
    let window = openWindow()
    let id = start("one.pdf")
    let answers: [(String, (DialogSheet) throws -> Void)] = [
      ("Cancel", { $0.view.cancelButton?.performClick(nil) }),
      ("Return", { sheet in
        let window = try XCTUnwrap(sheet.window)
        window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
          context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false,
          keyCode: UInt16(kVK_Return))))
      }),
      ("Escape", { $0.window?.cancelOperation(nil) }),
    ]
    for (name, answer) in answers {
      pressRestart(in: window)
      try answer(try question())
      XCTAssertNil(center.restartSheet, name)
      XCTAssertNil(window.window?.attachedSheet, name)
      XCTAssertTrue(source.performed.isEmpty, name)
      XCTAssertEqual(window.sidebarController.view.banner.notice, Self.update, name)
    }
    XCTAssertEqual(engine.download(id)?.state, .inProgress)
  }

  // MARK: Changes while it is open

  func testDownloadsThatFinishMeanwhileNeitherCloseTheQuestionNorRestart() throws {
    let window = openWindow()
    let ids = [start("one.pdf"), start("two.pdf")]
    pressRestart(in: window)
    let sheet = try question()
    for id in ids { engine.deliverDownloadBytes(id, 1_000) }
    XCTAssertTrue(center.restartSheet === sheet)
    XCTAssertTrue(source.performed.isEmpty)
    sheet.view.primaryButton.performClick(nil)
    XCTAssertEqual(source.performed, [Self.update])
  }

  /// The update is withdrawn, dismissed in another window, replaced, or hidden by "Changes not saved": there is no
  /// Restart to answer for any more.
  func testTheQuestionGoesWithItsNotice() throws {
    let window = openWindow()
    start("one.pdf")
    let changes: [(String, () -> Void, () -> Void)] = [
      ("withdrawn", { self.source.notices = [] }, { self.source.notices = [Self.update] }),
      ("a newer version", { self.source.notices = [.update(version: "1.4.3")] },
       { self.source.notices = [Self.update] }),
      ("not saved", { self.model.isSaveFailing = true }, { self.model.isSaveFailing = false }),
      ("dismissed", { self.model.dismiss() }, {}),
    ]
    for (name, change, undo) in changes {
      pressRestart(in: window)
      let sheet = try question()
      change()
      XCTAssertNil(center.restartSheet, name)
      XCTAssertNil(sheet.window?.sheetParent, name)
      undo()
    }
    XCTAssertTrue(source.performed.isEmpty)
  }

  // MARK: Two windows, asked twice

  func testASecondRestartInEitherWindowKeepsTheOneQuestion() throws {
    let first = openWindow()
    let second = openWindow()
    start("one.pdf")
    pressRestart(in: first)
    let sheet = try question()
    pressRestart(in: first)
    pressRestart(in: second)
    XCTAssertTrue(center.restartSheet === sheet)
    XCTAssertNil(second.window?.attachedSheet)
    XCTAssertTrue(source.performed.isEmpty)
    let order = NSApp.orderedWindows
    let place = { (window: NSWindow?) in order.firstIndex { $0 === window } ?? .max }
    XCTAssertLessThan(place(first.window), place(second.window), "the window with the question comes forward")
    sheet.view.primaryButton.performClick(nil)
    XCTAssertEqual(source.performed, [Self.update])
  }

  /// The downloads belong to the app, not to a window: the window clicked asks about all of them.
  func testTheSecondWindowAsksOnItself() throws {
    _ = openWindow()
    let second = openWindow()
    start("one.pdf")
    pressRestart(in: second)
    XCTAssertTrue(try question().window?.sheetParent === second.window)
  }

  func testClosingTheAskingWindowTakesTheQuestionAlongAndTheOtherWindowCanAsk() throws {
    let first = openWindow()
    let second = openWindow()
    start("one.pdf")
    pressRestart(in: first)
    first.close()
    XCTAssertNil(center.restartSheet)
    XCTAssertTrue(source.performed.isEmpty)
    pressRestart(in: second)
    XCTAssertTrue(try question().window?.sheetParent === second.window)
  }

  func testAnotherSheetOnTheWindowIsNotCovered() throws {
    let window = openWindow()
    start("one.pdf")
    let other = DialogSheet(content: .quitWarning)
    other.begin(on: try XCTUnwrap(window.window))
    pressRestart(in: window)
    XCTAssertNil(center.restartSheet)
    XCTAssertTrue(source.performed.isEmpty)
    other.dismiss()
  }

  // MARK: One question with the quit (#928)

  /// Held as unsafe, a file waits for the user's answer: a restart drops it without a word, as a quit does.
  func testAFileHeldForAnAnswerIsNotCounted() {
    let window = openWindow()
    engine.markDownloadDangerous(start("tool.dmg"), .dangerousFile)
    pressRestart(in: window)
    XCTAssertNil(center.restartSheet)
    XCTAssertEqual(source.performed, [Self.update])
  }

  func testAQuitBringsTheOpenQuestionForwardAndAsksNothing() throws {
    let window = openWindow()
    start("one.pdf")
    let gate = QuitWarningGate(powerOff: powerOff)
    gate.restart = center
    pressRestart(in: window)
    let sheet = try question()
    XCTAssertEqual(gate.begin(.init(warns: true, downloads: { 1 })), .stop)
    XCTAssertTrue(center.restartSheet === sheet)
    XCTAssertEqual(sheet.window?.preventsApplicationTerminationWhenModal, false, "the quit reaches Arkt at all")
  }

  func testRestartWhileAQuitIsDecidedAsksNothing() {
    let window = openWindow()
    start("one.pdf")
    center.isQuitAsking = { true }
    pressRestart(in: window)
    XCTAssertNil(center.restartSheet)
    XCTAssertTrue(source.performed.isEmpty)
  }

  func testALogoutTakesTheQuestionAwayWithoutARestart() throws {
    let window = openWindow()
    start("one.pdf")
    pressRestart(in: window)
    _ = try question()
    powerOff.post(name: NSWorkspace.willPowerOffNotification, object: nil)
    XCTAssertNil(center.restartSheet)
    XCTAssertNil(window.window?.attachedSheet)
    XCTAssertTrue(source.performed.isEmpty)
  }

  // MARK: Changes that cannot be saved (#928)

  private final class Save {
    var done: [@MainActor (Bool) -> Void] = []
    var declined = 0
  }

  private func connectSave() -> Save {
    let save = Save()
    center.hasUnsavedChanges = { true }
    center.saveBeforeRestart = { save.done.append($0) }
    center.onRestartDeclined = { save.declined += 1 }
    return save
  }

  func testChangesThatSaveNowRestartWithoutAQuestion() {
    let window = openWindow(), save = connectSave()
    pressRestart(in: window)
    pressRestart(in: window)
    XCTAssertEqual(save.done.count, 1, "one save")
    XCTAssertTrue(source.performed.isEmpty, "the save comes first")
    save.done[0](false)
    XCTAssertNil(center.restartSheet)
    XCTAssertEqual(source.performed, [Self.update])
  }

  /// The failed save puts "Changes not saved" in front of the update in the banner; the question stays and restarts.
  func testAFailedSaveAsksOnceWithTheDownloadsAndRestartsAnyway() throws {
    let window = openWindow(), save = connectSave()
    for name in ["one.pdf", "two.pdf"] { start(name) }
    pressRestart(in: window)
    model.isSaveFailing = true
    save.done[0](true)
    let sheet = try question()
    XCTAssertEqual(sheet.content, .restartUnsaved(losing: RestartLoss(downloads: 2)))
    model.isSaveFailing = false
    model.isSaveFailing = true
    XCTAssertTrue(center.restartSheet === sheet)
    sheet.view.primaryButton.performClick(nil)
    XCTAssertEqual(source.performed, [Self.update])
    XCTAssertNil(center.restartSheet)
    XCTAssertEqual(save.declined, 0)
  }

  /// A quit that comes while the save still runs waits for the question, so the question then comes forward. Another
  /// click on Restart asks for nothing new.
  func testAQuitDuringTheSaveBringsTheQuestionForward() throws {
    var activations = 0
    center.activate = { activations += 1 }
    let window = openWindow(), save = connectSave()
    pressRestart(in: window)
    pressRestart(in: window)
    XCTAssertTrue(center.bringForward(forQuit: false), "as the last Incognito window asks when it closes (#557)")
    save.done[0](true)
    XCTAssertEqual(activations, 0)
    try XCTUnwrap(question().view.cancelButton).performClick(nil)

    pressRestart(in: window)
    XCTAssertTrue(center.bringForward(forQuit: true))
    XCTAssertEqual(activations, 0, "nothing to show yet")
    save.done[1](true)
    _ = try question()
    XCTAssertEqual(activations, 1)
  }

  func testCancelAndAWithdrawnUpdateTakeBackWhatTheSavePrepared() throws {
    let window = openWindow(), save = connectSave()
    pressRestart(in: window)
    save.done[0](true)
    try XCTUnwrap(question().view.cancelButton).performClick(nil)
    XCTAssertEqual(save.declined, 1)

    pressRestart(in: window)
    save.done[1](true)
    source.notices = []
    XCTAssertNil(center.restartSheet)
    XCTAssertEqual(save.declined, 2)
    XCTAssertTrue(source.performed.isEmpty)
  }

  /// "Changes not saved" stays in front, so the banner does not change when the update goes.
  func testAnUpdateWithdrawnBehindTheSaveFailureTakesTheQuestionAway() throws {
    let window = openWindow(), save = connectSave()
    pressRestart(in: window)
    model.isSaveFailing = true
    save.done[0](true)
    _ = try question()
    source.notices = []
    XCTAssertNil(center.restartSheet)
    XCTAssertNil(window.window?.attachedSheet)
    XCTAssertEqual(save.declined, 1)
  }

  /// A save that ends after its question was withdrawn leaves alone what the next one prepared.
  func testALateSaveLeavesTheNextQuestionAlone() throws {
    let window = openWindow(), save = connectSave()
    pressRestart(in: window)
    center.withdraw()
    pressRestart(in: window)
    XCTAssertEqual(save.declined, 1)
    save.done[0](true)
    XCTAssertEqual(save.declined, 1)
    save.done[1](true)
    _ = try question()
    XCTAssertEqual(save.declined, 1)
  }

  func testRestartInSettingsWithUnsavedChangesWorksAlthoughTheBannerWasDismissed() throws {
    let save = connectSave()
    model.dismiss()
    let window = settingsWindow()
    center.restartToUpdate(from: window)
    XCTAssertTrue(source.performed.isEmpty, "the save comes first")
    save.done[0](false)
    XCTAssertEqual(source.performed, [Self.update])

    center.restartToUpdate(from: window)
    save.done[1](true)
    XCTAssertEqual(try question().content, .restartUnsaved(losing: RestartLoss()))
    try question().view.primaryButton.performClick(nil)
    XCTAssertEqual(source.performed, [Self.update, Self.update])
    XCTAssertEqual(save.declined, 0)
  }

  /// No question on a window that is gone, and no restart without it.
  func testSettingsClosedDuringTheSaveRestartsNothing() {
    let save = connectSave()
    for (index, isUnsaved) in [false, true].enumerated() {
      let window = settingsWindow()
      center.restartToUpdate(from: window)
      window.close()
      save.done[index](isUnsaved)
      XCTAssertNil(center.restartSheet)
      XCTAssertNil(window.attachedSheet)
      XCTAssertTrue(source.performed.isEmpty)
      XCTAssertEqual(save.declined, index + 1, "what the save prepared is taken back")
    }
    center.restartToUpdate(from: settingsWindow())
    save.done[2](false)
    XCTAssertEqual(source.performed, [Self.update], "Restart works again")
  }

  /// A logout or a closed window during the save: its answer comes too late. What the save prepared goes with the
  /// question, and again at its end, as it may begin only after the question went.
  func testNothingRestartsWhenTheSaveEndsAfterALogoutOrAClosedWindow() {
    let window = openWindow(), save = connectSave()
    pressRestart(in: window)
    XCTAssertTrue(center.bringForward(forQuit: true), "a quit meanwhile waits for what Restart asks")
    powerOff.post(name: NSWorkspace.willPowerOffNotification, object: nil)
    save.done[0](false)
    pressRestart(in: window)
    window.close()
    save.done[1](true)
    XCTAssertNil(center.restartSheet)
    XCTAssertTrue(source.performed.isEmpty)
    XCTAssertEqual(save.declined, 4)
  }

  // MARK: VoiceOver

  func testVoiceOverReadsTheQuestionAndWhatRestartDoes() throws {
    let window = openWindow()
    for name in ["one.pdf", "two.pdf", "three.pdf"] { start(name) }
    pressRestart(in: window)
    let sheet = try question()
    XCTAssertEqual(sheet.window?.accessibilityLabel(), "Stop 3 downloads and restart?")
    XCTAssertEqual(sheet.window?.accessibilitySubrole(), .dialog)
    XCTAssertEqual(sheet.view.accessibilityHelp(),
                   "Arkt restarts to install the update. Downloads that haven't finished will stop.")
    XCTAssertEqual(sheet.view.primaryButton.accessibilityLabel(), "Restart")
    XCTAssertEqual(sheet.view.primaryButton.accessibilityHelp(), "Stops the downloads and restarts Arkt")
    XCTAssertEqual(sheet.view.cancelButton?.accessibilityLabel(), "Cancel")
    XCTAssertTrue(sheet.view.initialFocus === sheet.view.cancelButton, "focus starts on Cancel")
  }
}
