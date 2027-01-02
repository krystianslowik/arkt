import AppKit
@testable import CoreBridge
import EngineAPI
@testable import EngineAPITestSupport
import SidebarModel
import XCTest
@_spi(Smoke) @testable import ShellUI

/// #101: one window with Spaces of two profiles. "Home" uses Default, "Office" the profile Work; each profile has an
/// engine window of its own, and the current Space's is in front.
@MainActor
final class ProfileWindowTests: XCTestCase {
  private var sets: [ShellWindowSet] = []

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  override func tearDown() async throws {
    for set in sets { for controller in set.controllers { controller.close() } }
    for set in sets { set.closeAllForTesting() }
    sets = []
  }

  @MainActor
  private final class Fixture {
    let source: ModelSidebarSource
    let engine = InMemoryEngine()
    let set: ShellWindowSet
    let window: ShellWindowController
    let home: SpaceID, office: SpaceID, empty: SpaceID
    let homeTabs: [NodeID], officeTabs: [NodeID]
    let work: EngineProfileID
    var questions: [ProfileMoveQuestion] = []
    var agrees = true

    init(opensWork: Bool = true) throws {
      var sidebar = SidebarModel.Sidebar()
      let profile = try sidebar.addProfile(name: "Work")
      let home = sidebar.addSpace(title: "Home"), office = sidebar.addSpace(title: "Office", profile: profile)
      empty = sidebar.addSpace(title: "Empty", profile: profile)
      homeTabs = try (0..<3).map { try sidebar.addTab(url: EngineWorld.url("h\($0)"), title: "H\($0)",
                                                      in: .today(home)) }
      officeTabs = try (0..<2).map { try sidebar.addTab(url: EngineWorld.url("w\($0)"), title: "W\($0)",
                                                        in: .today(office)) }
      (self.home, self.office, work) = (home, office, EngineProfileID(profile))
      source = ModelSidebarSource(sidebar: sidebar, now: { EngineWorld.now })
      engine.reportsLeaveSiteDialogs = true
      if opensWork { engine.openProfiles.insert(work) }
      set = ShellWindowSet(engine: engine, sidebar: source, hostLookup: { [engine] in engine.host(of: $0) })
      window = set.openWindow(opensFirstTab: false)
      window.onArchive = { [source] in _ = source.archive($0, reason: .manual, at: EngineWorld.now) }
      set.profileMover.ask = { [unowned self] question, _, answer in
        questions.append(question)
        answer(agrees)
      }
    }

    /// Shows `node` in the window and returns its page.
    @discardableResult
    func load(_ node: NodeID) throws -> TabID {
      window.activate(node: node)
      return try XCTUnwrap(window.engineTab(of: node))
    }

    /// The engine window of `profile` behind the window.
    func engineWindow(_ profile: EngineProfileID) -> EngineWindowID? { window.slots[profile]?.window }

    func profile(ofPage node: NodeID) throws -> EngineProfileID {
      let tab = try XCTUnwrap(window.engineTab(of: node))
      return engine.profile(of: try XCTUnwrap(engine.snapshot(of: tab)?.window))
    }

    func dropOnto(_ space: SpaceID, _ nodes: [NodeID]) -> Bool {
      let index = source.children(of: .today(space)).count
      return window.performSidebarDrop(SidebarDropRequest(
        nodes: nodes, target: .insert(location: .today(space), index: index, gapBeforeRow: index, level: 0),
        duplicate: false, fromOtherWindow: false))
    }
  }

  private func makeFixture(opensWork: Bool = true) throws -> Fixture {
    let fixture = try Fixture(opensWork: opensWork)
    sets.append(fixture.set)
    return fixture
  }

  // MARK: One engine window per profile

  func testEachProfileHasAnEngineWindowAndTheCurrentSpacesIsInFront() throws {
    let f = try makeFixture()
    try f.load(f.homeTabs[0])
    let first = try XCTUnwrap(f.window.engineWindow)
    f.window.sidebarController.showSpace(f.office)
    waitUntil("Office's tab opens") { f.window.currentNode == f.officeTabs[0] }
    let second = try XCTUnwrap(f.window.engineWindow)

    XCTAssertNotEqual(first, second)
    XCTAssertEqual(f.engine.profile(of: second), f.work)
    XCTAssertFalse(f.engine.host(of: first) === f.engine.host(of: second))
    XCTAssertTrue(f.engine.isInFront(second))
    XCTAssertFalse(f.engine.isInFront(first))
    XCTAssertEqual(f.window.currentNode, f.officeTabs[0])

    f.window.sidebarController.showSpace(f.home)
    XCTAssertEqual(f.window.engineWindow, first)
    XCTAssertEqual(Set(f.engine.windowIDs), [first, second], "going back makes no new one")
    XCTAssertTrue(f.engine.isInFront(first))
    XCTAssertFalse(f.engine.isInFront(second))
    waitUntil("Home's tab is back") { f.window.currentNode == f.homeTabs[0] }
  }

  /// The media tray lists what plays or records at the back, and a press brings its Space with its profile (#117).
  func testTheMediaTrayReachesThePagesOfTheOtherProfile() throws {
    let f = try makeFixture()
    f.window.peek.reduceMotion = { true }
    let song = try f.load(f.officeTabs[1]), source = try f.load(f.officeTabs[0])
    f.window.peek.open(EngineWorld.url("peek"), from: source)
    let peek = try XCTUnwrap(f.window.peek.session).tab
    try f.load(f.homeTabs[0])
    f.engine.setPlayback(song, TabPlayback(state: .playing))
    f.engine.setMediaUse(peek, .microphone)
    let tray = f.window.sidebarController.view.mediaTray
    XCTAssertEqual(tray.rows.map(\.tab), [peek, song])

    tray.onPress?(peek)
    waitUntil("the call's Peek is back") { f.window.peek.tabInFront == peek }
    XCTAssertEqual(f.window.currentTab, source)
    XCTAssertTrue(f.engine.isInFront(try XCTUnwrap(f.engineWindow(f.work))))
    XCTAssertEqual(tray.rows.map(\.tab), [song])

    try f.load(f.homeTabs[0])
    tray.onPress?(song)
    waitUntil("the song's page is shown") { f.window.currentTab == song }
    XCTAssertEqual(tray.rows.map(\.tab), [peek])
  }

  /// A page at the back that holds the pointer neither shows its hint nor takes Escape until it is in front (#626).
  func testTheHintOfASiteBelongsToTheProfileInFront() throws {
    let f = try makeFixture()
    f.engine.fullScreen = InMemoryFullScreen()
    try f.load(f.officeTabs[0])
    let page = try f.load(f.homeTabs[0])
    let access = ExclusiveAccess(.pointer, tab: page, host: "games.example")
    f.engine.setExclusiveAccess(access, in: try XCTUnwrap(f.engineWindow(.default)))
    XCTAssertEqual(f.window.fullScreen.model.access, access)

    try f.load(f.officeTabs[0])
    XCTAssertNil(f.window.fullScreen.model.access)
    try f.load(f.homeTabs[0])
    XCTAssertEqual(f.window.fullScreen.model.access, access)

    try f.load(f.officeTabs[0])
    f.engine.setExclusiveAccess(nil, in: try XCTUnwrap(f.engineWindow(.default)))
    try f.load(f.homeTabs[0])
    XCTAssertNil(f.window.fullScreen.model.access, "it ended at the back")
  }

  /// The command bar searches the history of the Space's profile, also before that profile has a page (#631).
  func testTheCommandBarSuggestsPagesOfTheProfileInFront() async throws {
    let f = try makeFixture()
    f.engine.offersBrowsingHistory = true
    let suggestions = try XCTUnwrap(ProfileHistorySuggestions(engine: f.engine))
    f.window.suggestHistory(from: suggestions)
    f.engine.pageHistory.record(EngineWorld.url("private"), title: "Seen at home")
    f.engine.pageHistory(of: f.work)?.record(EngineWorld.url("report"), title: "Seen at work")
    func suggested() async -> [String] {
      _ = f.window.commandBar.historyProvider()
      for each in suggestions.byProfile.values { await each.pendingRead?.value }
      return f.window.commandBar.historyProvider().map(\.title)
    }
    f.window.sidebarController.showSpace(f.home)
    let atHome = await suggested()
    XCTAssertEqual(atHome, ["Seen at home"])
    f.window.sidebarController.showSpace(f.empty)
    let atWork = await suggested()
    XCTAssertEqual(atWork, ["Seen at work"])
    f.window.sidebarController.showSpace(f.home)
    let back = await suggested()
    XCTAssertEqual(back, ["Seen at home"])
  }

  /// The same for bookmarks (#639): Default's are not offered in Work, also when the bar stays open meanwhile.
  func testTheCommandBarFindsBookmarksOfTheProfileInFront() async throws {
    let f = try makeFixture()
    _ = await f.engine.importBookmarks([EngineImportContract.bookmark("Quarry map", url: "https://maps.example/quarry")])
    let bar = f.window.commandBar
    func titles() -> [String] { bar.results.map(\.title) }
    f.window.sidebarController.showSpace(f.home)
    let atHome = await bar.bookmarksProvider?("quarry", 10) ?? []
    XCTAssertEqual(atHome.map(\.title), ["Quarry map"])
    bar.toggle(.newTab)
    bar.setQueryForTesting("quarry")
    await suspendUntil("the bookmark") { titles().contains("Quarry map") }
    f.window.sidebarController.showSpace(f.empty)
    XCTAssertFalse(titles().contains("Quarry map"))
    let atWork = await bar.bookmarksProvider?("quarry", 10) ?? []
    XCTAssertTrue(atWork.isEmpty)
    f.window.sidebarController.showSpace(f.home)
    await suspendUntil("the bookmark again") { titles().contains("Quarry map") }
  }

