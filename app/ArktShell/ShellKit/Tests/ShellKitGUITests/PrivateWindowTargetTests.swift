import AppKit
@testable import CoreBridge
import EngineAPI
import EngineAPITestSupport
import MemoryDefaults
import SidebarModel
import XCTest
@testable import ShellUI

/// #1203: a page of the shared sidebar never lands in a blank or incognito window because that window was the last one
/// in front. Little Arkt's Open in, links and files from other apps, and rows shown again use a regular window.
/// InMemoryEngine; no wall-clock waits.
@MainActor
final class PrivateWindowTargetTests: XCTestCase {
  private var sets: [ShellWindowSet] = []
  private let page = URL(string: "https://example.com/story")!
  private let privatePage = URL(string: "https://example.org/secret")!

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

  private struct Rig {
    let set: ShellWindowSet
    let engine: InMemoryEngine
    let source: ModelSidebarSource
    let archived: Archived
    let defaults: UserDefaults

    @MainActor func pages(in window: ShellWindowController) -> Int {
      guard let id = window.engineWindow else { return 0 }
      return engine.tabIDs.filter { engine.snapshot(of: $0)?.window == id }.count
    }
  }

  private final class Archived { var nodes: [NodeID] = [] }

  private func makeRig() throws -> Rig {
    let engine = InMemoryEngine()
    var sidebar = SidebarModel.Sidebar()
    for name in ["one", "two"] {
      let space = sidebar.addSpace(title: name)
      _ = try sidebar.addTab(url: EngineWorld.url(name), title: name, in: .today(space))
    }
    let source = ModelSidebarSource(sidebar: sidebar, now: { EngineWorld.now })
    let defaults = MemoryDefaults()
    let set = ShellWindowSet(engine: engine, sidebar: source, sessionStore: WindowSessionStore(defaults: defaults),
                             hostLookup: { [engine] in engine.host(of: $0) })
    set.littleArktReduceMotion = { false }
    set.littleArktConfigure = { $0.drivesDisplayLink = false }
    let archived = Archived()
    set.configure = { window in
      window.onArchive = { archived.nodes += $0 }
      window.showSharePicker = { _ in }         // the walk over the menu actions would open the system's sheet
    }
    engine.windowHostProvider = { [unowned set] in set.host(for: $0) }
    sets.append(set)
    return Rig(set: set, engine: engine, source: source, archived: archived, defaults: defaults)
  }

  /// A private window with one page, the most recent main window.
  private func openPrivate(_ kind: ShellWindowSet.WindowKind, in rig: Rig) throws -> ShellWindowController {
    let window = rig.set.openWindow(opensFirstTab: false, kind: kind)
    window.openPrivately(URL(string: "https://example.org/private")!)
    NotificationCenter.default.post(name: NSWindow.didBecomeMainNotification, object: window.window)
    XCTAssertTrue(rig.set.primary === window, "the case under test")
    XCTAssertEqual(rig.pages(in: window), 1)
    return window
  }

  private func openIn(_ little: LittleArktWindowController) {
    little.openIn()
    little.flight?.runToEnd()
    little.finishMotion()
  }

  private func todayURLs(_ window: ShellWindowController) -> [URL] {
    guard let space = window.currentSpace else { return [] }
    return window.sidebar.children(of: .today(space)).compactMap { node in
      if case .tab(_, let url, _)? = window.sidebar.node(node) { return url }
      return nil
    }
  }

  // MARK: Little Arkt's Open in

  func testOpenInGoesToTheRegularWindowBehindAPrivateOne() throws {
    for kind in [ShellWindowSet.WindowKind.incognito, .blank] {
      let rig = try makeRig()
      let regular = rig.set.openWindow()
      let little = rig.set.openLittleArkt(url: page)
      let tab = try XCTUnwrap(little.shownTab)
      little.finishMotion()
      let hidden = try openPrivate(kind, in: rig)

      openIn(little)

      XCTAssertEqual(rig.engine.snapshot(of: tab)?.window, regular.engineWindow, "\(kind)")
      XCTAssertEqual(rig.pages(in: hidden), 1, "\(kind): its own page only")
      XCTAssertEqual(todayURLs(regular).first, page, "\(kind)")
      XCTAssertEqual(rig.set.sidebar.spaceOrder.count, 2, "\(kind): no Space is made for the page")
    }
  }

