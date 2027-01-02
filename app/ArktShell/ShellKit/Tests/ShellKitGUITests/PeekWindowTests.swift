import AppKit
@testable import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// Peek in a real shell window (#313, docs/design/peek.md): a link activation opens it over the source tab, every
/// close leaves the source as it was, Open as Tab and Add to Split View move the same engine tab into the sidebar,
/// Esc goes to the page first, and a split pane of 600 pt or more gets a Peek of its own.
@MainActor
final class PeekWindowTests: XCTestCase {
  private static let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
  private static let mail = URL(string: "https://mail.example.com/inbox")!
  private static let atlas = URL(string: "https://atlas.example/lisbon")!

  private struct World {
    var sidebar = SidebarModel.Sidebar()
    var space: UUID
    var pinned: UUID
    var today: [UUID]
  }

  @MainActor
  private final class Harness {
    let source: ModelSidebarSource
    let engine = InMemoryEngine()
    let controller: ShellWindowController
    var announcements: [String] = []

    init(_ sidebar: SidebarModel.Sidebar, width: CGFloat = 1200, reduceMotion: Bool = false,
         steppedMotion: Bool = false) {
      let source = ModelSidebarSource(sidebar: sidebar, now: { PeekWindowTests.now })
      self.source = source
      controller = ShellWindowController(engine: engine, sidebar: source)
      controller.window?.setFrame(NSRect(x: 0, y: 0, width: width, height: 800), display: false)
      layout()
      controller.onArchive = { ids in _ = source.archive(ids, reason: .manual, at: PeekWindowTests.now) }
      controller.peek.reduceMotion = { reduceMotion }
      controller.peek.animator.drivesDisplayLink = !steppedMotion   // true: the test steps motion with settle()
      controller.peek.linkSettings = { PeekLinkSettings() }
      controller.peek.announce = { [unowned self] text, _ in announcements.append(text) }
    }

    var peek: PeekController { controller.peek }
    func tab(_ node: UUID) -> TabID? { controller.engineTab(of: node) }
    func layout() { controller.window?.contentView?.layoutSubtreeIfNeeded() }

    /// Clicks a link in `node`'s page and lets the Peek open (the window answers, then opens after the call).
    @discardableResult
    func click(_ url: URL, in node: UUID, modifiers: EngineLinkModifiers = [],
               disposition: EngineDisposition = .currentTab) throws -> EngineLinkDecision {
      let tab = try XCTUnwrap(self.tab(node))
      let before = peek.session?.tab
      let decision = engine.simulateLinkActivation(in: tab, url: url, modifiers: modifiers, disposition: disposition)
      if decision == .cancel {                  // the Peek or the new tab opens after the call returns
        waitUntil("the window acts on the link") { peek.session?.tab != before || peek.session == nil && before != nil }
      }
      return decision
    }

    func settle() { peek.animator.settleNow() }
  }

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  private static func makeWorld() throws -> World {
    var sidebar = SidebarModel.Sidebar()
    let space = sidebar.addSpace(title: "Work")
    let pinned = try sidebar.addTab(url: mail, title: "Mail", in: .pinned(space))
    let t0 = try sidebar.addTab(url: URL(string: "https://notes.example/t0")!, title: "T0", in: .today(space))
    let t1 = try sidebar.addTab(url: URL(string: "https://notes.example/t1")!, title: "T1", in: .today(space))
    return World(sidebar: sidebar, space: space, pinned: pinned, today: [t0, t1])
  }

  private func openPeek(_ harness: Harness, _ world: World) throws -> PeekSession {
    harness.controller.activate(node: world.pinned)
    XCTAssertEqual(try harness.click(Self.atlas, in: world.pinned), .cancel)
    return try XCTUnwrap(harness.peek.session)
  }

  // MARK: Opening

  /// BH-144: a link to another site in a pinned tab opens a Peek; the source tab does not navigate and no sidebar
  /// row is added for the Peek's tab (BH-152).
  func testACrossSiteLinkInAPinnedTabOpensAPeekWithoutARow() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let rows = harness.source.children(of: .today(world.space))
    let session = try openPeek(harness, world)
    let sourceTab = try XCTUnwrap(harness.tab(world.pinned))