  /// An Incognito window the engine opened in Work keeps Default's slot, but suggests Work's pages.
  func testAnIncognitoWindowSuggestsPagesOfItsOwnProfile() async throws {
    let f = try makeFixture()
    f.engine.offersBrowsingHistory = true
    let suggestions = try XCTUnwrap(ProfileHistorySuggestions(engine: f.engine))
    f.engine.pageHistory.record(EngineWorld.url("private"), title: "Seen at home")
    f.engine.pageHistory(of: f.work)?.record(EngineWorld.url("report"), title: "Seen at work")
    f.engine.windowHostProvider = { [unowned set = f.set] in set.host(for: $0) }
    let id = try XCTUnwrap(f.engine.openEngineWindow(EngineWindowRequest(
      kind: .extension, profile: f.work, initialURL: EngineWorld.url("private"), isOffTheRecord: true)))
    let incognito = try XCTUnwrap(f.set.controllers.first { $0.engineWindow == id })
    incognito.suggestHistory(from: suggestions)
    _ = incognito.commandBar.historyProvider()
    for each in suggestions.byProfile.values { await each.pendingRead?.value }
    XCTAssertEqual(incognito.commandBar.historyProvider().map(\.title), ["Seen at work"])
  }

  /// A page of Work's history opens with Work's sign-ins, whatever Space is in front: in Work's Space shown last.
  func testAPageOfTheHistoryOpensInASpaceOfItsProfile() throws {
    let f = try makeFixture()
    func today(_ space: SpaceID) -> [NodeID] { f.source.children(of: .today(space)) }
    func open(_ page: String, of profile: EngineProfileID?, inBackground: Bool = false) {
      f.window.openFromHistory(EngineWorld.url(page), title: page, of: profile, inBackground: inBackground)
    }
    try f.load(f.homeTabs[0])
    open("first", of: f.work)
    XCTAssertEqual(f.window.sidebarController.currentSpace, f.office, "Work's first Space, as none was shown yet")
    XCTAssertEqual(today(f.office).count, 3)
    XCTAssertEqual(try f.profile(ofPage: XCTUnwrap(f.window.currentNode)), f.work)

    f.window.sidebarController.showSpace(f.empty)
    open("here", of: f.work)
    XCTAssertEqual(f.window.sidebarController.currentSpace, f.empty, "the one in front has the profile")
    XCTAssertEqual(today(f.empty).count, 1)

    f.window.sidebarController.showSpace(f.home)
    open("behind", of: f.work, inBackground: true)
    XCTAssertEqual(f.window.sidebarController.currentSpace, f.home, "in the background nothing is shown")
    XCTAssertEqual([today(f.home), today(f.office), today(f.empty)].map(\.count), [3, 3, 2])

    open("last", of: f.work)
    XCTAssertEqual(f.window.sidebarController.currentSpace, f.empty, "Work's Space shown last")
    XCTAssertEqual(today(f.empty).count, 3)
  }

  /// Without a Space of its profile, or with one profile only, the page opens in the Space in front.
  func testAPageOfTheHistoryOpensInFrontWhenItsProfileHasNoSpace() throws {
    let f = try makeFixture()
    try f.load(f.homeTabs[0])
    let idle = try f.source.mutate { try $0.addProfile(name: "Idle") }
    for profile in [EngineProfileID(idle), nil] {
      let before = f.source.children(of: .today(f.home)).count
      f.window.openFromHistory(EngineWorld.url("page"), title: "Page", of: profile, inBackground: false)
      XCTAssertEqual(f.window.sidebarController.currentSpace, f.home)
      XCTAssertEqual(f.source.children(of: .today(f.home)).count, before + 1)
      XCTAssertEqual(try f.profile(ofPage: XCTUnwrap(f.window.currentNode)), .default)
    }
  }