  func testOpenInWithOnlyAPrivateWindowOpensARegularOne() throws {
    let rig = try makeRig()
    let little = rig.set.openLittleArkt(url: page)
    let tab = try XCTUnwrap(little.shownTab)
    little.finishMotion()
    let hidden = try openPrivate(.incognito, in: rig)

    openIn(little)

    XCTAssertEqual(rig.pages(in: hidden), 1)
    let regular = try XCTUnwrap(rig.set.primaryRegular, "a regular window opens")
    XCTAssertEqual(rig.engine.snapshot(of: tab)?.window, regular.engineWindow)
  }

  /// The button names the Space of the window the page goes to.
  func testOpenInNamesTheRegularWindowsSpace() throws {
    let rig = try makeRig()
    let regular = rig.set.openWindow()
    let spaces = rig.set.sidebar.spaceOrder
    regular.sidebarController.showSpace(spaces[0])
    let little = rig.set.openLittleArkt(url: page)
    let hidden = try openPrivate(.incognito, in: rig)
    hidden.sidebarController.showSpace(spaces[1])

    XCTAssertEqual(little.targetSpace()?.id, spaces[0])
  }

  // MARK: Links and files from other apps

  func testALinkFromAnotherAppGoesToTheRegularWindow() throws {
    let rig = try makeRig()
    let regular = rig.set.openWindow()
    let hidden = try openPrivate(.incognito, in: rig)

    rig.set.openFromOtherApp([page])

    XCTAssertEqual(todayURLs(regular).first, page)
    XCTAssertEqual(rig.pages(in: hidden), 1)
    XCTAssertEqual(rig.set.controllers.count, 2)
  }

  // MARK: Links of a page's sheet or card (#122)

  func testALinkOfAPrivatePagesPromptStaysPrivate() throws {
    for kind in [ShellWindowSet.WindowKind.incognito, .blank] {
      let rig = try makeRig()
      let regular = rig.set.openWindow()
      let hidden = try openPrivate(kind, in: rig)
      let (before, first) = (rig.pages(in: regular), hidden.currentTab)

      hidden.pagePrompts.openLink(privatePage)

      XCTAssertEqual(rig.pages(in: hidden), 2, "\(kind): a page of its own")
      let shown = try XCTUnwrap(hidden.currentTab)
      XCTAssertNotEqual(shown, first, "\(kind)")
      XCTAssertEqual(rig.engine.snapshot(of: shown)?.url, privatePage, "\(kind)")
      XCTAssertEqual(rig.pages(in: regular), before, "\(kind)")
      XCTAssertFalse(todayURLs(regular).contains(privatePage), "\(kind)")
    }
  }

  func testALinkOfAPromptInAPrivateLittleArktOpensAPrivateWindow() throws {
    let rig = try makeRig()
    let regular = rig.set.openWindow()
    let little = rig.set.openLittleArkt(url: page)
    little.finishMotion()
    little.isPrivate = true
    let before = rig.pages(in: regular)

    little.pagePrompts.openLink(privatePage)

    let hidden = try XCTUnwrap(rig.set.controllers.first { $0.isPrivateWindow })
    XCTAssertEqual(hidden.currentTab.flatMap { rig.engine.snapshot(of: $0)?.url }, privatePage)
    XCTAssertEqual(rig.pages(in: regular), before)
    XCTAssertFalse(todayURLs(regular).contains(privatePage))
  }

  // MARK: Rows of the shared sidebar

