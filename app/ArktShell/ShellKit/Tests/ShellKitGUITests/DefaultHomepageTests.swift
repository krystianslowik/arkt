import AppKit
import EngineAPI
import EngineAPITestSupport
import FakeEngineKit
import XCTest
@testable import ShellUI

/// #809: a launch with nothing else to show opens the default homepage as one ordinary Today tab. A saved session, a
/// restored tab, a window the engine queued (a link from another app) and a running first run all come before it, and
/// it opens at most once per launch.
@MainActor
final class DefaultHomepageTests: XCTestCase {
  /// Never loaded: the engine is in memory.
  private let homepage = URL(string: "https://homepage.test/")!
  private let page = URL(string: "https://page.test/")!
  private var suiteName = ""
  private var sets: [ShellWindowSet] = []
  private var focusFilters: [OutsideFocusFilter] = []
  private let schedule = ManualOnboardingSchedule()

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    suiteName = "DefaultHomepageTests.\(UUID().uuidString)"
  }

  override func tearDown() async throws {
    for set in sets { for controller in set.controllers { controller.close() } }
    sets = []
    focusFilters = []
    UserDefaults().removePersistentDomain(forName: suiteName)
  }

  private func store() throws -> WindowSessionStore {
    WindowSessionStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suiteName)))
  }

  private func makeSet(_ sidebar: StubSidebar, store: WindowSessionStore = .ephemeral()) -> ShellWindowSet {
    let set = ShellWindowSet(engine: InMemoryEngine(), sidebar: sidebar, sessionStore: store)
    sets.append(set)
    return set
  }

  /// Every row that shows the homepage, in any Space.
  private func homepageRows(_ sidebar: StubSidebar) -> [NodeID] {
    sidebar.spaceOrder.flatMap { sidebar.children(of: .pinned($0)) + sidebar.children(of: .today($0)) }.filter {
      if case .tab(_, let url, _)? = sidebar.node($0) { url == homepage } else { false }
    }
  }

  // MARK: The fallback

  func testALaunchWithNothingToShowOpensTheHomepageAsOneCurrentTodayTab() throws {
    let sidebar = StubSidebar()
    let set = makeSet(sidebar, store: try store())
    let window = set.openWindow()

    XCTAssertTrue(set.openLaunchHomepage(homepage))

    let space = try XCTUnwrap(window.currentSpace)
    XCTAssertEqual(sidebar.children(of: .today(space)), homepageRows(sidebar))
    XCTAssertEqual(homepageRows(sidebar).count, 1)
    XCTAssertEqual(window.currentNode, homepageRows(sidebar).first)
    XCTAssertEqual(set.controllers.count, 1, "no second window")
  }

  func testItOpensOnlyOncePerLaunch() throws {
    let sidebar = StubSidebar()
    let set = makeSet(sidebar)
    let window = set.openWindow()
    XCTAssertTrue(set.openLaunchHomepage(homepage))
    sidebar.removeNode(try XCTUnwrap(homepageRows(sidebar).first))
    XCTAssertNil(window.currentNode, "the user closed it")

    XCTAssertFalse(set.openLaunchHomepage(homepage))
    XCTAssertEqual(homepageRows(sidebar), [])
  }

  func testAnEmptySpaceWithNoSavedSessionOpensIt() throws {
    let sidebar = StubSidebar()
    let space = sidebar.addSpace(title: "Empty")
    sidebar.addFolder(title: "No tabs", in: .pinned(space))
    let set = makeSet(sidebar, store: try store())
    set.openWindow()

    XCTAssertTrue(set.openLaunchHomepage(homepage), "an empty Space is not a destination")
    XCTAssertEqual(sidebar.spaceOrder, [space])
    XCTAssertEqual(sidebar.children(of: .today(space)), homepageRows(sidebar))
  }

  // MARK: What comes before it

  func testAFavoriteOrATabInAnotherSpaceComesFirst() {
    for inFavorites in [true, false] {
      let sidebar = StubSidebar()
      sidebar.addSpace(title: "Empty")
      let other = sidebar.addSpace(title: "Other")
      sidebar.addTab(url: page, title: "Page", in: inFavorites ? .favorites(profile: "default") : .today(other))
      let set = makeSet(sidebar)
      let window = set.openWindow()

      XCTAssertFalse(set.openLaunchHomepage(homepage))
      XCTAssertNil(window.currentNode, "the empty Space shows an empty card, as before")
      XCTAssertEqual(homepageRows(sidebar), [])
    }
  }

  func testRestoredTabsComeFirst() throws {
    let sidebar = StubSidebar.sample()
    let set = makeSet(sidebar, store: try store())
    let window = set.openWindow()
    let shown = try XCTUnwrap(window.currentNode)

    XCTAssertFalse(set.openLaunchHomepage(homepage))
    XCTAssertEqual(window.currentNode, shown)
    XCTAssertEqual(homepageRows(sidebar), [])
  }

  func testASavedSessionWithNoOpenTabKeepsTheEmptyWindow() throws {
    let sidebar = StubSidebar()
    let space = sidebar.addSpace(title: "Empty")
    let store = try store()
    store.save(WindowSessionState(frame: CGRect(x: 40, y: 80, width: 640, height: 440), space: space))
    let set = makeSet(sidebar, store: store)
    let window = set.openWindow()

    XCTAssertFalse(set.openLaunchHomepage(homepage))
    XCTAssertNil(window.currentNode)
    XCTAssertEqual(window.currentSpace, space)
    XCTAssertEqual(homepageRows(sidebar), [])
  }

  func testAWindowTheEngineQueuedForALinkComesFirst() {
    let sidebar = StubSidebar()
    let set = makeSet(sidebar)
    set.opensLinksInLittleArkt = { false }
    _ = set.host(for: EngineWindowRequest(kind: .startupURL, profile: EngineProfileID("default"),
                                          initialURL: URL(string: "https://link.test/")))

    XCTAssertFalse(set.openLaunchHomepage(homepage))
    XCTAssertEqual(homepageRows(sidebar), [])
    XCTAssertEqual(set.controllers.count, 1, "no extra window")
  }

  func testARunningFirstRunComesFirst() {
    let sidebar = StubSidebar()
    let set = makeSet(sidebar)
    let window = set.openWindow()
    window.presentOnboarding(services: FakeOnboardingServices(sidebar: sidebar, arcFound: false),
                             options: .init(mode: .firstRun, includesExtensions: false),
                             stage: CoreAnimationOnboardingStage())

    XCTAssertFalse(set.openLaunchHomepage(homepage), "the first run's end opens it")
    XCTAssertEqual(homepageRows(sidebar), [])
  }

  // MARK: Windows that never open it

  func testNewWindowAndPrivateWindowsNeverOpenIt() {
    for kind in [ShellWindowSet.WindowKind.regular, .blank, .incognito] {
      let sidebar = StubSidebar()
      let set = makeSet(sidebar)
      set.openWindow(opensFirstTab: false, kind: kind)

      XCTAssertFalse(set.openLaunchHomepage(homepage), "\(kind)")
      XCTAssertEqual(homepageRows(sidebar), [], "\(kind)")
    }
  }

  // MARK: Links that started the app (#1040)

  func testLinksThatStartedTheAppOpenInTheLaunchWindowInsteadOfTheHomepage() {
    let second = URL(string: "https://second.test/")!
    let sidebar = StubSidebar()
    let set = makeSet(sidebar)
    set.opensLinksInLittleArkt = { false }
    let window = set.openWindow()

    set.openLaunchPages(links: [page, second], homepage: homepage)

    XCTAssertEqual(todayURLs(window), [second, page], "each opens on top, as in a running app")
    XCTAssertEqual(set.controllers.count, 1, "no second window")
  }

  func testALaunchWithoutALinkThatOpensStillGetsTheHomepage() {
    for links in [[], [URL(string: "mailto:someone@example.com")!]] {
      let sidebar = StubSidebar()
      let set = makeSet(sidebar)
      let window = set.openWindow()

      set.openLaunchPages(links: links, homepage: homepage)

      XCTAssertEqual(todayURLs(window), [homepage])
      XCTAssertEqual(set.controllers.count, 1)
    }
  }

  func testALinkThatStartedTheAppKeepsTheFirstRunAndDropsItsHomepage() {
    let sidebar = StubSidebar()
    let set = makeSet(sidebar)
    let (window, _, onboarding) = firstRun(set, sidebar, homepage: homepage)

    set.openLaunchPages(links: [page], homepage: homepage)
    XCTAssertTrue(window.isShowingOnboarding, "the first run goes on over the tab")
    finish(onboarding)

    XCTAssertEqual(todayURLs(window), [ShellWindowController.blankPage, page])
    window.commandBar.hide()
  }

  // MARK: The end of the first run

  /// Stands in as the delegate of the command bar's panel, so that a test does not depend on which app has the keyboard
  /// focus (#1099): the bar stays open when the focus goes to something outside the test, and still hides when its own
  /// shell window takes it.
  @MainActor
  private final class OutsideFocusFilter: NSObject, NSWindowDelegate {
    private let bar: CommandBarController

    init(_ window: ShellWindowController) {
      bar = window.commandBar
      super.init()
      bar.panel.delegate = self
      NotificationCenter.default.addObserver(
        self, selector: #selector(shellWindowTookFocus), name: NSWindow.didBecomeKeyNotification, object: window.window)
    }

    @objc private func shellWindowTookFocus(_ notification: Notification) { bar.windowDidResignKey(notification) }

    func windowDidBecomeKey(_ notification: Notification) { bar.windowDidBecomeKey(notification) }
  }

  /// Opens the first run on a launch window. `homepage` nil: what the app passes when a queued window opened instead.
  private func firstRun(_ set: ShellWindowSet, _ sidebar: StubSidebar, homepage: URL?, arcFound: Bool = false,
                        extensions: Bool = false)
    -> (window: ShellWindowController, services: FakeOnboardingServices, onboarding: OnboardingController) {
    let run = startFirstRun(set, sidebar, homepage: homepage, arcFound: arcFound, extensions: extensions)
    spin { run.onboarding.flow.conditions.arc != .checking }
    return run
  }

  /// `firstRun` before the Arc check has ended; an async test awaits it, since `spin` would hold the main actor.
  private func startFirstRun(_ set: ShellWindowSet, _ sidebar: StubSidebar, homepage: URL?, arcFound: Bool = false,
                             extensions: Bool = false)
    -> (window: ShellWindowController, services: FakeOnboardingServices, onboarding: OnboardingController) {
    let window = set.primary ?? set.openWindow()
    focusFilters.append(OutsideFocusFilter(window))
    let services = FakeOnboardingServices(sidebar: sidebar, arcFound: arcFound)
    let onboarding = window.presentOnboarding(
      services: services, options: .init(mode: .firstRun, includesExtensions: extensions, homepage: homepage),
      stage: CoreAnimationOnboardingStage())
    schedule.install(on: onboarding)
    onboarding.confirmSkip = { answer in answer(true) }
    return (window, services, onboarding)
  }

  /// Ends the first run. Another app then takes the keyboard focus, which must not matter to any test (#1099).
  private func finish(_ onboarding: OnboardingController) {
    onboarding.view.onSkipSetup?()
    schedule.runAll()
    for set in sets { for controller in set.controllers { controller.commandBar.panel.resignKey() } }
  }

  private func spin(until condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(3)
    while !condition(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    XCTAssertTrue(condition())
  }

  private func todayURLs(_ window: ShellWindowController) -> [URL] {
    guard let space = window.currentSpace else { return [] }
    return window.sidebar.children(of: .today(space)).compactMap {
      if case .tab(_, let url, _)? = window.sidebar.node($0) { url } else { nil }
    }
  }

  func testTheFirstRunEndsOnTheHomepageInsteadOfABlankTab() {
    let sidebar = StubSidebar()
    let (window, _, onboarding) = firstRun(makeSet(sidebar), sidebar, homepage: homepage)
    finish(onboarding)

    XCTAssertEqual(todayURLs(window), [homepage])
    XCTAssertEqual(window.currentNode, homepageRows(sidebar).first)
    XCTAssertTrue(window.commandBar.isVisible, "open over the homepage")
    XCTAssertEqual(window.commandBar.barView.field.stringValue, "", "nothing to delete before typing")
    window.commandBar.hide()
  }

  /// The filter ignores only a loss to the outside: a shell window that takes the focus back still closes the bar.
  func testTheBarOverTheHomepageHidesWhenItsWindowTakesTheFocus() throws {
    let sidebar = StubSidebar()
    let (window, _, onboarding) = firstRun(makeSet(sidebar), sidebar, homepage: homepage)
    finish(onboarding)
    XCTAssertTrue(window.commandBar.isVisible, "fixture")

    try XCTUnwrap(window.window).becomeKey()

    XCTAssertFalse(window.commandBar.isVisible)
  }

  /// A first run that ended on a real homepage, fully loaded under the open command bar.
  private func landedOnLoadedHomepage() async throws
    -> (window: ShellWindowController, engine: FakeEngine, server: LoopbackServer, tab: TabID) {
    func page(_ title: String) -> LoopbackServer.Response {
      .init(mime: "text/html", body: Data("<title>\(title)</title><input autofocus>".utf8))
    }
    let server = try await LoopbackServer.start(routes: ["/home": page("Home"), "/typed": page("Typed")])
    let home = try XCTUnwrap(URL(string: "http://127.0.0.1:\(server.port)/home"))
    let sidebar = StubSidebar()
    let engine = FakeEngine()
    let set = ShellWindowSet(engine: engine, sidebar: sidebar, sessionStore: .ephemeral())
    sets.append(set)
    let (window, _, onboarding) = startFirstRun(set, sidebar, homepage: home)
    try await EngineContract.waitUntil(timeout: .seconds(10)) { onboarding.flow.conditions.arc != .checking }
    finish(onboarding)
    let tab = try XCTUnwrap(window.currentTab)
    try await waitForPage(home, in: tab, of: engine)
    return (window, engine, server, tab)
  }

  private func waitForPage(_ url: URL, in tab: TabID, of engine: FakeEngine) async throws {
    try await EngineContract.waitUntil(timeout: .seconds(10)) {
      engine.snapshot(of: tab)?.url == url && engine.snapshot(of: tab)?.isLoading == false
    }
  }

  /// A key press sent to the command bar's window only, to whatever has the focus there.
  private func press(_ characters: String, keyCode: UInt16 = 0, in window: ShellWindowController) throws {
    let panel = try XCTUnwrap(window.commandBar.barView.window)
    let event = try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber, context: nil,
      characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
    panel.sendEvent(event)
  }

  func testTypingOverTheHomepageGoesToTheBarAndReturnLoadsTheAddressInThatTab() async throws {
    let (window, engine, server, tab) = try await landedOnLoadedHomepage()
    defer { server.stop() }
    XCTAssertTrue(window.commandBar.isVisible, "the loaded page does not close it")

    let address = "http://127.0.0.1:\(server.port)/typed"
    for character in address { try press(String(character), in: window) }
    XCTAssertEqual(window.commandBar.barView.field.stringValue, address)
    try press("\r", keyCode: 36, in: window)

    try await waitForPage(try XCTUnwrap(URL(string: address)), in: tab, of: engine)
    XCTAssertFalse(window.commandBar.isVisible)
    XCTAssertEqual(window.currentTab, tab, "the same tab")
    XCTAssertEqual(todayURLs(window).count, 1, "no second tab")
  }

  func testEscapeLeavesTheHomepageVisible() async throws {
    let (window, engine, server, tab) = try await landedOnLoadedHomepage()
    defer { server.stop() }

    try press("\u{1b}", keyCode: 53, in: window)

    XCTAssertFalse(window.commandBar.isVisible)
    XCTAssertEqual(window.currentTab, tab)
    XCTAssertEqual(engine.snapshot(of: tab)?.url?.path, "/home")
    XCTAssertEqual(todayURLs(window).count, 1)
    XCTAssertFalse(window.rootView.card.isHidden)
  }

  func testAFirstRunWithAnImportEndsOnTheHomepageInTheFirstImportedSpace() {
    let sidebar = StubSidebar()
    let (window, services, onboarding) = firstRun(makeSet(sidebar), sidebar, homepage: homepage, arcFound: true)
    onboarding.performPrimary()                                           // Get started
    spin { onboarding.flow.importPhase == .ready }
    onboarding.performPrimary()                                           // Import now
    spin { services.importStarted }
    services.finishImport()
    spin { if case .imported = onboarding.flow.importPhase { true } else { false } }
    let imported = sidebar.spaceOrder
    finish(onboarding)

    XCTAssertEqual(sidebar.spaceOrder, imported, "no Space is added")
    XCTAssertEqual(window.currentSpace, imported.first)
    XCTAssertEqual(todayURLs(window).first, homepage)
    XCTAssertEqual(homepageRows(sidebar).count, 1)
    XCTAssertFalse(todayURLs(window).contains(ShellWindowController.blankPage))
    XCTAssertTrue(window.commandBar.isVisible, "open over the homepage")
    window.commandBar.hide()
  }

  func testTheChromeWebStoreOptionWins() throws {
    let sidebar = StubSidebar()
    let (window, _, onboarding) = firstRun(makeSet(sidebar), sidebar, homepage: homepage, extensions: true)
    onboarding.performPrimary()                                           // Get started
    onboarding.performEscape()                                            // Skip Make it yours
    onboarding.performEscape()                                            // Not now
    XCTAssertEqual(onboarding.flow.step, .extensions)
    try XCTUnwrap(onboarding.view.stepView?.option).onToggle?(true)
    finish(onboarding)

    XCTAssertEqual(todayURLs(window), [OnboardingController.Options.chromeWebStore])
    XCTAssertFalse(window.commandBar.isVisible, "nothing covers the store")
  }

  func testALinkFromAnotherAppDuringTheFirstRunKeepsTheHomepageOut() {
    let sidebar = StubSidebar()
    let set = makeSet(sidebar)
    let (window, _, onboarding) = firstRun(set, sidebar, homepage: homepage)
    set.openFromOtherApp([page])
    finish(onboarding)

    XCTAssertEqual(todayURLs(window), [ShellWindowController.blankPage, page], "as before")
    XCTAssertTrue(window.commandBar.isVisible, "over the blank tab")
    window.commandBar.hide()
  }

  func testALinkTheEngineOpensDuringTheFirstRunKeepsTheHomepageOut() {
    let sidebar = StubSidebar()
    let engine = InMemoryEngine()
    let set = ShellWindowSet(engine: engine, sidebar: sidebar, hostLookup: { [engine] in engine.host(of: $0) })
    sets.append(set)
    engine.windowHostProvider = { [unowned set] in set.host(for: $0) }
    let (window, _, onboarding) = firstRun(set, sidebar, homepage: homepage)
    engine.openEngineWindow(EngineWindowRequest(kind: .startupURL, profile: EngineProfileID("default"),
                                                initialURL: page))
    XCTAssertEqual(set.controllers.count, 1, "the launch window took it")
    finish(onboarding)

    XCTAssertTrue(todayURLs(window).contains(page))
    XCTAssertTrue(todayURLs(window).contains(ShellWindowController.blankPage), "as before")
    XCTAssertEqual(homepageRows(sidebar), [])
  }

  func testAFirstRunWithoutAHomepageEndsOnABlankTab() {
    let sidebar = StubSidebar()
    let (window, _, onboarding) = firstRun(makeSet(sidebar), sidebar, homepage: nil)
    finish(onboarding)

    XCTAssertEqual(todayURLs(window), [ShellWindowController.blankPage])
    XCTAssertTrue(window.commandBar.isVisible, "over the blank tab")
    window.commandBar.hide()
  }
}