  func testCommandsAndNewPagesReachTheProfileInFront() throws {
    let f = try makeFixture()
    try f.load(f.homeTabs[0])
    try f.load(f.officeTabs[0])
    let shell = try XCTUnwrap(f.window.window as? ShellWindow)
    let reload = NSMenuItem(title: "Reload", action: #selector(ShellWindow.commandDispatch(_:)), keyEquivalent: "")
    reload.tag = EngineCommand.reload.rawValue
    shell.commandDispatch(reload)
    f.window.sidebarController.showSpace(f.home)
    waitUntil("Home's tab is back") { f.window.currentNode == f.homeTabs[0] }
    shell.commandDispatch(reload)

    XCTAssertEqual(f.engine.executedCommands.map(\.window), [f.engineWindow(f.work), f.engineWindow(.default)])
    XCTAssertTrue(shell.commandHost === f.window.slots[.default]?.host)
    XCTAssertEqual(try f.profile(ofPage: f.homeTabs[0]), .default)
    XCTAssertEqual(try f.profile(ofPage: f.officeTabs[0]), f.work)
  }

  /// The page commands ask for a page in front (#1293), in the engine window of each profile.
  func testPageCommandsAreOnInTheSpacesOfEachProfileAndOffWithoutAPage() throws {
    let f = try makeFixture()
    let shell = try XCTUnwrap(f.window.window as? ShellWindow)
    let reload = NSMenuItem(title: "Reload", action: #selector(ShellWindow.commandDispatch(_:)), keyEquivalent: "")
    reload.tag = EngineCommand.reload.rawValue
    try f.load(f.homeTabs[0])
    XCTAssertTrue(shell.validateUserInterfaceItem(reload))

    let page = try f.load(f.officeTabs[0])
    XCTAssertEqual(f.window.commandPage, page)
    XCTAssertTrue(shell.validateUserInterfaceItem(reload))
    shell.commandDispatch(reload)
    XCTAssertEqual(f.engine.executedCommands.map(\.window), [f.engineWindow(f.work)])

    f.window.sidebarController.showSpace(f.empty)
    XCTAssertNil(f.window.commandPage)
    XCTAssertFalse(shell.validateUserInterfaceItem(reload))
    shell.commandDispatch(reload)
    XCTAssertEqual(f.engine.executedCommands.count, 1, "nothing runs on the page of the Space before")
  }

  func testAPageOpenedAtTheBackGetsARowInItsProfileAndDoesNotTakeTheScreen() throws {
    let f = try makeFixture()
    try f.load(f.officeTabs[0])
    try f.load(f.homeTabs[0])
    let tab = f.engine.engineCreateTab(url: EngineWorld.url("popup"), in: try XCTUnwrap(f.engineWindow(f.work)))
    waitUntil("the page has a row") { f.window.nodeByTab[tab] != nil }

    let row = try XCTUnwrap(f.window.nodeByTab[tab])
    XCTAssertEqual(f.source.spaceID(containing: row), f.office)
    XCTAssertEqual(f.window.currentNode, f.homeTabs[0])
    XCTAssertEqual(f.window.currentSpace, f.home)
  }

  func testAPageTheEngineSelectsAtTheBackIsCurrentWhenItsSpaceIsShown() throws {
    let f = try makeFixture()
    let first = try f.load(f.officeTabs[0])
    try f.load(f.officeTabs[1])
    try f.load(f.homeTabs[0])
    f.engine.engineActivate(first)

    XCTAssertEqual(f.window.currentNode, f.homeTabs[0], "nothing on screen changes")
    f.window.sidebarController.showSpace(f.office)
    waitUntil("Office shows a tab") { f.window.currentNode != nil }
    XCTAssertEqual(f.window.currentNode, f.officeTabs[0])
  }

  func testTheLastPageOfAProfileLeavesTheWindowOpen() throws {
    let f = try makeFixture()
    let page = try f.load(f.officeTabs[0])
    let old = try XCTUnwrap(f.engineWindow(f.work))
    let kept = try f.load(f.homeTabs[0])
    f.engine.closeTab(page)
    f.engine.engineCloseWindow(old, reason: .lastTabClosed)      // as Chromium does with its last tab

    XCTAssertNil(f.engineWindow(f.work))
    XCTAssertFalse(f.window.isClosed)
    XCTAssertEqual(f.window.currentTab, kept)
    XCTAssertEqual(f.window.lifecycle.phase, .open)

    try f.load(f.officeTabs[1])
    XCTAssertNotNil(f.engineWindow(f.work))
    XCTAssertNotEqual(f.engineWindow(f.work), old)
  }

  func testASpaceWithoutAPagePutsNoEngineWindowInFrontUntilItsFirstPage() throws {
    let f = try makeFixture()
    try f.load(f.homeTabs[0])
    f.window.sidebarController.showSpace(f.empty)
    XCTAssertNil(f.window.engineWindow)
    XCTAssertFalse(f.engine.isInFront(try XCTUnwrap(f.engineWindow(.default))))

    try f.load(f.officeTabs[0])
    XCTAssertTrue(f.engine.isInFront(try XCTUnwrap(f.window.engineWindow)))
  }

  func testFiftyChangesLeaveTwoEngineWindowsAndNothingBehind() throws {
    weak var released: ShellWindowController?
    try autoreleasepool {
      let f = try Fixture()
      try f.load(f.homeTabs[0])
      try f.load(f.officeTabs[0])
      for turn in 0..<50 { f.window.sidebarController.showSpace(turn.isMultiple(of: 2) ? f.home : f.office) }
      XCTAssertEqual(f.engine.windowIDs.count, 2)
      XCTAssertEqual(f.engine.tabIDs.count, 2)
      XCTAssertEqual(f.window.slots.count, 2)
      released = f.window
      f.window.close()
      f.set.closeAllForTesting()
    }
    waitUntil("the window is released") { released == nil }
  }

  // MARK: A profile that is not open yet

  func testAPageWaitsForItsProfileAndIsShownThen() throws {
    let f = try makeFixture(opensWork: false)
    f.engine.heldProfiles = [f.work]
    try f.load(f.homeTabs[0])
    f.window.activate(node: f.officeTabs[0])
    waitUntil("the profile is asked for") { f.engine.waitingOpens(of: f.work) == 1 }
    XCTAssertNil(f.window.currentTab, "it never opens in another profile")
    XCTAssertEqual(f.engine.windowIDs.count, 1)

    f.engine.finishOpening(f.work)
    waitUntil("the page is there") { f.window.currentTab != nil }
    XCTAssertEqual(try f.profile(ofPage: f.officeTabs[0]), f.work)
  }

  func testALateProfileDoesNotTakeTheScreen() throws {
    let f = try makeFixture(opensWork: false)
    f.engine.heldProfiles = [f.work]
    let kept = try f.load(f.homeTabs[0])
    f.window.activate(node: f.officeTabs[0])
    waitUntil("the profile is asked for") { f.engine.waitingOpens(of: f.work) == 1 }
    f.window.activate(node: f.homeTabs[0])
    f.engine.finishOpening(f.work)
    waitUntil("the answer has arrived") { f.window.openingProfiles.isEmpty }

    XCTAssertEqual(f.window.currentTab, kept)
    XCTAssertNil(f.window.engineTab(of: f.officeTabs[0]))
  }

  func testAProfileThatDoesNotOpenSaysSoAndCanBeTriedAgain() throws {
    let f = try makeFixture(opensWork: false)
    f.engine.failingProfiles = [f.work]
    f.window.activate(node: f.officeTabs[0])
    waitUntil("the notice shows") { f.window.profileWait?.hasFailed == true }
    let notice = try XCTUnwrap(f.window.rootView.card.pageOverlayView as? PageNoticeView)
    XCTAssertEqual(notice.kind, .profileFailed(name: "Work"))

    f.engine.failingProfiles = []
    notice.onAction?(.tryAgain)
    waitUntil("the page is there") { f.window.currentTab != nil }
    XCTAssertFalse(f.window.rootView.card.pageOverlayView is PageNoticeView)
  }

  // MARK: Closing

  /// A page of both profiles, Home's in front.
  private func loadBoth(_ f: Fixture) throws -> (home: TabID, office: TabID) {
    let office = try f.load(f.officeTabs[0])
    return (try f.load(f.homeTabs[0]), office)
  }

  func testAWindowWithoutAHeldPageClosesBothEngineWindows() throws {
    let f = try makeFixture()
    _ = try loadBoth(f)
    f.window.window?.performClose(nil)
    XCTAssertTrue(f.window.isClosed)
    XCTAssertEqual(f.engine.windowIDs, [])
    XCTAssertEqual(f.window.lifecycle.log.filter { $0.hasPrefix("open ->") }, ["open -> closeRequested"])
  }

  func testStayOnAPageAtTheBackKeepsEverything() throws {
    let f = try makeFixture()
    let pages = try loadBoth(f)
    f.engine.holdClose(pages.office)
    f.window.window?.performClose(nil)
    XCTAssertEqual(f.window.currentTab, pages.office, "its Space comes forward for the question")
    XCTAssertTrue(f.engine.answerDialog(pages.office, accept: false))

    XCTAssertFalse(f.window.isClosed)
    XCTAssertEqual(f.window.lifecycle.phase, .open)
    XCTAssertEqual(f.window.currentSpace, f.office)
    XCTAssertEqual(f.window.engineTab(of: f.homeTabs[0]), pages.home, "nothing has closed")
  }

  func testAPageAtTheBackThatOnlyListensStaysThere() throws {
    let f = try makeFixture()
    let pages = try loadBoth(f)
    f.engine.listenForLeaving(pages.office)
    var shown: [TabID?] = []                                     // at each engine window's close
    f.engine.onClientCall = { [weak window = f.window] in
      if case .closeWindow = $0 { shown.append(window?.currentTab) }
    }
    f.window.window?.performClose(nil)
    waitUntil("the window closed") { f.window.isClosed }
    XCTAssertEqual(shown.count, 2)
    XCTAssertFalse(shown.contains(pages.office), "there is no question to come forward for")
  }

  func testLeaveOnAHeldPageClosesTheOtherToo() throws {
    let f = try makeFixture()
    let pages = try loadBoth(f)
    f.engine.holdClose(pages.office)
    f.window.window?.performClose(nil)
    XCTAssertTrue(f.engine.answerDialog(pages.office, accept: true))
    XCTAssertTrue(f.window.isClosed)
    XCTAssertEqual(f.engine.windowIDs, [])
  }

  func testLeaveThenStayKeepsTheWindowWithTheSecondPage() throws {
    let f = try makeFixture()
    let pages = try loadBoth(f)
    f.engine.holdClose(pages.home)
    f.engine.holdClose(pages.office)
    f.window.window?.performClose(nil)
    XCTAssertTrue(f.engine.answerDialog(pages.home, accept: true), "the one in front is asked first")
    XCTAssertEqual(f.window.currentTab, pages.office)
    XCTAssertTrue(f.engine.answerDialog(pages.office, accept: false))

    XCTAssertFalse(f.window.isClosed)
    XCTAssertEqual(f.window.lifecycle.phase, .open)
    XCTAssertNil(f.engineWindow(.default))
    XCTAssertNotNil(f.source.node(f.homeTabs[0]), "its row stays")
    XCTAssertNotEqual(try f.load(f.homeTabs[0]), pages.home, "and loads again")
  }

  func testLeaveTwiceClosesTheWindow() throws {
    let f = try makeFixture()
    let pages = try loadBoth(f)
    f.engine.holdClose(pages.home)
    f.engine.holdClose(pages.office)
    f.window.window?.performClose(nil)
    XCTAssertTrue(f.engine.answerDialog(pages.home, accept: true))
    XCTAssertTrue(f.engine.answerDialog(pages.office, accept: true))
    XCTAssertTrue(f.window.isClosed)
  }

  func testAnExtensionThatClosesOneEngineWindowLeavesTheOther() throws {
    let f = try makeFixture()
    let pages = try loadBoth(f)
    f.engine.engineCloseWindow(try XCTUnwrap(f.engineWindow(f.work)), reason: .extension)
    XCTAssertFalse(f.window.isClosed)
    XCTAssertEqual(f.window.currentTab, pages.home)
    XCTAssertNil(f.window.engineTab(of: f.officeTabs[0]))
    XCTAssertEqual(f.window.lifecycle.phase, .open)
  }

  // MARK: Quitting

  func testStayAtAQuitLosesNothingAndShowsThePageThatAsks() throws {
    let f = try makeFixture()
    let pages = try loadBoth(f)
    f.engine.holdClose(pages.office)
    f.engine.engineQuit()
    XCTAssertEqual(f.window.currentTab, pages.office)
    XCTAssertTrue(f.engine.answerDialog(pages.office, accept: false))
    XCTAssertFalse(f.window.isClosed)
    XCTAssertEqual(Set(f.engine.tabIDs), [pages.home, pages.office])
  }

  func testAQuitClosesTheWindowWithItsLastEngineWindow() throws {
    let f = try makeFixture()
    let pages = try loadBoth(f)
    f.engine.holdClose(pages.office)
    f.engine.engineQuit()
    XCTAssertTrue(f.engine.answerDialog(pages.office, accept: true))
    XCTAssertTrue(f.window.isClosed)
    XCTAssertEqual(f.engine.windowIDs, [])
  }

  // MARK: Moving to another profile

  func testAMovedPageOpensAgainInTheOtherProfile() throws {
    let f = try makeFixture()
    let old = try f.load(f.homeTabs[0])
    f.engine.navigate(old, to: EngineWorld.url("further"))
    XCTAssertTrue(f.dropOnto(f.office, [f.homeTabs[0]]))

    XCTAssertEqual(f.questions, [ProfileMoveQuestion(tabs: 1, destination: "Office", profile: "Work",
                                                     hasOpenPage: true)])
    XCTAssertNil(f.engine.snapshot(of: old))
    XCTAssertEqual(f.source.spaceID(containing: f.homeTabs[0]), f.office)
    XCTAssertEqual(f.window.currentNode, f.homeTabs[0])
    XCTAssertEqual(try f.profile(ofPage: f.homeTabs[0]), f.work)
    let page = try XCTUnwrap(f.window.engineTab(of: f.homeTabs[0]))
    XCTAssertEqual(f.engine.snapshot(of: page)?.url, EngineWorld.url("further"), "the address it showed last")
  }

  func testAHeldPageIsNotAskedTwice() throws {
    let f = try makeFixture()
    let old = try f.load(f.homeTabs[0])
    f.engine.holdClose(old)
    XCTAssertTrue(f.dropOnto(f.office, [f.homeTabs[0]]))
    XCTAssertNil(f.engine.snapshot(of: old), "the first question was the answer")
  }

  func testCancelChangesNothing() throws {
    let f = try makeFixture()
    let old = try f.load(f.homeTabs[0])
    f.agrees = false
    _ = f.dropOnto(f.office, [f.homeTabs[0]])
    XCTAssertEqual(f.questions.count, 1)
    XCTAssertEqual(f.window.engineTab(of: f.homeTabs[0]), old)
    XCTAssertEqual(f.source.spaceID(containing: f.homeTabs[0]), f.home)
  }

  func testAMoveToAProfileThatDoesNotOpenChangesNothing() throws {
    let f = try makeFixture(opensWork: false)
    f.engine.failingProfiles = [f.work]
    let old = try f.load(f.homeTabs[0])
    _ = f.dropOnto(f.office, [f.homeTabs[0]])
    waitUntil("the message shows") { f.window.toasts.current != nil }
    XCTAssertEqual(f.window.toasts.current?.text, "The Work profile didn't open, so nothing moved.")
    XCTAssertEqual(f.window.engineTab(of: f.homeTabs[0]), old)
    XCTAssertEqual(f.source.spaceID(containing: f.homeTabs[0]), f.home)
  }

  func testAMoveStopsWhenItsRowIsGoneMeanwhile() throws {
    let f = try makeFixture(opensWork: false)
    f.engine.heldProfiles = [f.work]
    try f.load(f.homeTabs[0])
    _ = f.dropOnto(f.office, [f.homeTabs[1]])
    waitUntil("the profile is asked for") { f.engine.waitingOpens(of: f.work) == 1 }
    _ = f.source.archive([f.homeTabs[1]], reason: .manual, at: EngineWorld.now)
    f.engine.finishOpening(f.work)
    // The move's task was queued before this one, so it has run when this one has.
    var isLater = false
    Task { @MainActor in isLater = true }
    waitUntil("the move was told") { isLater }
    XCTAssertEqual(f.source.children(of: .today(f.office)), f.officeTabs)
  }

  /// A page was opened while the profile was: the user had agreed to a move that closes none.
  func testAMoveStopsWhenAPageWasOpenedMeanwhile() throws {
    let f = try makeFixture(opensWork: false)
    f.engine.heldProfiles = [f.work]
    _ = f.dropOnto(f.office, [f.homeTabs[1]])
    XCTAssertEqual(f.questions.map(\.hasOpenPage), [false])
    waitUntil("the profile is asked for") { f.engine.waitingOpens(of: f.work) == 1 }
    let page = try f.load(f.homeTabs[1])
    f.engine.finishOpening(f.work)
    waitUntil("the message shows") { f.window.toasts.current?.text == ProfileMover.changedMeanwhile }
    XCTAssertEqual(f.window.engineTab(of: f.homeTabs[1]), page)
    XCTAssertEqual(f.source.spaceID(containing: f.homeTabs[1]), f.home)
  }

  /// The sidebar refuses the move after the windows let go of the page: the same page comes back, not a new one.
  func testARefusedMoveKeepsThePage() throws {
    let f = try makeFixture()
    let page = try f.load(f.homeTabs[0])
    f.engine.holdClose(page)
    XCTAssertFalse(f.set.profileMover.exchange([f.homeTabs[0]]) { false })
    XCTAssertEqual(f.window.engineTab(of: f.homeTabs[0]), page)
    XCTAssertEqual(f.window.currentTab, page)
    XCTAssertEqual(f.engine.snapshot(of: page)?.isClosing, false)
  }

  /// What the page was asking goes back to it unanswered.
  func testAPagesQuestionSurvivesARefusedMove() throws {
    let f = try makeFixture()
    let page = try f.load(f.homeTabs[0])
    let id = try XCTUnwrap(f.engine.raisePagePrompt(
      in: page, .savePassword(SavePasswordPrompt(isUpdate: false, userName: "robin"))))
    XCTAssertEqual(f.window.pagePrompts.pending(page).map(\.id), [id], "fixture")
    XCTAssertFalse(f.set.profileMover.exchange([f.homeTabs[0]]) { false })
    XCTAssertEqual(f.window.engineTab(of: f.homeTabs[0]), page)
    XCTAssertEqual(f.window.pagePrompts.pending(page).map(\.id), [id])
    XCTAssertTrue(f.engine.promptState.answers.isEmpty)
  }

  func testAMoveInsideAProfileIsNotAsked() throws {
    let f = try makeFixture()
    let old = try f.load(f.officeTabs[0])
    XCTAssertTrue(f.dropOnto(f.empty, [f.officeTabs[0]]))
    XCTAssertEqual(f.questions, [])
    XCTAssertEqual(f.window.engineTab(of: f.officeTabs[0]), old, "its page stays open")
  }

  func testMoveToListsEverySpaceAndAsks() throws {
    let f = try makeFixture()
    try f.load(f.homeTabs[0])
    f.window.perform(.moveToSpace([f.homeTabs[1], f.homeTabs[2]], f.office))
    XCTAssertEqual(f.questions, [ProfileMoveQuestion(tabs: 2, destination: "Office", profile: "Work",
                                                     hasOpenPage: false)])
    XCTAssertEqual(f.source.children(of: .today(f.office)).count, 4)
    XCTAssertEqual(f.window.currentNode, f.homeTabs[0])
  }

  /// The Library's board: the same question, and Undo opens the page once more in its old profile without one.
  func testTheLibrarysBoardAsksAndItsUndoDoesNot() throws {
    let f = try makeFixture()
    try f.load(f.homeTabs[0])
    let section = f.set.makeSpacesSection()
    section.announce = { _ in }
    section.move([f.homeTabs[0]], toSpace: f.office)
    XCTAssertEqual(f.questions.count, 1)
    XCTAssertEqual(f.source.spaceID(containing: f.homeTabs[0]), f.office)
    XCTAssertEqual(try f.profile(ofPage: f.homeTabs[0]), f.work)

    section.undo()
    XCTAssertEqual(f.questions.count, 1)
    XCTAssertEqual(f.source.spaceID(containing: f.homeTabs[0]), f.home)
    XCTAssertEqual(try f.profile(ofPage: f.homeTabs[0]), .default)
  }

  /// Undo of a move whose row the user has moved on since leaves that row and its page alone.
  func testUndoLeavesThePageOfARowThatMovedOn() throws {
    let f = try makeFixture()
    try f.load(f.homeTabs[0])
    let section = f.set.makeSpacesSection()
    section.announce = { _ in }
    section.move([f.homeTabs[0], f.homeTabs[1]], toSpace: f.office)
    let page = try XCTUnwrap(f.window.engineTab(of: f.homeTabs[0]))
    XCTAssertTrue(f.dropOnto(f.empty, [f.homeTabs[0]]))

    section.undo()
    XCTAssertEqual(f.source.spaceID(containing: f.homeTabs[1]), f.home)
    XCTAssertEqual(f.source.spaceID(containing: f.homeTabs[0]), f.empty)
    XCTAssertEqual(f.window.engineTab(of: f.homeTabs[0]), page, "its page did not load again")
  }

  private func board(_ f: Fixture) -> SpacesSectionController {
    let section = f.set.makeSpacesSection()
    section.announce = { _ in }
    return section
  }

  /// A page of the newest move is at its leave-site question already: neither that move nor the one before goes back.
  func testUndoStopsAtAPageThatWaitsForAnAnswer() throws {
    let f = try makeFixture()
    let section = board(f)
    section.move([f.homeTabs[0]], toSpace: f.office)
    section.move([f.homeTabs[1]], toSpace: f.office)
    let page = try f.load(f.homeTabs[1])
    f.engine.holdClose(page)
    f.engine.closeTab(page)

    section.undo()
    XCTAssertEqual(section.toasts.current?.text, ProfileMover.waitsToClose)
    XCTAssertEqual(f.homeTabs.map { f.source.spaceID(containing: $0) }, [f.office, f.office, f.home])

    XCTAssertTrue(f.engine.answerDialog(page, accept: true))
    section.undo()
    XCTAssertEqual(f.homeTabs.map { f.source.spaceID(containing: $0) }, [f.office, f.home, f.home], "the newest")
    section.undo()
    XCTAssertEqual(f.source.spaceID(containing: f.homeTabs[0]), f.home)
  }

  /// A page that only listens for its end has no question, so the Undo waits for nothing.
  func testUndoDoesNotWaitForAPageThatOnlyListens() throws {
    let f = try makeFixture()
    let section = board(f)
    section.move([f.homeTabs[0]], toSpace: f.office)
    let page = try f.load(f.homeTabs[0])
    f.engine.listenForLeaving(page)
    var modes: [CloseMode] = []
    f.engine.onClientCall = { if case .closeTab(page, let mode) = $0 { modes.append(mode) } }
    section.undo()
    XCTAssertEqual(f.source.spaceID(containing: f.homeTabs[0]), f.home, "at once")
    XCTAssertEqual(modes, [.honourUnloadHandlers], "what it saves when it closes is saved")
    waitUntil("its page closed") { f.engine.snapshot(of: page) == nil }
  }

  /// Undo asks nothing about the profile, but a page that asks before it closes does.
  func testUndoAsksAPageThatHoldsItsClose() throws {
    let f = try makeFixture()
    let section = board(f)
    section.move([f.homeTabs[0]], toSpace: f.office)
    let page = try f.load(f.homeTabs[0])
    f.engine.holdClose(page)
    try f.load(f.officeTabs[0])

    section.undo()
    XCTAssertEqual(f.engine.snapshot(of: page)?.isClosing, true)
    XCTAssertEqual(f.window.currentNode, f.homeTabs[0], "the page that asks is on screen")
    XCTAssertEqual(f.source.spaceID(containing: f.homeTabs[0]), f.office, "nothing moves before the answer")
    XCTAssertTrue(f.engine.answerDialog(page, accept: false))
    waitUntil("the refusal") { section.toasts.current?.text == ProfileMover.staysOpen }
    XCTAssertEqual(f.window.engineTab(of: f.homeTabs[0]), page)
    XCTAssertEqual(f.source.spaceID(containing: f.homeTabs[0]), f.office)

    section.undo()
    XCTAssertTrue(f.engine.answerDialog(page, accept: true))
    waitUntil("the move is taken back") { f.source.spaceID(containing: f.homeTabs[0]) == f.home }
    XCTAssertEqual(f.questions.count, 1, "only the move itself asked")
    XCTAssertEqual(f.window.currentNode, f.homeTabs[0], "shown as before")
    XCTAssertEqual(try f.profile(ofPage: f.homeTabs[0]), .default)
  }

  /// The move waits for its page, or the page waits already: the Clear before it is not taken instead (#1271).
  func testUndoOfAClearBeforeAMoveWaitsWithTheMove() throws {
    let f = try makeFixture()
    let section = board(f)
    var clearsUndone = 0
    section.showCleared(UUID(), rows: [], tabs: 1) { clearsUndone += 1; return true }
    section.move([f.homeTabs[0]], toSpace: f.office)
    let page = try f.load(f.homeTabs[0])
    f.engine.holdClose(page)
    try f.load(f.officeTabs[0])

    section.undo()
    XCTAssertEqual(clearsUndone, 0, "the move is asking")
    section.undo()
    XCTAssertEqual(section.toasts.current?.text, ProfileMover.waitsToClose)
    XCTAssertEqual(clearsUndone, 0, "the move still waits")

    XCTAssertTrue(f.engine.answerDialog(page, accept: true))
    waitUntil("the move is taken back") { f.source.spaceID(containing: f.homeTabs[0]) == f.home }
    XCTAssertEqual(clearsUndone, 0)
    section.undo()
    XCTAssertEqual(clearsUndone, 1)
  }

  /// Two panes that both ask: one leaves and one stays, then both leave. No pane is left as a closed one.
  func testUndoAsksEachPaneAndShowsTheSplitAgain() throws {
    let f = try makeFixture()
    let (first, second) = (f.homeTabs[0], f.homeTabs[1])
    let split = try f.source.mutate { try $0.createSplit(of: [first, second]) }
    let section = board(f)
    section.move([split], toSpace: f.office)
    let one = try f.load(first), two = try XCTUnwrap(f.window.engineTab(of: second))
    f.engine.holdClose(one)
    f.engine.holdClose(two)

    section.undo()
    XCTAssertTrue(f.engine.answerDialog(one, accept: true))
    waitUntil("the second pane asks") { f.engine.snapshot(of: two)?.isClosing == true }
    XCTAssertNil(f.window.engineTab(of: first), "not loaded again between the questions")
    XCTAssertTrue(f.engine.answerDialog(two, accept: false))
    waitUntil("the refusal") { section.toasts.current?.text == ProfileMover.staysOpen }
    XCTAssertEqual(f.source.spaceID(containing: split), f.office)
    XCTAssertEqual(f.window.engineTab(of: second), two)
    let again = try XCTUnwrap(f.window.engineTab(of: first), "its pane shows its page again")
    XCTAssertEqual(f.window.splitState.closedPanes, [])

    f.engine.holdClose(again)
    section.undo()
    XCTAssertTrue(f.engine.answerDialog(again, accept: true))
    waitUntil("the second pane asks again") { f.engine.snapshot(of: two)?.isClosing == true }
    XCTAssertNil(f.window.engineTab(of: first), "not loaded again between the questions")
    XCTAssertTrue(f.engine.answerDialog(two, accept: true))
    waitUntil("the move is taken back") { f.source.spaceID(containing: split) == f.home }
    XCTAssertEqual(f.window.splitState.closedPanes, [])
    for pane in [first, second] { XCTAssertEqual(try f.profile(ofPage: pane), .default) }
  }

  /// A split in Office whose first pane left for an Undo while its second still asks; `homeTabs[2]` has a page too.
  private func undoWaitingForTheSecondPane(_ f: Fixture, _ section: SpacesSectionController) throws -> TabID {
    let (first, second) = (f.homeTabs[0], f.homeTabs[1])
    try f.load(f.homeTabs[2])
    let split = try f.source.mutate { try $0.createSplit(of: [first, second]) }
    section.move([split], toSpace: f.office)
    let one = try f.load(first), two = try XCTUnwrap(f.window.engineTab(of: second))
    f.engine.holdClose(one)
    f.engine.holdClose(two)
    section.undo()
    XCTAssertTrue(f.engine.answerDialog(one, accept: true))
    waitUntil("the second pane asks") { f.engine.snapshot(of: two)?.isClosing == true }
    XCTAssertNil(f.window.engineTab(of: first))
    return two
  }

  /// Another tab changes its profile between the two answers: the first pane still comes back when the second stays.
  func testAnotherMoveDuringAnUndoDoesNotForgetThePaneThatLeft() throws {
    let f = try makeFixture()
    let section = board(f)
    let two = try undoWaitingForTheSecondPane(f, section)

    section.move([f.homeTabs[2]], toSpace: f.office)
    XCTAssertEqual(f.source.spaceID(containing: f.homeTabs[2]), f.office)
    XCTAssertNil(f.window.engineTab(of: f.homeTabs[0]), "not loaded again before the answer")
    XCTAssertTrue(f.engine.answerDialog(two, accept: false))
    waitUntil("the first pane shows its page again") { f.window.engineTab(of: f.homeTabs[0]) != nil }
    XCTAssertEqual(f.window.engineTab(of: f.homeTabs[1]), two)
    XCTAssertEqual(f.window.splitState.closedPanes, [])
  }

  /// An extension closes the engine window of the page that asks: the pane that left before is shown again.
  func testAPageThatGoesWithoutAnAnswerBringsThePaneBeforeItBack() throws {
    let f = try makeFixture()
    let section = board(f)
    _ = try undoWaitingForTheSecondPane(f, section)

    f.engine.engineEndWindow(try XCTUnwrap(f.engineWindow(f.work)), reason: .extension)
    waitUntil("the first pane shows its page again") { f.window.engineTab(of: f.homeTabs[0]) != nil }
    XCTAssertFalse(f.window.isClosed)
    XCTAssertEqual(f.source.spaceID(containing: f.homeTabs[0]), f.office, "nothing moved")
    XCTAssertEqual(f.window.splitState.closedPanes, [])
  }

  /// Two rows of one move, each on screen in a window of its own: the first window's page left, the second one's asks.
  private func undoWaitingInASecondWindow(_ f: Fixture,
                                          _ section: SpacesSectionController) throws -> (ShellWindowController, TabID) {
    let (first, second) = (f.homeTabs[0], f.homeTabs[1])
    section.move([first, second], toSpace: f.office)
    let one = try f.load(first)
    let other = f.set.openWindow(opensFirstTab: false)
    other.activate(node: second)
    let two = try XCTUnwrap(other.engineTab(of: second))
    f.engine.holdClose(one)
    f.engine.holdClose(two)
    section.undo()
    XCTAssertTrue(f.engine.answerDialog(one, accept: true))
    waitUntil("the second page asks") { f.engine.snapshot(of: two)?.isClosing == true }
    XCTAssertNil(f.window.currentTab, "the case under test")
    return (other, two)
  }

  /// Another tab changes its profile between the two answers: the window whose page left is not forgotten.
  func testAnotherMoveDuringAnUndoLeavesNoWindowWithoutItsPage() throws {
    let f = try makeFixture()
    let section = board(f)
    let (other, two) = try undoWaitingInASecondWindow(f, section)
    section.move([f.homeTabs[2]], toSpace: f.office)
    XCTAssertNil(f.window.currentTab, "not loaded again before the answer")
    XCTAssertTrue(f.engine.answerDialog(two, accept: false))
    waitUntil("the first window shows its page again") { f.window.engineTab(of: f.homeTabs[0]) != nil }
    XCTAssertEqual(f.window.currentNode, f.homeTabs[0])
    XCTAssertEqual(other.engineTab(of: f.homeTabs[1]), two)
  }

  /// An extension closes the page that asks, in the second window: the first one shows its page again.
  func testAPageThatGoesInAnotherWindowBringsTheFirstPageBack() throws {
    let f = try makeFixture()
    let section = board(f)
    let (other, _) = try undoWaitingInASecondWindow(f, section)
    f.engine.engineEndWindow(try XCTUnwrap(other.slots[f.work]?.window), reason: .extension)
    waitUntil("the first window shows its page again") { f.window.engineTab(of: f.homeTabs[0]) != nil }
    XCTAssertEqual(f.window.currentNode, f.homeTabs[0])
    XCTAssertEqual(f.source.spaceID(containing: f.homeTabs[0]), f.office, "nothing moved")
  }

  /// The window closes while the Undo waits, and another profile's engine window still asks: no page opens again in it.
  func testAClosingWindowGetsNoPageBackFromAnUndo() throws {
    let f = try makeFixture()
    let section = board(f)
    _ = try undoWaitingForTheSecondPane(f, section)
    // A page without a row, as in a Peek: asking about it brings nothing on screen.
    let asking = f.engine.createTab(url: EngineWorld.url("asking"), in: try XCTUnwrap(f.engineWindow(.default)))
    f.engine.holdClose(asking)
    f.engine.reportsLeaveSiteDialogs = false
    f.window.window?.performClose(nil)
    f.engine.engineEndWindow(try XCTUnwrap(f.engineWindow(f.work)), reason: .userClose)
    XCTAssertTrue(f.window.isWindowCloseRequested, "the case under test")
    XCTAssertNil(f.window.currentTab, "the case under test")

    var isLater = false
    Task { @MainActor in isLater = true }
    waitUntil("a turn later") { isLater }
    XCTAssertNil(f.window.engineTab(of: f.homeTabs[0]))
    XCTAssertEqual(f.engine.windowIDs.count, 1, "no new engine window")
    XCTAssertTrue(f.engine.answerDialog(asking, accept: true))
    XCTAssertTrue(f.window.isClosed)
  }

  /// The page that asks is closed for good meanwhile: the move before stays.
  func testUndoDoesNotGoOnToAnOlderMoveAfterAnAnswer() async throws {
    let f = try makeFixture()
    let section = board(f)
    section.move([f.homeTabs[0]], toSpace: f.office)
    section.move([f.homeTabs[1]], toSpace: f.office)
    let page = try f.load(f.homeTabs[1])
    f.engine.holdClose(page)
    section.undo()
    f.window.close(node: f.homeTabs[1])
    XCTAssertTrue(f.engine.answerDialog(page, accept: true))
    await suspendUntil("the row is archived") { f.source.node(f.homeTabs[1]) == nil }
    for _ in 0..<50 { await Task.yield() }
    XCTAssertEqual(f.source.spaceID(containing: f.homeTabs[0]), f.office)
  }

  /// The same in a second window that is closed then: nothing keeps it.
  func testAWindowWhosePageLeftForAnUndoIsReleased() throws {
    let f = try makeFixture()
    let section = board(f)
    weak var released: ShellWindowController?
    try autoreleasepool {
      let second = f.set.openWindow(opensFirstTab: false)
      released = second
      second.onArchive = { [source = f.source] in _ = source.archive($0, reason: .manual, at: EngineWorld.now) }
      section.move([f.homeTabs[0]], toSpace: f.office)
      second.activate(node: f.homeTabs[0])
      let page = try XCTUnwrap(second.engineTab(of: f.homeTabs[0]))
      f.engine.holdClose(page)
      section.undo()
      second.close(node: f.homeTabs[0])
      XCTAssertTrue(f.engine.answerDialog(page, accept: true))
      waitUntil("the row is archived") { f.source.node(f.homeTabs[0]) == nil }
      second.close()
    }
    XCTAssertEqual(f.set.controllers.count, 1, "the set lets go of a closed window when it is asked for the open ones")
    waitUntil("the closed window is released") { released == nil }
  }

  /// A tab that came into a moved folder later goes back with it, and its page does not run on in the other profile.
  func testUndoTakesThePagesThatAreInTheFolderNow() throws {
    let f = try makeFixture()
    let folder = try f.source.addFolder(title: "Folder", in: .today(f.home), at: 0)
    _ = try f.source.addTab(url: EngineWorld.url("in"), title: "In", in: .folder(folder), at: 0)
    let section = board(f)
    section.move([folder], toSpace: f.office)
    let late = try f.source.addTab(url: EngineWorld.url("late"), title: "Late", in: .folder(folder), at: 0)
    let page = try f.load(late)
    try f.load(f.homeTabs[1])

    section.undo()
    XCTAssertEqual(f.source.spaceID(containing: late), f.home)
    XCTAssertNil(f.engine.snapshot(of: page))
  }

  /// What the question said is not true any more: a page was opened, or more would close.
  func testAnAnswerToAnOldQuestionMovesNothing() throws {
    let f = try makeFixture()
    var answers: [@MainActor (Bool) -> Void] = []
    f.set.profileMover.ask = { _, _, answer in answers.append(answer) }
    var errors: [String] = []
    _ = f.set.profileMover.move([f.homeTabs[0]], to: .today(f.office), on: nil, onError: { errors.append($0) }) {
      XCTFail("nothing moves")
      return false
    }
    try f.load(f.homeTabs[0])
    try XCTUnwrap(answers.first)(true)
    XCTAssertEqual(errors, [ProfileMover.changedMeanwhile])

    let favorite = try f.source.addTab(url: EngineWorld.url("fav"), title: "Fav",
                                       in: .favorites(profile: f.work.rawValue), at: 0)
    f.window.sidebarController.showSpace(f.office)
    let page = try f.load(favorite)
    f.set.profileMover.askForSpace = { _, _, answer in answers.append(answer) }
    var failures: [String?] = []
    f.set.changeProfile(of: f.office, to: "default", on: nil) { failures.append($0) }
    _ = f.source.removeSpace(f.empty, at: EngineWorld.now)            // Office is the last Space of Work now
    try XCTUnwrap(answers.last)(true)
    XCTAssertEqual(failures, ["The sidebar changed meanwhile, so Office keeps its profile."])
    XCTAssertEqual(f.source.space(f.office)?.profile, f.work.rawValue)
    XCTAssertNotNil(f.engine.snapshot(of: page))
  }

  /// #611: the row goes back to its Space, which has another profile by now; the deleted one is not made again.
  func testUndoAfterItsProfileWasDeletedDoesNotBringThatBack() throws {
    let f = try makeFixture()
    try f.load(f.officeTabs[0])
    let section = f.set.makeSpacesSection()
    section.announce = { _ in }
    section.move([f.officeTabs[0]], toSpace: f.home)
    f.set.profileMover.askForSpace = { _, _, answer in answer(true) }
    for space in [f.office, f.empty] { f.set.changeProfile(of: space, to: "default", on: nil) { XCTAssertNil($0) } }
    try f.source.mutate { try $0.removeProfile(f.work.rawValue) }
    f.engine.openProfiles.remove(f.work)
    let page = try XCTUnwrap(f.window.engineTab(of: f.officeTabs[0]))

    section.undo()
    XCTAssertEqual(f.source.spaceID(containing: f.officeTabs[0]), f.office)
    XCTAssertEqual(f.window.engineTab(of: f.officeTabs[0]), page, "both Spaces use Default now")
    XCTAssertEqual(f.source.sidebar.profiles.map(\.id), ["default"])
    XCTAssertFalse(f.engine.isProfileOpen(f.work))
  }

  /// A pinned row keeps its own address, and its page opens where it was.
  func testAPinnedPageOpensAgainAtTheAddressItShowed() throws {
    let f = try makeFixture()
    let pinned = f.homeTabs[0], url = EngineWorld.url("h0"), further = EngineWorld.url("further")
    try f.source.moveNodes([pinned], to: .pinned(f.home), at: 0)
    f.engine.navigate(try f.load(pinned), to: further)
    f.window.perform(.moveToSpace([pinned], f.office))

    XCTAssertEqual(f.source.children(of: .pinned(f.office)), [pinned])
    guard case .tab(_, let stored, _)? = f.source.node(pinned) else { return XCTFail("the row is a tab") }
    XCTAssertEqual(stored, url)
    XCTAssertEqual(f.engine.snapshot(of: try XCTUnwrap(f.window.engineTab(of: pinned)))?.url, further)
  }

  /// The sheet answers later than the drop returns: what changed meanwhile counts.
  func testALateAnswerForARowThatIsGoneMovesNothing() throws {
    let f = try makeFixture()
    var answers: [@MainActor (Bool) -> Void] = []
    f.set.profileMover.ask = { _, _, answer in answers.append(answer) }
    try f.load(f.homeTabs[0])
    XCTAssertTrue(f.dropOnto(f.office, [f.homeTabs[1], f.homeTabs[2]]))
    XCTAssertEqual(f.source.children(of: .today(f.home)), f.homeTabs, "nothing moves before the answer")
    _ = f.source.archive([f.homeTabs[1]], reason: .manual, at: EngineWorld.now)
    try XCTUnwrap(answers.first)(true)
    XCTAssertEqual(f.source.children(of: .today(f.office)), f.officeTabs)
    XCTAssertEqual(f.source.spaceID(containing: f.homeTabs[2]), f.home)
  }

  func testDeletingAProfilesLastSpaceClosesItsFavoritesPages() throws {
    let f = try makeFixture()
    _ = f.source.removeSpace(f.empty, at: EngineWorld.now)
    let favorite = try f.source.addTab(url: EngineWorld.url("fav"), title: "Fav",
                                       in: .favorites(profile: f.work.rawValue), at: 0)
    try f.load(f.homeTabs[0])
    f.window.sidebarController.showSpace(f.office)
    let page = try f.load(favorite)
    var prompts: [SpaceRemovalPrompt] = []
    f.window.confirmSpaceRemoval = { prompt, answer in
      prompts.append(prompt)
      answer(true)
    }
    f.window.onRemoveSpace = { [source = f.source] in _ = source.removeSpace($0, at: EngineWorld.now) }
    f.window.deleteSpace(nil)

    XCTAssertEqual(prompts, [SpaceRemovalPrompt(space: f.office, title: "Office", hasItems: true,
                                                closesFavoritesOf: "Work")])
    XCTAssertNil(f.engine.snapshot(of: page))
    XCTAssertNotNil(f.source.node(favorite), "the Favorite stays")
    XCTAssertEqual(f.window.currentSpace, f.home)
    XCTAssertFalse(f.window.isClosed)
  }

  /// The profile's other Space goes while the question is open: it is asked again, now naming the Favorites (#1271).
  func testDeleteAsksAgainWhenAProfileWouldNowClose() throws {
    let f = try makeFixture()
    let favorite = try f.source.addTab(url: EngineWorld.url("fav"), title: "Fav",
                                       in: .favorites(profile: f.work.rawValue), at: 0)
    f.window.sidebarController.showSpace(f.office)
    let page = try f.load(favorite)
    var named: [Bool] = []
    f.window.confirmSpaceRemoval = { [source = f.source, other = f.empty] prompt, answer in
      named.append(prompt.information.contains("Favorites"))
      if named.count == 1 { _ = source.removeSpace(other, at: EngineWorld.now) }
      answer(true)
    }
    f.window.onRemoveSpace = { [source = f.source] in _ = source.removeSpace($0, at: EngineWorld.now) }
    f.window.delete(space: f.office)
    XCTAssertEqual(named, [false, true])
    XCTAssertNil(f.source.space(f.office))
    XCTAssertNil(f.engine.snapshot(of: page))
  }

  /// The board's Delete Space says and does the same (#1271).
  func testTheBoardsDeleteOfAProfilesLastSpaceClosesItsFavoritesPages() throws {
    let f = try makeFixture()
    _ = f.source.removeSpace(f.empty, at: EngineWorld.now)
    let favorite = try f.source.addTab(url: EngineWorld.url("fav"), title: "Fav",
                                       in: .favorites(profile: f.work.rawValue), at: 0)
    try f.load(f.homeTabs[0])
    f.window.sidebarController.showSpace(f.office)
    let page = try f.load(favorite)
    let section = board(f)
    section.onRemoveSpace = { [source = f.source] in _ = source.removeSpace($0, at: EngineWorld.now) }
    let host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 600), styleMask: [.titled],
                        backing: .buffered, defer: false)
    host.isReleasedWhenClosed = false
    defer { host.close() }
    host.contentView = section.view

    section.perform(.delete, on: f.office)
    try XCTUnwrap(section.spaceRemovalSheet).view.primaryButton.performClick(nil)

    XCTAssertNil(f.source.space(f.office))
    XCTAssertNil(f.engine.snapshot(of: page))
    XCTAssertNotNil(f.source.node(favorite), "the Favorite stays")
  }