  /// Every way to a shared tab from a private window: a pick in its command bar, a keyboard command, and the rows the
  /// app shows itself.
  func testATabPickedInAPrivateWindowIsShownInTheRegularWindow() throws {
    let ways: [(String, @MainActor (ShellWindowController, NodeID) -> Void)] = [
      ("command bar", { $0.commandBar.onSwitch?($1) }),
      ("keyboard", { $0.activateByKeyboard($1) }),
      ("the app", { $0.activate(node: $1) }),
    ]
    for (name, pick) in ways {
      let rig = try makeRig()
      let regular = rig.set.openWindow()
      let node = try XCTUnwrap(regular.currentNode)
      let tab = try XCTUnwrap(regular.currentTab)
      let hidden = try openPrivate(.incognito, in: rig)
      let shown = hidden.currentTab

      pick(hidden, node)

      XCTAssertEqual(rig.engine.snapshot(of: tab)?.window, regular.engineWindow, name)
      XCTAssertEqual(regular.currentNode, node, name)
      XCTAssertEqual(rig.pages(in: hidden), 1, name)
      XCTAssertEqual(hidden.currentTab, shown, "\(name): the private page stays shown")
    }
  }

  /// The picked tab shows in a regular window that was not used last: that one comes forward (#635). No page moves, and
  /// the private one shows nowhere else.
  func testATabPickedInAPrivateWindowIsShownWhereItShowsAlready() throws {
    let rig = try makeRig()
    let shows = rig.set.openWindow(), last = rig.set.openWindow()
    let nodes = try rig.set.sidebar.spaceOrder.map { try XCTUnwrap(rig.set.sidebar.children(of: .today($0)).first) }
    shows.activate(node: nodes[0])
    last.activate(node: nodes[1])
    NotificationCenter.default.post(name: NSWindow.didBecomeMainNotification, object: last.window)
    let tab = try XCTUnwrap(shows.currentTab)
    let hidden = try openPrivate(.incognito, in: rig)
    let page = try XCTUnwrap(hidden.currentTab)
    XCTAssertTrue(rig.set.primaryRegular === last)

    hidden.commandBar.onSwitch?(nodes[0])

    XCTAssertEqual(rig.engine.snapshot(of: tab)?.window, shows.engineWindow)
    XCTAssertEqual(shows.currentNode, nodes[0])
    XCTAssertEqual(last.currentNode, nodes[1])
    XCTAssertEqual(hidden.currentTab, page)
    XCTAssertEqual(rig.engine.snapshot(of: page)?.window, hidden.engineWindow)
    XCTAssertEqual(rig.pages(in: hidden), 1)
    XCTAssertFalse([shows, last].contains { $0.currentTab == page })
  }

  /// A row whose page is live in a private window is shown nowhere else: no page opens for it and none moves.
  func testARowWithALivePrivatePageIsNotShownElsewhere() throws {
    let rig = try makeRig()
    let regular = rig.set.openWindow()
    let nodes = try rig.set.sidebar.spaceOrder.map { try XCTUnwrap(rig.set.sidebar.children(of: .today($0)).first) }
    regular.activate(node: nodes[1])
    let hidden = try openPrivate(.incognito, in: rig)
    let page = try XCTUnwrap(hidden.currentTab), tabs = rig.engine.tabIDs
    hidden.tabsByNode[nodes[0]] = page

    rig.set.showInRegularWindow(nodes[0])

    XCTAssertEqual(regular.currentNode, nodes[1])
    XCTAssertEqual(rig.engine.tabIDs, tabs)
    XCTAssertEqual(rig.engine.snapshot(of: page)?.window, hidden.engineWindow)
    XCTAssertEqual(hidden.currentTab, page)
    XCTAssertEqual(rig.set.controllers.count, 2)
    hidden.tabsByNode[nodes[0]] = nil
  }

  /// Cmd-1 and Cmd-Opt-Down reach the Favorites from a private window too.
  func testAFavoriteReachedByKeyboardIsShownInTheRegularWindow() throws {
    let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    item.tag = 1
    let ways: [(String, @MainActor (ShellWindowController) -> Void)] = [
      ("Cmd-1", { $0.goToSidebarItem(item) }), ("Cmd-Opt-Down", { $0.nextSidebarTab(nil) }),
    ]
    for (name, press) in ways {
      let rig = try makeRig()
      let regular = rig.set.openWindow()
      let favorite = try rig.set.sidebar.addTab(url: page, title: "Favorite",
                                                in: .favorites(profile: regular.sidebarController.profile), at: 0)
      let hidden = try openPrivate(.incognito, in: rig)

      press(hidden)

      XCTAssertEqual(rig.pages(in: hidden), 1, name)
      XCTAssertEqual(regular.currentNode, favorite, name)
    }
  }

