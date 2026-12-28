import AppKit
import CoreBridge
import EngineAPI
@testable import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// A window's extensions follow the profile it shows (#610): the panel, the command bar's Open Extension and the
/// install messages; every Space's profile opens at launch; a deleted profile leaves nothing. Space Home uses Default,
/// Office uses Work.
@MainActor
final class ProfileExtensionsWindowTests: XCTestCase {
  private var sets: [ShellWindowSet] = []

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  override func tearDown() async throws {
    for set in sets {
      for controller in set.controllers { controller.close() }
      set.closeAllForTesting()
    }
    sets = []
  }

  @MainActor
  private struct Fixture {
    let engine = InMemoryEngine()
    let source: ModelSidebarSource
    let set: ShellWindowSet
    let home: SpaceID, office: SpaceID
    let homeTab: NodeID, officeTab: NodeID
    let work: EngineProfileID

    init(offers: Bool, opensWork: Bool) throws {
      var sidebar = SidebarModel.Sidebar()
      let profile = try sidebar.addProfile(name: "Work")
      home = sidebar.addSpace(title: "Home")
      office = sidebar.addSpace(title: "Office", profile: profile)
      homeTab = try sidebar.addTab(url: EngineWorld.url("h"), title: "H", in: .today(home))
      officeTab = try sidebar.addTab(url: EngineWorld.url("w"), title: "W", in: .today(office))
      work = EngineProfileID(profile)
      source = ModelSidebarSource(sidebar: sidebar, now: { EngineWorld.now })
      engine.offersProfiles = offers
      if opensWork { engine.openProfiles.insert(work) }
      set = ShellWindowSet(engine: engine, sidebar: source, hostLookup: { [engine] in engine.host(of: $0) })
    }

    func install(_ id: String, _ name: String, in profile: EngineProfileID) {
      engine.inProfile(profile) {
        engine.installExtension(InstalledExtension(id: id, name: name), action: ExtensionAction(id: id, name: name))
      }
    }
  }

  private func make(offers: Bool = true, opensWork: Bool = true) throws -> Fixture {
    let fixture = try Fixture(offers: offers, opensWork: opensWork)
    sets.append(fixture.set)
    return fixture
  }

  // MARK: The panel and the command bar

  func testTheWindowShowsTheExtensionsOfTheProfileInFront() throws {
    let f = try make()
    let window = f.set.openWindow(opensFirstTab: false)
    window.activate(node: f.homeTab)
    XCTAssertTrue(window.shownExtensions === f.engine)
    XCTAssertEqual(window.profileOfExtensions, .default)
    window.activate(node: f.officeTab)
    XCTAssertTrue(window.shownExtensions === f.engine.extensions(of: f.work))
    XCTAssertEqual(window.profileOfExtensions, f.work, "Manage Extension... goes there")
    XCTAssertTrue(window.observedExtensions === window.shownExtensions, "and its changes are heard")
  }

  /// The product today: the Space has another profile, the engine only Default.
  func testWithoutProfilesEveryExtensionIsDefaults() throws {
    let f = try make(offers: false)
    let window = f.set.openWindow(opensFirstTab: false)
    window.activate(node: f.officeTab)
    XCTAssertTrue(window.shownExtensions === f.engine)
    XCTAssertEqual(window.profileOfExtensions, .default)
    XCTAssertNil(window.defaultProfileToName, "no text names a profile")
  }

  /// The question is about an extension of Work; another Space can be in front when it is answered.
  func testRemoveTakesTheExtensionOfTheProfileItAskedAbout() throws {
    let f = try make()
    let window = f.set.openWindow(opensFirstTab: false)
    window.activate(node: f.homeTab)
    window.activate(node: f.officeTab)
    f.install("a", "Notes", in: .default)
    f.install("a", "Notes", in: f.work)
    let shown = try XCTUnwrap(window.engineWindow)
    let action = try XCTUnwrap(window.shownExtensions?.extensionActions(in: shown).first)
    window.extensionsPanel?.presentRemoveSheet(for: action)
    let sheet = try XCTUnwrap(window.extensionsPanel?.removeSheet)
    sheet.onFinish?(false)
    XCTAssertEqual(f.engine.installedExtensions.map(\.id), ["a"], "Default keeps its own")
    XCTAssertEqual(f.engine.extensions(of: f.work)?.installedExtensions.map(\.id), [])
    sheet.dismiss()
  }

