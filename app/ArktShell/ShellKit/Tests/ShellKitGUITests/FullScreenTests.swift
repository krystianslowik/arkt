import AppKit
import Carbon.HIToolbox
@testable import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// Full screen's hint, Esc, Fn-F and new windows (#613), and the hidden pointer's hint (#626), on InMemoryEngine. No
/// test enters real full screen: AppKit's notifications are posted, the clock is a number, and leaving is recorded.
@MainActor
final class FullScreenTests: XCTestCase {
  private var sets: [ShellWindowSet] = []
  /// The clock of the fixture made last; keys carry its time.
  private var bench: Bench?

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  // XCTest keeps each test case object until the run ends: release the windows too, not only hide them (#805).
  override func tearDown() async throws {
    for set in sets {
      for controller in set.controllers { controller.close() }
      for little in set.littleArkts { little.window.close() }
      set.closeAllForTesting()
    }
    sets = []
    bench = nil
  }

  /// A clock that moves only by hand, and what the presenter said and did.
  @MainActor
  private final class Bench {
    var now: TimeInterval = 0
    private(set) var timers: [Int: (at: TimeInterval, fire: @MainActor () -> Void)] = [:]
    private var lastTimer = 0
    var isEscapeDown = true
    var pointerAtTop = false
    var spoken: [String] = []
    var leftWithoutEngine = 0

    func attach(_ presenter: FullScreenPresenter, reduceMotion: Bool = false) {
      presenter.now = { self.now }
      presenter.schedule = { delay, fire in
        self.lastTimer += 1
        let id = self.lastTimer
        self.timers[id] = (self.now + delay, fire)
        return { self.timers[id] = nil }
      }
      presenter.isEscapeDown = { self.isEscapeDown }
      presenter.isPointerAtTopEdge = { self.pointerAtTop }
      presenter.leaveWithoutEngine = { _ in self.leftWithoutEngine += 1 }
      presenter.reduceMotion = { reduceMotion }
      presenter.announce = { self.spoken.append($0) }
    }

    func run(to time: TimeInterval) {
      while let next = timers.min(by: { $0.value.at < $1.value.at }), next.value.at <= time {
        now = max(now, next.value.at)
        timers[next.key] = nil
        next.value.fire()
      }
      now = time
    }
  }

  @MainActor
  private struct Fixture {
    let engine = InMemoryEngine()
    let seam = InMemoryFullScreen()
    let bench = Bench()
    let world: EngineWorld
    let set: ShellWindowSet
    let controller: ShellWindowController

    var presenter: FullScreenPresenter { controller.fullScreen }
    var id: EngineWindowID { get throws { try XCTUnwrap(controller.engineWindow) } }
    var tab: TabID { get throws { try XCTUnwrap(engine.activeTab(in: id)) } }
    var window: NSWindow { get throws { try XCTUnwrap(controller.window) } }

    init(offersFullScreen: Bool = true, showsPage: Bool = true, reduceMotion: Bool = false) throws {
      if offersFullScreen { engine.fullScreen = seam }
      world = try EngineWorld.make()
      let source = ModelSidebarSource(sidebar: world.sidebar, now: { EngineWorld.now })
      set = ShellWindowSet(engine: engine, sidebar: source, hostLookup: { [engine] in engine.host(of: $0) })
      engine.windowHostProvider = { [weak set] request in
        guard let set else { preconditionFailure("the set outlives the test") }
        return set.host(for: request)
      }
      controller = set.openWindow(opensFirstTab: showsPage)
      bench.attach(controller.fullScreen, reduceMotion: reduceMotion)
      controller.window?.contentView?.layoutSubtreeIfNeeded()
    }
  }

  private func make(offersFullScreen: Bool = true, showsPage: Bool = true,
                    reduceMotion: Bool = false) throws -> Fixture {
    let fixture = try Fixture(offersFullScreen: offersFullScreen, showsPage: showsPage, reduceMotion: reduceMotion)
    sets.append(fixture.set)
    bench = fixture.bench
    return fixture
  }

  private func enter(_ window: NSWindow) {
    NotificationCenter.default.post(name: NSWindow.didEnterFullScreenNotification, object: window)
  }

  private func key(_ code: Int = kVK_Escape, types: String? = nil, up: Bool = false, repeats: Bool = false,
                   flags: NSEvent.ModifierFlags = [], in window: NSWindow) throws -> NSEvent {
    let characters = types ?? (code == kVK_Escape ? "\u{1b}" : "f")
    return try XCTUnwrap(NSEvent.keyEvent(
      with: up ? .keyUp : .keyDown, location: .zero, modifierFlags: flags, timestamp: bench?.now ?? 0,
      windowNumber: window.windowNumber, context: nil, characters: characters,
      charactersIgnoringModifiers: characters, isARepeat: repeats, keyCode: UInt16(code)))
  }

  private func tapEscape(_ fixture: Fixture, at time: TimeInterval) throws {
    fixture.bench.run(to: time)
    fixture.presenter.watch(try key(in: try fixture.window))
    fixture.presenter.watch(try key(up: true, in: try fixture.window))
  }

