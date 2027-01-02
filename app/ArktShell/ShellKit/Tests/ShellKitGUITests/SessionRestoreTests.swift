import AppKit
import EngineAPI
import EngineAPITestSupport
import MemoryDefaults
import XCTest
@testable import ShellUI

/// #116: a relaunch opens the main window where it was, on the Space it showed, with the tab it showed and each
/// Space's selected tab. A Space or tab that is gone falls back to the first-launch behavior; a frame no screen shows
/// is moved onto one. Only the session's first window restores and saves.
@MainActor
final class SessionRestoreTests: XCTestCase {
  /// One per test: a second store over it is a relaunch.
  private let defaults = MemoryDefaults()

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  /// The machine's own main screen, so AppKit never constrains a frame that sits inside it: a screen of fixed size can
  /// reach under the Dock or the menu bar of the machine that runs the test (the CI runner's 1024 x 768 screen has a
  /// 63 pt Dock strip), and AppKit then moves the window.
  private static let screen = ScreenGeometry(
    frame: NSScreen.main?.frame ?? CGRect(x: 0, y: 0, width: 1024, height: 768),
    visibleFrame: NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 63, width: 1024, height: 674))

  @MainActor private struct World {
    let sidebar = StubSidebar.sample()
    let personal: SpaceID
    let work: SpaceID
    let readingList: NodeID      // Personal, Today
    let teamDocs: NodeID         // Work, Pinned
    let designReview: NodeID     // Work, Today
    let favorite: NodeID

    init() {
      personal = sidebar.spaceOrder[0]
      work = sidebar.spaceOrder[1]
      readingList = sidebar.children(of: .today(personal))[1]
      teamDocs = sidebar.children(of: .pinned(work))[1]
      designReview = sidebar.children(of: .today(work))[0]
      favorite = sidebar.children(of: .favorites(profile: "default"))[0]
    }

    /// What a quit left behind: the user was on Team Docs in Work; Personal had Reading List selected.
    func savedState(frame: CGRect) -> WindowSessionState {
      WindowSessionState(frame: frame, screenFrame: SessionRestoreTests.screen.frame, space: work,
                         currentTab: teamDocs, selectedTabs: [personal: readingList, work: teamDocs])
    }
  }

  private func store() throws -> WindowSessionStore {
    WindowSessionStore(defaults: defaults)
  }

  private func makeSet(_ world: World, store: WindowSessionStore) -> ShellWindowSet {
    let set = ShellWindowSet(engine: InMemoryEngine(), sidebar: world.sidebar, sessionStore: store)
    set.screens = { [Self.screen] }
    return set
  }

  /// Inside the usable area, above the Dock, and no smaller than the window's minimum (640 x 420).
  private static let savedFrame = CGRect(x: screen.visibleFrame.minX + 40, y: screen.visibleFrame.minY + 40,
                                         width: 640, height: 440)

  // MARK: Restoring at launch

  func testTheLaunchWindowOpensWhereItWasOnTheSameSpaceAndTab() throws {
    let world = World()
    let store = try store()
    store.save(world.savedState(frame: Self.savedFrame))
    let set = makeSet(world, store: store)

    let window = set.openWindow()
    XCTAssertEqual(window.window?.frame, Self.savedFrame)
    XCTAssertEqual(window.currentSpace, world.work, "the last Space, not the first")
    XCTAssertEqual(window.currentNode, world.teamDocs, "the tab that was current, not the Space's first tab")
    XCTAssertEqual(window.sidebarController.tabToRestore(in: world.personal), world.readingList,
                   "each Space comes back on its own selected tab")
    window.close()
  }

  func testNothingSavedOpensTheFirstTabOfTheFirstSpaceCentered() throws {
    let world = World()
    let set = makeSet(world, store: try store())

    let window = set.openWindow()
    XCTAssertEqual(window.currentSpace, world.personal)
    XCTAssertEqual(window.currentNode, world.sidebar.children(of: .pinned(world.personal)).first)
    let usable = Self.screen.visibleFrame.size
    XCTAssertEqual(window.window?.frame.size, CGSize(width: min(1200, usable.width), height: min(800, usable.height)),
                   "the default size, shrunk to the usable area of a screen too small for it")
    window.close()
  }

  func testAFrameOnNoScreenIsMovedOntoOne() throws {
    let world = World()
    let store = try store()
    store.save(world.savedState(frame: CGRect(x: 5000, y: 4000, width: 700, height: 500)))
    let set = makeSet(world, store: store)

    let window = set.openWindow()
    let area = Self.screen.visibleFrame
    XCTAssertEqual(window.window?.frame, CGRect(x: area.maxX - 700, y: area.maxY - 500, width: 700, height: 500),
                   "against the corner nearest to where it was, inside the visible area")
    window.close()
  }

  func testADeletedTabFallsBackToTheSpacesFirstTab() throws {
    let world = World()
    let store = try store()
    store.save(world.savedState(frame: Self.savedFrame))
    world.sidebar.removeNode(world.teamDocs)
    let set = makeSet(world, store: store)

    let window = set.openWindow()
    XCTAssertEqual(window.currentSpace, world.work, "the Space is still there")
    XCTAssertEqual(window.currentNode, world.sidebar.children(of: .pinned(world.work)).first)
    XCTAssertEqual(window.sidebarController.tabToRestore(in: world.personal), world.readingList,
                   "the other Space keeps its selected tab")
    window.close()
  }

  func testADeletedSpaceFallsBackToTheFirstSpaceAndItsSelectedTab() throws {
    let world = World()
    let store = try store()
    store.save(world.savedState(frame: Self.savedFrame))
    world.sidebar.removeSpace(world.work)
    let set = makeSet(world, store: store)

    let window = set.openWindow()
    XCTAssertEqual(window.currentSpace, world.personal)
    XCTAssertEqual(window.currentNode, world.readingList, "the first Space's own selected tab")
    XCTAssertEqual(window.window?.frame, Self.savedFrame, "the frame does not depend on the Space")
    window.close()
  }

  func testATabMovedToAnotherSpaceIsNotTakenForTheSavedOne() throws {
    let world = World()
    let store = try store()
    var state = world.savedState(frame: Self.savedFrame)
    state.selectedTabs[world.work] = world.readingList      // a Personal tab recorded for Work (stale)
    state.currentTab = world.readingList
    store.save(state)
    let set = makeSet(world, store: store)

    let window = set.openWindow()
    XCTAssertEqual(window.currentSpace, world.work)
    XCTAssertEqual(window.currentNode, world.sidebar.children(of: .pinned(world.work)).first,
                   "a tab outside the saved Space is ignored")
    window.close()
  }

  func testAFavoriteThatWasCurrentComesBackCurrent() throws {
    let world = World()
    let store = try store()
    var state = world.savedState(frame: Self.savedFrame)
    state.currentTab = world.favorite
    store.save(state)
    let set = makeSet(world, store: store)

    let window = set.openWindow()
    XCTAssertEqual(window.currentNode, world.favorite)
    XCTAssertEqual(window.currentSpace, world.work, "a Favorite belongs to no Space; the last Space stays")
    window.close()
  }

  func testOnlyTheFirstWindowRestoresAndSaves() throws {
    let world = World()
    let store = try store()
    store.save(world.savedState(frame: Self.savedFrame))
    let set = makeSet(world, store: store)

    let first = set.openWindow()
    let second = set.openWindow()
    XCTAssertEqual(second.currentSpace, world.personal, "a New Window opens on the first Space")
    XCTAssertNotEqual(second.window?.frame, Self.savedFrame)

    second.activate(node: world.readingList)
    second.saveSession()
    XCTAssertEqual(store.load(), world.savedState(frame: Self.savedFrame),
                   "a later window does not overwrite the restored window's state")
    first.close()
    second.close()
  }

  // MARK: Saving

  func testSwitchingTabsSavesTheSpaceTheTabAndTheSelections() throws {
    let world = World()
    let store = try store()
    let set = makeSet(world, store: store)
    let window = set.openWindow()

    window.activate(node: world.designReview)
    var saved = try XCTUnwrap(store.load())
    XCTAssertEqual(saved.space, world.work)
    XCTAssertEqual(saved.currentTab, world.designReview)
    XCTAssertEqual(saved.selectedTabs[world.work], world.designReview)
    XCTAssertEqual(saved.frame, window.window?.frame)

    window.activate(node: world.readingList)
    saved = try XCTUnwrap(store.load())
    XCTAssertEqual(saved.space, world.personal)
    XCTAssertEqual(saved.currentTab, world.readingList)
    XCTAssertEqual(saved.selectedTabs[world.work], world.designReview, "Work keeps its selection")
    XCTAssertEqual(saved.selectedTabs[world.personal], world.readingList)
    window.close()
  }

  func testTheFrameIsSavedWhenTheWindowStopsBeingKey() throws {
    let world = World()
    let store = try store()
    let set = makeSet(world, store: store)
    let window = set.openWindow()
    let moved = CGRect(x: 55, y: 70, width: 640, height: 430)

    window.window?.setFrame(moved, display: false)
    window.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
    XCTAssertEqual(store.load()?.frame, moved)
    window.close()
  }

  func testQuitSavesOnceAndTheClosingTabsDoNotOverwriteIt() throws {
    let world = World()
    let store = try store()
    let set = makeSet(world, store: store)
    let window = set.openWindow()
    window.activate(node: world.teamDocs)

    set.saveSessionsForTermination()
    let atQuit = try XCTUnwrap(store.load())
    XCTAssertEqual(atQuit.currentTab, world.teamDocs)

    window.activate(node: world.readingList)      // the engine closing tabs during a quit moves the selection
    XCTAssertEqual(store.load(), atQuit, "the state written at the quit stays")

    set.resumeSessions()                          // the quit was cancelled
    window.activate(node: world.designReview)
    XCTAssertEqual(store.load()?.currentTab, world.designReview)
    window.close()
  }

  // MARK: Engine windows and the session window

  func testAnEngineRequestedWindowBuiltBeforeLaunchDoesNotTakeTheSession() throws {
    let world = World()
    let store = try store()
    store.save(world.savedState(frame: Self.savedFrame))
    let set = makeSet(world, store: store)

    // An extension's window: a link from another app (`.startupURL`) owns the session like a Dock reopen (#328).
    let popup = set.host(for: EngineWindowRequest(kind: .extension, bounds: CGRect(x: 300, y: 200, width: 500, height: 400),
                                                  profile: EngineProfileID("default")))
    XCTAssertEqual(set.controllers.count, 1)
    let window = set.openWindow()
    XCTAssertEqual(window.window?.frame, Self.savedFrame, "the shell's launch window restores")
    XCTAssertEqual(window.currentNode, world.teamDocs)
    _ = popup
    for other in set.controllers where other !== window { other.saveSession() }
    XCTAssertEqual(store.load()?.frame, Self.savedFrame, "the engine's window never saved over the main window")
    window.close()
  }

  /// #328 (maintainer decision 2026-11-24): a link from another app at a cold launch (`.startupURL`, no opener, no
  /// bounds) is built before the shell's launch window and owns the session like a Dock reopen.
  func testALinkWindowBuiltBeforeLaunchTakesTheSession() throws {
    let world = World()
    let store = try store()
    store.save(world.savedState(frame: Self.savedFrame))
    let set = makeSet(world, store: store)

    let host = set.host(for: EngineWindowRequest(kind: .startupURL, profile: EngineProfileID("default"),
                                                 initialURL: URL(string: "https://example.com/link")))
    let link = try XCTUnwrap(set.controllers.first { $0.engineHost === host })
    XCTAssertEqual(link.window?.frame, Self.savedFrame, "the link's window restores the saved frame")
    XCTAssertTrue(link.savesSession, "it is the session window")
    let later = set.openWindow(opensFirstTab: false)
    XCTAssertFalse(later.savesSession, "a later shell window does not take the session from it")
    XCTAssertNotEqual(later.window?.frame, Self.savedFrame)

    link.activate(node: world.designReview)
    link.saveSession()
    XCTAssertEqual(store.load()?.currentTab, world.designReview, "the link's window saves the session")
    XCTAssertEqual(store.load()?.space, world.work)
    later.close()
    link.close()
  }

  func testTheNextShellWindowTakesTheSessionAfterTheOwnerCloses() throws {
    let world = World()
    let store = try store()
    store.save(world.savedState(frame: Self.savedFrame))
    let set = makeSet(world, store: store)
    let first = set.openWindow()
    first.close()

    let next = set.openWindow(opensFirstTab: false)
    XCTAssertNotEqual(next.window?.frame, Self.savedFrame, "only the first owner restores")
    next.activate(node: world.designReview)
    XCTAssertEqual(store.load()?.currentTab, world.designReview, "the new owner saves")
    XCTAssertEqual(store.load()?.space, world.work)
    next.close()
  }

  /// The owner closes while other normal windows stay open: the one used last saves from then on, at once, so a crash
  /// or a quit later does not bring back a window closed long ago.
  func testAnotherOpenWindowSavesTheSessionOnceTheOwnerCloses() throws {
    let world = World()
    let store = try store()
    let set = makeSet(world, store: store)
    let owner = set.openWindow()
    let used = set.openWindow(opensFirstTab: false)
    let other = set.openWindow(opensFirstTab: false)
    used.activate(node: world.readingList)
    other.activate(node: world.teamDocs)
    NotificationCenter.default.post(name: NSWindow.didBecomeMainNotification, object: other.window)
    NotificationCenter.default.post(name: NSWindow.didBecomeMainNotification, object: used.window)
    owner.activate(node: world.designReview)
    XCTAssertEqual(store.load()?.currentTab, world.designReview, "fixture: the owner saves")

    owner.close()
    XCTAssertEqual(store.load()?.currentTab, world.readingList, "saved as the owner closes")
    XCTAssertEqual(store.load()?.frame, used.window?.frame)
    used.activate(node: world.favorite)
    XCTAssertEqual(store.load()?.currentTab, world.favorite, "and as it changes")
    other.activate(node: world.designReview)
    XCTAssertEqual(store.load()?.currentTab, world.favorite, "one window saves")

    used.close()
    XCTAssertEqual(store.load()?.currentTab, world.designReview, "the last one is next")
    other.close()
    XCTAssertEqual(store.load()?.currentTab, world.designReview, "nothing is left to save over it")
  }

  /// A quit has written the session: the owner closing then hands nothing over. After a cancelled quit the window that
  /// is left saves.
  func testAnOwnerThatClosesDuringAQuitHandsTheSessionOverOnlyWhenItIsCancelled() throws {
    let world = World()
    let store = try store()
    let set = makeSet(world, store: store)
    let owner = set.openWindow()
    let left = set.openWindow(opensFirstTab: false)
    left.activate(node: world.readingList)
    owner.activate(node: world.teamDocs)

    set.saveSessionsForTermination()
    owner.close()
    left.activate(node: world.designReview)
    XCTAssertEqual(store.load()?.currentTab, world.teamDocs, "the state written at the quit stays")

    set.resumeSessions()
    XCTAssertEqual(store.load()?.currentTab, world.designReview)
    left.close()
  }

  /// The window that saves has closed during a quit, then a link from another app opens one: the state written at the
  /// quit stays when the quit goes on. When it is cancelled, the window keeps its link and is what the session saves.
  func testALinkThatOpensAWindowDuringAQuitLeavesTheSavedSessionAlone() throws {
    let world = World()
    let store = try store()
    let engine = InMemoryEngine()
    let set = ShellWindowSet(engine: engine, sidebar: world.sidebar,
                             sidebarStateStore: SidebarWindowStateStore(defaults: defaults), sessionStore: store,
                             hostLookup: { [weak engine] in engine?.host(of: $0) })
    set.screens = { [Self.screen] }
    engine.windowHostProvider = { [unowned set] in set.host(for: $0) }
    let owner = set.openWindow()
    owner.activate(node: world.teamDocs)
    set.saveSessionsForTermination()
    let atQuit = try XCTUnwrap(store.load())
    XCTAssertEqual(atQuit.currentTab, world.teamDocs)
    owner.close()

    let url = try XCTUnwrap(URL(string: "https://example.com/link"))
    _ = try XCTUnwrap(engine.openEngineWindow(EngineWindowRequest(
      kind: .startupURL, profile: EngineProfileID("default"), initialURL: url)))
    let linked = try XCTUnwrap(set.controllers.first)
    XCTAssertEqual(linked.currentTab.flatMap { engine.snapshot(of: $0)?.url }, url)
    let link = try XCTUnwrap(linked.currentNode, "the link has a row")
    linked.rootView.sidebarWidth = 320
    XCTAssertEqual(store.load(), atQuit, "the quit goes on: the session it wrote stays whole")
    XCTAssertNil(SidebarWindowStateStore(defaults: defaults).state(), "and so does its sidebar")

    set.resumeSessions()                          // the quit was cancelled
    XCTAssertEqual(store.load()?.currentTab, link, "saved at once")
    XCTAssertEqual(SidebarWindowStateStore(defaults: defaults).state()?.width, 320)
    XCTAssertNotNil(world.sidebar.node(link))
    linked.activate(node: world.designReview)
    XCTAssertEqual(store.load()?.currentTab, world.designReview, "and as it changes")
    linked.close()
  }

  /// A closed window is released at once: another takes the session over although its owner is gone, as the owner closes
  /// and after a quit that was cancelled.
  func testAnotherWindowTakesOverFromAnOwnerThatWasReleased() throws {
    for quits in [false, true] {
      let world = World()
      let store = try store()
      let set = makeSet(world, store: store)
      weak var released: ShellWindowController?
      try autoreleasepool {
        let owner = set.openWindow()
        released = owner
        let left = set.openWindow(opensFirstTab: false)
        left.activate(node: world.readingList)
        owner.activate(node: world.teamDocs)
        XCTAssertEqual(store.load()?.currentTab, world.teamDocs, "fixture: the owner saves")
        if quits { set.saveSessionsForTermination() }
        try XCTUnwrap(owner.window).performClose(nil)
        waitUntil("the owner closed") { owner.isClosed }
      }
      XCTAssertNil(released, "fixture: the owner is released, quits: \(quits)")
      if quits {
        XCTAssertEqual(store.load()?.currentTab, world.teamDocs, "the state written at the quit stays")
        set.resumeSessions()
      }

      XCTAssertEqual(store.load()?.currentTab, world.readingList, "quits: \(quits)")
      let left = try XCTUnwrap(set.controllers.first)
      XCTAssertEqual(set.controllers.count, 1)
      left.activate(node: world.designReview)
      XCTAssertEqual(store.load()?.currentTab, world.designReview, "and it saves on, quits: \(quits)")
      left.close()
    }
  }

  /// A full-size window that a page opened takes over too, whether the engine names the opener or not.
  func testAWindowThatAPageOpenedTakesTheSessionOver() throws {
    for opener in [nil, EngineWindowID()] {
      let world = World()
      let store = try store()
      let set = makeSet(world, store: store)
      let owner = set.openWindow()
      owner.activate(node: world.teamDocs)
      _ = set.host(for: EngineWindowRequest(kind: .reopen, openerWindow: opener, profile: EngineProfileID("default")))
      let page = try XCTUnwrap(set.controllers.first { $0 !== owner })
      page.activate(node: world.readingList)

      owner.close()
      XCTAssertEqual(store.load()?.currentTab, world.readingList, opener == nil ? "no opener" : "opener")
      page.close()
    }
  }

  /// A private window and an extension's window do not take the session over either.
  func testPrivateAndEngineRequestedWindowsDoNotTakeTheSessionOver() throws {
    let world = World()
    let store = try store()
    let set = makeSet(world, store: store)
    let owner = set.openWindow()
    owner.activate(node: world.teamDocs)
    let others = [set.openWindow(opensFirstTab: false, kind: .incognito), set.openWindow(opensFirstTab: false, kind: .blank)]
    _ = set.host(for: EngineWindowRequest(kind: .extension, bounds: CGRect(x: 300, y: 200, width: 500, height: 400),
                                          profile: EngineProfileID("default")))
    XCTAssertEqual(set.controllers.count, 4)
    let atClose = try XCTUnwrap(store.load())

    owner.close()
    for window in set.controllers {
      XCTAssertFalse(window.savesSession)
      window.saveSession()
    }
    XCTAssertEqual(store.load(), atClose)
    others.forEach { $0.close() }
  }

  /// A blank or incognito window opened while no normal window is left does not take the session: the next normal
  /// window saves it, and a cancelled quit does not let the private one write over it.
  func testAPrivateWindowNeverOwnsTheSession() throws {
    for kind in [ShellWindowSet.WindowKind.incognito, .blank] {
      let world = World()
      let store = try store()
      store.save(world.savedState(frame: Self.savedFrame))
      let set = makeSet(world, store: store)
      set.openWindow().close()
      let atClose = try XCTUnwrap(store.load())

      let hidden = set.openWindow(opensFirstTab: false, kind: kind)
      set.saveSessionsForTermination()
      set.resumeSessions()                        // the quit was cancelled
      hidden.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
      XCTAssertEqual(store.load(), atClose, "\(kind): a private window saves nothing")

      let next = set.openWindow(opensFirstTab: false)
      next.activate(node: world.designReview)
      XCTAssertEqual(store.load()?.currentTab, world.designReview, "\(kind): the next normal window saves")
      next.close()
      hidden.close()
    }
  }

  func testEnteringFullScreenRemembersTheWindowedFrame() throws {
    let world = World()
    let store = try store()
    store.save(world.savedState(frame: Self.savedFrame))
    let set = makeSet(world, store: store)
    let window = set.openWindow()

    window.windowWillEnterFullScreen(Notification(name: NSWindow.willEnterFullScreenNotification))
    XCTAssertEqual(window.frameBeforeFullScreen, Self.savedFrame)
    XCTAssertEqual(window.currentSessionState()?.frame, Self.savedFrame, "windowed: its own frame")
    XCTAssertEqual(window.currentSessionState()?.isFullScreen, false)
    window.close()
  }
}