  func testAChangeOfProfileClosesTheQuestionAndRemovesNothing() throws {
    let f = try make()
    let window = f.set.openWindow(opensFirstTab: false)
    window.activate(node: f.homeTab)
    window.activate(node: f.officeTab)
    f.install("a", "Notes", in: .default)
    f.install("a", "Notes", in: f.work)
    let shown = try XCTUnwrap(window.engineWindow)
    let action = try XCTUnwrap(window.shownExtensions?.extensionActions(in: shown).first)
    window.extensionsPanel?.presentRemoveSheet(for: action)
    XCTAssertNotNil(window.extensionsPanel?.removeSheet)
    window.activate(node: f.homeTab)
    XCTAssertNil(window.extensionsPanel?.removeSheet)
    XCTAssertEqual(f.engine.installedExtensions.map(\.id), ["a"])
    XCTAssertEqual(f.engine.extensions(of: f.work)?.installedExtensions.map(\.id), ["a"])
  }

  // MARK: Install messages

  func testAnInstallIsToldInAWindowOfItsProfile() throws {
    let f = try make()
    let first = f.set.openWindow(opensFirstTab: false)
    first.activate(node: f.officeTab)
    let second = f.set.openWindow(opensFirstTab: false)
    second.activate(node: f.homeTab)
    f.install("a", "Notes", in: f.work)
    XCTAssertEqual(first.toasts.current?.text, "\u{201C}Notes\u{201D} added")
    XCTAssertNil(second.toasts.current)
  }

  func testAnInstallNamesItsProfileWhereNoWindowShowsIt() throws {
    let f = try make()
    let window = f.set.openWindow(opensFirstTab: false)
    window.activate(node: f.officeTab)
    window.activate(node: f.homeTab)
    f.install("a", "Notes", in: f.work)
    XCTAssertEqual(window.toasts.current?.text, "\u{201C}Notes\u{201D} added in Work")
  }

  // MARK: Launch

  func testTheProfilesOfTheSpacesOpenInTheBackground() async throws {
    let f = try make(opensWork: false)
    f.engine.heldProfiles = [f.work]
    let window = f.set.openWindow(opensFirstTab: false)
    window.activate(node: f.homeTab)
    var opened: [EngineProfileID] = []
    f.set.onProfileOpened = { opened.append($0) }
    f.set.openProfilesOfSpaces()
    XCTAssertEqual(window.currentNode, f.homeTab, "the launch went on")
    await suspendUntil("Work is asked for") { f.engine.waitingOpens(of: f.work) == 1 }
    f.engine.finishOpening(f.work)
    await suspendUntil("Work is followed") { opened == [f.work] }
    f.install("a", "Notes", in: f.work)
    XCTAssertEqual(window.toasts.current?.text, "\u{201C}Notes\u{201D} added in Work")
  }

  func testAProfileThatDoesNotOpenAtLaunchIsNamed() async throws {
    let f = try make(opensWork: false)
    f.engine.failingProfiles = [f.work]
    let window = f.set.openWindow(opensFirstTab: false)
    window.activate(node: f.homeTab)
    f.set.openProfilesOfSpaces()
    await suspendUntil("the message") { window.toasts.current != nil }
    XCTAssertEqual(window.toasts.current?.text, "The Work profile didn't open")
  }

  /// The message has one line, and what happened stands at its end.
  func testALongProfileNameLeavesRoomForWhatHappened() async throws {
    let f = try make(opensWork: false)
    try f.source.mutate { try $0.renameProfile(f.work.rawValue, to: "Research and long reading for the whole year") }
    f.engine.failingProfiles = [f.work]
    let window = f.set.openWindow(opensFirstTab: false)
    window.activate(node: f.homeTab)
    f.set.openProfilesOfSpaces()
    await suspendUntil("the message") { window.toasts.current != nil }
    XCTAssertEqual(window.toasts.current?.text, "The Research and long readi... profile didn't open")
  }