  // MARK: The hint

  func testEnteringShowsTheHintAtTheTopOfTheScreenForFourSeconds() throws {
    let fixture = try make()
    enter(try fixture.window)
    let hint = try XCTUnwrap(fixture.presenter.view), host = try XCTUnwrap(hint.superview)
    XCTAssertEqual(hint.hint, .window)
    XCTAssertEqual(hint.frame.height, 36)
    XCTAssertEqual(hint.frame.midX, host.bounds.midX, accuracy: 1)
    let gap = host.isFlipped ? hint.frame.minY : host.bounds.maxY - hint.frame.maxY
    XCTAssertGreaterThanOrEqual(gap, 16)
    XCTAssertEqual(fixture.bench.spoken, ["Hold Escape or press it twice to leave full screen"])
    XCTAssertNil(host.hitTest(host.convert(NSPoint(x: hint.frame.midX, y: hint.frame.midY), to: host.superview))
      .flatMap { $0 === hint ? $0 : nil }, "a click goes to the page")
    XCTAssertFalse(hint.isAccessibilityElement())
    fixture.bench.run(to: 3.9)
    XCTAssertNotNil(fixture.presenter.view)
    fixture.bench.run(to: 4)
    XCTAssertNil(fixture.presenter.view)
    XCTAssertTrue(fixture.bench.timers.isEmpty, "nothing runs once the hint is gone")
  }

  func testTheMenuBarTakesTheHintAway() throws {
    let fixture = try make()
    enter(try fixture.window)
    fixture.bench.pointerAtTop = true
    fixture.bench.run(to: 0.2)
    XCTAssertNil(fixture.presenter.view)
  }

  /// Chromium and FakeEngine offer nothing yet: no hint may promise it, and Esc stays as it was.
  func testWithoutTheEnginesPartNothingChanges() throws {
    let fixture = try make(offersFullScreen: false)
    enter(try fixture.window)
    fixture.engine.setExclusiveAccess(ExclusiveAccess(.pointer, tab: try fixture.tab, host: "a.example"),
                                      in: try fixture.id)
    XCTAssertNil(fixture.presenter.view)
    XCTAssertFalse(fixture.presenter.ownsEscape)
    XCTAssertTrue(fixture.engine.simulateUnhandledKeyDown(try key(in: try fixture.window), in: try fixture.tab),
                  "Esc still stops a loading page")
  }

  func testAPagesHintNamesItsSiteAndReplacesTheWindows() throws {
    let fixture = try make()
    enter(try fixture.window)
    let first = try XCTUnwrap(fixture.presenter.view)
    fixture.engine.setExclusiveAccess(ExclusiveAccess(.page, tab: try fixture.tab, host: "films.example"),
                                      in: try fixture.id)
    let second = try XCTUnwrap(fixture.presenter.view)
    XCTAssertFalse(first === second)
    XCTAssertEqual(second.hint, .page(host: "films.example", takesEscape: false))
    fixture.engine.setExclusiveAccess(ExclusiveAccess(.window), in: try fixture.id)
    XCTAssertNil(fixture.presenter.view, "the window's hint does not come again")
  }

  func testAHiddenPointersHintIsCenteredOnThePage() throws {
    let fixture = try make()
    fixture.engine.setExclusiveAccess(ExclusiveAccess(.pointer, tab: try fixture.tab, host: "games.example"),
                                      in: try fixture.id)
    let hint = try XCTUnwrap(fixture.presenter.view), host = try XCTUnwrap(hint.superview)
    let view = try XCTUnwrap(fixture.engine.contentView(for: try fixture.tab))
    let page = view.convert(view.bounds, to: host)
    XCTAssertEqual(hint.frame.midX, page.midX, accuracy: 1)
    XCTAssertEqual(host.isFlipped ? hint.frame.minY - page.minY : page.maxY - hint.frame.maxY, 16, accuracy: 1)
    fixture.engine.setExclusiveAccess(nil, in: try fixture.id)
    XCTAssertNil(fixture.presenter.view)
  }