  // MARK: Pages that must not reach the wrong profile

  /// A Space gets another profile past `ProfileMover`: neither the page on screen nor one at the back stays.
  func testAChangedSpaceNeverShowsAPageOfItsOldProfile() throws {
    let f = try makeFixture()
    let back = try f.load(f.homeTabs[1]), front = try f.load(f.homeTabs[0])
    XCTAssertTrue(f.source.setProfile(f.home, to: f.work.rawValue))
    waitUntil("the row's page is Work's") { (try? f.profile(ofPage: f.homeTabs[0])) == f.work }
    XCTAssertNil(f.engine.snapshot(of: front))
    f.window.activate(node: f.homeTabs[1])
    XCTAssertEqual(try f.profile(ofPage: f.homeTabs[1]), f.work)
    XCTAssertNil(f.engine.snapshot(of: back))
    XCTAssertEqual(f.window.currentTab, f.window.engineTab(of: f.homeTabs[1]))
  }

  /// The engine names no window for a page of Work: it is left alone, not taken for one of Default.
  func testAPageOfAnUnknownProfileIsLeftAlone() throws {
    let f = try makeFixture()
    let page = try f.load(f.officeTabs[0])
    try f.load(f.homeTabs[0])
    f.engine.snapshots[page]?.window = nil
    XCTAssertNil(f.window.engineProfile(ofTab: page))
    XCTAssertEqual(f.window.openEngineTab(for: f.officeTabs[0]), page)
    XCTAssertNotNil(f.engine.snapshot(of: page))
  }