  func testATabPickedWithOnlyAPrivateWindowOpensARegularOne() throws {
    let rig = try makeRig()
    let hidden = try openPrivate(.blank, in: rig)
    let space = try XCTUnwrap(rig.set.sidebar.spaceOrder.first)
    let node = try XCTUnwrap(hidden.sidebar.children(of: .today(space)).first)

    hidden.commandBar.onSwitch?(node)

    XCTAssertEqual(rig.set.primaryRegular?.currentNode, node)
    XCTAssertEqual(rig.pages(in: hidden), 1)
  }

  // MARK: The other way: a private page never leaves its window

  /// Everything that outlives a private window or shows elsewhere: the sidebar's rows and Spaces, the Archive, the
  /// regular windows' closed tabs and pages.
  private struct Shared: Equatable {
    var spaces: [SpaceID]
    var rows: [[NodeID]]
    var archived: [NodeID]
    var closed: Int
    var regularPages: Int
  }

  private func shared(_ rig: Rig) -> Shared {
    let regular = rig.set.controllers.filter { !$0.isPrivateWindow }
    let sidebar = rig.set.sidebar
    return Shared(spaces: sidebar.spaceOrder,
                  rows: sidebar.spaceOrder.flatMap {
                    [sidebar.children(of: .today($0)), sidebar.children(of: .pinned($0))]
                  } + [sidebar.children(of: .favorites(profile: "default"))],
                  archived: rig.archived.nodes, closed: regular.reduce(0) { $0 + $1.reopenStack.items.count },
                  regularPages: regular.reduce(0) { $0 + rig.pages(in: $1) })
  }

  /// No address of a private page (all on example.org) is in the sidebar or the saved session.
  private func assertNoPrivateAddress(_ rig: Rig, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
    for controller in rig.set.controllers { controller.saveSession() }
    let session = rig.defaults.data(forKey: WindowSessionStore.defaultsKey).map { String(decoding: $0, as: UTF8.self) }
    let written = "\(rig.source.sidebar) \(session ?? "")"
    XCTAssertFalse(written.contains("example.org"), "\(what): a private address was written", file: file, line: line)
  }

  private func openPeek(_ url: URL, in window: ShellWindowController, _ rig: Rig) throws -> TabID {
    window.peek.reduceMotion = { false }
    window.peek.animator.drivesDisplayLink = false
    let source = try XCTUnwrap(window.currentTab)
    XCTAssertEqual(rig.engine.simulateLinkActivation(in: source, url: url, modifiers: .shift), .cancel)
    waitUntil("the Peek opens") { window.peek.session != nil }
    window.peek.animator.settleNow()
    return try XCTUnwrap(window.peek.session?.tab)
  }

  func testOpenAsTabFromAPeekKeepsThePrivatePageInItsWindow() throws {
    for kind in [ShellWindowSet.WindowKind.incognito, .blank] {
      let rig = try makeRig()
      _ = rig.set.openWindow()
      let hidden = try openPrivate(kind, in: rig)
      let before = shared(rig)
      let tab = try openPeek(privatePage, in: hidden, rig)

      hidden.peek.openAsTab()
      hidden.peek.animator.settleNow()

      XCTAssertEqual(shared(rig), before, "\(kind): nothing is written to the shared sidebar")
      XCTAssertEqual(rig.engine.snapshot(of: tab)?.window, hidden.engineWindow, "\(kind): the page stays")
      assertNoPrivateAddress(rig, "\(kind)")
      XCTAssertNil(hidden.peek.session, "\(kind)")
      XCTAssertEqual(hidden.currentTab, tab, "\(kind): it is the shown page")
      XCTAssertEqual(hidden.privatePageOrder.pages.last, tab, "\(kind): with a row in the Pages list")
    }
  }