  /// The page picks the moment: a question right before or during the hint must not cover the site's name.
  func testAQuestionWaitsWhileTheHintNamesTheSite() throws {
    let fixture = try make(), tab = try fixture.tab, id = try fixture.id
    let cards = fixture.controller.messageCards
    cards.reduceMotion = { true }
    cards.isOnScreen = { true }
    try fixture.window.orderFront(nil)
    let kinds = [ExclusiveAccess(.pointer, tab: tab, host: "games.example"),
                 ExclusiveAccess(.page, tab: tab, host: "films.example")]
    for (turn, access) in kinds.enumerated() {
      let start = Double(turn) * 20
      fixture.bench.run(to: start)
      if turn == 1 { enter(try fixture.window) }
      _ = try XCTUnwrap(fixture.engine.askPermission(in: tab, kinds: [.camera]))
      XCTAssertNotNil(cards.panel(for: tab), "\(access.kind): fixture, the card is up first")
      fixture.engine.setExclusiveAccess(access, in: id)
      XCTAssertNotNil(fixture.presenter.view)
      XCTAssertNil(cards.panel(for: tab), "\(access.kind): asked before")
      _ = try XCTUnwrap(fixture.engine.askPermission(in: tab, kinds: [.microphone]))
      cards.refresh()
      XCTAssertNil(cards.panel(for: tab), "\(access.kind): asked while it shows")
      XCTAssertEqual(cards.pending[tab]?.kinds, [.microphone], "\(access.kind): kept")
      fixture.bench.run(to: start + FullScreenModel.hintDuration + 0.1)
      XCTAssertNil(fixture.presenter.view)
      XCTAssertNotNil(cards.panel(for: tab), "\(access.kind): the hint is gone")
      XCTAssertTrue(fixture.engine.permissionAnswers.isEmpty, "\(access.kind): waiting answers nothing")
      fixture.engine.setExclusiveAccess(nil, in: id)
      fixture.engine.withdrawPermission(in: tab)
    }
  }

  /// A closing small window must not bring the waiting card for a moment.
  func testAClosingLittleArktLeavesNoWaitingCard() throws {
    let fixture = try make()
    let little = fixture.set.openLittleArkt(url: EngineWorld.url("little"))
    fixture.bench.attach(little.fullScreen)
    little.window.orderFront(nil)
    little.window.contentView?.layoutSubtreeIfNeeded()
    let tab = try XCTUnwrap(little.shownTab), cards = little.messageCards
    cards.isOnScreen = { true }
    var announced = 0
    cards.announce = { _, _, _ in announced += 1 }
    _ = try XCTUnwrap(fixture.engine.askPermission(in: tab, kinds: [.microphone]))
    XCTAssertNotNil(cards.panel(for: tab), "fixture, this window can show a card")
    XCTAssertEqual(announced, 1)
    fixture.engine.withdrawPermission(in: tab)
    fixture.engine.setExclusiveAccess(ExclusiveAccess(.pointer, tab: tab, host: "games.example"),
                                      in: try XCTUnwrap(little.engineWindow))
    XCTAssertNotNil(little.fullScreen.view)
    _ = try XCTUnwrap(fixture.engine.askPermission(in: tab, kinds: [.camera]))
    XCTAssertNil(cards.panel(for: tab), "it waits here too")
    little.window.close()
    XCTAssertNil(cards.panel(for: tab))
    XCTAssertEqual(announced, 1, "the waiting one never came")
  }

  /// An infobar strip is a window over the page: the hint stands below it and follows its height.
  func testAHintStandsBelowTheInfobars() throws {
    for isFullScreen in [false, true] {
      let fixture = try make(), tab = try fixture.tab, strips = fixture.controller.infobarStrips
      if isFullScreen { enter(try fixture.window) }
      let first = try XCTUnwrap(fixture.engine.raiseInfobar(in: tab, message: "One"))
      fixture.engine.setExclusiveAccess(ExclusiveAccess(.pointer, tab: tab, host: "games.example"),
                                        in: try fixture.id)
      let hint = try XCTUnwrap(fixture.presenter.view), host = try XCTUnwrap(hint.superview)
      func gap() throws -> CGFloat {
        let strip = try XCTUnwrap(strips.areas(in: host).first)
        return host.isFlipped ? hint.frame.minY - strip.maxY : strip.minY - hint.frame.maxY
      }
      XCTAssertEqual(try XCTUnwrap(strips.areas(in: host).first).height, 40)
      XCTAssertEqual(try gap(), 16, accuracy: 1, "\(isFullScreen): one infobar")
      let second = try XCTUnwrap(fixture.engine.raiseInfobar(in: tab, message: "Two"))
      XCTAssertEqual(try XCTUnwrap(strips.areas(in: host).first).height, 80)
      XCTAssertEqual(try gap(), 16, accuracy: 1, "\(isFullScreen): a second one")
      let low = hint.frame
      fixture.engine.removeInfobar(first)
      fixture.engine.removeInfobar(second)
      XCTAssertTrue(strips.areas(in: host).isEmpty)
      XCTAssertGreaterThan(host.isFlipped ? low.minY - hint.frame.minY : hint.frame.maxY - low.maxY, 40,
                           "\(isFullScreen): back up")
    }
  }

  /// The window's own hint names no site, so nothing has to wait for it.
  func testAQuestionDoesNotWaitForTheWindowsHint() throws {
    let fixture = try make(), tab = try fixture.tab, cards = fixture.controller.messageCards
    cards.isOnScreen = { true }
    try fixture.window.orderFront(nil)
    enter(try fixture.window)
    _ = try XCTUnwrap(fixture.engine.askPermission(in: tab, kinds: [.camera]))
    XCTAssertNotNil(fixture.presenter.view)
    XCTAssertNotNil(cards.panel(for: tab))
  }