  /// An extension of Work brings a hidden Peek's page forward while Home is on screen (#117): the screen stays, and the
  /// Peek is there over its page when Office is shown next.
  func testAHiddenPeekActivatedAtTheBackDoesNotTakeTheScreen() throws {
    let f = try makeFixture()
    let peek = f.window.peek
    peek.reduceMotion = { false }
    peek.animator.drivesDisplayLink = false
    let source = try f.load(f.officeTabs[0])
    peek.open(EngineWorld.url("peek"), from: source)
    peek.animator.settleNow()
    let page = try XCTUnwrap(peek.session?.tab)
    try f.load(f.officeTabs[1])
    let home = try f.load(f.homeTabs[0])
    XCTAssertEqual(peek.hiddenPeeks[source]?.tab, page, "the case under test")

    f.engine.engineActivate(page)
    peek.animator.settleNow()
    XCTAssertEqual(f.window.currentTab, home)
    XCTAssertNil(peek.session)
    XCTAssertEqual(f.window.engineWindow, f.engineWindow(.default))

    f.window.sidebarController.showSpace(f.office)
    waitUntil("the Peek's page is shown") { f.window.currentTab == source }
    peek.animator.settleNow()
    XCTAssertEqual(peek.session?.tab, page)
  }

  /// A Peek of a Favorite becomes a tab while the user goes to a Space of Work: its row goes to a Space of Default.
  func testAPeekOfAFavoriteBecomesATabInItsOwnProfile() throws {
    let f = try makeFixture()
    let favorite = try f.source.addTab(url: EngineWorld.url("fav"), title: "Fav",
                                       in: .favorites(profile: "default"), at: 0)
    let peek = f.window.peek
    peek.reduceMotion = { false }
    peek.animator.drivesDisplayLink = false
    peek.open(EngineWorld.url("peek"), from: try f.load(favorite))
    peek.animator.settleNow()
    let page = try XCTUnwrap(peek.session?.tab)
    peek.openAsTab()
    f.window.sidebarController.showSpace(f.office)
    waitUntil("Office's tab opens") { f.window.currentNode == f.officeTabs[0] }
    XCTAssertEqual(peek.session?.phase, .expanding, "the case under test")
    peek.animator.settleNow()

    let row = try XCTUnwrap(f.source.children(of: .today(f.home)).first)
    XCTAssertEqual(f.window.engineTab(of: row), page, "the page itself, not loaded again")
    XCTAssertEqual(try f.profile(ofPage: row), .default)
    XCTAssertEqual(f.source.children(of: .today(f.office)), f.officeTabs)
  }