  func testOpenAsTabPastTheCapKeepsThePeek() throws {
    let rig = try makeRig()
    let hidden = try openPrivate(.incognito, in: rig)
    let before = shared(rig)
    while !hidden.privatePageOrder.isFull { hidden.openPrivately(page, inNewPage: true) }
    let tab = try openPeek(privatePage, in: hidden, rig)

    hidden.peek.openAsTab()
    hidden.peek.animator.settleNow()

    XCTAssertEqual(hidden.peek.session?.tab, tab)
    XCTAssertEqual(hidden.privatePageOrder.pages.count, PrivatePageOrder.cap)
    XCTAssertNotNil(hidden.toasts.current)
    XCTAssertEqual(shared(rig), before)
  }

  /// Shift-click inside the Peek asks for a new tab (BH-146).
  func testALinkFromAPeekOpensAsAPrivatePage() throws {
    let rig = try makeRig()
    let hidden = try openPrivate(.incognito, in: rig)
    let before = shared(rig)
    let peek = try openPeek(privatePage, in: hidden, rig)
    let next = URL(string: "https://example.org/next")!

    XCTAssertEqual(rig.engine.simulateLinkActivation(in: peek, url: next, modifiers: .shift), .cancel)
    waitUntil("the link opens") { hidden.peek.session == nil }

    XCTAssertEqual(hidden.currentTab.flatMap { rig.engine.snapshot(of: $0)?.url }, next)
    XCTAssertEqual(hidden.privatePageOrder.pages.count, 2)
    XCTAssertEqual(shared(rig), before)
  }

  /// That Peek closed like any other: Reopen Closed Tab brings it back in the private window.
  func testAPrivatePeekThatGaveWayToANewPageReopens() throws {
    let rig = try makeRig()
    let hidden = try openPrivate(.incognito, in: rig)
    let before = shared(rig)
    let peek = try openPeek(privatePage, in: hidden, rig)
    let next = URL(string: "https://example.org/next")!
    XCTAssertEqual(rig.engine.simulateLinkActivation(in: peek, url: next, modifiers: .shift), .cancel)
    waitUntil("the link opens") { hidden.peek.session == nil }

    hidden.reopenClosed()
    XCTAssertEqual(hidden.peek.session?.url, privatePage)
    XCTAssertEqual(hidden.privatePageOrder.pages.count, 2)
    XCTAssertEqual(shared(rig), before)
  }

  func testTheToolbarsNewTabsStayPrivate() throws {
    let ways: [(String, Bool, @MainActor (ContentToolbarView) -> Void)] = [
      ("duplicate", true, { $0.onDuplicateTab?() }),
      ("back", false, { $0.onBackInNewTab?() }),
      ("forward", false, { $0.onForwardInNewTab?() }),
    ]
    for (name, isShown, press) in ways {
      let rig = try makeRig()
      _ = rig.set.openWindow()
      let hidden = try openPrivate(.incognito, in: rig)
      let shown = try XCTUnwrap(hidden.currentTab)
      for step in ["a", "b"] { rig.engine.navigate(shown, to: URL(string: "https://example.org/\(step)")!) }
      rig.engine.goBack(shown)
      let before = shared(rig)

      press(hidden.rootView.card.toolbar)

      XCTAssertEqual(shared(rig), before, "\(name): nothing is written to the shared sidebar")
      assertNoPrivateAddress(rig, name)
      XCTAssertEqual(rig.pages(in: hidden), 2, "\(name): another private page")
      XCTAssertEqual(hidden.privatePageOrder.pages.count, 2, "\(name): with its row")
      XCTAssertEqual(hidden.currentTab == shown, !isShown, name)
      let expected = ["duplicate": "a", "back": "private", "forward": "b"][name]
      let added = hidden.privatePageOrder.pages.last
      XCTAssertEqual(added.flatMap { rig.engine.snapshot(of: $0)?.url?.lastPathComponent }, expected, name)
    }
  }

  func testTheToolbarOpensNothingPastTheCap() throws {
    let rig = try makeRig()
    let hidden = try openPrivate(.incognito, in: rig)
    while !hidden.privatePageOrder.isFull { hidden.openPrivately(page, inNewPage: true) }
    let before = shared(rig)
    hidden.rootView.card.toolbar.onDuplicateTab?()
    XCTAssertEqual(rig.pages(in: hidden), PrivatePageOrder.cap)
    XCTAssertEqual(shared(rig), before)
  }