  /// The engine tells the same access again while Esc is held, and its end before AppKit has left (#613).
  func testRepeatedAndEarlyReportsChangeNothingElse() throws {
    let fixture = try make(), id = try fixture.id
    let page = ExclusiveAccess(.page, tab: try fixture.tab, host: "films.example")
    enter(try fixture.window)
    fixture.engine.setExclusiveAccess(page, in: id)
    let view = try XCTUnwrap(fixture.presenter.view)
    fixture.bench.run(to: 2)
    fixture.engine.setExclusiveAccess(page, in: id)
    XCTAssertTrue(fixture.presenter.view === view, "the hint does not start over")
    fixture.bench.run(to: 4.1)
    XCTAssertNil(fixture.presenter.view, "nor stay longer")
    fixture.engine.setExclusiveAccess(nil, in: id)
    XCTAssertTrue(fixture.presenter.model.isFullScreen, "only the window says that it left")
    XCTAssertTrue(fixture.presenter.ownsEscape)
    // A page inside a window that was full screen already: page, window, nothing.
    fixture.engine.setExclusiveAccess(page, in: id)
    fixture.engine.setExclusiveAccess(ExclusiveAccess(.window), in: id)
    fixture.engine.setExclusiveAccess(nil, in: id)
    XCTAssertNil(fixture.presenter.view)
    XCTAssertTrue(fixture.presenter.model.isFullScreen)
  }

  func testALongHostStaysInsideTheBar() throws {
    let hint = FullScreenHintView(hint: .page(host: String(repeating: "long.", count: 40) + "example",
                                              takesEscape: false))
    XCTAssertEqual(hint.preferredSize(in: 1600).width, 560)
    XCTAssertEqual(hint.preferredSize(in: 500).width, 452)
  }

  func testTheKeyIsAsWideAsEveryKeyCap() {
    let hint = FullScreenHintView(hint: .keepHolding)
    hint.setFrameSize(hint.preferredSize(in: 1600))
    hint.layoutSubtreeIfNeeded()
    XCTAssertEqual(hint.keyLayer.frame.size, KeyCapLayer.size(of: "esc"))
  }

  /// In a window as narrow as Little Arkt may be, the hint gets shorter at its front and still says what the key does.
  func testANarrowPointerHintKeepsWhatTheKeyDoes() throws {
    let hint = FullScreenHintView(hint: .pointer(host: "games.example"))
    let full = FullScreenHintText(.pointer(host: "games.example"))
    XCTAssertEqual(hint.words(in: hint.preferredSize(in: 640).width), full)
    let narrow = hint.preferredSize(in: LittleArktLayout.minimumSize.width)
    XCTAssertLessThanOrEqual(narrow.width, 312)
    XCTAssertEqual(hint.words(in: narrow.width), try XCTUnwrap(full.short))
    XCTAssertLessThan(narrow.width, LittleArktLayout.minimumSize.width - 2 * FullScreenHintView.sideMargin,
                      "it fits without being cut")
    XCTAssertNil(full.short?.site)
    XCTAssertEqual(full.short?.before, "Pointer hidden. Press")
    XCTAssertEqual(full.short?.after, full.after)
    XCTAssertEqual(full.spoken, "games.example is hiding your pointer. Press Escape to show it")
  }

  /// A narrow split pane at the window's edge: the hint may leave the page, not the window.
  func testAPointerHintStaysInsideTheWindow() throws {
    let fixture = try make(), tab = try fixture.tab
    let page = NSView(frame: NSRect(x: 0, y: 0, width: 160, height: 300))
    try XCTUnwrap(try fixture.window.contentView).addSubview(page)
    fixture.presenter.page = { $0 == tab ? page : nil }
    fixture.engine.setExclusiveAccess(ExclusiveAccess(.pointer, tab: tab, host: "games.example"), in: try fixture.id)
    let hint = try XCTUnwrap(fixture.presenter.view)
    XCTAssertGreaterThan(hint.frame.width, 160)
    XCTAssertEqual(hint.frame.minX, FullScreenHintView.sideMargin, accuracy: 1)
  }

  func testOnlyThisScreensTopEdgeCounts() {
    let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
    XCTAssertTrue(FullScreenPresenter.isTopEdge(CGPoint(x: 10, y: 800), of: screen))
    XCTAssertFalse(FullScreenPresenter.isTopEdge(CGPoint(x: 10, y: 700), of: screen))
    XCTAssertFalse(FullScreenPresenter.isTopEdge(CGPoint(x: 1200, y: 800), of: screen), "a display beside it")
    XCTAssertFalse(FullScreenPresenter.isTopEdge(CGPoint(x: 10, y: 900), of: screen), "a display above it")
  }

  func testReduceMotionKeepsOnlyTheFade() throws {
    for reduce in [false, true] {
      let fixture = try make(reduceMotion: reduce)
      enter(try fixture.window)
      fixture.bench.run(to: 5)
      fixture.presenter.watch(try key(in: try fixture.window))
      fixture.bench.run(to: 5.5)
      let hint = try XCTUnwrap(fixture.presenter.view)
      XCTAssertEqual(hint.hint, .keepHolding)
      XCTAssertNotNil(hint.layer?.animation(forKey: FullScreenHintView.fadeKey))
      XCTAssertEqual(hint.layer?.animation(forKey: FullScreenHintView.dropKey) == nil, reduce)
      XCTAssertEqual(hint.keyFill.animation(forKey: FullScreenHintView.fillKey) == nil, reduce)
      XCTAssertEqual(hint.keyFill.isHidden, reduce)
    }
  }