  func testAPrivateWindowBesideTwoProfilesUsesNeitherEngineWindow() throws {
    let f = try makeFixture()
    try f.load(f.officeTabs[0])
    try f.load(f.homeTabs[0])
    let hidden = f.set.openWindow(opensFirstTab: false, kind: .incognito)
    hidden.openPrivately(EngineWorld.url("private"))
    let engineWindow = try XCTUnwrap(hidden.engineWindow)
    XCTAssertFalse([f.engineWindow(.default), f.engineWindow(f.work)].contains(engineWindow))
    let page = try XCTUnwrap(hidden.currentTab)
    _ = f.dropOnto(f.office, [f.homeTabs[0]])
    XCTAssertEqual(hidden.currentTab, page, "a move leaves it alone")
    XCTAssertEqual(f.engine.snapshot(of: page)?.window, engineWindow)
  }

  /// A normal page of the profile at the back is no private one: its late notification stays (#627).
  func testANotificationOfAPageAtTheBackIsNotTakenForPrivate() throws {
    let f = try makeFixture()
    let page = try f.load(f.officeTabs[0])
    try f.load(f.homeTabs[0])
    XCTAssertFalse(f.engine.isInFront(try XCTUnwrap(f.engineWindow(f.work))), "fixture: at the back")
    let seam = InMemoryWebNotifications(of: f.engine)
    f.engine.webNotifications = seam
    f.set.startWebNotifications()
    seam.holdsReports = true
    let id = try XCTUnwrap(seam.send(from: page, title: "Late", profile: f.work))
    f.engine.closeTab(page, mode: .skipUnloadHandlers)
    seam.holdsReports = false
    XCTAssertEqual(seam.shown.map(\.id), [id])
  }

