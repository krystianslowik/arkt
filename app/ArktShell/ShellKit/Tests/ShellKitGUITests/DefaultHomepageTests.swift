import AppKit
import EngineAPI
import EngineAPITestSupport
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
  private let schedule = ManualOnboardingSchedule()

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    suiteName = "DefaultHomepageTests.\(UUID().uuidString)"
  }

  override func tearDown() async throws {
    for set in sets { for controller in set.controllers { controller.close() } }
    sets = []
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

  // MARK: The end of the first run

  /// Opens the first run on a launch window. `homepage` nil: what the app passes when a queued window opened instead.
  private func firstRun(_ set: ShellWindowSet, _ sidebar: StubSidebar, homepage: URL?, arcFound: Bool = false,
                        extensions: Bool = false)
    -> (window: ShellWindowController, services: FakeOnboardingServices, onboarding: OnboardingController) {
    let window = set.primary ?? set.openWindow()
    let services = FakeOnboardingServices(sidebar: sidebar, arcFound: arcFound)
    let onboarding = window.presentOnboarding(
      services: services, options: .init(mode: .firstRun, includesExtensions: extensions, homepage: homepage),
      stage: CoreAnimationOnboardingStage())
    schedule.install(on: onboarding)
    onboarding.confirmSkip = { answer in answer(true) }
    spin { onboarding.flow.conditions.arc != .checking }
    return (window, services, onboarding)
  }

  private func finish(_ onboarding: OnboardingController) {
    onboarding.view.onSkipSetup?()
    schedule.runAll()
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
    XCTAssertFalse(window.commandBar.isVisible, "nothing covers the homepage")
    XCTAssertEqual(window.currentNode, homepageRows(sidebar).first)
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