  // MARK: The loading line (#649)

  /// The loading line's clock, moved by hand.
  @MainActor
  private final class LineClock {
    private var time = ProcessInfo.processInfo.systemUptime
    private var timers: [Int: (due: TimeInterval, fire: @MainActor () -> Void)] = [:]
    private var lastID = 0

    init(_ presenter: PageLoadingPresenter) {
      presenter.now = { self.time }
      presenter.schedule = { delay, fire in
        self.lastID += 1
        let id = self.lastID
        self.timers[id] = (self.time + delay, fire)
        return { self.timers[id] = nil }
      }
      presenter.announce = { _ in }
    }

    func advance(by seconds: TimeInterval) {
      let target = time + seconds
      while let next = timers.filter({ $0.value.due <= target }).min(by: { $0.value.due < $1.value.due }) {
        timers[next.key] = nil
        time = max(time, next.value.due)
        next.value.fire()
      }
      time = target
    }
  }

  /// An incognito window whose shown page has loaded and has a history, and its loading line on a manual clock.
  private func openLoadedPrivate(in rig: Rig) throws -> (window: ShellWindowController, clock: LineClock) {
    let hidden = try openPrivate(.incognito, in: rig)
    let shown = try XCTUnwrap(hidden.currentTab)
    for step in ["a", "b"] { rig.engine.navigate(shown, to: URL(string: "https://example.org/\(step)")!) }
    rig.engine.goBack(shown)
    rig.engine.finishLoad(shown, title: "Loaded")
    let clock = LineClock(hidden.pageLoading)
    clock.advance(by: 5)
    XCTAssertFalse(lineIsUp(hidden), "nothing loads")
    return (hidden, clock)
  }

  private func lineIsUp(_ window: ShellWindowController) -> Bool { window.rootView.card.loadingEdge?.isShown ?? false }

  /// Loads the shown page: the line is up while it loads, and gone after it.
  private func assertTheShownPageHasItsLine(_ window: ShellWindowController, _ clock: LineClock, _ rig: Rig,
                                            _ what: String) throws {
    let tab = try XCTUnwrap(window.currentTab)
    rig.engine.finishLoad(tab, title: "Loaded")
    clock.advance(by: 5)
    XCTAssertFalse(lineIsUp(window), "\(what): it has loaded")
    rig.engine.navigate(tab, to: URL(string: "https://example.org/next")!)
    clock.advance(by: 1)
    XCTAssertTrue(lineIsUp(window), "\(what): its own line")
    rig.engine.finishLoad(tab, title: "Next")
    clock.advance(by: 5)
    XCTAssertFalse(lineIsUp(window), "\(what): the line goes with the load")
  }

  func testThePagesOpenAsTabAndDuplicateMakeShowTheirOwnLoadingLine() throws {
    let peeked = try makeRig()
    let (window, clock) = try openLoadedPrivate(in: peeked)
    let tab = try openPeek(privatePage, in: window, peeked)
    window.peek.openAsTab()
    window.peek.animator.settleNow()
    XCTAssertEqual(window.currentTab, tab)
    try assertTheShownPageHasItsLine(window, clock, peeked, "Open as Tab")

    let copied = try makeRig()
    let (other, otherClock) = try openLoadedPrivate(in: copied)
    let original = other.currentTab
    other.rootView.card.toolbar.onDuplicateTab?()
    XCTAssertNotEqual(other.currentTab, original)
    try assertTheShownPageHasItsLine(other, otherClock, copied, "duplicate")
  }