  /// Once for several at once, in a regular window even when a private one is in front.
  func testRefusedWindowsAreToldOnceAndNeverInAPrivateWindow() throws {
    let f = try make(opensWork: false)
    let window = f.set.openWindow(opensFirstTab: false)
    window.activate(node: f.homeTab)
    let privately = f.set.openWindow(opensFirstTab: false)
    privately.makeIncognito()
    let request = EngineWindowRequest(kind: .page, profile: f.work, initialURL: EngineWorld.url("a"))
    _ = f.set.host(for: request)
    let first = try XCTUnwrap(window.toasts.current)
    XCTAssertEqual(first.text, "The Work profile didn't open")
    XCTAssertFalse(f.set.tellThatWindowWasRefused(f.work), "the window says it already")
    XCTAssertNil(privately.toasts.current)
    window.toasts.dismiss()
    XCTAssertNil(window.toasts.current)
    _ = f.set.host(for: request)
    XCTAssertEqual(window.toasts.current?.text, first.text, "a later one is told again")
  }

  // MARK: Following

  /// The engine can open a profile itself, before anything here asks for it.
  func testAProfileThatIsOpenAlreadyIsFollowed() async throws {
    let launched = try make()
    launched.set.openProfilesOfSpaces()
    await suspendUntil("the launch") { launched.set.openedProfiles.contains(launched.work) }
    let read = try make()
    XCTAssertFalse(read.set.openedProfiles.contains(read.work))
    let isOpen = await read.set.openProfile(read.work)
    XCTAssertTrue(isOpen)
    XCTAssertTrue(read.set.openedProfiles.contains(read.work))
    let moved = try make()
    moved.set.openProfile(moved.work, onFailure: {}, then: {})
    XCTAssertTrue(moved.set.openedProfiles.contains(moved.work))
  }

  func testAProfileIsFollowedAfterTheWindowThatAskedCloses() async throws {
    let f = try make(opensWork: false)
    f.engine.heldProfiles = [f.work]
    weak var asked: ShellWindowController?
    autoreleasepool {
      let window = f.set.openWindow(opensFirstTab: false)
      window.activate(node: f.officeTab)
      asked = window
    }
    await suspendUntil("the question to the engine") { f.engine.waitingOpens(of: f.work) == 1 }
    autoreleasepool { asked?.close() }
    f.engine.finishOpening(f.work)
    await suspendUntil("the profile followed") { f.set.openedProfiles.contains(f.work) }
  }

  // MARK: The Space of a profile

  func testASpaceOfTheProfileComesToTheFront() throws {
    let f = try make()
    let window = f.set.openWindow(opensFirstTab: false)
    window.activate(node: f.officeTab)
    window.activate(node: f.homeTab)
    let shown = try XCTUnwrap(f.set.showSpace(of: f.work))
    XCTAssertEqual(window.currentSpace, f.office)
    XCTAssertEqual(shown, window.engineWindow)
    XCTAssertEqual(f.engine.profile(of: shown), f.work)
    XCTAssertNil(f.set.showSpace(of: EngineProfileID("none")))
    XCTAssertEqual(window.currentSpace, f.office, "without a Space nothing changes")
  }

  /// The engine opens an extension's page only in a window of the profile, so an empty Space gets one, in front.
  func testAnEmptySpaceGetsAnEngineWindowForAnExtensionsPage() throws {
    let f = try make()
    let window = f.set.openWindow(opensFirstTab: false)
    window.activate(node: f.homeTab)
    f.source.removeNode(f.officeTab)
    let shown = try XCTUnwrap(f.set.showSpace(of: f.work))
    XCTAssertEqual(window.currentSpace, f.office)
    XCTAssertEqual(f.engine.profile(of: shown), f.work)
    XCTAssertEqual(window.engineWindow, shown)
    XCTAssertEqual(f.set.showSpace(of: f.work), shown, "the same one again")
    XCTAssertTrue(f.set.beginDeleting(f.work.rawValue))
    XCTAssertFalse(f.engine.windowIDs.contains(shown), "nothing opened in it, and it would keep the profile")
    f.set.endDeleting(f.work.rawValue)
  }