    XCTAssertEqual(session.source, sourceTab)
    XCTAssertEqual(harness.engine.snapshot(of: sourceTab)?.url, Self.mail, "the source stays where it was")
    XCTAssertEqual(harness.engine.snapshot(of: session.tab)?.url, Self.atlas)
    XCTAssertNil(harness.controller.nodeByTab[session.tab], "no row for the Peek")
    XCTAssertEqual(harness.source.children(of: .today(world.space)), rows)
    let overlay = try XCTUnwrap(harness.peek.overlay)
    XCTAssertTrue(overlay.card.page === harness.engine.contentView(for: session.tab))
    XCTAssertEqual(harness.controller.currentTab, sourceTab, "the source stays the current tab")
    XCTAssertEqual(harness.controller.urlBar.url, Self.atlas, "the URL bar shows the Peek (KB-013, KB-014)")
    harness.settle()
    XCTAssertEqual(harness.peek.session?.phase, .open)
    XCTAssertTrue(harness.announcements.contains { $0.hasPrefix("Peek opened") })
    harness.controller.close()
  }

  /// View > Developer's site commands (#630) act on the page in front, as Reload does.
  func testTheDeveloperCommandsActOnThePeeksPage() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let commands = InMemoryDeveloperCommands(engine: harness.engine)
    harness.engine.developerCommands = commands
    let session = try openPeek(harness, world)
    harness.settle()
    harness.controller.openNetworkInspector(nil)
    XCTAssertEqual(commands.calls, [.networkInspector(session.tab)])
    harness.controller.close()
  }

  /// Layout per the design: insets 56 / 34 / 26 in the content card, controls outside on the right, the source
  /// card receded to 0.985.
  func testThePeekCardSitsAtTheDesignInsetsAndTheSourceRecedes() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    _ = try openPeek(harness, world)
    harness.settle()
    let overlay = try XCTUnwrap(harness.peek.overlay)
    let content = harness.controller.rootView.card.frame
    XCTAssertEqual(overlay.card.frame, CGRect(x: content.minX + 56, y: content.minY + 34, width: content.width - 112,
                                              height: content.height - 60))
    XCTAssertEqual(overlay.controlsView.frame.minX, overlay.card.frame.maxX + 12)
    let close = overlay.convert(overlay.closeButton.frame, from: overlay.controlsView)
    let split = overlay.convert(overlay.splitButton.frame, from: overlay.controlsView)
    XCTAssertEqual(close.minY, overlay.card.frame.minY, "Close is the top control, top-aligned with the card")
    XCTAssertGreaterThan(split.minY, close.minY, "Close, Open as Tab, Add to Split View, top to bottom")
    let transform = try XCTUnwrap(harness.controller.rootView.card.layer?.transform)
    XCTAssertEqual(transform.m11, 0.985, accuracy: 1e-6)
    XCTAssertEqual(overlay.closeButton.accessibilityLabel(), "Close Peek")
    XCTAssertEqual(overlay.card.accessibilitySubrole(), .dialog)
    harness.controller.close()
  }

  func testASameSiteLinkAndATodayLinkNavigate() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    harness.controller.activate(node: world.pinned)
    let same = URL(string: "https://docs.example.com/page")!
    XCTAssertEqual(try harness.click(same, in: world.pinned), .navigate)
    XCTAssertNil(harness.peek.session)
    harness.controller.activate(node: world.today[0])
    XCTAssertEqual(try harness.click(Self.atlas, in: world.today[0]), .navigate)
    XCTAssertNil(harness.peek.session)
    harness.controller.close()
  }

  /// BH-145: Shift-click opens a Peek from a Today tab too.
  func testAShiftClickInATodayTabOpensAPeek() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    harness.controller.activate(node: world.today[0])
    XCTAssertEqual(try harness.click(Self.atlas, in: world.today[0], modifiers: .shift, disposition: .newWindow),
                   .cancel)
    XCTAssertNotNil(harness.peek.session)
    harness.controller.close()
  }

  /// A second request for the same source while the Peek opens replaces the URL; the open is not restarted.
  func testASecondLinkWhileOpeningReplacesTheURLInTheSamePeek() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let session = try openPeek(harness, world)
    let other = URL(string: "https://maps.example/route")!
    harness.peek.open(other, from: session.source)
    XCTAssertEqual(harness.peek.session?.tab, session.tab)
    XCTAssertEqual(harness.engine.snapshot(of: session.tab)?.url, other)
    harness.controller.close()
  }

  // MARK: Closing (BH-149)

  func testTheCloseControlClosesThePeekAndKeepsTheSource() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let session = try openPeek(harness, world)
    harness.settle()
    let overlay = try XCTUnwrap(harness.peek.overlay)
    overlay.closeButton.performClick(nil)
    XCTAssertEqual(harness.peek.session?.phase, .closing)
    harness.settle()
    XCTAssertNil(harness.peek.session)
    XCTAssertNil(overlay.superview, "the overlay is gone")
    XCTAssertNil(harness.engine.snapshot(of: session.tab), "the Peek's tab closed")
    XCTAssertEqual(harness.engine.snapshot(of: session.source)?.url, Self.mail)
    XCTAssertTrue(CATransform3DIsIdentity(try XCTUnwrap(harness.controller.rootView.card.layer?.transform)))
    XCTAssertEqual(harness.controller.urlBar.url, Self.mail)
    waitUntil("the Peek closed toast") { harness.controller.toasts.current != nil }
    XCTAssertEqual(harness.controller.toasts.current?.spokenText, "Peek closed. Press Command-Z to reopen.")
    harness.controller.close()
  }

  func testAClickOnTheScrimClosesThePeek() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    _ = try openPeek(harness, world)
    harness.settle()
    let overlay = try XCTUnwrap(harness.peek.overlay)
    let corner = CGPoint(x: overlay.scrim.frame.minX + 5, y: overlay.scrim.frame.minY + 5)
    XCTAssertTrue(overlay.hitTest(corner) === overlay.scrim, "the scrim takes clicks outside the card")
    overlay.scrim.onClick?()
    harness.settle()
    XCTAssertNil(harness.peek.session)
    harness.controller.close()
  }

  /// KB-078: Cmd-W closes the Peek, not the source tab.
  func testCommandWClosesThePeekOnly() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let session = try openPeek(harness, world)
    harness.settle()
    harness.controller.closeTab(nil)
    harness.settle()
    XCTAssertNil(harness.peek.session)
    XCTAssertNotNil(harness.engine.snapshot(of: session.source), "the pinned page stays open")
    harness.controller.close()
  }

  /// Esc goes to the page first (decided 2026-10-25): only an Esc the page passed on reaches the Peek, which closes.
  func testAnEscThePageDidNotUseClosesThePeek() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let session = try openPeek(harness, world)
    harness.settle()
    XCTAssertTrue(harness.engine.simulateUnhandledKeyDown(try Self.key(53), in: session.tab))
    harness.settle()
    XCTAssertNil(harness.peek.session)
    harness.controller.close()
  }

  func testOtherUnhandledKeysAndEscFromAnotherTabLeaveThePeek() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let session = try openPeek(harness, world)
    harness.settle()
    XCTAssertFalse(harness.engine.simulateUnhandledKeyDown(try Self.key(36), in: session.tab), "Return")
    XCTAssertFalse(harness.engine.simulateUnhandledKeyDown(try Self.key(53), in: session.source))
    XCTAssertEqual(harness.peek.session?.phase, .open)
    harness.controller.close()
  }

  /// KB-055 (#614): Esc stops a loading page only when no Peek is on screen. The Peek takes the first Esc; one that
  /// comes while the card is still closing (the Peek declines it) stops nothing either, though its page is loading.
  func testAPeekKeepsEscBeforeStopEvenWhileClosing() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar, steppedMotion: true)
    let session = try openPeek(harness, world)
    XCTAssertEqual(harness.engine.snapshot(of: session.tab)?.isLoading, true, "fixture: the Peek page is loading")
    XCTAssertEqual(harness.controller.engineWindow.flatMap { harness.engine.latestActiveTab(in: $0) }, session.tab,
                   "fixture: the Peek page is the window's active tab, the one Stop acts on")
    XCTAssertTrue(harness.engine.simulateUnhandledKeyDown(try Self.key(53), in: session.tab))
    XCTAssertEqual(harness.peek.session?.phase, .closing)
    XCTAssertFalse(harness.engine.simulateUnhandledKeyDown(try Self.key(53), in: session.tab), "Esc while closing")
    XCTAssertFalse(harness.engine.simulateUnhandledKeyDown(try Self.key(53), in: session.source), "Esc from the source")
    XCTAssertFalse(harness.engine.executedCommands.contains { $0.command == .stop })
    harness.settle()
    XCTAssertNil(harness.peek.session)
    harness.controller.close()
  }

  /// Every transition is interruptible: an Esc during the open closes from where the card is.
  func testAnEscDuringTheOpenRetargetsTheClose() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let session = try openPeek(harness, world)
    XCTAssertEqual(harness.peek.session?.phase, .opening)
    XCTAssertTrue(harness.peek.handleEscape(in: session.tab))
    XCTAssertEqual(harness.peek.session?.phase, .closing)
    harness.settle()
    XCTAssertNil(harness.peek.session)
    harness.controller.close()
  }

  func testTheAccessibilityCancelActionClosesThePeek() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    _ = try openPeek(harness, world)
    harness.settle()
    XCTAssertTrue(try XCTUnwrap(harness.peek.overlay).card.accessibilityPerformCancel())
    harness.settle()
    XCTAssertNil(harness.peek.session)
    harness.controller.close()
  }

  /// Closing the source tab takes its Peek with it.
  func testClosingTheSourceTabClosesThePeek() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let session = try openPeek(harness, world)
    harness.engine.engineCloseTab(session.source, reason: .page)
    XCTAssertNil(harness.peek.session)
    XCTAssertNil(harness.engine.snapshot(of: session.tab))
    harness.controller.close()
  }

  // MARK: Across tab and Space switches (#348)

  /// Switching to another tab hides the Peek with its live page: no overlay, no recede, no row, nothing on the
  /// reopen stack, and the URL bar shows the new tab.
  func testShowingAnotherTabHidesThePeekAndKeepsItsPage() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let rows = harness.source.children(of: .today(world.space))
    let session = try openPeek(harness, world)
    harness.settle()
    harness.controller.activate(node: world.today[0])

    XCTAssertNil(harness.peek.session)
    XCTAssertNil(harness.peek.overlay)
    XCTAssertNotNil(harness.engine.snapshot(of: session.tab), "the Peek's page stays live")
    XCTAssertEqual(harness.peek.hiddenPeeks[session.source]?.tab, session.tab)
    XCTAssertNil(harness.controller.nodeByTab[session.tab], "still no row")
    XCTAssertEqual(harness.source.children(of: .today(world.space)), rows)
    XCTAssertTrue(harness.controller.reopenStack.isEmpty, "a hidden Peek is not a closed one")
    XCTAssertTrue(CATransform3DIsIdentity(try XCTUnwrap(harness.controller.rootView.card.layer?.transform)))
    XCTAssertEqual(harness.controller.currentTab, harness.tab(world.today[0]))
    XCTAssertNotEqual(harness.controller.urlBar.url, Self.atlas)
    harness.controller.close()
  }

  /// Coming back to the source brings the same Peek back, its page untouched, with the open motion.
  func testReturningToTheSourceRestoresTheSamePeekWithTheOpenMotion() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar, steppedMotion: true)
    let session = try openPeek(harness, world)
    harness.settle()
    harness.controller.activate(node: world.today[0])
    harness.controller.activate(node: world.pinned)

    let restored = try XCTUnwrap(harness.peek.session)
    XCTAssertEqual(restored.tab, session.tab, "the same tab, never closed or reloaded")
    XCTAssertEqual(restored.source, session.source)
    XCTAssertEqual(restored.phase, .opening)
    XCTAssertTrue(harness.peek.hiddenPeeks.isEmpty)
    let overlay = try XCTUnwrap(harness.peek.overlay)
    XCTAssertTrue(overlay.card.page === harness.engine.contentView(for: session.tab))
    XCTAssertEqual(overlay.scene[.cardScale], 0.90, accuracy: 0.01, "the open starts small")
    XCTAssertLessThan(overlay.scene[.cardOpacity], 0.1)
    XCTAssertEqual(harness.controller.urlBar.url, Self.atlas)
    harness.settle()
    XCTAssertEqual(harness.peek.session?.phase, .open)
    let transform = try XCTUnwrap(harness.controller.rootView.card.layer?.transform)
    XCTAssertEqual(transform.m11, 0.985, accuracy: 1e-6, "the source recedes again")

    harness.peek.close(.control)                       // a close by the user still goes on the stack (#346)
    harness.settle()
    XCTAssertNil(harness.peek.session)
    XCTAssertEqual(harness.controller.reopenStack.items.count, 1)
    harness.controller.close()
  }

  /// Reduce Motion: the restored Peek fades in at its frame.
  func testReduceMotionRestoresThePeekWithAFade() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar, reduceMotion: true, steppedMotion: true)
    _ = try openPeek(harness, world)
    harness.settle()
    harness.controller.activate(node: world.today[0])
    harness.controller.activate(node: world.pinned)

    let overlay = try XCTUnwrap(harness.peek.overlay)
    XCTAssertEqual(overlay.scene[.cardScale], 1)
    XCTAssertEqual(overlay.scene[.cardX], 0)
    XCTAssertEqual(overlay.scene[.cardY], 0)
    XCTAssertLessThan(overlay.scene[.cardOpacity], 0.1, "the restore starts transparent")
    harness.settle()
    XCTAssertEqual(overlay.scene[.cardOpacity], 1)
    XCTAssertTrue(CATransform3DIsIdentity(try XCTUnwrap(harness.controller.rootView.card.layer?.transform)))
    harness.controller.close()
  }

  /// A Space switch hides the Peek as a tab switch does; coming back to the Space shows its source and the Peek.
  func testSwitchingSpaceHidesThePeekAndComingBackRestoresIt() throws {
    var world = try Self.makeWorld()
    let home = world.sidebar.addSpace(title: "Home")
    let other = try world.sidebar.addTab(url: URL(string: "https://notes.example/home")!, title: "Home",
                                         in: .today(home))
    let empty = world.sidebar.addSpace(title: "Empty")
    let harness = Harness(world.sidebar)
    let session = try openPeek(harness, world)
    harness.settle()

    harness.controller.activate(node: other)                   // a tab of another Space
    XCTAssertEqual(harness.controller.currentSpace, home)
    XCTAssertNil(harness.peek.session)
    XCTAssertNotNil(harness.engine.snapshot(of: session.tab))
    harness.controller.activate(node: world.pinned)
    XCTAssertEqual(harness.peek.session?.tab, session.tab)
    harness.settle()

    harness.controller.sidebarController.showSpace(empty)      // a Space with no tab to show
    XCTAssertNil(harness.controller.currentTab)
    XCTAssertNil(harness.peek.session)
    XCTAssertNotNil(harness.peek.hiddenPeeks[session.source])
    harness.controller.activate(node: world.pinned)
    XCTAssertEqual(harness.peek.session?.tab, session.tab)
    harness.controller.close()
  }

  /// #117: the engine brings a hidden Peek's tab forward (an extension's `chrome.tabs.update`): its source shows, the
  /// Peek over it.
  func testAHiddenPeekTheEngineActivatesComesBackOverItsSource() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let session = try openPeek(harness, world)
    harness.settle()
    harness.controller.activate(node: world.today[0])
    XCTAssertEqual(harness.peek.hiddenPeeks[session.source]?.tab, session.tab)

    harness.engine.engineActivate(session.tab)
    harness.settle()
    XCTAssertEqual(harness.controller.currentTab, session.source)
    XCTAssertEqual(harness.peek.session?.tab, session.tab)
    XCTAssertTrue(harness.peek.hiddenPeeks.isEmpty)
    XCTAssertEqual(harness.engine.activeTab(in: try XCTUnwrap(harness.controller.engineWindow)), session.tab)
    harness.controller.close()
  }

  /// Both rows in a split, each with a Peek: one is open, the other waits hidden.
  private func splitWithTwoPeeks(_ world: World) throws -> (Harness, open: PeekSession, source: TabID, hidden: TabID) {
    let harness = Harness(world.sidebar, width: 1720, steppedMotion: true)
    for node in world.today {
      harness.controller.activate(node: node)
      harness.peek.open(Self.atlas, from: try XCTUnwrap(harness.tab(node)))
      harness.settle()
    }
    harness.controller.openInSplitView(world.today)
    harness.layout()
    harness.settle()
    let open = try XCTUnwrap(harness.peek.session)
    let hidden = try XCTUnwrap(harness.peek.hiddenPeeks.first)
    XCTAssertEqual(harness.peek.hiddenPeeks.count, 1)
    return (harness, open, hidden.key, hidden.value.tab)
  }

  /// The same in a split where the other pane has its Peek open: that one hides, and only that one.
  func testAHiddenPeekTheEngineActivatesTakesTheOtherPanesPlace() throws {
    let (harness, open, source, hidden) = try splitWithTwoPeeks(try Self.makeWorld())
    harness.engine.engineActivate(hidden)
    harness.settle()
    XCTAssertEqual(harness.peek.session?.tab, hidden)
    XCTAssertEqual(harness.controller.currentTab, source)
    XCTAssertEqual(harness.peek.hiddenPeeks.mapValues(\.tab), [open.source: open.tab])
    XCTAssertEqual(harness.engine.activeTab(in: try XCTUnwrap(harness.controller.engineWindow)), hidden)
    harness.controller.close()
  }

  /// The other pane's Peek was closing: its close ends at once, onto the reopen stack, and it does not come back.
  func testAHiddenPeekTheEngineActivatesEndsTheOtherPanesClose() throws {
    let (harness, open, source, hidden) = try splitWithTwoPeeks(try Self.makeWorld())
    let openSource = harness.controller.nodeByTab[open.source]
    harness.peek.close(.control)
    XCTAssertEqual(harness.peek.session?.phase, .closing)

    harness.engine.engineActivate(hidden)
    XCTAssertNil(harness.engine.snapshot(of: open.tab), "closed before its motion ended")
    guard case .peek(let closed)? = harness.controller.reopenStack.items.last else {
      return XCTFail("the closed Peek is on the reopen stack")
    }
    XCTAssertEqual(closed.sourceNode, openSource)
    harness.settle()
    XCTAssertEqual(harness.peek.session?.tab, hidden)
    XCTAssertEqual(harness.controller.currentTab, source)
    XCTAssertTrue(harness.peek.hiddenPeeks.isEmpty)
    harness.controller.close()
  }

  /// The other pane's Peek was on its way into a tab: it gets there, and the hidden one stays hidden.
  func testAHiddenPeekTheEngineActivatesLetsAnExpandFinish() throws {
    let (harness, open, source, hidden) = try splitWithTwoPeeks(try Self.makeWorld())
    harness.peek.openAsTab()
    XCTAssertEqual(harness.peek.session?.phase, .expanding)

    harness.engine.engineActivate(hidden)
    XCTAssertEqual(harness.peek.session?.tab, open.tab)
    XCTAssertEqual(harness.peek.session?.phase, .expanding)
    harness.settle()
    XCTAssertNil(harness.peek.session)
    XCTAssertEqual(harness.controller.currentTab, open.tab, "the Peek became the tab in front")
    XCTAssertNotNil(harness.controller.nodeByTab[open.tab])
    XCTAssertEqual(harness.peek.hiddenPeeks.mapValues(\.tab), [source: hidden])
    harness.controller.close()
  }

  /// After a close the engine may pick a hidden Peek's page as the next one: the shell's own page stays in front.
  func testAHiddenPeekTheEnginePicksAfterACloseStaysHidden() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let controller = harness.controller
    controller.scheduleReactivationLapse = { _, _ in }
    let session = try openPeek(harness, world)
    harness.settle()
    controller.activate(node: world.today[0])
    controller.expectEngineReactivation()

    harness.engine.engineActivate(session.tab)
    XCTAssertEqual(controller.currentNode, world.today[0])
    XCTAssertNil(harness.peek.session)
    XCTAssertEqual(harness.peek.hiddenPeeks[session.source]?.tab, session.tab)
    XCTAssertEqual(harness.engine.activeTab(in: try XCTUnwrap(controller.engineWindow)), controller.currentTab)
    controller.close()
  }

  /// The same in a private window, whose pages have no rows.
  func testAHiddenPrivatePeekTheEngineActivatesComesBackOverItsPage() throws {
    let harness = Harness(try Self.makeWorld().sidebar)
    let controller = harness.controller
    controller.makeIncognito()
    controller.openPrivately(Self.mail, inNewPage: true)
    let source = try XCTUnwrap(controller.currentTab)
    harness.peek.open(Self.atlas, from: source)
    harness.settle()
    let peek = try XCTUnwrap(harness.peek.session).tab
    controller.openPrivately(Self.mail, inNewPage: true)
    XCTAssertEqual(harness.peek.hiddenPeeks[source]?.tab, peek)

    harness.engine.engineActivate(peek)
    harness.settle()
    XCTAssertEqual(controller.currentTab, source)
    XCTAssertEqual(harness.peek.session?.tab, peek)
    XCTAssertEqual(harness.engine.activeTab(in: try XCTUnwrap(controller.engineWindow)), peek)
    controller.close()
  }

  /// One hidden Peek per source tab; each comes back over its own source only.
  func testEachSourceKeepsItsOwnHiddenPeek() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let first = try openPeek(harness, world)
    harness.settle()
    harness.controller.activate(node: world.today[0])
    XCTAssertEqual(try harness.click(Self.atlas, in: world.today[0], modifiers: .shift, disposition: .newWindow),
                   .cancel)
    let second = try XCTUnwrap(harness.peek.session)
    XCTAssertNotEqual(second.tab, first.tab)
    harness.settle()

    harness.controller.activate(node: world.today[1])
    XCTAssertEqual(Set(harness.peek.hiddenPeeks.keys), [first.source, second.source])
    harness.controller.activate(node: world.pinned)
    XCTAssertEqual(harness.peek.session?.tab, first.tab)
    XCTAssertEqual(Array(harness.peek.hiddenPeeks.keys), [second.source])
    harness.controller.activate(node: world.today[0])
    XCTAssertEqual(harness.peek.session?.tab, second.tab)
    XCTAssertEqual(Array(harness.peek.hiddenPeeks.keys), [first.source])
    harness.controller.close()
  }

  /// The source closing while its Peek is hidden closes the Peek too.
  func testClosingTheSourceOfAHiddenPeekClosesThePeek() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let session = try openPeek(harness, world)
    harness.settle()
    harness.controller.activate(node: world.today[0])
    harness.engine.engineCloseTab(session.source, reason: .page)
    XCTAssertTrue(harness.peek.hiddenPeeks.isEmpty)
    XCTAssertNil(harness.engine.snapshot(of: session.tab))
    XCTAssertNil(harness.peek.session)
    harness.controller.close()
  }

  /// A hidden Peek whose page closes itself is gone, with nothing to bring back.
  func testAHiddenPeekWhosePageClosesItselfIsDropped() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let session = try openPeek(harness, world)
    harness.settle()
    harness.controller.activate(node: world.today[0])
    harness.engine.engineCloseTab(session.tab, reason: .page)
    XCTAssertTrue(harness.peek.hiddenPeeks.isEmpty)
    harness.controller.activate(node: world.pinned)
    XCTAssertNil(harness.peek.session)
    XCTAssertTrue(harness.controller.reopenStack.isEmpty)
    harness.controller.close()
  }

  /// Tab Handoff (#300): the source's page moving to another window closes its hidden Peek, parked on this window's
  /// reopen stack.
  func testHandingOffTheSourceClosesItsHiddenPeek() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let session = try openPeek(harness, world)
    harness.settle()
    harness.controller.activate(node: world.today[0])
    XCTAssertEqual(harness.controller.releaseLiveTab(of: world.pinned), .released(session.source))
    XCTAssertTrue(harness.peek.hiddenPeeks.isEmpty)
    XCTAssertNil(harness.engine.snapshot(of: session.tab))
    guard case .peek(let closed)? = harness.controller.reopenStack.items.last else {
      return XCTFail("the Peek is on the reopen stack")
    }
    XCTAssertEqual(closed.sourceNode, world.pinned)
    XCTAssertEqual(closed.url, Self.atlas)
    harness.controller.close()
  }

  /// Tab Handoff of the source while its Peek is shown closes the Peek the same way.
  func testHandingOffTheSourceOfAShownPeekClosesIt() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let session = try openPeek(harness, world)
    harness.settle()
    XCTAssertEqual(harness.controller.releaseLiveTab(of: world.pinned), .released(session.source))
    XCTAssertNil(harness.peek.session)
    XCTAssertTrue(harness.peek.hiddenPeeks.isEmpty)
    XCTAssertNil(harness.engine.snapshot(of: session.tab))
    XCTAssertEqual(harness.controller.reopenStack.items.count, 1)
    harness.controller.close()
  }

  /// Deleting the Space that holds a hidden Peek's source closes the Peek's tab with it: nothing is left hidden.
  func testDeletingTheSpaceOfAHiddenPeeksSourceClosesThePeek() throws {
    var world = try Self.makeWorld()
    let home = world.sidebar.addSpace(title: "Home")
    let other = try world.sidebar.addTab(url: URL(string: "https://notes.example/home")!, title: "Home",
                                         in: .today(home))
    let harness = Harness(world.sidebar)
    let session = try openPeek(harness, world)
    harness.settle()
    harness.controller.activate(node: other)
    XCTAssertNotNil(harness.peek.hiddenPeeks[session.source])

    _ = harness.source.removeSpace(world.space, at: Self.now)
    XCTAssertTrue(harness.peek.hiddenPeeks.isEmpty)
    XCTAssertNil(harness.engine.snapshot(of: session.tab), "no live page outlives its source")
    XCTAssertNil(harness.peek.session)
    harness.controller.close()
  }

  /// The engine window closing (the window's close, or quit) takes a hidden Peek's tab with it.
  func testClosingTheWindowClosesAHiddenPeeksTab() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let session = try openPeek(harness, world)
    harness.settle()
    harness.controller.activate(node: world.today[0])
    XCTAssertNotNil(harness.peek.hiddenPeeks[session.source])

    harness.engine.closeWindow(try XCTUnwrap(harness.controller.engineWindow))
    XCTAssertTrue(harness.peek.hiddenPeeks.isEmpty)
    XCTAssertNil(harness.engine.snapshot(of: session.tab))
    harness.controller.close()
  }

  // MARK: Drag (GS-022)

  func testADragPastTheThresholdDismissesAndAShortOneSnapsBack() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    _ = try openPeek(harness, world)
    harness.settle()
    let handle = try XCTUnwrap(harness.peek.overlay).dragHandle
    handle.onBegan?()
    handle.onChanged?(60)
    XCTAssertEqual(try XCTUnwrap(harness.peek.overlay).scene[.cardY], 60)
    handle.onEnded?(60, 100)
    XCTAssertEqual(harness.peek.session?.phase, .open)
    harness.settle()
    XCTAssertEqual(try XCTUnwrap(harness.peek.overlay).scene, .rest)

    handle.onBegan?()
    handle.onChanged?(40)
    handle.onEnded?(40, 1200)
    XCTAssertEqual(harness.peek.session?.phase, .closing, "a fast flick dismisses")
    harness.settle()
    XCTAssertNil(harness.peek.session)
    harness.controller.close()
  }

  // MARK: Open as Tab (BH-148, KB-076)

  func testOpenAsTabMakesTheSameEngineTabATodayRowAtTheTopSelected() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let session = try openPeek(harness, world)
    harness.settle()
    let tabs = harness.engine.tabIDs
    let page = harness.engine.contentView(for: session.tab)

    harness.peek.openAsTab()
    XCTAssertEqual(harness.peek.session?.phase, .expanding)
    harness.settle()

    XCTAssertNil(harness.peek.session)
    XCTAssertEqual(harness.engine.tabIDs, tabs, "no tab was created or closed")
    let top = try XCTUnwrap(harness.source.children(of: .today(world.space)).first)
    XCTAssertEqual(harness.tab(top), session.tab)
    XCTAssertEqual(harness.controller.currentTab, session.tab, "the new row is selected")
    XCTAssertTrue(harness.controller.rootView.card.contentView === page, "the same page view, in the content card")
    XCTAssertEqual(harness.source.children(of: .pinned(world.space)), [world.pinned], "the source stays pinned")
    harness.controller.close()
  }

  func testCommandOOpensThePeekAsATab() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    _ = try openPeek(harness, world)
    harness.settle()
    let overlay = try XCTUnwrap(harness.peek.overlay)
    let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                               windowNumber: harness.controller.window?.windowNumber ?? 0,
                                               context: nil, characters: "o", charactersIgnoringModifiers: "o",
                                               isARepeat: false, keyCode: 31))
    XCTAssertTrue(overlay.performKeyEquivalent(with: event))
    XCTAssertEqual(harness.peek.session?.phase, .expanding)
    harness.controller.close()
  }

  // MARK: Add to Split View (BH-117, BH-148)

  func testAddToSplitViewPutsThePeekRightOfTheSourceWithFocus() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let session = try openPeek(harness, world)
    harness.settle()

    try XCTUnwrap(harness.peek.overlay).splitButton.performClick(nil)
    harness.settle()

    XCTAssertNil(harness.peek.session)
    guard case .split(let split)? = harness.source.parent(of: world.pinned) else {
      return XCTFail("the source is a pane now")
    }
    let panes = harness.source.children(of: .split(split))
    XCTAssertEqual(panes.count, 2)
    XCTAssertEqual(panes.first, world.pinned)
    XCTAssertEqual(harness.tab(panes[1]), session.tab, "the Peek's own tab is the right pane")
    XCTAssertEqual(harness.controller.currentTab, session.tab)
    XCTAssertFalse(harness.controller.rootView.split.isHidden)
    harness.controller.close()
  }

  /// Where `card` is drawn, in the root view: its mask, moved by its layer's translation. The frame without a mask.
  private func drawn(_ card: NSView, in root: NSView) throws -> CGRect {
    let layer = try XCTUnwrap(card.layer)
    guard let mask = layer.mask else { return root.convert(card.bounds, from: card) }
    let parent = try XCTUnwrap(card.superview)
    return root.convert(card.convert(mask.frame, to: parent).offsetBy(dx: layer.transform.m41, dy: layer.transform.m42),
                        from: parent)
  }

  /// One frame of the motion, by hand: `expand` of the way, everything else as at the end.
  private func showSlide(_ harness: Harness, _ expand: Double) {
    harness.peek.animator.onFrame?(PeekScene([.expand: expand, .recede: 1, .scrim: 0, .controls: 0, .grabber: 0]))
  }

  /// #563: the source goes into the left pane while the Peek goes into the right one. Only layers move; both pages keep
  /// their size until the split shows.
  func testTheSourceSlidesIntoItsPaneTogetherWithThePeek() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar, steppedMotion: true)
    let session = try openPeek(harness, world)
    harness.settle()
    let root = harness.controller.rootView
    let card = root.card.frame
    let pages = try [session.source, session.tab].map { try XCTUnwrap(harness.engine.contentView(for: $0)) }
    let sizes = pages.map(\.frame.size)
    harness.peek.addToSplitView()
    XCTAssertEqual(try drawn(root.card, in: root).width, card.width, accuracy: 0.5, "starts where it is")

    showSlide(harness, 0.5)
    let half = try drawn(root.card, in: root)
    XCTAssertEqual(half.minX, card.minX, accuracy: 0.5)
    XCTAssertGreaterThan(half.width, card.width / 2)
    XCTAssertLessThan(half.width, card.width)
    harness.controller.rootView.needsLayout = true
    harness.layout()
    XCTAssertEqual(try drawn(root.card, in: root), half, "a layout pass on the way changes nothing")

    showSlide(harness, 1)
    let left = try drawn(root.card, in: root)
    let right = try XCTUnwrap(harness.peek.overlay).card.frame
    XCTAssertEqual(right.minX - left.maxX, root.split.gap, accuracy: 1)
    XCTAssertEqual(pages.map(\.frame.size), sizes, "no page was resized on the way")

    harness.settle()
    harness.layout()
    let panes = root.split.paneCards.map { root.convert($0.frame, from: root.split) }
    XCTAssertEqual(panes[0].width, left.width, accuracy: 1, "the split shows where the cards arrived")
    XCTAssertEqual(panes[1].minX, right.minX, accuracy: 1)
    XCTAssertNil(root.card.layer?.mask)
    XCTAssertTrue(CATransform3DIsIdentity(try XCTUnwrap(root.card.layer?.transform)))
    harness.controller.close()
  }

  /// In a split every pane makes room: the ones before the new pane and the ones after it.
  func testEveryPaneOfASplitMakesRoom() throws {
    let (world, nodes) = try splitWorld()
    let harness = Harness(world.sidebar, width: 1720, steppedMotion: true)
    harness.controller.activate(node: nodes[0])
    harness.layout()
    try harness.click(Self.atlas, in: nodes[0], modifiers: .shift, disposition: .newWindow)
    harness.settle()
    let root = harness.controller.rootView
    harness.peek.addToSplitView()
    showSlide(harness, 1)
    let left = try drawn(root.split.paneCards[0], in: root), right = try drawn(root.split.paneCards[1], in: root)
    let middle = try XCTUnwrap(harness.peek.overlay).card.frame
    XCTAssertEqual(middle.minX - left.maxX, root.split.gap, accuracy: 1)
    XCTAssertEqual(right.minX - middle.maxX, root.split.gap, accuracy: 1)
    root.split.needsLayout = true
    harness.layout()
    for card in root.split.paneCards {
      let shift = try XCTUnwrap(card.closeButton?.layer).transform.m41
      XCTAssertLessThan(shift, -1)
      XCTAssertEqual(shift, try drawn(card, in: root).width - card.frame.width, accuracy: 1, "at the cropped edge")
    }
    harness.settle()
    harness.layout()
    for card in root.split.paneCards { XCTAssertEqual(try XCTUnwrap(card.closeButton?.layer).transform.m41, 0) }
    XCTAssertEqual(root.split.paneCards.count, 3)
    for card in root.split.paneCards { XCTAssertNil(card.layer?.mask) }
    harness.controller.close()
  }

  /// Esc on the way turns both cards around: the Peek is open again, nothing was added, and it can be added after.
  func testEscapeOnTheWayBringsThePeekBack() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar, steppedMotion: true)
    let session = try openPeek(harness, world)
    harness.settle()
    let root = harness.controller.rootView
    let overlay = try XCTUnwrap(harness.peek.overlay)
    let rest = overlay.card.frame
    harness.peek.addToSplitView()
    showSlide(harness, 0.5)

    XCTAssertTrue(harness.peek.handleEscape(in: session.tab))
    XCTAssertEqual(harness.peek.session?.phase, .opening)
    harness.settle()

    XCTAssertEqual(harness.peek.session?.phase, .open)
    XCTAssertEqual(overlay.card.frame, rest)
    XCTAssertEqual(overlay.card.page?.frame.size, rest.size)
    XCTAssertNil(overlay.card.surface.layer?.mask)
    XCTAssertNil(root.card.layer?.mask, "the source is whole again")
    XCTAssertTrue(root.split.isHidden)
    XCTAssertEqual(try XCTUnwrap(root.card.layer?.transform).m11, 0.985, accuracy: 1e-6, "and set back under the Peek")

    harness.peek.addToSplitView()
    harness.settle()
    XCTAssertFalse(root.split.isHidden)
    harness.controller.close()
  }

  /// The same for Open as Tab: the Peek is open again and no row was added.
  func testEscapeOnTheWayIntoATabBringsThePeekBack() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar, steppedMotion: true)
    let session = try openPeek(harness, world)
    harness.settle()
    let overlay = try XCTUnwrap(harness.peek.overlay)
    let rest = overlay.card.frame
    let rows = harness.source.children(of: .today(world.space))
    harness.peek.openAsTab()

    XCTAssertTrue(harness.peek.handleEscape(in: session.tab))
    harness.settle()

    XCTAssertEqual(harness.peek.session?.phase, .open)
    XCTAssertEqual(overlay.card.frame, rest)
    XCTAssertNil(overlay.card.surface.layer?.mask)
    XCTAssertEqual(harness.source.children(of: .today(world.space)), rows)
    harness.controller.close()
  }

  /// While an expand turns back, the other command and a drag wait for the open Peek; the same command takes over.
  func testWhileAnExpandTurnsBackOnlyTheSameCommandTakesOver() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar, steppedMotion: true)
    let session = try openPeek(harness, world)
    harness.settle()
    let handle = try XCTUnwrap(harness.peek.overlay).dragHandle
    harness.peek.addToSplitView()
    XCTAssertTrue(harness.peek.handleEscape(in: session.tab))

    harness.peek.openAsTab()
    XCTAssertEqual(harness.peek.session?.phase, .opening, "the other command is ignored")
    handle.onBegan?()
    XCTAssertEqual(harness.peek.session?.phase, .opening, "and so is a drag")
    harness.peek.addToSplitView()
    XCTAssertEqual(harness.peek.session?.phase, .expanding, "the same command turns it around again")

    XCTAssertTrue(harness.peek.handleEscape(in: session.tab))
    harness.settle()
    harness.peek.openAsTab()
    XCTAssertEqual(harness.peek.session?.phase, .expanding, "at rest the other command works")
    harness.controller.close()
  }

  /// The source's page closes on the way: no mask and no transform stay on the card.
  func testTheSourceClosingOnTheWayLeavesAWholeCard() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar, steppedMotion: true)
    let session = try openPeek(harness, world)
    harness.settle()
    harness.peek.addToSplitView()
    showSlide(harness, 0.5)
    harness.engine.closeTab(session.source)
    XCTAssertNil(harness.peek.session)
    let card = harness.controller.rootView.card
    XCTAssertNil(card.layer?.mask)
    XCTAssertTrue(CATransform3DIsIdentity(try XCTUnwrap(card.layer?.transform)))
    harness.controller.close()
  }

  /// Reduce Motion: nothing slides; the Peek fades out, and the split fades in with both pages.
  func testWithReduceMotionNothingSlidesIntoTheSplit() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar, reduceMotion: true, steppedMotion: true)
    _ = try openPeek(harness, world)
    harness.settle()
    let root = harness.controller.rootView
    harness.peek.addToSplitView()
    showSlide(harness, 0.5)
    XCTAssertNil(root.card.layer?.mask)
    harness.settle()
    XCTAssertFalse(root.split.isHidden)
    XCTAssertNotNil(root.split.layer?.animation(forKey: "peekFadeIn"))
    harness.controller.close()
  }

  func testAFullSplitDisablesAddToSplitView() throws {
    var world = try Self.makeWorld()
    let split = try world.sidebar.addSplit(orientation: .horizontal, widthFactors: [0.25, 0.25, 0.25, 0.25],
                                           in: .today(world.space))
    let panes = try (0..<4).map {
      try world.sidebar.addTab(url: URL(string: "https://notes.example/p\($0)")!, title: "P\($0)", in: .split(split))
    }
    let harness = Harness(world.sidebar, width: 2200)
    harness.controller.activate(node: panes[0])
    harness.layout()
    try harness.click(Self.atlas, in: panes[0], modifiers: .shift, disposition: .newWindow)
    let overlay = try XCTUnwrap(harness.peek.overlay)
    XCTAssertTrue(harness.peek.isSplitFull)
    XCTAssertFalse(overlay.splitButton.isEnabled)
    XCTAssertEqual(overlay.splitButton.toolTip, "Split View is full")
    XCTAssertEqual(overlay.splitButton.cell?.accessibilityHelp(), "Split View is full", "what VoiceOver gets (#1114)")
    harness.controller.close()
  }

  // MARK: Split View panes (decided 2026-10-25)

  private func splitWorld() throws -> (World, panes: [UUID]) {
    var world = try Self.makeWorld()
    let split = try world.sidebar.addSplit(orientation: .horizontal, widthFactors: [0.5, 0.5], in: .today(world.space))
    let panes = try (0..<2).map {
      try world.sidebar.addTab(url: URL(string: "https://notes.example/s\($0)")!, title: "S\($0)", in: .split(split))
    }
    return (world, panes)
  }

  func testAWidePaneGetsAPeekOverThatPaneOnlyAndAClickOnTheOtherPaneClosesIt() throws {
    let (world, panes) = try splitWorld()
    let harness = Harness(world.sidebar, width: 1720)
    harness.controller.activate(node: panes[0])
    harness.layout()
    try harness.click(Self.atlas, in: panes[0], modifiers: .shift, disposition: .newWindow)
    harness.settle()
    let overlay = try XCTUnwrap(harness.peek.overlay)
    let root = harness.controller.rootView
    let paneFrame = root.convert(root.split.paneCards[0].frame, from: root.split)
    XCTAssertGreaterThanOrEqual(paneFrame.width, 600)
    XCTAssertEqual(overlay.scrim.frame, paneFrame, "the scrim covers the source pane only")
    XCTAssertEqual(overlay.card.frame.minX, paneFrame.minX + 24)
    XCTAssertEqual(overlay.card.frame.maxX, paneFrame.maxX - 52)
    let other = root.convert(root.split.paneCards[1].frame, from: root.split)
    XCTAssertNil(overlay.hitTest(CGPoint(x: other.midX, y: other.midY)), "the other pane stays live")
    XCTAssertTrue(CATransform3DIsIdentity(try XCTUnwrap(root.split.paneCards[1].layer?.transform)))

    let window = try XCTUnwrap(harness.controller.window)
    let click = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown,
                                                 location: root.convert(CGPoint(x: other.midX, y: other.midY), to: nil),
                                                 modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                 clickCount: 1, pressure: 1))
    NSApp.sendEvent(click)                    // local monitors run in NSApp.sendEvent
    XCTAssertEqual(harness.peek.session?.phase, .closing)
    harness.controller.close()
  }

  func testANarrowPaneGetsAPeekOverTheWholeContentArea() throws {
    let (world, panes) = try splitWorld()
    let harness = Harness(world.sidebar, width: 1280)
    harness.controller.activate(node: panes[0])
    harness.layout()
    try harness.click(Self.atlas, in: panes[0], modifiers: .shift, disposition: .newWindow)
    harness.settle()
    let overlay = try XCTUnwrap(harness.peek.overlay)
    let root = harness.controller.rootView
    XCTAssertLessThan(root.split.paneCards[0].frame.width, 600)
    XCTAssertEqual(overlay.scrim.frame, root.card.frame)
    XCTAssertEqual(try XCTUnwrap(root.split.layer?.transform).m11, 0.985, accuracy: 1e-6, "every pane recedes")
    harness.controller.close()
  }

  // MARK: VoiceOver and the keyboard path (#348)

  /// The source card leaves the accessibility tree while the Peek is open and comes back with it; the sidebar stays
  /// reachable (docs/design/peek.md, VoiceOver).
  func testTheSourceCardIsHiddenFromAccessibilityWhileThePeekIsOpen() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let card = harness.controller.rootView.card
    let sidebar = harness.controller.rootView.sidebarContainer
    XCTAssertFalse(card.isAccessibilityHidden())

    _ = try openPeek(harness, world)
    harness.settle()
    XCTAssertTrue(card.isAccessibilityHidden(), "the source card is hidden from VoiceOver")
    XCTAssertFalse(sidebar.isAccessibilityHidden(), "the sidebar stays reachable")

    try XCTUnwrap(harness.peek.overlay).closeButton.performClick(nil)
    harness.settle()
    XCTAssertFalse(card.isAccessibilityHidden(), "the source card is back after the close")
    harness.controller.close()
  }

  /// A Peek over a wide pane hides that pane only; the other panes of the split stay live (decided 2026-10-25).
  func testAPeekOverAWidePaneHidesThatPaneFromAccessibilityOnly() throws {
    let (world, panes) = try splitWorld()
    let harness = Harness(world.sidebar, width: 1720)
    harness.controller.activate(node: panes[0])
    harness.layout()
    try harness.click(Self.atlas, in: panes[0], modifiers: .shift, disposition: .newWindow)
    harness.settle()
    let root = harness.controller.rootView
    XCTAssertEqual(try XCTUnwrap(harness.peek.overlay).scrim.frame,
                   root.convert(root.split.paneCards[0].frame, from: root.split), "over the source pane only")
    XCTAssertTrue(root.split.paneCards[0].isAccessibilityHidden())
    XCTAssertFalse(root.split.paneCards[1].isAccessibilityHidden(), "the other pane stays reachable")
    harness.controller.close()
  }

  /// A Peek over the whole content area (a pane under 600 pt) hides the split; the sidebar stays reachable.
  func testAPeekOverTheWholeContentAreaHidesTheSplitFromAccessibility() throws {
    let (world, panes) = try splitWorld()
    let harness = Harness(world.sidebar, width: 1280)
    harness.controller.activate(node: panes[0])
    harness.layout()
    try harness.click(Self.atlas, in: panes[0], modifiers: .shift, disposition: .newWindow)
    harness.settle()
    let root = harness.controller.rootView
    XCTAssertTrue(root.split.isAccessibilityHidden())
    XCTAssertFalse(root.sidebarContainer.isAccessibilityHidden())
    harness.controller.close()
  }

  /// Opening puts the keyboard focus on the Peek's page and closing puts it back on the source page at once.
  func testFocusGoesToThePeekPageAndBackToTheSourcePageOnClose() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let session = try openPeek(harness, world)
    let window = try XCTUnwrap(harness.controller.window)
    XCTAssertTrue(window.firstResponder === harness.engine.contentView(for: session.tab), "the Peek's page")

    try XCTUnwrap(harness.peek.overlay).closeButton.performClick(nil)
    XCTAssertTrue(window.firstResponder === harness.engine.contentView(for: session.source),
                  "the source page gets the focus back at once")
    harness.settle()
    harness.controller.close()
  }

  /// Esc and Cmd-W give the source page its focus back the same way.
  func testAKeyboardCloseReturnsFocusToTheSourcePage() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let session = try openPeek(harness, world)
    harness.settle()
    let window = try XCTUnwrap(harness.controller.window)
    XCTAssertTrue(harness.peek.handleEscape(in: session.tab))
    XCTAssertTrue(window.firstResponder === harness.engine.contentView(for: session.source))
    harness.settle()
    harness.controller.close()
  }

  /// Tab and Shift-Tab move through the page, the three controls and back; the window's own loop is off while the
  /// Peek is open, so focus never leaves it (docs/design/peek.md, Keyboard).
  func testTabAndShiftTabKeepTheFocusInsideThePeek() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let window = try XCTUnwrap(harness.controller.window)
    let loopWasAutomatic = window.autorecalculatesKeyViewLoop
    let session = try openPeek(harness, world)
    harness.settle()
    let overlay = try XCTUnwrap(harness.peek.overlay)
    let page = try XCTUnwrap(harness.engine.contentView(for: session.tab))
    XCTAssertFalse(window.autorecalculatesKeyViewLoop, "the Peek owns the loop while it is open")
    XCTAssertTrue(page.nextKeyView === overlay.closeButton)
    XCTAssertTrue(overlay.closeButton.nextKeyView === overlay.expandButton)
    XCTAssertTrue(overlay.expandButton.nextKeyView === overlay.splitButton)
    XCTAssertTrue(overlay.splitButton.nextKeyView === page, "back to the page, never out of the Peek")

    XCTAssertTrue(window.makeFirstResponder(page))
    if NSApp.isFullKeyboardAccessEnabled {
      window.selectNextKeyView(nil)
      XCTAssertTrue(window.firstResponder === overlay.closeButton, "Tab reaches the controls")
      window.selectNextKeyView(nil)
      XCTAssertTrue(window.firstResponder === overlay.expandButton)
      window.selectNextKeyView(nil)
      XCTAssertTrue(window.firstResponder === overlay.splitButton)
      window.selectNextKeyView(nil)
      XCTAssertTrue(window.firstResponder === page, "Tab wraps from the last control to the page")
      window.selectPreviousKeyView(nil)
      XCTAssertTrue(window.firstResponder === overlay.splitButton, "Shift-Tab wraps back the same way")
    } else {
      // Without Full Keyboard Access (the CI runners) buttons refuse key view, as everywhere in macOS: Tab and
      // Shift-Tab skip the controls and the focus stays on the Peek's page instead of leaving the Peek.
      window.selectNextKeyView(nil)
      XCTAssertTrue(window.firstResponder === page, "Tab stays inside the Peek")
      window.selectPreviousKeyView(nil)
      XCTAssertTrue(window.firstResponder === page, "Shift-Tab stays inside the Peek")
    }

    overlay.closeButton.performClick(nil)
    harness.settle()
    XCTAssertEqual(window.autorecalculatesKeyViewLoop, loopWasAutomatic,
                   "the window's own loop is back after the close")
    harness.controller.close()
  }

  /// The controls take keyboard focus and draw the chrome's ink ring (#687), which only a keyboard focus shows; the
  /// ring follows the circle (never the system ring, never a mustard stroke).
  func testThePeekControlsUseTheInkFocusRingOnlyForKeyboardFocus() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    _ = try openPeek(harness, world)
    harness.settle()
    let overlay = try XCTUnwrap(harness.peek.overlay)
    let window = try XCTUnwrap(harness.controller.window)
    for control in overlay.controls {
      XCTAssertEqual(control.focusRingType, .none, "not the system focus ring")
      XCTAssertEqual(control.keyboardFocusRing.frame, control.bounds.insetBy(dx: -5, dy: -5), "outside the circle")
      XCTAssertEqual(control.keyboardFocusRing.cornerRadius, PeekLayout.controlSize / 2 + 5, "follows the circle")
      XCTAssertTrue(control.keyboardFocusRing.isHidden, "no ring without keyboard focus")
      XCTAssertTrue(control.acceptsFirstResponder)
    }
    XCTAssertTrue(window.makeFirstResponder(overlay.closeButton), "Tab reaches Close")
    XCTAssertTrue(window.firstResponder === overlay.closeButton)
    XCTAssertTrue(overlay.closeButton.keyboardFocusRing.isFocused, "the ring follows the keyboard")
    harness.controller.close()
  }

  /// Opening moves the VoiceOver focus to the Peek's page, closing moves it back to the source page.
  func testTheAccessibilityFocusFollowsTheOpenAndTheClose() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    var focused: [NSView] = []
    var cardHiddenAtFocus: [Bool] = []
    let card = harness.controller.rootView.card
    harness.peek.moveAccessibilityFocus = { view in
      focused.append(view)
      cardHiddenAtFocus.append(card.isAccessibilityHidden())
    }
    let session = try openPeek(harness, world)
    harness.settle()
    XCTAssertTrue(focused.last === harness.engine.contentView(for: session.tab), "the Peek's page")
    harness.peek.close(.control)
    harness.settle()
    XCTAssertTrue(focused.last === harness.engine.contentView(for: session.source), "the source page")
    XCTAssertEqual(cardHiddenAtFocus.last, false,
                   "the source card is back in the accessibility tree when VoiceOver focus moves to its page")
    harness.controller.close()
  }

  // MARK: Reduce Motion

  func testReduceMotionFadesWithoutTravelScaleOrRecede() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar, reduceMotion: true, steppedMotion: true)
    _ = try openPeek(harness, world)
    let overlay = try XCTUnwrap(harness.peek.overlay)
    XCTAssertEqual(overlay.scene[.cardScale], 1)
    XCTAssertEqual(overlay.scene[.cardX], 0)
    XCTAssertLessThan(overlay.scene[.cardOpacity], 0.1, "the open starts transparent")
    harness.settle()
    XCTAssertTrue(CATransform3DIsIdentity(try XCTUnwrap(harness.controller.rootView.card.layer?.transform)))
    XCTAssertEqual(overlay.scene[.cardOpacity], 1)
    harness.controller.close()
  }

  // MARK: Tokens on screen

  func testTheGrabberAndScrimUseThePeekTokens() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    _ = try openPeek(harness, world)
    let overlay = try XCTUnwrap(harness.peek.overlay)
    overlay.flavor = .dark
    XCTAssertEqual(overlay.grabber.layer?.backgroundColor, ShellTokens.peekGrabber.dark.cgColor)
    XCTAssertEqual(overlay.scrim.layer?.backgroundColor, ShellTokens.peekScrim.dark.cgColor)
    overlay.reducesTransparency = true
    XCTAssertEqual(overlay.closeButton.layer?.backgroundColor, ShellTokens.toolbarSurface.dark.cgColor,
                   "Reduce Transparency: opaque controls")
    harness.controller.close()
  }

  private static func key(_ code: UInt16) throws -> NSEvent {
    try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                   context: nil, characters: code == 53 ? "\u{1b}" : "\r",
                                   charactersIgnoringModifiers: code == 53 ? "\u{1b}" : "\r", isARepeat: false,
                                   keyCode: code))
  }

  // MARK: Tabs the engine opens (#345)

  /// A `target=_blank` link (or `window.open` without features) in a pinned tab to another site: the engine's new
  /// foreground tab, opened by the pinned tab, becomes the Peek; no Today row is added.
  func testAnEngineTabOpenedByAPinnedTabToAnotherSiteBecomesThePeek() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    harness.controller.activate(node: world.pinned)
    let source = try XCTUnwrap(harness.tab(world.pinned))
    let window = try XCTUnwrap(harness.controller.engineWindow)
    let rows = harness.source.children(of: .today(world.space))

    let opened = harness.engine.engineCreateTab(url: Self.atlas, in: window, opener: source, active: true)

    // Decided after the engine's batch: the tab's URL and activation follow its creation.
    waitUntil("the engine's tab becomes the Peek") { harness.peek.session != nil }
    let session = try XCTUnwrap(harness.peek.session)
    XCTAssertEqual(session.tab, opened, "the engine's tab itself is the Peek: no second page")
    XCTAssertEqual(session.source, source)
    XCTAssertNil(harness.controller.nodeByTab[opened], "no row for the Peek")
    XCTAssertEqual(harness.source.children(of: .today(world.space)), rows)
    XCTAssertTrue(harness.peek.overlay?.card.page === harness.engine.contentView(for: opened))
    XCTAssertEqual(harness.controller.currentTab, source)
    harness.peek.close(.keyboard)
    harness.settle()
    XCTAssertNil(harness.engine.snapshot(of: opened), "closing the Peek closes the engine's tab")
    harness.controller.close()
  }

  /// The engine's tab stays a Today row when it is same-site, opened in the background (Command-click), or opened
  /// from a Today tab.
  func testOtherEngineTabsStayTodayRows() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    harness.controller.activate(node: world.pinned)
    let pinned = try XCTUnwrap(harness.tab(world.pinned))
    let window = try XCTUnwrap(harness.controller.engineWindow)
    let sameSite = URL(string: "https://docs.example.com/page")!

    let same = harness.engine.engineCreateTab(url: sameSite, in: window, opener: pinned, active: true)
    waitUntil("a row for the same-site tab") { harness.controller.nodeByTab[same] != nil }
    XCTAssertNil(harness.peek.session)
    XCTAssertEqual(harness.controller.currentTab, same, "a foreground tab is selected")

    harness.controller.activate(node: world.pinned)
    let background = harness.engine.engineCreateTab(url: Self.atlas, in: window, opener: pinned, active: false)
    waitUntil("a row for the background tab") { harness.controller.nodeByTab[background] != nil }
    XCTAssertNil(harness.peek.session)
    XCTAssertEqual(harness.controller.currentTab, pinned, "a background tab is not selected")

    harness.controller.activate(node: world.today[0])
    let fromToday = try XCTUnwrap(harness.tab(world.today[0]))
    let todays = harness.engine.engineCreateTab(url: Self.atlas, in: window, opener: fromToday, active: true)
    waitUntil("a row for the Today tab's tab") { harness.controller.nodeByTab[todays] != nil }
    XCTAssertNil(harness.peek.session)
    harness.controller.close()
  }

  /// Command-Shift-click is the engine's (a foreground tab): the window was asked first and answered navigate, so
  /// the foreground tab that follows is not taken for a `target=_blank` link.
  func testACommandShiftClickInAPinnedTabStaysAForegroundTodayTab() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    harness.controller.activate(node: world.pinned)
    let pinned = try XCTUnwrap(harness.tab(world.pinned))
    let window = try XCTUnwrap(harness.controller.engineWindow)

    XCTAssertEqual(try harness.click(Self.atlas, in: world.pinned, modifiers: [.command, .shift],
                                     disposition: .newForegroundTab), .navigate)
    let opened = harness.engine.engineCreateTab(url: Self.atlas, in: window, opener: pinned, active: true)

    waitUntil("a row for the foreground tab") { harness.controller.nodeByTab[opened] != nil }
    XCTAssertNil(harness.peek.session)
    harness.controller.close()
  }

  /// A Command-click and a middle-click (no flags, background-tab disposition) in a pinned tab are the engine's: the
  /// window answers navigate, no Peek opens, and the background tab that follows is a Today row that is not selected
  /// (BH-162, BH-163).
  func testCommandAndMiddleClicksOpenBackgroundTodayTabs() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    harness.controller.activate(node: world.pinned)
    let pinned = try XCTUnwrap(harness.tab(world.pinned))
    let window = try XCTUnwrap(harness.controller.engineWindow)

    for (modifiers, label) in [(EngineLinkModifiers.command, "Command-click"), ([], "middle-click")] {
      XCTAssertEqual(try harness.click(Self.atlas, in: world.pinned, modifiers: modifiers,
                                       disposition: .newBackgroundTab), .navigate, label)
      let opened = harness.engine.engineCreateTab(url: Self.atlas, in: window, opener: pinned, active: false)
      waitUntil("a row for the \(label) tab") { harness.controller.nodeByTab[opened] != nil }
      XCTAssertNil(harness.peek.session, label)
      XCTAssertEqual(harness.controller.currentTab, pinned, "\(label) keeps the page in front")
    }
    harness.controller.close()
  }

  /// Shift-click inside a Peek opens a Today tab, not a Peek on the Peek (docs/design/peek.md, Open, step 5).
  func testAShiftClickInsideAPeekOpensATodayTab() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let session = try openPeek(harness, world)
    let other = URL(string: "https://maps.example/route")!
    let rows = harness.source.children(of: .today(world.space)).count

    let decision = harness.engine.simulateLinkActivation(in: session.tab, url: other, modifiers: .shift,
                                                         disposition: .newWindow)
    XCTAssertEqual(decision, .cancel)
    waitUntil("the Today tab opens") { harness.source.children(of: .today(world.space)).count == rows + 1 }
    XCTAssertNil(harness.peek.session, "the Peek gives way to the new tab")
    harness.controller.close()
  }

  /// That Peek closed like any other: Reopen Closed Tab brings it back, over its source.
  func testAPeekThatGaveWayToATodayTabReopens() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let session = try openPeek(harness, world)
    let shown = harness.engine.snapshot(of: session.tab)?.url ?? session.url
    let route = try XCTUnwrap(URL(string: "https://maps.example/route"))
    _ = harness.engine.simulateLinkActivation(in: session.tab, url: route, modifiers: .shift, disposition: .newWindow)
    waitUntil("the Peek closes") { harness.peek.session == nil }

    harness.controller.reopenClosed()
    XCTAssertEqual(harness.peek.session?.url, shown)
    XCTAssertEqual(harness.controller.currentNode, world.pinned)
    harness.controller.close()
  }
}