  // MARK: Esc

  func testTwoPressesLeaveThroughTheEngineAndOneDoesNot() throws {
    let fixture = try make()
    enter(try fixture.window)
    try tapEscape(fixture, at: 5)
    try tapEscape(fixture, at: 6)
    XCTAssertEqual(fixture.seam.exits, [])
    try tapEscape(fixture, at: 6.3)
    XCTAssertEqual(fixture.seam.exits, [try fixture.id])
    NotificationCenter.default.post(name: NSWindow.willExitFullScreenNotification, object: try fixture.window)
    fixture.bench.run(to: 20)
    XCTAssertEqual(fixture.bench.leftWithoutEngine, 0, "never both: the second would enter full screen again")
  }

  /// A hung engine or page must not keep the user in.
  func testTheShellLeavesWhenTheEngineDoesNot() throws {
    let fixture = try make()
    enter(try fixture.window)
    try tapEscape(fixture, at: 5)
    try tapEscape(fixture, at: 5.2)
    fixture.bench.run(to: 5.6)
    XCTAssertEqual(fixture.bench.leftWithoutEngine, 0, "the engine's turn first")
    fixture.bench.run(to: 20)
    XCTAssertEqual(fixture.bench.leftWithoutEngine, 1, "once")
  }

  /// Pressing on because nothing happens must not put the shell's own way out off.
  func testMorePressesDoNotDelayTheShellsWayOut() throws {
    let fixture = try make()
    enter(try fixture.window)
    for time in [5, 5.2, 5.4, 5.6] { try tapEscape(fixture, at: time) }
    fixture.bench.run(to: 5.75)
    XCTAssertEqual(fixture.bench.leftWithoutEngine, 1, "0.5 s after the first pair")
    XCTAssertEqual(fixture.seam.exits.count, 1)
  }