  func testWithoutProfilesTheLaunchOpensNone() async throws {
    let f = try make(offers: false, opensWork: false)
    f.set.openProfilesOfSpaces()
    for _ in 0..<50 { await Task.yield() }
    XCTAssertEqual(f.engine.profileRequests, [])
  }

  // MARK: Questions in several windows

  func testTwoWindowsEachHaveTheirQuestion() throws {
    let f = try make()
    let old = try f.source.mutate { try $0.addProfile(name: "Old") }
    f.engine.openProfiles.insert(EngineProfileID(old))
    let mover = f.set.profileMover
    let one = f.set.openWindow(opensFirstTab: false), two = f.set.openWindow(opensFirstTab: false)
    var ends: [String] = []
    func ask(_ space: SpaceID, _ profile: String, _ window: ShellWindowController, _ name: String) {
      f.set.changeProfile(of: space, to: profile, on: window.window) { ends.append("\(name): \($0 ?? "ended")") }
    }
    ask(f.home, f.work.rawValue, one, "one")
    ask(f.office, old, two, "two")
    let first = try XCTUnwrap(mover.sheet(on: one.window)), second = try XCTUnwrap(mover.sheet(on: two.window))
    second.view.primaryButton.performClick(nil)
    waitUntil("Office changes") { f.source.space(f.office)?.profile == old }
    XCTAssertTrue(one.window?.attachedSheet === first.window)
    first.view.primaryButton.performClick(nil)
    waitUntil("Home changes") { f.source.space(f.home)?.profile == f.work.rawValue }
    XCTAssertEqual(ends, ["two: ended", "one: ended"])

    // The same Space: the first answer counts.
    ends = []
    ask(f.home, "default", one, "one")
    ask(f.home, old, two, "two")
    try XCTUnwrap(mover.sheet(on: one.window)).view.primaryButton.performClick(nil)
    waitUntil("Home changes back") { f.source.space(f.home)?.profile == "default" }
    XCTAssertNil(two.window?.attachedSheet)
    XCTAssertEqual(ends, ["two: ended", "one: ended"])

    // A window that closes takes its question with it.
    ends = []
    ask(f.home, old, one, "one")
    ask(f.office, "default", two, "two")
    two.window?.close()
    XCTAssertEqual(ends, ["two: ended"])
    XCTAssertNotNil(one.window?.attachedSheet)

    // The profile it asks about is being deleted.
    XCTAssertTrue(f.set.beginDeleting(old))
    XCTAssertNil(one.window?.attachedSheet)
    XCTAssertEqual(ends, ["two: ended", "one: The Old profile didn't open, so Home keeps its profile."])
    f.set.endDeleting(old)
  }

  /// Home was not Default's last Space when the other window asked; now its Favorites would close too.
  func testAQuestionWhoseTextNoLongerHoldsIsTakenBackAndTold() throws {
    let f = try make()
    let trips = try f.source.addSpace(title: "Trips")
    _ = try f.source.addTab(url: EngineWorld.url("t"), title: "T", in: .today(trips), at: nil)
    let favorite = try f.source.addTab(url: EngineWorld.url("f"), title: "F", in: .favorites(profile: "default"), at: 0)
    let one = f.set.openWindow(opensFirstTab: false), two = f.set.openWindow(opensFirstTab: false)
    one.activate(node: favorite)
    one.perform(.setProfile(f.work.rawValue), on: trips)
    two.perform(.setProfile(f.work.rawValue), on: f.home)
    let asked = try XCTUnwrap(f.set.profileMover.sheet(on: two.window))
    try XCTUnwrap(f.set.profileMover.sheet(on: one.window)).view.primaryButton.performClick(nil)
    waitUntil("Trips changes") { f.source.space(trips)?.profile == f.work.rawValue }
    let told = try XCTUnwrap(f.set.profileMover.sheet(on: two.window))
    XCTAssertFalse(told === asked)
    XCTAssertEqual(told.content.title, "The sidebar changed meanwhile, so Home keeps its profile.")
    XCTAssertEqual(f.source.space(f.home)?.profile, "default")
    told.view.primaryButton.performClick(nil)
    XCTAssertNil(two.window?.attachedSheet)
  }

