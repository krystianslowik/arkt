import AppKit
import EngineAPI
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// What the user asks of Arkt over another app comes to the front: macOS itself makes Arkt active, nothing stands in
/// for the activation. A test cannot click the real Dock, which may allow more than these tests see.
///
/// The name makes the class run last: once the test process was active, a menu test after it no longer gets its keys.
@MainActor
final class ZzComeForwardTests: XCTestCase {
  private var engine: InMemoryEngine!
  private var set: ShellWindowSet!
  /// The app that `makeAnotherAppActive` left in front.
  private var appInFront: pid_t?

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    engine = InMemoryEngine()
    set = ShellWindowSet(engine: engine, sidebar: StubSidebar.sample(),
                         hostLookup: { [engine] in engine!.host(of: $0) })
    set.littleArktReduceMotion = { true }
    engine.windowHostProvider = { [weak set] request in
      guard let set else { preconditionFailure("the set outlives the test") }
      return set.host(for: request)
    }
  }

  override func tearDown() async throws {
    for controller in set.controllers { controller.close() }
    for little in set.littleArkts { little.window.close() }
    set.closeAllForTesting()
    set = nil
    engine = nil
    makeAnotherAppActive()                             // whoever was in front is again
  }

  func testARowOfALittleArktWindow() throws {
    _ = set.openWindow()
    let first = try openLittle("One")
    _ = try openLittle("Two")
    for isHidden in [false, true] {
      makeAnotherAppActive(hidingArkt: isHidden)
      try choose("One")
      expectInFront(first.window, "hidden before: \(isHidden)")
    }
  }

  func testShowAll() throws {
    _ = set.openWindow()
    _ = try openLittle("One")
    let last = try openLittle("Two")
    try choose(LittleArktCopy.hideAll)
    makeAnotherAppActive()
    try choose(LittleArktCopy.showAll)
    expectInFront(last.window)
  }

  func testCloseAllWithAPageThatAsks() throws {
    _ = set.openWindow()
    let asking = try openLittle("One")
    engine.holdClose(try XCTUnwrap(asking.shownTab))
    makeAnotherAppActive()
    try choose(LittleArktCopy.closeAll)
    expectInFront(asking.window)
  }

  func testNewWindow() throws {
    let old = set.openWindow()
    makeAnotherAppActive()
    set.openNewWindow()
    let new = try XCTUnwrap(set.controllers.first { $0 !== old }?.window)
    expectInFront(new)
  }

  func testTheQuitQuestion() {
    makeAnotherAppActive()
    let alert = DialogAlert(content: .quitWarning)
    let gate = QuitWarningGate(powerOff: NotificationCenter())
    XCTAssertEqual(gate.begin(.init(warns: true)), .ask(.quit(windowIsOpen: true)))
    var turns = 0
    var isActive = false
    let look = Timer(timeInterval: 0.02, repeats: true) { _ in
      MainActor.assumeIsolated {
        turns += 1
        isActive = NSRunningApplication.current.isActive
        if isActive || turns == 200 { alert.close(answering: .cancel) }
      }
    }
    RunLoop.main.add(look, forMode: .common)
    XCTAssertFalse(gate.show(alert))
    look.invalidate()
    XCTAssertTrue(isActive)
  }

  func testAQuitWithTheRestartQuestionOpen() throws {
    let source = ManualSidebarNoticeSource(notices: [.update(version: "1.4.2")])
    let model = SidebarBannerModel(source: source, dismissals: .ephemeral()) { _, _ in }
    model.reduceMotion = { true }
    let center = SidebarBannerCenter(model: model, powerOff: NotificationCenter())
    set.sidebarBanner = center
    center.restartLoss = { RestartLoss(downloads: 1) }
    let window = try XCTUnwrap(set.openWindow().window)
    defer { center.withdraw() }
    makeAnotherAppActive()
    set.controllers[0].sidebarController.view.banner.restartButton.performClick(nil)
    XCTAssertNotNil(center.restartSheet)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
    XCTAssertFalse(NSRunningApplication.current.isActive, "the question alone does not take the front")

    let gate = QuitWarningGate(powerOff: NotificationCenter())
    gate.restart = center
    XCTAssertEqual(gate.begin(.init(warns: true)), .stop)
    wait("Arkt is active") { NSRunningApplication.current.isActive }
    XCTAssertTrue(window.isVisible)
  }

  // MARK: Helpers

  private func openLittle(_ title: String) throws -> LittleArktWindowController {
    let little = set.openLittleArkt(url: URL(string: "https://example.net/\(title)")!)
    engine.setDocumentTitle(try XCTUnwrap(little.shownTab), title)
    little.finishMotion()
    return little
  }

  private func choose(_ title: String) throws {
    let item = try XCTUnwrap(set.littleArktMenus.dockItems().first { $0.title == title }, "no \(title) row")
    XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
  }

  /// Hiding Arkt makes macOS activate the app behind it. Arkt's windows then show again without taking that back.
  private func makeAnotherAppActive(hidingArkt: Bool = false) {
    NSApp.hide(nil)
    wait("another app is active") { !NSRunningApplication.current.isActive && NSApp.isHidden }
    appInFront = NSWorkspace.shared.frontmostApplication?.processIdentifier
    guard !hidingArkt else { return }
    NSApp.unhideWithoutActivation()
    wait("Arkt shows again") { !NSApp.isHidden }
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
    XCTAssertFalse(NSRunningApplication.current.isActive, "showing again does not make Arkt active")
  }

  private func expectInFront(_ window: NSWindow, _ what: String = "") {
    wait("Arkt is active \(what)") { NSRunningApplication.current.isActive }
    guard !comes({ frontWindow() == window.windowNumber }) else { return }
    // Now and then a window stayed behind the app that was active before, although Arkt was active and ordering it
    // front again did not help. What is said here tells which step does.
    let before = "\(windowsFrontToBack()); active \(NSApp.isActive), key \(window.isKeyWindow), "
      + "macOS has Arkt in front \(NSWorkspace.shared.frontmostApplication == .current)"
    let steps: [(String, () -> Void)] = [
      ("ordered front again", { window.orderFront(nil) }),
      ("activated again", { NSApp.comeForward() }),
      ("ordered front regardless", { window.orderFrontRegardless() }),
    ]
    let helped = steps.first { step in
      step.1()
      return comes { frontWindow() == window.windowNumber }
    }
    XCTFail("the window is in front \(what): window \(window.windowNumber) behind \(before); "
      + "what helped: \(helped?.0 ?? "nothing")")
  }

  /// The ordinary windows on screen, as "owner number". Other apps are not named: they are those of whoever runs this.
  private func windowsFrontToBack() -> [String] {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
    return (list as? [[String: Any]] ?? []).filter { $0[kCGWindowLayer as String] as? Int == 0 }.map {
      let owner = $0[kCGWindowOwnerPID as String] as? pid_t
      let name = owner == ProcessInfo.processInfo.processIdentifier ? "Arkt"
        : owner == appInFront ? "the app in front" : "another app"
      return "\(name) \($0[kCGWindowNumber as String] as? Int ?? 0)"
    }
  }

  private func frontWindow() -> Int? {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
    let front = (list as? [[String: Any]])?.first { $0[kCGWindowLayer as String] as? Int == 0 }
    return front?[kCGWindowNumber as String] as? Int
  }

  /// The window server answers from outside and ends no run loop turn, so this looks again every 20 ms.
  private func comes(_ done: () -> Bool) -> Bool {
    let deadline = Date(timeIntervalSinceNow: 5)
    while !done(), Date() < deadline { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02)) }
    return done()
  }

  private func wait(_ what: String, until done: () -> Bool) { XCTAssertTrue(comes(done), what) }
}