  /// The shell only watches: the page's view gets both presses of a double Esc, down and up.
  func testThePageGetsEveryEsc() throws {
    let fixture = try make(), window = try fixture.window
    let page = KeyRecorder(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
    try XCTUnwrap(fixture.engine.contentView(for: try fixture.tab)).addSubview(page)
    XCTAssertTrue(window.makeFirstResponder(page), "fixture: focus")
    enter(window)
    for _ in 0..<2 {
      NSApp.sendEvent(try key(in: window))
      NSApp.sendEvent(try key(up: true, in: window))
    }
    XCTAssertEqual(page.keys, ["down", "up", "down", "up"])
    XCTAssertEqual(fixture.seam.exits, [try fixture.id], "and the shell saw them too")
  }

  /// AppKit gives a new window's keyboard to the Favorites grid, where nobody put it: Esc counts there.
  func testANewWindowsUntouchedKeyboardCounts() throws {
    let fixture = try make(), window = try fixture.window
    let grid = fixture.controller.sidebarController.view.favorites.collectionView
    XCTAssertTrue(window.makeFirstResponder(grid), "fixture: focus")
    enter(window)
    try tapEscape(fixture, at: 5)
    try tapEscape(fixture, at: 5.2)
    XCTAssertEqual(fixture.seam.exits, [try fixture.id])
  }

  /// Esc is the frame's while one is chosen (#646).
  func testEscapeDuringACaptureKeepsFullScreen() throws {
    let fixture = try make()
    enter(try fixture.window)
    fixture.controller.capture.start()
    XCTAssertTrue(fixture.controller.capture.isCapturing, "fixture: a frame")
    try tapEscape(fixture, at: 5)
    try tapEscape(fixture, at: 5.2)
    XCTAssertEqual(fixture.seam.exits, [])
  }

  func testAWindowWithoutAPageLeavesByItself() throws {
    let fixture = try make(showsPage: false)
    XCTAssertNil(fixture.controller.engineWindow, "fixture: nothing was shown yet")
    enter(try fixture.window)
    try tapEscape(fixture, at: 5)
    try tapEscape(fixture, at: 5.2)
    XCTAssertEqual(fixture.bench.leftWithoutEngine, 1)
    XCTAssertEqual(fixture.seam.exits, [])
  }

  /// With the keyboard in the page the engine's own timer leaves; outside it the shell's does.
  func testHoldingLeavesOnlyWhenThePageHasNoFocus() throws {
    for inPage in [false, true] {
      let fixture = try make(), window = try fixture.window
      let page = try XCTUnwrap(fixture.engine.contentView(for: try fixture.tab))
      let focused = FocusableView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
      (inPage ? page : try XCTUnwrap(window.contentView)).addSubview(focused)
      XCTAssertTrue(window.makeFirstResponder(focused), "fixture: focus")
      enter(window)
      fixture.bench.run(to: 5)
      fixture.presenter.watch(try key(in: window))
      fixture.presenter.watch(try key(repeats: true, in: window))
      fixture.bench.run(to: 6.6)
      XCTAssertEqual(fixture.seam.exits.count, inPage ? 0 : 1, "in the page: \(inPage)")
    }
  }

  func testALostReleaseDoesNotLeave() throws {
    let fixture = try make()
    enter(try fixture.window)
    fixture.bench.run(to: 5)
    fixture.presenter.watch(try key(in: try fixture.window))
    fixture.bench.isEscapeDown = false
    fixture.bench.run(to: 10)
    XCTAssertEqual(fixture.seam.exits, [])
    XCTAssertNil(fixture.presenter.view)
  }

  func testAnEscThatEndsSomethingElseDoesNotCount() throws {
    let fixture = try make(), window = try fixture.window
    enter(window)
    let field = NSTextView(frame: NSRect(x: 0, y: 0, width: 80, height: 20))
    window.contentView?.addSubview(field)
    XCTAssertTrue(window.makeFirstResponder(field), "fixture: text is being edited")
    try tapEscape(fixture, at: 5)
    window.makeFirstResponder(nil)
    try tapEscape(fixture, at: 5.2)
    XCTAssertEqual(fixture.seam.exits, [])
    try tapEscape(fixture, at: 5.4)
    XCTAssertEqual(fixture.seam.exits, [try fixture.id])
  }

  /// A question card (#1197) with the keyboard is the key window: its Esc ends the question, not full screen.
  func testEscInACardsOwnWindowDoesNotCount() throws {
    let fixture = try make(), window = try fixture.window
    enter(window)
    let card = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 120), styleMask: [.borderless],
                       backing: .buffered, defer: false)
    card.isReleasedWhenClosed = false
    window.addChildWindow(card, ordered: .above)
    defer {
      window.removeChildWindow(card)
      card.close()
    }
    for time in [10, 10.2] {
      fixture.bench.run(to: time)
      fixture.presenter.watch(try key(in: card))
      fixture.presenter.watch(try key(up: true, in: card))
    }
    fixture.bench.run(to: 12)
    XCTAssertTrue(fixture.presenter.model.isFullScreen)
    XCTAssertEqual(fixture.seam.exits, [])
    try tapEscape(fixture, at: 13)
    try tapEscape(fixture, at: 13.2)
    XCTAssertEqual(fixture.seam.exits, [try fixture.id], "the window's own Esc does")
  }

  /// In the sidebar and its popovers Esc closes or gives the keyboard back; an input method's Esc ends its text.
  func testEscOfTheSidebarItsPopoversAndAnInputMethodDoesNotCount() throws {
    let cases: [(String, @MainActor (Fixture) throws -> Void)] = [
      ("sidebar row", { $0.controller.revealCurrentTab(nil) }),
      ("favorite tile", { fixture in
        let grid = fixture.controller.sidebarController.view.favorites, window = try fixture.window
        XCTAssertTrue(window.makeFirstResponder(grid.collectionView), "fixture: focus")
        grid.keyboardFocusID = fixture.world.pinned              // the cursor is on a tile
      }),
      ("theme creator", { fixture in
        let sidebar = fixture.controller.sidebarController
        sidebar.openThemeCreator(for: try XCTUnwrap(sidebar.currentSpace))
        XCTAssertTrue(sidebar.isThemeCreatorOpen, "fixture")
      }),
      ("edit pin", { fixture in
        XCTAssertTrue(fixture.controller.sidebarController.openEditPin(
          node: fixture.world.pinned, focus: .name, currentPage: nil), "fixture")
      }),
      ("input method", { fixture in
        let view = ComposingView(frame: NSRect(x: 0, y: 0, width: 10, height: 10)), window = try fixture.window
        window.contentView?.addSubview(view)
        XCTAssertTrue(window.makeFirstResponder(view), "fixture")
      }),
    ]
    for (name, open) in cases {
      let fixture = try make()
      enter(try fixture.window)
      try open(fixture)
      try tapEscape(fixture, at: 5)
      try tapEscape(fixture, at: 5.2)
      XCTAssertEqual(fixture.seam.exits, [], name)
    }
  }

  /// A busy main thread gets to the keys late: the time between two presses is the time between the keys.
  func testPressesCountByWhenTheyWereMade() throws {
    let fixture = try make(), window = try fixture.window
    enter(window)
    fixture.bench.run(to: 5)
    let first = try key(in: window), firstUp = try key(up: true, in: window)
    fixture.bench.run(to: 5.3)
    let second = try key(in: window)
    fixture.bench.run(to: 7)
    for event in [first, firstUp, second] { fixture.presenter.watch(event) }
    XCTAssertEqual(fixture.seam.exits, [try fixture.id])
  }

  /// The page hands an Esc back late: the second press after the window left already, then nothing for a while.
  func testTheSecondPressThatLeftDoesNotStopTheLoadingPage() throws {
    let fixture = try make(), window = try fixture.window, tab = try fixture.tab
    enter(window)
    try tapEscape(fixture, at: 5)
    fixture.bench.run(to: 5.3)
    let second = try key(in: window)
    fixture.presenter.watch(second)
    XCTAssertEqual(fixture.seam.exits.count, 1, "fixture: leaving")
    NotificationCenter.default.post(name: NSWindow.willExitFullScreenNotification, object: window)
    XCTAssertFalse(fixture.engine.simulateUnhandledKeyDown(second, in: tab))
    fixture.bench.run(to: 5.4)
    fixture.presenter.watch(try key(up: true, in: window))
    fixture.bench.run(to: 5.8)
    XCTAssertFalse(fixture.engine.simulateUnhandledKeyDown(second, in: tab), "the page was slow")
    fixture.bench.run(to: 6)
    XCTAssertTrue(fixture.engine.simulateUnhandledKeyDown(try key(in: window), in: tab), "a new press stops")
  }

  func testAHoldThatLeftDoesNotStopTheLoadingPage() throws {
    let fixture = try make(), window = try fixture.window, tab = try fixture.tab
    enter(window)
    fixture.bench.run(to: 5)
    let press = try key(in: window)
    fixture.presenter.watch(press)
    fixture.bench.run(to: 7.6)                                       // also when the page has the focus
    XCTAssertEqual(fixture.seam.exits.count, 1, "fixture: leaving")
    NotificationCenter.default.post(name: NSWindow.willExitFullScreenNotification, object: window)
    fixture.bench.run(to: 8)
    XCTAssertFalse(fixture.engine.simulateUnhandledKeyDown(press, in: tab), "still held")
    XCTAssertFalse(fixture.engine.simulateUnhandledKeyDown(try key(repeats: true, in: window), in: tab))
    fixture.presenter.watch(try key(up: true, in: window))
    fixture.bench.run(to: 9)
    XCTAssertFalse(fixture.engine.simulateUnhandledKeyDown(try key(repeats: true, in: window), in: tab),
                   "a repeat is no press, whenever it comes")
    XCTAssertTrue(fixture.engine.simulateUnhandledKeyDown(try key(in: window), in: tab))
  }

  /// The release went to another app: Esc is not full screen's for ever.
  func testALostReleaseAfterLeavingGivesEscBack() throws {
    let fixture = try make(), window = try fixture.window
    enter(window)
    fixture.bench.run(to: 5)
    fixture.presenter.watch(try key(in: window))
    NotificationCenter.default.post(name: NSWindow.willExitFullScreenNotification, object: window)
    fixture.bench.run(to: 7)
    XCTAssertTrue(fixture.presenter.ownsEscape, "held")
    fixture.bench.isEscapeDown = false
    XCTAssertFalse(fixture.presenter.ownsEscape)
  }

  func testEscInFullScreenDoesNotStopALoadingPage() throws {
    let fixture = try make()
    XCTAssertEqual(fixture.engine.snapshot(of: try fixture.tab)?.isLoading, true, "fixture: loading")
    enter(try fixture.window)
    XCTAssertFalse(fixture.engine.simulateUnhandledKeyDown(try key(in: try fixture.window), in: try fixture.tab))
    XCTAssertEqual((try fixture.window as? ShellWindow)?.keepsFullScreenOnEscape?(), true, "AppKit leaves on one Esc")
    NotificationCenter.default.post(name: NSWindow.willExitFullScreenNotification, object: try fixture.window)
    XCTAssertTrue(fixture.engine.simulateUnhandledKeyDown(try key(in: try fixture.window), in: try fixture.tab))
  }

  // MARK: Fn-F (KB-052) and new windows (BH-171)

  func testFnFTogglesFullScreenBeforeThePage() throws {
    let fixture = try make(), window = try XCTUnwrap(try fixture.window as? ShellWindow)
    var toggles = 0
    window.toggleFullScreenByKey = { _ in toggles += 1 }
    window.sendEvent(try key(kVK_ANSI_F, flags: .function, in: window))
    window.sendEvent(try key(kVK_ANSI_F, repeats: true, flags: .function, in: window))
    XCTAssertEqual(toggles, 1)
    XCTAssertTrue(window.performKeyEquivalent(with: try key(kVK_ANSI_F, flags: .function, in: window)))
    XCTAssertEqual(toggles, 2)
    window.sendEvent(try key(kVK_ANSI_F, in: window))
    XCTAssertEqual(toggles, 2, "a plain f is the page's")
    // The key that types "f" on a Dvorak layout, the one that does not, and F's place on a Cyrillic one.
    window.sendEvent(try key(kVK_ANSI_Y, flags: .function, in: window))
    XCTAssertEqual(toggles, 3)
    window.sendEvent(try key(kVK_ANSI_F, types: "u", flags: .function, in: window))
    XCTAssertEqual(toggles, 3)
    window.sendEvent(try key(kVK_ANSI_F, types: "\u{430}", flags: .function, in: window))
    XCTAssertEqual(toggles, 4)
  }

  func testFnFTogglesALittleArktWindowToo() throws {
    let fixture = try make()
    let popup = try XCTUnwrap(fixture.engine.openEngineWindow(EngineWindowRequest(
      kind: .page, openerWindow: try fixture.id, profile: EngineProfileID("default"),
      initialURL: EngineWorld.url("popup"), isPopup: true)))
    let window = try XCTUnwrap(fixture.set.littleArkts.first { $0.engineWindow == popup }).window
    var toggles = 0
    window.toggleFullScreenByKey = { _ in toggles += 1 }
    window.sendEvent(try key(kVK_ANSI_F, flags: .function, in: window))
    XCTAssertTrue(window.performKeyEquivalent(with: try key(kVK_ANSI_F, flags: .function, in: window)))
    XCTAssertEqual(toggles, 2)
  }

  func testNewWindowsFollowAFullScreenWindow() throws {
    for isFullScreen in [false, true] {
      let fixture = try make(offersFullScreen: false)
      var entered: [NSWindow] = []
      fixture.set.isFullScreen = { _ in isFullScreen }
      fixture.set.enterFullScreen = { entered.append($0) }
      let kinds: [ShellWindowSet.WindowKind] = [.regular, .blank, .incognito]
      let opened = kinds.compactMap { fixture.set.openWindow(opensFirstTab: false, kind: $0).window }
      XCTAssertEqual(entered, isFullScreen ? opened : [])
      // Not a Dock reopen, which takes a window that has shown no page yet.
      let request = EngineWindowRequest(kind: .extension, profile: EngineProfileID("default"),
                                        initialURL: EngineWorld.url("new"))
      let count = entered.count, id = try XCTUnwrap(fixture.engine.openEngineWindow(request))
      XCTAssertEqual(entered.count, count + (isFullScreen ? 1 : 0), "a window the engine asks for")
      XCTAssertTrue(!isFullScreen || entered.last === fixture.engine.host(of: id)?.window)
    }
  }

  // MARK: Pictures

  /// Writes each hint in light and dark to ARKT_FULLSCREEN_SHOTS_DIR.
  func testPictures() throws {
    guard let path = ProcessInfo.processInfo.environment["ARKT_FULLSCREEN_SHOTS_DIR"], !path.isEmpty else {
      throw XCTSkip("set ARKT_FULLSCREEN_SHOTS_DIR to export the hints")
    }
    let folder = URL(filePath: path)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let hints: [(String, FullScreenModel.Hint, CGFloat)] = [
      ("window", .window, 1280), ("hold", .keepHolding, 1280),
      ("page", .page(host: "films.example", takesEscape: false), 1280),
      ("page-keys", .page(host: nil, takesEscape: true), 1280), ("pointer", .pointer(host: "games.example"), 1280),
      ("pointer-narrow", .pointer(host: "games.example"), LittleArktLayout.minimumSize.width),
      ("long", .page(host: String(repeating: "long.", count: 20) + "films.example", takesEscape: false), 1280),
    ]
    for (flavor, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
      for (name, hint, available) in hints {
        let view = FullScreenHintView(hint: hint)
        view.appearance = NSAppearance(named: appearance)
        let size = view.preferredSize(in: available)
        view.frame = NSRect(origin: .zero, size: size)
        view.layoutSubtreeIfNeeded()
        let scale = 2.0, margin = 24.0
        let context = try XCTUnwrap(CGContext(
          data: nil, width: Int((size.width + 2 * margin) * scale), height: Int((size.height + 2 * margin) * scale),
          bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.displayP3)!,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(gray: flavor == "light" ? 0.85 : 0.2, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        // A flipped view's layer draws top down.
        context.translateBy(x: margin * scale, y: (size.height + margin) * scale)
        context.scaleBy(x: scale, y: -scale)
        view.layer?.render(in: context)
        let image = NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))
        try XCTUnwrap(image.representation(using: .png, properties: [:]))
          .write(to: folder.appending(path: "hint-\(name)-\(flavor).png"))
      }
    }
  }
}

private final class KeyRecorder: NSView {
  var keys: [String] = []
  override var acceptsFirstResponder: Bool { true }
  override func keyDown(with event: NSEvent) { keys.append("down") }
  override func keyUp(with event: NSEvent) { keys.append("up") }
}

/// A page's view while an input method composes in it.
private final class ComposingView: NSView, @preconcurrency NSTextInputClient {
  override var acceptsFirstResponder: Bool { true }
  func hasMarkedText() -> Bool { true }
  func insertText(_ string: Any, replacementRange: NSRange) {}
  func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {}
  func selectedRange() -> NSRange { NSRange(location: 0, length: 0) }
  func markedRange() -> NSRange { NSRange(location: 0, length: 1) }
  func unmarkText() {}
  func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
  func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
  func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect { .zero }
  func characterIndex(for point: NSPoint) -> Int { 0 }
}

private final class FocusableView: NSView {
  override var acceptsFirstResponder: Bool { true }
}