  func testAPageGoesToAnotherWindowInsideItsProfile() throws {
    let f = try makeFixture()
    let page = try f.load(f.officeTabs[0])
    let second = f.set.openWindow(opensFirstTab: false)
    second.activate(node: f.officeTabs[0])
    XCTAssertEqual(second.engineTab(of: f.officeTabs[0]), page, "no reload")
    XCTAssertNil(f.window.engineTab(of: f.officeTabs[0]))
    XCTAssertEqual(f.engine.snapshot(of: page)?.window, second.slots[f.work]?.window)
  }

  func testAMoveOfAPageThatWaitsForAnAnswerSaysSo() throws {
    let f = try makeFixture()
    let page = try f.load(f.homeTabs[0])
    f.engine.holdClose(page)
    f.engine.closeTab(page)
    XCTAssertEqual(f.engine.snapshot(of: page)?.isClosing, true, "the case under test")
    var errors: [String] = []
    _ = f.set.profileMover.move([f.homeTabs[0]], to: .today(f.office), on: nil, onError: { errors.append($0) }) {
      XCTFail("nothing moves")
      return false
    }
    XCTAssertEqual(errors, [ProfileMover.waitsToClose])
    XCTAssertEqual(f.window.engineTab(of: f.homeTabs[0]), page)
  }

  /// The same for a whole Space.
  func testASpaceWithAPageThatWaitsForAnAnswerKeepsItsProfile() throws {
    let f = try makeFixture()
    f.set.profileMover.askForSpace = { _, _, answer in answer(true) }
    let page = try f.load(f.homeTabs[0])
    f.engine.holdClose(page)
    f.engine.closeTab(page)
    var changes: [ProfileMover.SpaceChange] = []
    f.set.profileMover.changeProfile(of: f.home, to: f.work.rawValue, on: nil) { changes.append($0) }
    XCTAssertEqual(changes, [.failed("A page is waiting for your answer, so Home keeps its profile.")])
    XCTAssertEqual(f.source.space(f.home)?.profile, EngineProfileID.default.rawValue)
    XCTAssertEqual(f.window.engineTab(of: f.homeTabs[0]), page)
  }

  // MARK: A window the engine asks for

  /// #610: never a window with the sign-ins of another profile. The engine's window closes again; a popup as well.
  func testAWindowOfAProfileThatIsNotOpenIsRefused() throws {
    let f = try makeFixture(opensWork: false)
    f.engine.offersProfiles = true
    f.engine.windowHostProvider = { [unowned set = f.set] in set.host(for: $0) }
    let shown = f.set.controllers.count, windows = f.engine.windowIDs
    let requests = [
      EngineWindowRequest(kind: .extension, profile: f.work, initialURL: EngineWorld.url("a")),
      EngineWindowRequest(kind: .page, profile: f.work, initialURL: EngineWorld.url("b"), isPopup: true),
      EngineWindowRequest(kind: .extension, profile: f.work, isOffTheRecord: true),
      EngineWindowRequest(kind: .startupURL, profile: f.work, initialURL: EngineWorld.url("c")),
    ]
    for request in requests {
      let window = try XCTUnwrap(f.engine.openEngineWindow(request))
      let host = try XCTUnwrap(f.engine.host(of: window))
      XCTAssertTrue(host.isPrivate, "and its page is in no history")
      XCTAssertFalse(host.window.isVisible)
      waitUntil("the engine's window closed") { f.engine.windowIDs == windows }
    }
    XCTAssertEqual(f.window.toasts.current?.text, "The Work profile didn't open")
    XCTAssertEqual(f.set.controllers.count, shown)
    XCTAssertTrue(f.set.littleArkts.isEmpty)
    XCTAssertEqual(f.set.openedProfiles, [.default])

    f.engine.openProfiles.insert(f.work)
    let window = try XCTUnwrap(f.engine.openEngineWindow(requests[0]))
    XCTAssertEqual(f.engine.profile(of: window), f.work)
    XCTAssertEqual(f.set.controllers.count, shown + 1, "an open one gets its window")
  }

  /// The product today: whatever the engine calls its profile, the window is Default's.
  func testWithoutProfilesAWindowOfAnyNameIsDefaults() throws {
    let f = try makeFixture(opensWork: false)
    f.engine.windowHostProvider = { [unowned set = f.set] in set.host(for: $0) }
    let shown = f.set.controllers.count
    XCTAssertNotNil(f.engine.openEngineWindow(EngineWindowRequest(kind: .extension, profile: EngineProfileID("x"))))
    XCTAssertEqual(f.set.controllers.count, shown + 1)
  }

  // MARK: Little Arkt windows of another profile