  func testAPrivatePageLoadingInTheBackgroundPutsNoLineOnTheShownCard() throws {
    let ways: [(String, @MainActor (ContentToolbarView) -> Void)] = [
      ("back", { $0.onBackInNewTab?() }), ("forward", { $0.onForwardInNewTab?() }),
    ]
    for (name, press) in ways {
      let rig = try makeRig()
      let (window, clock) = try openLoadedPrivate(in: rig)
      let shown = window.currentTab
      press(window.rootView.card.toolbar)
      let background = try XCTUnwrap(window.privatePageOrder.pages.last)
      XCTAssertNotEqual(background, shown, name)

      // Its first load began before the window had it; a second one reports its start to a window that has.
      rig.engine.finishLoad(background, title: "Loaded")
      clock.advance(by: 5)
      XCTAssertFalse(lineIsUp(window), name)
      rig.engine.navigate(background, to: URL(string: "https://example.org/slow")!)
      for _ in 0..<20 {
        clock.advance(by: 0.1)
        XCTAssertFalse(lineIsUp(window), "\(name): the shown page does not load")
      }
      XCTAssertEqual(window.currentTab, shown, name)

      window.selectPrivatePage(background)
      clock.advance(by: 1)
      XCTAssertEqual(window.currentTab, background, name)
      XCTAssertTrue(lineIsUp(window), "\(name): it still loads, and is shown now")
      try assertTheShownPageHasItsLine(window, clock, rig, name)
    }
  }

  /// A Peek in a private window has the line on its card (#1173).
  func testAPeekInAPrivateWindowHasItsLoadingLine() throws {
    let rig = try makeRig()
    let (window, clock) = try openLoadedPrivate(in: rig)
    window.peek.animator.drivesDisplayLink = false
    window.peek.open(privatePage, from: try XCTUnwrap(window.currentTab))
    window.peek.animator.settleNow()
    let tab = try XCTUnwrap(window.peek.session).tab
    let card = try XCTUnwrap(window.peek.overlay).card
    clock.advance(by: 1)
    XCTAssertEqual(card.loadingEdge?.isShown, true)
    XCTAssertFalse(lineIsUp(window), "the page under it has loaded")
    rig.engine.finishLoad(tab, title: "Loaded")
    clock.advance(by: 1)
    XCTAssertEqual(card.loadingEdge?.container.isHidden, true)
  }

  // MARK: Every action of a private window

  /// The menu actions of the window, read from the class itself so that a new one is walked too.
  private static func menuActions() -> [Selector] {
    var count: UInt32 = 0
    guard let list = class_copyMethodList(ShellWindowController.self, &count) else { return [] }
    defer { free(list) }
    // Delegate calls, setters and event handlers, which take something else than a menu item.
    let notActions = ["window", "set", "init", "show", "validate", "synchronize", "otherMouse", "mouse", "swipe", "key"]
    return (0..<Int(count)).map { method_getName(list[$0]) }.filter { selector in
      let name = NSStringFromSelector(selector)
      return name.hasSuffix(":") && name.filter { $0 == ":" }.count == 1 && !name.hasPrefix("_")
        && !notActions.contains { name.hasPrefix($0) }
    }
  }

  /// Walks them one by one, each in a private window of its own, with a page that has a history: nothing may reach the
  /// shared sidebar, the saved session, the Archive or a regular window's closed tabs.
  func testNoMenuActionOfAPrivateWindowWritesAnything() throws {
    let actions = Self.menuActions().map(NSStringFromSelector).sorted()
    for known in ["pinCurrentTab:", "newFolder:", "newSpace:", "duplicateSelectedTabs:", "addSplitRight:",
                  "closeTab:"] {
      XCTAssertTrue(actions.contains(known), "the list finds \(known)")
    }
    XCTAssertGreaterThanOrEqual(actions.count, 45)
    for action in actions { try walk(action) { _ = $0.perform(Selector(action), with: Self.firstItem) } }
  }

