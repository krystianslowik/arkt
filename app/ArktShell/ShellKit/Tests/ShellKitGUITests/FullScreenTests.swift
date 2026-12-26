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
    let set: ShellWindowSet
    let controller: ShellWindowController

    var presenter: FullScreenPresenter { controller.fullScreen }
    var id: EngineWindowID { get throws { try XCTUnwrap(controller.engineWindow) } }
    var tab: TabID { get throws { try XCTUnwrap(engine.activeTab(in: id)) } }
    var window: NSWindow { get throws { try XCTUnwrap(controller.window) } }

    init(offersFullScreen: Bool = true, showsPage: Bool = true, reduceMotion: Bool = false) throws {
      if offersFullScreen { engine.fullScreen = seam }
      let source = ModelSidebarSource(sidebar: try EngineWorld.make().sidebar, now: { EngineWorld.now })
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
    return fixture
  }

  private func enter(_ window: NSWindow) {
    NotificationCenter.default.post(name: NSWindow.didEnterFullScreenNotification, object: window)
  }

  private func key(_ code: Int = kVK_Escape, up: Bool = false, repeats: Bool = false,
                   flags: NSEvent.ModifierFlags = [], in window: NSWindow) throws -> NSEvent {
    let characters = code == kVK_Escape ? "\u{1b}" : "f"
    return try XCTUnwrap(NSEvent.keyEvent(
      with: up ? .keyUp : .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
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

  func testALongHostStaysInsideTheBar() throws {
    let hint = FullScreenHintView(hint: .page(host: String(repeating: "long.", count: 40) + "example",
                                              takesEscape: false))
    XCTAssertEqual(hint.preferredSize(in: 1600).width, 560)
    XCTAssertEqual(hint.preferredSize(in: 500).width, 452)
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
      let request = EngineWindowRequest(kind: .reopen, profile: EngineProfileID("default"),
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
    let hints: [(String, FullScreenModel.Hint)] = [
      ("window", .window), ("hold", .keepHolding), ("page", .page(host: "films.example", takesEscape: false)),
      ("page-keys", .page(host: nil, takesEscape: true)), ("pointer", .pointer(host: "games.example")),
      ("long", .page(host: String(repeating: "long.", count: 20) + "films.example", takesEscape: false)),
    ]
    for (flavor, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
      for (name, hint) in hints {
        let view = FullScreenHintView(hint: hint)
        view.appearance = NSAppearance(named: appearance)
        let size = view.preferredSize(in: 1280)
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

private final class FocusableView: NSView {
  override var acceptsFirstResponder: Bool { true }
}