  // MARK: Deleting

  /// The only engine window is the empty one made for Options: it closes, and the browser window stays.
  func testAWindowStaysWhenItsOnlyEngineWindowWasOfADeletedProfile() throws {
    let f = try make()
    let window = f.set.openWindow(opensFirstTab: false)
    f.source.removeNode(f.officeTab)
    let shown = try XCTUnwrap(f.set.showSpace(of: f.work))
    XCTAssertEqual(f.engine.windowIDs, [shown], "no page is open in Default")
    f.set.changeProfile(of: f.office, to: "default", on: window.window) { XCTAssertNil($0) }
    XCTAssertTrue(f.set.beginDeleting(f.work.rawValue))
    waitUntil("the engine window goes") { window.slots[f.work]?.window == nil }
    XCTAssertTrue(f.engine.windowIDs.isEmpty)
    XCTAssertFalse(window.isClosed)
    XCTAssertEqual(f.set.controllers.count, 1)
    f.set.endDeleting(f.work.rawValue)
    window.activate(node: f.homeTab)
    XCTAssertNotNil(window.engineTab(of: f.homeTab), "and opens pages as before")
  }

  func testTheCopiesForReopenClosedTabOfADeletedProfileClose() throws {
    let f = try make()
    let window = f.set.openWindow(opensFirstTab: false)
    window.activate(node: f.homeTab)
    window.activate(node: f.officeTab)
    let page = try XCTUnwrap(window.engineTab(of: f.officeTab))
    let own = try XCTUnwrap(window.engineTab(of: f.homeTab))
    let copy = try XCTUnwrap(window.park(page)), kept = try XCTUnwrap(window.park(own))
    XCTAssertTrue(f.set.beginDeleting(f.work.rawValue))
    XCTAssertNil(f.engine.snapshot(of: copy))
    XCTAssertEqual(window.parkedTabs, [kept], "Default's stay")
    f.set.endDeleting(f.work.rawValue)
  }

  func testAClosedLittleArktWindowOfADeletedProfileIsForgotten() throws {
    let f = try make()
    for profile in [EngineProfileID.default, f.work] {
      let little = try XCTUnwrap(f.set.openLittleArkt(url: EngineWorld.url("l"), profile: profile))
      little.closeTab(nil)
      little.finishMotion()
    }
    XCTAssertEqual(f.set.closedLittleArkts.map(\.profile), [.default, f.work], "the case under test")
    f.set.profileDeleted(f.work.rawValue)
    XCTAssertEqual(f.set.closedLittleArkts.map(\.profile), [.default])
  }

  // MARK: Texts

  func testAnIncognitoWindowNamesDefaultWhileThereAreProfiles() {
    XCTAssertEqual(PageNoticeView.sentence(of: .privateWindow(.incognito, profile: "Default")),
                   "Open a page and it shows up here. Incognito windows use the Default profile.")
    XCTAssertEqual(PageNoticeView.sentence(of: .privateWindow(.incognito)), "Open a page and it shows up here.")
  }

  func testOnlyIncognitoWindowsNameDefaultAndOnlyWithProfiles() throws {
    let plain = "Open a page and it shows up here."
    for (offers, incognito, sentence) in [(true, true, plain + " Incognito windows use the Default profile."),
                                          (true, false, plain), (false, true, plain)] {
      let f = try make(offers: offers)
      let window = f.set.openWindow(opensFirstTab: false)
      if incognito { window.makeIncognito() } else { window.makeBlank() }
      let notice = try XCTUnwrap(window.rootView.card.pageOverlayView as? PageNoticeView)
      XCTAssertEqual(notice.sentenceLabel.stringValue, sentence)
    }
  }
}