  /// The ways that are no menu action: drops, Open in, splits, the command bar, extensions and Open as Tab's sibling.
  func testNoOtherWayOutOfAPrivateWindowWritesAnything() throws {
    let link = privatePage
    let ways: [(String, @MainActor (ShellWindowController, Rig) throws -> Void)] = [
      ("command bar, new tab", { window, _ in window.commandBar.onOpen?(link, .newTab) }),
      ("command bar, split pane", { window, _ in window.openInNewSplitPane(link) }),
      ("paste and go", { window, _ in window.sidebarController.onPasteAndGo?(link) }),
      ("a dropped link", { window, rig in
        let space = try XCTUnwrap(rig.set.sidebar.spaceOrder.first)
        let placement = SidebarDropPlacement(location: .today(space), index: 0)
        XCTAssertEqual(window.sidebarController.onSidebarTextDrop?(link, "Secret", placement), false)
      }),
      ("a moved page", { window, rig in
        let space = try XCTUnwrap(rig.set.sidebar.spaceOrder.first)
        XCTAssertNil(window.beginReceiving(try XCTUnwrap(window.currentTab), in: space))
      }),
      ("an extension's tab", { window, rig in
        rig.engine.engineCreateTab(url: link, in: try XCTUnwrap(window.engineWindow))
      }),
      ("a page's own new tab", { window, rig in
        rig.engine.engineCreateTab(url: link, in: try XCTUnwrap(window.engineWindow), opener: window.currentTab)
      }),
      ("Add to Split View from a Peek", { window, rig in
        _ = try self.openPeek(link, in: window, rig)
        window.peek.addToSplitView()
        window.peek.animator.settleNow()
      }),
      ("a closed Peek, then the window", { window, rig in
        _ = try self.openPeek(link, in: window, rig)
        window.peek.close(.keyboard)
        window.peek.animator.settleNow()
        window.close()
      }),
    ]
    for (name, way) in ways {
      try walk(name) { [self] window in
        do { try way(window, try XCTUnwrap(rigOfWalk)) } catch { XCTFail("\(name): \(error)") }
      }
    }
  }

  private var rigOfWalk: Rig?
  private static let firstItem: NSMenuItem = {
    let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    item.tag = 1
    return item
  }()

  private func walk(_ name: String, _ act: (ShellWindowController) -> Void) throws {
    let rig = try makeRig()
    rigOfWalk = rig
    defer { rigOfWalk = nil }
    _ = rig.set.openWindow()
    let hidden = try openPrivate(.incognito, in: rig)
    rig.engine.navigate(try XCTUnwrap(hidden.currentTab), to: URL(string: "https://example.org/second")!)
    let before = shared(rig)
    XCTAssertTrue("\(rig.source.sidebar)".contains(EngineWorld.url("one").absoluteString), "addresses can be seen")

    act(hidden)
    let turn = expectation(description: "what the action put off has run")
    DispatchQueue.main.async { DispatchQueue.main.async { turn.fulfill() } }
    wait(for: [turn], timeout: 10)

    XCTAssertEqual(shared(rig), before, name)
    assertNoPrivateAddress(rig, name)
  }

  // MARK: Edges

  /// What such a window cannot do is off in the menus.
  func testNewSpaceAndNewFolderAreOffInAPrivateWindow() throws {
    let rig = try makeRig()
    let regular = rig.set.openWindow()
    let hidden = try openPrivate(.incognito, in: rig)
    for action in [#selector(ShellWindowController.newSpace(_:)), #selector(ShellWindowController.newFolder(_:))] {
      let item = NSMenuItem(title: "", action: action, keyEquivalent: "")
      XCTAssertFalse(hidden.validateMenuItem(item))
      XCTAssertTrue(regular.validateMenuItem(item))
    }
  }

  func testARowThatIsGoneOpensNoWindow() throws {
    let rig = try makeRig()
    _ = try openPrivate(.incognito, in: rig)
    rig.set.showInRegularWindow(UUID())
    XCTAssertEqual(rig.set.controllers.count, 1)
  }

  func testANewWindowOpensOnTheRegularWindowsSpace() throws {
    let rig = try makeRig()
    let regular = rig.set.openWindow()
    let second = try XCTUnwrap(rig.set.sidebar.spaceOrder.last)
    regular.sidebarController.showSpace(second)
    _ = try openPrivate(.incognito, in: rig)
    XCTAssertEqual(rig.set.openWindow(opensFirstTab: false).currentSpace, second)
  }

  /// A file, as a web link can open in Little Arkt.
  func testAFileFromAnotherAppGoesToTheRegularWindow() throws {
    let rig = try makeRig()
    let regular = rig.set.openWindow()
    let hidden = try openPrivate(.incognito, in: rig)
    let file = URL(fileURLWithPath: "/tmp/page.html")

    rig.set.openFromOtherApp([file])

    XCTAssertEqual(todayURLs(regular).first, file)
    XCTAssertEqual(rig.pages(in: hidden), 1)
  }
}
