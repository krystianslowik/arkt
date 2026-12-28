import AppKit
import EngineAPI
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// What a page asks for and goes on without, as cards among its messages (#122, #133, #265, #632).
@MainActor
final class PagePromptCardTests: XCTestCase {
  private var window: NSWindow!
  private var page: NSView!
  private var engine: InMemoryEngine!
  private var tab: TabID!
  private var messages: MessagePresenter!
  private var prompts: PagePromptPresenter!
  private var observation: EngineObservation?
  private var now: TimeInterval = 100
  private var pageIsShown = true

  private let save = PagePrompt.Request.savePassword(SavePasswordPrompt(isUpdate: false, userName: "robin"))
  private let update = PagePrompt.Request.savePassword(
    SavePasswordPrompt(isUpdate: true, userName: "robin", userNames: ["robin", "moss"]))

  private func devices(_ ids: [String], _ state: DevicePrompt.State = .searching,
                       kind: DevicePrompt.Kind = .usb) -> PagePrompt.Request {
    .device(DevicePrompt(kind: kind, devices: ids.map { PromptDevice(id: $0, name: "Device \($0)") }, state: state))
  }

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    window = NSWindow(contentRect: NSRect(x: 60, y: 200, width: 900, height: 600), styleMask: [.titled],
                      backing: .buffered, defer: false)
    page = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
    window.contentView = page
    window.orderFront(nil)
    engine = InMemoryEngine()
    tab = engine.createTab(url: URL(string: "https://fieldguide.example/a")!,
                           in: engine.createWindow(host: StubWindowHost()))
    messages = makeMessages()
    prompts = PagePromptPresenter(engine: engine, anchor: { [unowned self] _ in pageIsShown ? page : nil },
                                  windowIsVisible: { _ in true })
    prompts.reduceMotion = { true }
    prompts.clock = { [unowned self] in now }
    prompts.isOnScreen = { true }
    prompts.fullDisk = FullDiskNotices()
    prompts.showCards = { [unowned self] tab, cards in messages.show(cards, of: tab) }
    observation = engine.observe { [unowned self] event in
      prompts.handle(event)
      messages.handle(event)
    }
  }

  private func makeMessages() -> MessagePresenter {
    let messages = MessagePresenter(engine: engine, showsInfobars: true,
                                    anchor: { [unowned self] _ in pageIsShown ? page : nil },
                                    windowIsVisible: { _ in true })
    messages.reduceMotion = { true }
    messages.clock = { [unowned self] in now }
    messages.isOnScreen = { true }
    messages.announce = { _, _, _ in }
    messages.onPromptAnswer = { [unowned self] id, tab, answer in prompts.answerCard(id, of: tab, answer) }
    messages.onPromptAction = { [unowned self] id, action in prompts.perform(action, for: id) }
    messages.onPromptShown = { [unowned self] prompt in prompts.cardIsUp(prompt) }
    return messages
  }

  /// A closed card still fades, and its window goes only then.
  override func tearDown() {
    let window: NSWindow? = window
    waitUntil("the closed cards faded out") {
      !(window?.childWindows ?? []).contains { $0 is InfobarWindow && $0.contentView?.alphaValue == 0 }
    }
  }

  // XCTest keeps each test case object until the run ends: release the windows too, not only hide them (#805).
  override func tearDown() async throws {
    observation?.cancel()
    prompts.closeAll()
    messages.closeAll()
    window.isReleasedWhenClosed = false
    window.close()
    prompts = nil
    messages = nil
    page = nil
    window = nil
    engine = nil
  }

  @discardableResult
  private func raise(_ request: PagePrompt.Request) throws -> PagePromptView {
    _ = try XCTUnwrap(engine.raisePagePrompt(in: tab, request))
    now += 1
    return try card()
  }

  private func card() throws -> PagePromptView { try XCTUnwrap(messages.panel(for: tab)?.prompt) }

  private var answers: [PagePromptAnswer] { engine.promptState.answers.map(\.1) }

  private func press(_ keyCode: UInt16) throws {
    let event = try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "",
      charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode))
    try XCTUnwrap(messages.panel(for: tab)).root.keyDown(with: event)
  }

  // MARK: Saving a password

  func testSavingAnswersWithTheNameThatStandsInTheField() throws {
    let card = try raise(save)
    XCTAssertEqual(card.passwordField?.field.isEditable, false)
    XCTAssertEqual(card.passwordField?.field.placeholderAttributedString?.string, SignInForm.savedDots)
    XCTAssertEqual(card.confirmButton.keyEquivalent, "", "no quick Return")
    let field = try XCTUnwrap(card.userNameField)
    field.field.stringValue = "moss"
    field.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field.field))
    card.confirmButton.performClick(nil)
    XCTAssertEqual(answers, [.savePassword(userName: "moss")])
    XCTAssertNil(messages.panel(for: tab))
  }

  /// A sign-in is followed by a navigation, often to another site.
  func testTheCardStaysWhenThePageGoesOnAfterTheSignIn() throws {
    let card = try raise(save)
    engine.navigate(tab, to: URL(string: "https://maps.example/")!)
    XCTAssertTrue(try self.card() === card)
    XCTAssertEqual(card.topLabel.stringValue, "fieldguide.example")
    card.confirmButton.performClick(nil)
    XCTAssertEqual(answers, [.savePassword(userName: "robin")])
    XCTAssertNil(messages.panel(for: tab))
  }

  /// What was typed in a card that is over does not stay behind while the panel shows the next one.
  func testThePanelForgetsWhatWasDoneInACardThatIsOver() throws {
    let card = try raise(save)
    _ = try XCTUnwrap(engine.raisePagePrompt(in: tab, devices(["a"])))
    let panel = try XCTUnwrap(messages.panel(for: tab))
    now += 1
    card.confirmButton.performClick(nil)
    XCTAssertEqual(answers, [.savePassword(userName: "robin")])
    XCTAssertTrue(messages.panel(for: tab) === panel && panel.prompt != nil, "the next card")
    XCTAssertTrue(panel.setAside.isEmpty)
  }

  func testNeverAndNotNow() throws {
    try raise(save).leadingButton.performClick(nil)
    try raise(save).closeButton.performClick(nil)
    XCTAssertEqual(answers, [.neverSavePassword, .dismiss])
  }

  func testAnUpdateOffersTheSavedNamesAndNoNever() throws {
    let card = try raise(update)
    XCTAssertTrue(card.leadingButton.isHidden)
    let field = try XCTUnwrap(card.userNameField)
    XCTAssertFalse(field.menuButton.isHidden)
    let item = NSMenuItem()
    item.representedObject = "moss"
    field.chooseName(item)
    card.confirmButton.performClick(nil)
    XCTAssertEqual(answers, [.savePassword(userName: "moss")])
  }

  /// Save turns into Update under the pointer: a press meant for before does not count.
  func testACardWhoseButtonsChangeIsProtectedAgain() throws {
    let card = try raise(save)
    let id = try XCTUnwrap(prompts.pending(tab).first?.id)
    engine.changePagePrompt(id, to: update)
    card.confirmButton.performClick(nil)
    XCTAssertTrue(answers.isEmpty)
    now += MessagePanel.inputProtection
    card.confirmButton.performClick(nil)
    XCTAssertEqual(answers, [.savePassword(userName: "robin")])
  }

  // MARK: Devices

  /// Events can come a turn late: the chosen device is gone in the engine and not yet here. The page must not wait on.
  func testAChoiceThatIsGoneByThenDismisses() throws {
    let card = try raise(devices(["a"]))
    card.list?.rows[0].performClick(nil)
    observation?.cancel()
    engine.changePagePrompt(try XCTUnwrap(prompts.pending(tab).first?.id), to: devices([]))
    card.confirmButton.performClick(nil)
    XCTAssertEqual(answers, [.dismiss])
    XCTAssertTrue(engine.promptState.open.isEmpty && prompts.pending(tab).isEmpty)
  }

  /// Choosing turns Connect on where it stands, and a sixth device only makes the list scroll: nothing moved, so the
  /// next press counts even when the card is placed again in between.
  func testAChoiceOrASixthDeviceDoesNotProtectTheCardAgain() throws {
    let card = try raise(devices(["a", "b", "c", "d", "e"]))
    let panel = try XCTUnwrap(messages.panel(for: tab))
    card.list?.rows[0].performClick(nil)
    messages.refresh()
    XCTAssertFalse(panel.isProtected)
    engine.changePagePrompt(try XCTUnwrap(prompts.pending(tab).first?.id), to: devices(["a", "b", "c", "d", "e", "f"]))
    messages.refresh()
    XCTAssertFalse(panel.isProtected)
    card.confirmButton.performClick(nil)
    XCTAssertEqual(answers, [.device("a")])
  }

  /// However often the protection starts again, one can still get rid of the card.
  func testACardThatIsCoveredAgainAndAgainCanStillBeDismissed() throws {
    let card = try raise(devices(["a"]))
    card.list?.rows[0].performClick(nil)
    for _ in 0..<10 {
      NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: NSMenu())
      now += 0.3
      card.confirmButton.performClick(nil)
      XCTAssertTrue(answers.isEmpty, "it says yes to nothing")
    }
    now += 0.21
    XCTAssertEqual(messages.panel(for: tab)?.isProtected, false, "half a second after the last time")
    NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: NSMenu())
    XCTAssertEqual(messages.panel(for: tab)?.isProtected, true)
    card.cancelButton.performClick(nil)
    XCTAssertEqual(answers, [.dismiss])
  }

  func testDevicesArriveWithoutMovingTheChoice() throws {
    let card = try raise(devices([]))
    XCTAssertEqual(card.list?.emptyLabel.stringValue, "Looking for devices...")
    XCTAssertFalse(card.confirmButton.isEnabled)
    let id = try XCTUnwrap(prompts.pending(tab).first?.id)
    engine.changePagePrompt(id, to: devices(["a"]))
    now += 1
    card.list?.rows[0].performClick(nil)
    engine.changePagePrompt(id, to: devices(["a", "b"], .finished))
    XCTAssertTrue(try self.card() === card)
    XCTAssertEqual(card.list?.rows.map(\.isChosen), [true, false])
    now += 1
    card.confirmButton.performClick(nil)
    XCTAssertEqual(answers, [.device("a")])
  }

  func testNothingFoundSearchesAgainAndBluetoothOffOpensItsSettings() throws {
    let card = try raise(devices([], .finished))
    card.leadingButton.performClick(nil)
    XCTAssertEqual(card.list?.emptyLabel.stringValue, "Looking for devices...")
    now += 1                                             // Search Again went away, so the card is protected again
    card.cancelButton.performClick(nil)
    try raise(devices([], .bluetoothOff, kind: .bluetooth)).confirmButton.performClick(nil)
    XCTAssertEqual(engine.promptState.openedBluetoothSettings, 1)
  }

  func testWhatMacOSBlocksIsSaidAndOpensTheListOfAppsAndTheCardStays() throws {
    var said: [String] = []
    messages.announce = { _, text, _ in said.append(text) }
    let card = try raise(devices([], kind: .bluetooth))
    let id = try XCTUnwrap(prompts.pending(tab).first?.id)
    engine.changePagePrompt(id, to: devices([], .bluetoothBlocked, kind: .bluetooth))
    XCTAssertEqual(said.count, 2)
    XCTAssertEqual(said.last?.hasPrefix("macOS blocks Bluetooth for Arkt. Turn on Arkt"), true)
    XCTAssertEqual(card.list?.emptyDetailLabel.isHidden, false)
    now += 1
    card.confirmButton.performClick(nil)
    XCTAssertEqual(engine.promptState.openedBluetoothPrivacySettings, 1)
    XCTAssertTrue(answers.isEmpty && prompts.pending(tab).count == 1)
    engine.changePagePrompt(id, to: devices([], kind: .bluetooth))
    XCTAssertEqual(card.list?.emptyLabel.stringValue, "Looking for devices...")
    XCTAssertEqual(card.confirmButton.title, "Connect")
    XCTAssertFalse(card.confirmButton.isEnabled)
    XCTAssertEqual(said.count, 2)
  }

  func testALinkOpensAndTheCardComesBackWithItsChoice() throws {
    var opened: [URL] = []
    prompts.openLink = { opened.append($0) }
    let terms = try XCTUnwrap(URL(string: "https://fieldguide.example/terms"))
    let accounts = ["a", "b"].map { SignInAccount(id: $0, name: $0, email: "\($0)@mail.example") }
    let card = try raise(.account(AccountPrompt(service: nil, accounts: accounts, disclosure: "Your name is shared.",
                                                termsOfService: terms, startedByUser: false)))
    card.list?.rows[1].performClick(nil)
    let link = try XCTUnwrap(card.linkText.links.first)
    XCTAssertEqual(card.linkText.links.count, 1)
    XCTAssertTrue(card.linkText.bounds.contains(link.frame) && link.frame.width > 40)
    XCTAssertTrue(card.keyboardControls.contains(link))
    link.performClick(nil)
    XCTAssertEqual(opened, [terms])
    XCTAssertTrue(answers.isEmpty)
    pageIsShown = false
    messages.refresh()
    XCTAssertNil(messages.panel(for: tab))
    pageIsShown = true
    messages.refresh()
    let back = try self.card()
    XCTAssertEqual(back.list?.rows.map(\.isChosen), [false, true])
    back.linkText.links.first?.performClick(nil)
    back.confirmButton.performClick(nil)
    XCTAssertTrue(answers.isEmpty && opened.count == 1, "protected again")
    now += 1
    back.confirmButton.performClick(nil)
    XCTAssertEqual(answers, [.account("b")])
  }

  func testAtMostFiveRowsShow() throws {
    let card = try raise(devices((0..<20).map(String.init), .finished))
    XCTAssertEqual(card.list?.frame.height, 5 * PagePromptRow.plainHeight + 2 * PagePromptList.padding)
  }

  // MARK: What macOS blocks, a full disk

  func testMacOSBlocksIsSaidOnceAfterAllowAndGoesWithTheSite() throws {
    try allowBlockedCamera()
    let card = try self.card()
    XCTAssertEqual(card.content.title, "macOS blocks the camera for Arkt")
    engine.navigate(tab, to: URL(string: "https://fieldguide.example/b")!)
    XCTAssertNotNil(messages.panel(for: tab)?.prompt, "still the same site")
    engine.navigate(tab, to: URL(string: "https://maps.example/")!)
    XCTAssertNil(messages.panel(for: tab))
    try allowBlockedCamera()
    XCTAssertNil(messages.panel(for: tab), "said once in this tab")
  }

  /// The user allows the camera, which macOS blocks.
  private func allowBlockedCamera() throws {
    engine.promptState.system = [(.camera, .blocked), (.microphone, .allowed)]
    XCTAssertNotNil(engine.askPermission(in: tab, kinds: [.camera, .microphone]))
    now += 1
    try XCTUnwrap(messages.panel(for: tab)?.question).allowButton.performClick(nil)
    now += 1
  }

  private func moveToAnotherWindow() {
    messages.release(tab)
    messages.closeAll()
    messages = makeMessages()
  }

  func testATabThatMovesKeepsThatItWasToldWhatMacOSBlocks() throws {
    try allowBlockedCamera()
    _ = try card()
    XCTAssertEqual(messages.panel(for: tab)?.dismissQuestion(), true)
    moveToAnotherWindow()
    try allowBlockedCamera()
    XCTAssertNil(messages.panel(for: tab))
  }

  func testATabThatMovesWithTheCardUpMayHearItAgain() throws {
    try allowBlockedCamera()
    _ = try card()
    moveToAnotherWindow()
    try allowBlockedCamera()
    XCTAssertEqual(try card().content.title, "macOS blocks the camera for Arkt")
  }

  func testNothingIsKeptOfAClosedTab() throws {
    try allowBlockedCamera()
    XCTAssertEqual(messages.systemBlocks.told[tab], [.camera])
    engine.closeTab(tab)
    XCTAssertNil(messages.systemBlocks.told[tab])
  }

  func testOpenSystemSettingsOpensThePaneOfTheKind() throws {
    engine.promptState.system = [(.microphone, .blocked)]
    XCTAssertNotNil(engine.askPermission(in: tab, kinds: [.microphone]))
    now += 1
    try XCTUnwrap(messages.panel(for: tab)?.question).allowButton.performClick(nil)
    now += 1
    try card().confirmButton.performClick(nil)
    XCTAssertEqual(engine.promptState.openedSettings, [.microphone])
    XCTAssertNil(messages.panel(for: tab))
  }

  func testAFullDiskIsSaidOncePerSite() throws {
    let card = try raise(.lowDisk(bytes: 3_800_000_000))
    XCTAssertTrue(card.confirmButton.isHidden && !card.closeButton.isHidden)
    card.closeButton.performClick(nil)
    _ = engine.raisePagePrompt(in: tab, .lowDisk(bytes: 3_900_000_000))
    XCTAssertNil(messages.panel(for: tab))
    XCTAssertEqual(answers, [.dismiss, .dismiss])
  }

  func testAPageNobodySawWasNotToldThatTheDiskIsFull() throws {
    pageIsShown = false
    let id = try XCTUnwrap(engine.raisePagePrompt(in: tab, .lowDisk(bytes: 1)))
    engine.endPagePrompt(id)
    pageIsShown = true
    try raise(.lowDisk(bytes: 1))
  }

  func testACardThatWaitedOrWasHiddenDidNotTellThatTheDiskIsFull() throws {
    let first = try raise(save)
    engine.endPagePrompt(try XCTUnwrap(engine.raisePagePrompt(in: tab, .lowDisk(bytes: 1))))
    first.closeButton.performClick(nil)
    engine.setTabFullscreen(tab, true)
    engine.endPagePrompt(try XCTUnwrap(engine.raisePagePrompt(in: tab, .lowDisk(bytes: 1))))
    engine.setTabFullscreen(tab, false)
    try raise(.lowDisk(bytes: 1))
  }

  func testAPrivateWindowKeepsToItselfWhichSiteWasTold() throws {
    prompts.isPrivate = { true }
    try raise(.lowDisk(bytes: 1)).closeButton.performClick(nil)
    _ = engine.raisePagePrompt(in: tab, .lowDisk(bytes: 1))
    XCTAssertNil(messages.panel(for: tab))
    prompts.isPrivate = { false }
    try raise(.lowDisk(bytes: 1))
  }

  // MARK: Keyboard and protection

  func testACardTakesNoKeyboardAndF6GoesToTheName() throws {
    let card = try raise(save)
    let panel = try XCTUnwrap(messages.panel(for: tab))
    XCTAssertFalse(panel.panel.isKeyWindow)
    let field = try XCTUnwrap(card.userNameField)
    XCTAssertNil(field.field.currentEditor(), "no focus ring while the keyboard is elsewhere")
    XCTAssertTrue(panel.focusKeyboard())
    XCTAssertTrue(panel.keyboardFocusedControl === field.editButton)
    try press(KeyCode.returnKey)
    XCTAssertFalse(panel.panel.firstResponder === panel.root, "the name is being edited")
    XCTAssertTrue(field.control(field.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertTab(_:))))
    XCTAssertTrue(panel.panel.firstResponder === panel.root)
    XCTAssertTrue(panel.keyboardFocusedControl === card.leadingButton)
    try press(KeyCode.escape)
    XCTAssertEqual(answers, [.dismiss])
  }

  func testNothingAnswersInTheFirstHalfSecond() throws {
    _ = engine.raisePagePrompt(in: tab, save)
    let card = try self.card()
    card.confirmButton.performClick(nil)
    card.closeButton.performClick(nil)
    XCTAssertTrue(answers.isEmpty)
    now += MessagePanel.inputProtection
    card.confirmButton.performClick(nil)
    XCTAssertEqual(answers.count, 1)
  }

  func testEveryCardKeepsItsControlsInside() throws {
    let account = AccountPrompt(service: .origin(URL(string: "https://accounts.example")!),
                                accounts: [SignInAccount(id: "a", name: String(repeating: "Long ", count: 40),
                                                         email: "a@b")],
                                disclosure: String(repeating: "What is shared. ", count: 20), startedByUser: false)
    for request in [save, update, devices(["a"]), devices([], .bluetoothOff, kind: .bluetooth),
                    devices([], .bluetoothBlocked, kind: .bluetooth), .account(account),
                    .lowDisk(bytes: 1)] {
      for width in [900.0, 284] {
        page.setFrameSize(NSSize(width: width, height: 600))
        let card = try raise(request)
        card.layoutSubtreeIfNeeded()
        for control in card.keyboardControls {
          let frame = control.convert(control.bounds, to: card)
          XCTAssertTrue(card.bounds.insetBy(dx: -0.5, dy: -0.5).contains(frame), "\(request) at \(width): \(control)")
        }
        for prompt in engine.promptState.open { engine.endPagePrompt(prompt.id) }
        prompts.fullDisk = FullDiskNotices()
      }
    }
  }
}