  /// Closed, its profile deleted, then Cmd-Shift-T: the page stays in the Archive.
  func testAClosedLittleArktOfADeletedProfileStaysInTheArchive() throws {
    let f = try makeFixture()
    let entry = UUID()
    var takenBack: [UUID] = []
    f.set.onLittleArktArchive = { _ in entry }
    f.set.onLittleArktTakeBack = { takenBack.append($0); return true }
    f.set.littleArktConfigure = { $0.drivesDisplayLink = false }
    let little = try XCTUnwrap(f.set.openLittleArkt(url: EngineWorld.url("little"), profile: f.work))
    little.finishMotion()
    little.closeTab(nil)
    little.finishMotion()
    XCTAssertTrue(little.isClosed)
    XCTAssertTrue(f.set.canReopenClosedLittleArkt)
    for space in [f.office, f.empty] { XCTAssertTrue(f.source.setProfile(space, to: "default")) }
    try f.source.mutate { try $0.removeProfile(f.work.rawValue) }
    f.engine.openProfiles.remove(f.work)

    XCTAssertFalse(f.set.canReopenClosedLittleArkt)
    XCTAssertNil(f.set.reopenClosedLittleArkt())
    XCTAssertEqual(takenBack, [])
    XCTAssertTrue(f.set.littleArkts.isEmpty)
    XCTAssertEqual(f.engine.profileRequests, [])
  }

  /// Its profile is there but not open: it opens first, and a failure loses nothing.
  func testAClosedLittleArktWaitsForItsProfile() throws {
    let f = try makeFixture()
    var takenBack = 0
    f.set.onLittleArktArchive = { _ in UUID() }
    f.set.onLittleArktTakeBack = { _ in takenBack += 1; return true }
    f.set.littleArktConfigure = { $0.drivesDisplayLink = false }
    let little = try XCTUnwrap(f.set.openLittleArkt(url: EngineWorld.url("little"), profile: f.work))
    little.finishMotion()
    little.closeTab(nil)
    little.finishMotion()
    f.engine.openProfiles.remove(f.work)
    f.engine.failingProfiles = [f.work]
    XCTAssertNil(f.set.reopenClosedLittleArkt())
    waitUntil("the failure") { f.window.toasts.current?.text == "The Work profile didn't open" }
    XCTAssertEqual(takenBack, 0)
    XCTAssertTrue(f.set.canReopenClosedLittleArkt)

    f.engine.failingProfiles = []
    XCTAssertNil(f.set.reopenClosedLittleArkt())
    waitUntil("the window") { f.set.littleArkts.count == 1 }
    XCTAssertEqual(f.set.littleArkts.first?.profile, f.work)
    XCTAssertEqual(takenBack, 1)
  }

  /// Pinned while its profile opens: the row stays, and no window opens.
  func testARowPinnedMeanwhileDoesNotLeaveForLittleArkt() throws {
    let f = try makeFixture(opensWork: false)
    f.engine.heldProfiles = [f.work]
    let row = f.officeTabs[0]
    XCTAssertEqual(f.window.onMoveToLittleArkt?(row, EngineWorld.url("w0")), true)
    waitUntil("the profile is asked for") { f.engine.waitingOpens(of: f.work) == 1 }
    try f.source.moveNodes([row], to: .pinned(f.office), at: 0)
    f.engine.finishOpening(f.work)
    waitUntil("nothing waits any more") { f.set.beginDeleting(f.work.rawValue) }
    XCTAssertEqual(f.source.children(of: .pinned(f.office)), [row])
    XCTAssertTrue(f.set.littleArkts.isEmpty)
  }

  /// Opt-Cmd-click on a pinned row or a Favorite before its profile is open.
  func testALinkForLittleArktOpensItsProfileFirst() throws {
    let f = try makeFixture(opensWork: false)
    f.set.littleArktConfigure = { $0.drivesDisplayLink = false }
    f.window.sidebarController.showSpace(f.office)
    XCTAssertEqual(f.window.frontProfile, f.work, "the case under test")
    f.window.onOpenLinkInLittleArkt?(EngineWorld.url("link"), nil)
    waitUntil("the window") { f.set.littleArkts.count == 1 }
    XCTAssertEqual(f.set.littleArkts.first?.profile, f.work)
  }

  // MARK: Little Arkt's Open in, across profiles

  private func littleArkt(_ f: Fixture) throws -> (LittleArktWindowController, TabID) {
    f.set.littleArktConfigure = { $0.drivesDisplayLink = false }
    let little = f.set.openLittleArkt(url: EngineWorld.url("little"))
    let tab = try XCTUnwrap(little.shownTab)
    little.finishMotion()
    return (little, tab)
  }

  func testOpenInAsksAndOpensThePageInTheOtherProfile() throws {
    let f = try makeFixture()
    try f.load(f.homeTabs[0])
    let (little, tab) = try littleArkt(f)
    f.agrees = false
    little.openIn(space: f.office)
    little.finishMotion()
    XCTAssertEqual(f.questions, [ProfileMoveQuestion(tabs: 1, destination: "Office", profile: "Work",
                                                     hasOpenPage: true)])
    XCTAssertNotNil(f.engine.snapshot(of: tab))
    XCTAssertEqual(f.source.children(of: .today(f.office)), f.officeTabs)

    f.agrees = true
    little.openIn(space: f.office)
    little.finishMotion()
    XCTAssertNil(f.engine.snapshot(of: tab))
    let row = try XCTUnwrap(f.source.children(of: .today(f.office)).first)
    XCTAssertFalse(f.officeTabs.contains(row))
    XCTAssertEqual(try f.profile(ofPage: row), f.work)
  }

  func testOpenInWaitsForItsProfileAndAddsOneRow() throws {
    let f = try makeFixture(opensWork: false)
    try f.load(f.homeTabs[0])
    f.engine.heldProfiles = [f.work]
    let (little, tab) = try littleArkt(f)
    little.openIn(space: f.office)
    waitUntil("the profile is asked for") { f.engine.waitingOpens(of: f.work) == 1 }
    XCTAssertEqual(f.source.children(of: .today(f.office)), f.officeTabs, "no row before the profile is open")
    f.engine.finishOpening(f.work)
    waitUntil("the page moves") {
      little.finishMotion()
      return f.engine.snapshot(of: tab) == nil
    }
    XCTAssertEqual(f.source.children(of: .today(f.office)).count, f.officeTabs.count + 1)
  }

  func testOpenInKeepsThePageWhenTheProfileDoesNotOpen() throws {
    let f = try makeFixture(opensWork: false)
    try f.load(f.homeTabs[0])
    f.engine.failingProfiles = [f.work]
    var told: [String] = []
    f.set.profileMover.tell = { text, _ in told.append(text) }
    let (little, tab) = try littleArkt(f)
    little.openIn(space: f.office)
    waitUntil("the failure") { told.count == 1 }
    XCTAssertEqual(told, [ProfileMover.failure(of: "Work")])
    XCTAssertEqual(little.shownTab, tab)
    XCTAssertEqual(f.source.children(of: .today(f.office)), f.officeTabs)
  }

  /// No main window is open, and the new one opens on a Space of Work.
  func testOpenInWithoutAMainWindowAsksForTheSpaceANewOneShows() throws {
    for inNewWindow in [false, true] {
      let f = try makeFixture()
      let (little, tab) = try littleArkt(f)
      f.window.close()
      XCTAssertTrue(f.source.setProfile(f.home, to: f.work.rawValue))
      XCTAssertNil(f.set.primaryRegular, "the case under test")
      let open = { inNewWindow ? little.openInNewWindow() : little.openIn() }
      f.agrees = false
      open()
      little.finishMotion()
      XCTAssertEqual(f.questions, [ProfileMoveQuestion(tabs: 1, destination: "Home", profile: "Work",
                                                       hasOpenPage: true)])
      XCTAssertTrue(f.set.controllers.isEmpty, "no window before the answer")
      XCTAssertEqual(little.shownTab, tab)

      f.agrees = true
      open()
      little.finishMotion()
      let window = try XCTUnwrap(f.set.primaryRegular)
      XCTAssertEqual(window.currentSpace, f.home)
      let row = try XCTUnwrap(f.source.children(of: .today(f.home)).first)
      XCTAssertFalse(f.homeTabs.contains(row))
      XCTAssertEqual(window.currentNode, row)
      XCTAssertNil(f.engine.snapshot(of: tab))
    }
  }

  func testOpenInWithoutAMainWindowLeavesNoneBehindWhenTheProfileDoesNotOpen() throws {
    let f = try makeFixture(opensWork: false)
    f.engine.failingProfiles = [f.work]
    var told: [String] = []
    f.set.profileMover.tell = { text, _ in told.append(text) }
    let (little, tab) = try littleArkt(f)
    f.window.close()
    XCTAssertTrue(f.source.setProfile(f.home, to: f.work.rawValue))
    little.openIn()
    waitUntil("the failure") { told.count == 1 }
    XCTAssertTrue(f.set.controllers.isEmpty)
    XCTAssertEqual(little.shownTab, tab)
  }

  func testOpenInInsideAProfileIsNotAsked() throws {
    let f = try makeFixture()
    try f.load(f.homeTabs[0])
    let (little, tab) = try littleArkt(f)
    little.openIn(space: f.home)
    little.flight?.runToEnd()
    little.finishMotion()
    XCTAssertEqual(f.questions, [])
    XCTAssertNotNil(f.engine.snapshot(of: tab), "the page itself moved")
  }

  func testWordsOfTheQuestion() {
    func text(_ tabs: Int, _ isOpen: Bool) -> String {
      ProfileMoveQuestion(tabs: tabs, destination: "Personal", profile: "Default", hasOpenPage: isOpen).text
    }
    XCTAssertEqual(ProfileMoveQuestion(tabs: 12, destination: "Personal", profile: "Default", hasOpenPage: true).title,
                   "Move 12 tabs to Personal?")
    XCTAssertEqual(text(1, true), "Personal uses the Default profile. The page reloads there, with the Default "
      + "profile's sign-ins and cookies. Text you typed in it is lost. Back and forward start again.")
    XCTAssertEqual(text(12, true), "Personal uses the Default profile. The pages reload there, with that profile's "
      + "sign-ins and cookies. Text you typed in them is lost. Back and forward start again.")
    XCTAssertEqual(text(1, false), "Personal uses the Default profile. The page opens there with the Default "
      + "profile's sign-ins and cookies.")
  }
}
