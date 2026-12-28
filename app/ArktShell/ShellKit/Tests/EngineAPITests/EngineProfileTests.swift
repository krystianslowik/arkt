import AppKit
import Testing
import EngineAPI
@testable import EngineAPITestSupport

/// Profiles in EngineAPI (#101): what an engine with one profile answers, and InMemoryEngine's rules for several.
@MainActor
struct EngineProfileTests {
  private let work = EngineProfileID("work")
  private let page = URL(string: "arkt-test://page/Mail")!

  /// Two hosts of one shell window.
  private final class SharedHost: EngineWindowHosting {
    let window: NSWindow
    let cardView = NSView()
    let isPrivate = false
    var forward: EngineCommandForwarding?
    var onCloseRequested: (@MainActor () -> Void)?
    init(_ window: NSWindow) { self.window = window }
    func claim(_ command: EngineCommand) -> CommandClaim? { nil }
    func perform(_ command: EngineCommand, disposition: EngineDisposition) -> Bool { false }
  }

  private func shellWindow() -> NSWindow {
    NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.titled], backing: .buffered,
             defer: true)
  }

  @Test func onlyDefaultIsOpenAtTheStart() async throws {
    let engine = InMemoryEngine()
    #expect(EngineProfileID.default.rawValue == "default")
    #expect(engine.isProfileOpen(.default) && !engine.isProfileOpen(work))
    #expect(await engine.openProfile(.default))
    let window = try #require(engine.createWindow(host: StubWindowHost(), profile: .default))
    #expect(engine.profile(of: window) == .default)
    #expect(engine.profile(of: EngineWindowID()) == .default)
  }

  @Test func anEngineWithOneProfileHasAllDataInDefault() {
    let engine = InMemoryEngine()
    #expect(engine.dataProfile(of: work) == .default)
    engine.offersProfiles = true
    #expect(engine.dataProfile(of: work) == work && engine.dataProfile(of: .default) == .default)
  }

  @Test func aWindowOfAProfileThatIsNotOpenIsNil() {
    let engine = InMemoryEngine()
    let recorder = EventRecorder(engine)
    let host = StubWindowHost()
    #expect(engine.createWindow(host: host, profile: work) == nil)
    #expect(engine.windowIDs.isEmpty && host.forward == nil && recorder.events.isEmpty)
  }

  @Test func anOpenedProfileGetsWindowsOfItsOwn() async throws {
    let engine = InMemoryEngine()
    #expect(await engine.openProfile(work))
    #expect(await engine.openProfile(work), "open already")
    #expect(engine.isProfileOpen(work) && engine.profileRequests == [work, work])
    let window = try #require(engine.createWindow(host: StubWindowHost(), profile: work))
    #expect(engine.profile(of: window) == work)
    engine.closeWindow(window)
    #expect(engine.isProfileOpen(work), "a profile stays open without windows")
    #expect(engine.profile(of: window) == .default)
  }

  @Test func aProfileThatCannotOpenStaysClosed() async {
    let engine = InMemoryEngine()
    engine.failingProfiles = [work]
    #expect(await !engine.openProfile(work))
    #expect(!engine.isProfileOpen(work))
    engine.failingProfiles = []
    #expect(await engine.openProfile(work), "asking again can succeed")
  }

  @Test(arguments: [true, false])
  func aHeldProfileAnswersEveryCallerWhenItOpens(succeeds: Bool) async {
    let engine = InMemoryEngine()
    engine.heldProfiles = [work]
    let first = Task { await engine.openProfile(work) }
    let second = Task { await engine.openProfile(work) }
    for _ in 0..<100 where engine.waitingOpens(of: work) < 2 { await Task.yield() }
    #expect(engine.waitingOpens(of: work) == 2 && !engine.isProfileOpen(work))
    engine.finishOpening(work, succeeds: succeeds)
    #expect(await first.value == succeeds)
    #expect(await second.value == succeeds)
    #expect(engine.isProfileOpen(work) == succeeds)
  }

  @Test func aTabDoesNotMoveToAnotherProfile() async throws {
    let engine = InMemoryEngine()
    _ = await engine.openProfile(work)
    let normal = engine.createWindow(host: StubWindowHost())
    let other = engine.createWindow(host: StubWindowHost())
    let working = try #require(engine.createWindow(host: StubWindowHost(), profile: work))
    let tab = engine.createTab(url: page, in: normal)
    #expect(engine.canMoveTab(tab, to: other) && !engine.canMoveTab(tab, to: working))
    #expect(!engine.canMoveTab(tab, to: EngineWindowID()) && !engine.canMoveTab(TabID(), to: other))

    let recorder = EventRecorder(engine)
    engine.moveTab(tab, to: working)
    #expect(engine.snapshot(of: tab)?.window == normal && recorder.events.isEmpty)
    engine.moveTab(tab, to: other)
    #expect(engine.snapshot(of: tab)?.window == other)
  }

  @Test func windowsOfOneShellWindowTakeTurnsAtTheFront() async throws {
    let engine = InMemoryEngine()
    _ = await engine.openProfile(work)
    let window = shellWindow()
    let normal = engine.createWindow(host: SharedHost(window))
    let working = try #require(engine.createWindow(host: SharedHost(window), profile: work))
    #expect(engine.isInFront(normal) && !engine.isInFront(working), "a new window waits at the back")

    engine.bringToFront(working)
    #expect(!engine.isInFront(normal) && engine.isInFront(working))
    engine.sendToBack(working)
    #expect(!engine.isInFront(normal) && !engine.isInFront(working), "none until the next call")
    engine.bringToFront(normal)
    #expect(engine.isInFront(normal))
    #expect(engine.frontCalls == [.front(working), .back(working), .front(normal)])

    engine.closeWindow(normal)
    #expect(!engine.isInFront(working), "closing the front window brings none forward")
    let next = engine.createWindow(host: SharedHost(window))
    #expect(engine.isInFront(next), "a new window is in front when no other is")
  }

  @Test func anotherShellWindowKeepsItsFront() async throws {
    let engine = InMemoryEngine()
    _ = await engine.openProfile(work)
    let normal = engine.createWindow(host: SharedHost(shellWindow()))
    let working = try #require(engine.createWindow(host: SharedHost(shellWindow()), profile: work))
    #expect(engine.isInFront(normal) && engine.isInFront(working))
    engine.bringToFront(working)
    engine.sendToBack(EngineWindowID())
    #expect(engine.isInFront(normal) && engine.frontCalls == [.front(working)])
  }

  @Test func quittingAsksEveryPageBeforeAnyWindowCloses() {
    let engine = InMemoryEngine()
    engine.reportsLeaveSiteDialogs = true
    let (first, second) = (engine.createWindow(host: StubWindowHost()), engine.createWindow(host: StubWindowHost()))
    let one = engine.createTab(url: page, in: first)
    let two = engine.createTab(url: page, in: second)
    engine.holdClose(one)
    engine.holdClose(two)
    let recorder = EventRecorder(engine)

    engine.engineQuit()
    #expect(engine.answerDialog(one, accept: true))
    #expect(engine.windowIDs == [first, second], "the second page is asked first")
    #expect(engine.answerDialog(two, accept: true))
    #expect(engine.windowIDs.isEmpty && engine.tabIDs.isEmpty)
    #expect(recorder.windowEvents == [.windowClosed(first, reason: .appQuit), .windowClosed(second, reason: .appQuit)])
  }

  @Test func stayingAtOnePageEndsTheQuit() {
    let engine = InMemoryEngine()
    engine.reportsLeaveSiteDialogs = true
    let (first, second) = (engine.createWindow(host: StubWindowHost()), engine.createWindow(host: StubWindowHost()))
    let one = engine.createTab(url: page, in: first)
    let two = engine.createTab(url: page, in: second)
    engine.holdClose(one)
    engine.holdClose(two)
    engine.engineQuit()
    #expect(engine.answerDialog(one, accept: true))
    #expect(engine.answerDialog(two, accept: false))
    #expect(engine.windowIDs == [first, second] && engine.tabIDs == [one, two])
    #expect(engine.snapshot(of: one)?.isClosing == false && engine.snapshot(of: two)?.isClosing == false)
  }
}