// MARK: - Sound of a hidden Peek (#364, #348)

extension PeekWindowTests {
  /// A hidden Peek keeps running its page, so it is muted while hidden; coming back unmutes it.
  func testAHiddenPeekIsMutedAndItsRestoreUnmutesIt() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let session = try openPeek(harness, world)
    harness.settle()
    harness.engine.setAudible(session.tab, true)

    harness.controller.activate(node: world.today[0])
    XCTAssertEqual(harness.engine.snapshot(of: session.tab)?.isMuted, true, "a hidden Peek plays nothing")
    XCTAssertEqual(harness.peek.hiddenPeeks[session.source]?.wasMuted, false)

    harness.controller.activate(node: world.pinned)
    XCTAssertEqual(harness.peek.session?.tab, session.tab)
    XCTAssertEqual(harness.engine.snapshot(of: session.tab)?.isMuted, false, "the restored Peek plays again")
    harness.controller.close()
  }

  /// A Peek the user had muted stays muted when it comes back.
  func testAPeekMutedBeforeItWasHiddenStaysMutedOnRestore() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let session = try openPeek(harness, world)
    harness.settle()
    harness.engine.setMuted(session.tab, muted: true)

    harness.controller.activate(node: world.today[0])
    XCTAssertEqual(harness.peek.hiddenPeeks[session.source]?.wasMuted, true)
    harness.controller.activate(node: world.pinned)

    XCTAssertEqual(harness.peek.session?.tab, session.tab)
    XCTAssertEqual(harness.engine.snapshot(of: session.tab)?.isMuted, true)
    harness.controller.close()
  }

  /// Open as Tab keeps the Peek's sound on its new row (the engine tab is adopted, not replayed).
  func testAMutedPeekOpenedAsATabShowsItsMuteOnTheRow() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let session = try openPeek(harness, world)
    harness.settle()
    harness.engine.setMuted(session.tab, muted: true)
    harness.peek.openAsTab()
    harness.settle()
    waitUntil("the Peek becomes a row") { harness.controller.nodeByTab[session.tab] != nil }
    let node = try XCTUnwrap(harness.controller.nodeByTab[session.tab])
    XCTAssertEqual(harness.controller.sidebarController.audio[node], .muted)
    harness.controller.close()
  }

  /// A hidden Peek closed with its source (Tab Handoff) is parked as an unmuted copy, so a reopen plays.
  func testAClosedHiddenPeekReopensUnmuted() throws {
    let world = try Self.makeWorld()
    let harness = Harness(world.sidebar)
    let session = try openPeek(harness, world)
    harness.settle()
    harness.controller.activate(node: world.today[0])
    XCTAssertEqual(harness.controller.releaseLiveTab(of: world.pinned), .released(session.source))
    guard case .peek(let closed)? = harness.controller.reopenStack.items.last,
          let parked = closed.parked else {
      return XCTFail("the Peek is on the reopen stack with a parked copy")
    }
    XCTAssertEqual(harness.engine.snapshot(of: parked)?.isMuted, false)
    harness.controller.close()
  }
}
