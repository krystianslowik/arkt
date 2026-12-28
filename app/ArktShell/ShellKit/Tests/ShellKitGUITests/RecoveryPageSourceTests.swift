import AppKit
import EngineAPI
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// Exercises the window set's shell-owned record boundary, not the engine's crash flag transport.
@MainActor
final class RecoveryPageSourceTests: XCTestCase {
  private func page(_ path: String, source: NodeID) -> ShellRecoveryPage {
    ShellRecoveryPage(title: path, url: URL(string: "https://example.invalid/\(path)")!,
                      kind: .peek, sourceNode: source)
  }

  func testRestoresLastPeekPerSourceAndKeepsBothPagesAlive() throws {
    _ = NSApplication.shared
    let engine = InMemoryEngine()
    let sidebar = StubSidebar()
    let space = sidebar.addSpace(title: "Test")
    let first = sidebar.addTab(url: URL(string: "https://example.invalid/a")!, title: "A", in: .today(space))
    let second = sidebar.addTab(url: URL(string: "https://example.invalid/b")!, title: "B", in: .today(space))
    let records = RecordingRecoveryPages([page("old", source: first), page("second", source: second),
                                          page("new", source: first)])
    engine.crashedSession.simulateCrashedExit()
    let set = ShellWindowSet(engine: engine, sidebar: sidebar, recoveryPageSource: records)
    let host = set.openWindow()
    host.window?.isReleasedWhenClosed = false
    host.peek.animator.drivesDisplayLink = false
    defer { host.close() }
    set.beginSessionRecovery(engine.crashedSession)
    let panel = try XCTUnwrap(host.rootView.subviews.compactMap { $0 as? RestorePagesView }.first)
    panel.restorePressed()
    host.peek.animator.settleNow()
    host.activate(node: first)
    let firstPeek = try XCTUnwrap(host.peek.session)
    XCTAssertEqual(firstPeek.source, host.currentTab)
    XCTAssertEqual(engine.snapshot(of: firstPeek.tab)?.url?.path, "/new")
    host.peek.animator.settleNow()
    host.activate(node: second)
    let secondPeek = try XCTUnwrap(host.peek.session)
    XCTAssertEqual(secondPeek.source, host.currentTab)
    XCTAssertEqual(engine.snapshot(of: secondPeek.tab)?.url?.path, "/second")
    XCTAssertNotEqual(firstPeek.tab, secondPeek.tab)
    XCTAssertNotNil(engine.snapshot(of: firstPeek.tab))
    XCTAssertEqual(host.peek.hiddenPeeks[firstPeek.source]?.tab, firstPeek.tab)
    XCTAssertEqual(engine.crashedSession.dismissals, 1)
  }

  func testRoutesToRegularWindowShowingSourceInsteadOfOfferHost() throws {
    _ = NSApplication.shared
    let engine = InMemoryEngine()
    let sidebar = StubSidebar()
    let space = sidebar.addSpace(title: "Test")
    let first = sidebar.addTab(url: URL(string: "https://example.invalid/a")!, title: "A", in: .today(space))
    let second = sidebar.addTab(url: URL(string: "https://example.invalid/b")!, title: "B", in: .today(space))
    let records = RecordingRecoveryPages([page("peek", source: second)])
    engine.crashedSession.simulateCrashedExit()
    let set = ShellWindowSet(engine: engine, sidebar: sidebar, recoveryPageSource: records)
    let host = set.openWindow()
    let other = set.openWindow(opensFirstTab: false)
    host.window?.isReleasedWhenClosed = false
    other.window?.isReleasedWhenClosed = false
    defer { host.close(); other.close() }
    host.activate(node: first)
    other.activate(node: second)
    let source = try XCTUnwrap(other.currentTab)
    set.beginSessionRecovery(engine.crashedSession)
    let owner = try XCTUnwrap([host, other].first { $0.rootView.subviews.contains { $0 is RestorePagesView } })
    try XCTUnwrap(owner.rootView.subviews.compactMap { $0 as? RestorePagesView }.first).restorePressed()
    XCTAssertEqual(other.peek.session?.source, source)
    XCTAssertEqual(other.peek.session.flatMap { engine.snapshot(of: $0.tab)?.url }?.path, "/peek")
    XCTAssertNil(host.peek.session)
    XCTAssertEqual(engine.crashedSession.dismissals, 1)
  }

  func testLiveAndHiddenPeekAreNotReplaced() throws {
    _ = NSApplication.shared
    for hidden in [false, true] {
      let engine = InMemoryEngine()
      let sidebar = StubSidebar()
      let space = sidebar.addSpace(title: "Test")
      let first = sidebar.addTab(url: URL(string: "https://example.invalid/a")!, title: "A", in: .today(space))
      let second = sidebar.addTab(url: URL(string: "https://example.invalid/b")!, title: "B", in: .today(space))
      let records = RecordingRecoveryPages([page("recovered", source: first)])
      engine.crashedSession.simulateCrashedExit()
      let set = ShellWindowSet(engine: engine, sidebar: sidebar, recoveryPageSource: records)
      let host = set.openWindow()
      host.window?.isReleasedWhenClosed = false
      host.peek.animator.drivesDisplayLink = false
      defer { host.close() }
      host.activate(node: first)
      let source = try XCTUnwrap(host.currentTab)
      host.peek.open(URL(string: "https://example.invalid/live")!, from: source)
      let existing = try XCTUnwrap(host.peek.session)
      host.peek.animator.settleNow()
      if hidden { host.activate(node: second) }
      set.beginSessionRecovery(engine.crashedSession)
      let panel = try XCTUnwrap(host.rootView.subviews.compactMap { $0 as? RestorePagesView }.first)
      panel.restorePressed()
      let preservedTab = hidden ? host.peek.hiddenPeeks[source]?.tab : host.peek.session?.tab
      XCTAssertEqual(preservedTab, existing.tab)
      XCTAssertEqual(engine.snapshot(of: existing.tab)?.url?.path, "/live")
      XCTAssertNotNil(panel.superview)
      XCTAssertEqual(engine.crashedSession.dismissals, 0)
    }
  }

  func testPartialFailureRollsBackAndRetryRestoresBoth() throws {
    _ = NSApplication.shared
    let engine = InMemoryEngine()
    let sidebar = StubSidebar()
    let space = sidebar.addSpace(title: "Test")
    let first = sidebar.addTab(url: URL(string: "https://example.invalid/a")!, title: "A", in: .today(space))
    let second = sidebar.addTab(url: URL(string: "https://example.invalid/b")!, title: "B", in: .today(space))
    let records = RecordingRecoveryPages([page("one", source: first), page("two", source: second),
      ShellRecoveryPage(title: "Window", url: URL(string: "https://example.invalid/little")!, kind: .littleArkt)])
    engine.crashedSession.simulateCrashedExit()
    let set = ShellWindowSet(engine: engine, sidebar: sidebar, recoveryPageSource: records)
    let host = set.openWindow()
    host.window?.isReleasedWhenClosed = false
    host.peek.animator.drivesDisplayLink = false
    defer { set.littleArkts.forEach { $0.window.close() }; host.close() }
    set.beginSessionRecovery(engine.crashedSession)
    let panel = try XCTUnwrap(host.rootView.subviews.compactMap { $0 as? RestorePagesView }.first)
    engine.unavailableContentURLs = [records.pages[1].url]
    panel.restorePressed()
    XCTAssertNil(host.peek.session)
    XCTAssertTrue(host.peek.hiddenPeeks.isEmpty)
    XCTAssertTrue(set.littleArkts.isEmpty)
    XCTAssertEqual(engine.crashedSession.dismissals, 0)
    engine.unavailableContentURLs = []
    panel.restorePressed()
    XCTAssertEqual(host.peek.hiddenPeeks.count, 1)
    XCTAssertNotNil(host.peek.session)
    XCTAssertEqual(set.littleArkts.count, 1)
    XCTAssertEqual(engine.crashedSession.dismissals, 1)
  }

  func testOfferSnapshotPrecedesBeginEvenAfterSourceChanges() throws {
    _ = NSApplication.shared
    let engine = InMemoryEngine()
    let old = ShellRecoveryPage(title: "Old", url: URL(string: "https://example.invalid/old")!, kind: .littleArkt)
    let records = RecordingRecoveryPages([old])
    engine.crashedSession.simulateCrashedExit()
    let set = ShellWindowSet(engine: engine, sidebar: StubSidebar.sample(), recoveryPageSource: records)
    records.pages = []
    let host = set.openWindow()
    host.window?.isReleasedWhenClosed = false
    defer { host.close() }
    set.beginSessionRecovery(engine.crashedSession)
    let panel = try XCTUnwrap(host.rootView.subviews.compactMap { $0 as? RestorePagesView }.first)
    XCTAssertTrue(panel.rowLabels.contains { $0.stringValue.contains("Old") })
  }

  // MARK: Profiles (#101)

  private struct ProfileWorld {
    let engine: InMemoryEngine
    let work = EngineProfileID("work")
    let records: RecordingRecoveryPages, set: ShellWindowSet, host: ShellWindowController
    let sidebar: StubSidebar, home: SpaceID
    let row: NodeID, little: ShellRecoveryPage, peek: ShellRecoveryPage
  }

  /// After a crash: a Little Arkt page of Work, a Peek of a row in Work and a Little Arkt page of Default. Work opens
  /// only when `finishOpening` says so. `morePeeks`: also one of another row in Work and one of a row in Default.
  private func crashedWithProfiles(morePeeks: Bool = false) throws -> ProfileWorld {
    _ = NSApplication.shared
    let sidebar = StubSidebar()
    sidebar.profileNames = ["default": "Default", "work": "Work"]
    let home = sidebar.addSpace(title: "Home")
    let plainRow = sidebar.addTab(url: URL(string: "https://example.invalid/home")!, title: "Home", in: .today(home))
    let office = sidebar.addSpace(title: "Office", profile: "work", theme: StubSidebar.defaultTheme)
    let row = sidebar.addTab(url: URL(string: "https://example.invalid/row")!, title: "Row", in: .today(office))
    let secondRow = sidebar.addTab(url: URL(string: "https://example.invalid/second")!, title: "Second",
                                   in: .today(office))
    let little = ShellRecoveryPage(title: "Little", url: URL(string: "https://example.invalid/little")!,
                                   kind: .littleArkt, profile: EngineProfileID("work"))
    let peek = page("peek", source: row)
    let records = RecordingRecoveryPages([little, peek, ShellRecoveryPage(
      title: "Plain", url: URL(string: "https://example.invalid/plain")!, kind: .littleArkt)]
      + (morePeeks ? [page("peek-second", source: secondRow), page("peek-home", source: plainRow)] : []))
    let engine = InMemoryEngine()
    engine.heldProfiles = [EngineProfileID("work")]
    engine.crashedSession.simulateCrashedExit()
    let set = ShellWindowSet(engine: engine, sidebar: sidebar, recoveryPageSource: records)
    set.littleArktConfigure = { $0.drivesDisplayLink = false }
    let host = set.openWindow()
    host.window?.isReleasedWhenClosed = false
    host.peek.animator.drivesDisplayLink = false
    set.beginSessionRecovery(engine.crashedSession)
    try XCTUnwrap(host.rootView.subviews.compactMap { $0 as? RestorePagesView }.first).restorePressed()
    return ProfileWorld(engine: engine, records: records, set: set, host: host, sidebar: sidebar, home: home, row: row,
                        little: little, peek: peek)
  }

  private func close(_ world: ProfileWorld) {
    world.set.littleArkts.forEach { $0.window.close() }
    world.host.close()
  }

  func testPagesOfAnotherProfileComeBackInItOnceItIsOpen() async throws {
    let world = try crashedWithProfiles()
    defer { close(world) }
    XCTAssertEqual(world.engine.crashedSession.dismissals, 1)
    XCTAssertEqual(world.set.littleArkts.map(\.profile), [.default], "Default's page does not wait")
    XCTAssertTrue(world.records.pages.contains(world.little) && world.records.pages.contains(world.peek),
                  "a crash while Work opens still finds them")
    await suspendUntil("the question to the engine") { world.engine.waitingOpens(of: world.work) > 0 }
    world.engine.finishOpening(world.work)
    await suspendUntil("the pages") { world.set.littleArkts.count == 2 && world.host.peek.session != nil }
    let little = try XCTUnwrap(world.set.littleArkts.first { $0.profile == world.work })
    XCTAssertEqual(world.engine.profile(of: try XCTUnwrap(little.engineWindow)), world.work)
    XCTAssertEqual(world.host.currentNode, world.row)
    let peek = try XCTUnwrap(world.host.peek.session?.tab)
    XCTAssertEqual(world.engine.snapshot(of: peek)?.window.map(world.engine.profile(of:)), world.work)
    XCTAssertEqual(world.records.pages.count, 3)
    XCTAssertEqual(world.records.pages.first { $0.url == world.little.url }?.profile, world.work, "saved with it")
  }

  func testPagesOfAProfileThatDoesNotOpenCanBeReopened() async throws {
    let world = try crashedWithProfiles()
    defer { close(world) }
    var archived: [UUID: String] = [:]
    world.set.onLittleArktArchive = { let id = UUID(); archived[id] = $0.title; return id }
    world.set.onLittleArktTakeBack = { archived.removeValue(forKey: $0) != nil }
    await suspendUntil("the question to the engine") { world.engine.waitingOpens(of: world.work) > 0 }
    world.engine.finishOpening(world.work, succeeds: false)
    await suspendUntil("the notice") { world.host.toasts.current?.text == "The Work profile didn't open" }
    XCTAssertEqual(world.set.littleArkts.map(\.profile), [.default], "they never open in another profile")
    XCTAssertEqual(world.records.pages.map(\.url.path), ["/plain"])
    XCTAssertEqual(archived.values.sorted(), ["Little", "peek"], "as closed Little Arkt windows are")
    XCTAssertTrue(world.set.canReopenClosedLittleArkt)
    world.set.reopenClosedLittleArkt()
    await suspendUntil("the window") { world.set.littleArkts.count == 2 }
    XCTAssertEqual(world.set.littleArkts.last?.profile, world.work)
    XCTAssertEqual(archived.count, 1, "its entry goes")
  }

  /// Each takes the place of the one before, and none becomes a window; one the user opened stays.
  func testEveryPeekOfAnotherProfileComesBackAsAPeek() async throws {
    let world = try crashedWithProfiles(morePeeks: true)
    defer { close(world) }
    XCTAssertEqual(world.host.peek.recoveryTabs.count, 1, "Default's")
    await suspendUntil("the question to the engine") { world.engine.waitingOpens(of: world.work) > 0 }
    world.engine.finishOpening(world.work)
    await suspendUntil("the pages") { world.records.pages.count == 5 && world.set.littleArkts.count == 2 }
    XCTAssertEqual(world.host.peek.recoveryTabs.count, 3)
    XCTAssertEqual(world.set.littleArkts.count, 2, "the two Little Arkt pages")
  }

  func testAPeekTheUserOpenedMeanwhileStays() async throws {
    let world = try crashedWithProfiles()
    defer { close(world) }
    await suspendUntil("the question to the engine") { world.engine.waitingOpens(of: world.work) > 0 }
    world.host.peek.open(URL(string: "https://example.invalid/mine")!, from: try XCTUnwrap(world.host.currentTab))
    let mine = try XCTUnwrap(world.host.peek.session)
    world.engine.finishOpening(world.work)
    await suspendUntil("the pages") { world.set.littleArkts.count == 3 }
    XCTAssertEqual(world.host.peek.session, mine)
    XCTAssertEqual(world.set.littleArkts.filter { $0.profile == world.work }.count, 2)
  }

  /// The row went to a Space of Default while Work opened: the page keeps Work's sign-ins, in a window of its own.
  func testAPeekWhoseRowChangedItsProfileKeepsItsOwn() async throws {
    let world = try crashedWithProfiles()
    defer { close(world) }
    await suspendUntil("the question to the engine") { world.engine.waitingOpens(of: world.work) > 0 }
    world.sidebar.moveNode(world.row, to: .today(world.home), at: 0)
    world.engine.finishOpening(world.work)
    await suspendUntil("the pages") { world.set.littleArkts.count == 3 }
    XCTAssertNil(world.host.peek.session)
    let urls = world.set.littleArkts.filter { $0.profile == world.work }.compactMap(\.shownTab)
      .compactMap { world.engine.snapshot(of: $0)?.url }
    XCTAssertEqual(Set(urls), [world.little.url, world.peek.url])
  }

  /// A quit while Work still opens: its pages go to the Archive, as the page of an open Little Arkt window does.
  func testAQuitArchivesPagesThatWaitForTheirProfile() async throws {
    let world = try crashedWithProfiles()
    defer { close(world) }
    var archived: [UUID: String] = [:]
    world.set.onLittleArktArchive = { let id = UUID(); archived[id] = $0.title; return id }
    world.set.onLittleArktTakeBack = { archived.removeValue(forKey: $0) != nil }
    await suspendUntil("the question to the engine") { world.engine.waitingOpens(of: world.work) > 0 }
    XCTAssertTrue(world.set.hasPagesLostByQuit)
    world.set.archiveLittleArktsForTermination()
    world.set.archiveLittleArktsForTermination()
    XCTAssertTrue(Set(archived.values).isSuperset(of: ["Little", "peek"]))
    XCTAssertEqual(archived.count, 3, "once each")
    let waiting = world.records.pages.filter { $0.url == world.little.url || $0.url == world.peek.url }
    XCTAssertEqual(Set(waiting.map { $0.archiveEntry.flatMap { archived[$0] } }), ["Little", "peek"],
                   "the saved list names the entries, so that a launch does not offer them twice")

    world.set.takeBackLittleArktsAfterCancelledQuit()
    XCTAssertTrue(archived.isEmpty)

    // Work opens while a leave-site question holds the quit: the pages wait until it is cancelled.
    world.set.archiveLittleArktsForTermination()
    world.engine.finishOpening(world.work)
    for _ in 0..<100 { await Task.yield() }
    XCTAssertEqual(archived.count, 3)
    XCTAssertEqual(world.set.littleArkts.count, 1)
    XCTAssertNil(world.host.peek.session)
    world.set.takeBackLittleArktsAfterCancelledQuit()
    XCTAssertTrue(archived.isEmpty)
    XCTAssertEqual(world.set.littleArkts.count, 2)
    XCTAssertNotNil(world.host.peek.session)
  }

  /// A restored Peek the user is closing is not kept behind its row.
  func testAClosingPeekMakesWayByClosing() async throws {
    let world = try crashedWithProfiles(morePeeks: true)
    defer { close(world) }
    let first = try XCTUnwrap(world.host.peek.session?.tab)
    world.host.peek.animator.settleNow()
    world.host.peek.close(.control)
    XCTAssertTrue(world.host.peek.isClosing)
    world.host.peek.hideRecoveryTab(first)
    XCTAssertNil(world.host.peek.session)
    XCTAssertTrue(world.host.peek.hiddenPeeks.isEmpty)

    // The pages of Work wait for an answer, and that wait would keep the windows after the test.
    await suspendUntil("the question to the engine") { world.engine.waitingOpens(of: world.work) > 0 }
    world.engine.finishOpening(world.work, succeeds: false)
    await suspendUntil("the notice") { world.host.toasts.current?.text == "The Work profile didn't open" }
  }

  func testRecordsOpenNavigationTitleAndCloseButNotPrivatePages() throws {
    _ = NSApplication.shared
    let engine = InMemoryEngine()
    let sidebar = StubSidebar()
    let space = sidebar.addSpace(title: "Test")
    let node = sidebar.addTab(url: URL(string: "https://example.invalid/source")!, title: "Source", in: .today(space))
    let other = sidebar.addTab(url: URL(string: "https://example.invalid/other")!, title: "Other", in: .today(space))
    let records = RecordingRecoveryPages([])
    let set = ShellWindowSet(engine: engine, sidebar: sidebar, recoveryPageSource: records)
    let host = set.openWindow()
    host.window?.isReleasedWhenClosed = false
    host.peek.animator.drivesDisplayLink = false
    defer { set.littleArkts.forEach { $0.window.close() }; host.close() }
    host.activate(node: node)
    host.peek.open(URL(string: "https://example.invalid/peek")!, from: try XCTUnwrap(host.currentTab))
    let peek = try XCTUnwrap(host.peek.session?.tab)
    let little = set.openLittleArkt(url: URL(string: "https://example.invalid/little")!)
    let littleTab = try XCTUnwrap(little.shownTab)
    XCTAssertEqual(records.pages.count, 2)
    XCTAssertEqual(records.pages.filter { $0.kind == .peek }.count, 1)
    XCTAssertEqual(records.pages.filter { $0.kind == .littleArkt }.count, 1)
    XCTAssertEqual(records.pages.first(where: { $0.kind == .peek })?.sourceNode, node)
    host.peek.animator.settleNow()
    let writesBeforeHide = records.writes
    host.activate(node: other)
    XCTAssertEqual(records.writes, writesBeforeHide)
    XCTAssertEqual(host.peek.hiddenPeeks.count, 1)
    engine.navigate(peek, to: URL(string: "https://example.invalid/hidden")!)
    engine.setDocumentTitle(peek, "Hidden")
    XCTAssertEqual(records.pages.first(where: { $0.kind == .peek })?.title, "Hidden")
    XCTAssertEqual(records.pages.first(where: { $0.kind == .peek })?.url.path, "/hidden")
    XCTAssertEqual(records.pages.first(where: { $0.kind == .peek })?.sourceNode, node)
    host.activate(node: node)
    host.peek.animator.settleNow()
    engine.navigate(peek, to: URL(string: "https://example.invalid/next")!)
    engine.setDocumentTitle(peek, "Next")
    engine.navigate(littleTab, to: URL(string: "https://example.invalid/later")!)
    engine.setDocumentTitle(littleTab, "Later")
    XCTAssertEqual(records.pages.first(where: { $0.kind == .peek })?.url.path, "/next")
    XCTAssertEqual(records.pages.first(where: { $0.kind == .peek })?.title, "Next")
    XCTAssertEqual(records.pages.first(where: { $0.kind == .littleArkt })?.url.path, "/later")
    XCTAssertEqual(records.pages.first(where: { $0.kind == .littleArkt })?.title, "Later")
    let before = records.pages
    for mode in [ShellWindowSet.WindowKind.blank, .incognito] {
      let window = set.openWindow(opensFirstTab: true, kind: mode)
      window.window?.isReleasedWhenClosed = false
      if let tab = window.currentTab { engine.navigate(tab, to: URL(string: "https://example.invalid/private")!) }
      window.close()
    }
    XCTAssertEqual(records.pages, before)
    host.peek.close(.control)
    host.peek.animator.settleNow()
    XCTAssertFalse(records.pages.contains { $0.kind == .peek })
    little.window.close()
    XCTAssertTrue(records.pages.isEmpty)
  }

  func testHiddenPeekClosesAndUnchangedMetadataDoesNotWrite() throws {
    _ = NSApplication.shared
    let engine = InMemoryEngine()
    let sidebar = StubSidebar()
    let space = sidebar.addSpace(title: "Test")
    let first = sidebar.addTab(url: URL(string: "https://example.invalid/a")!, title: "A", in: .today(space))
    let second = sidebar.addTab(url: URL(string: "https://example.invalid/b")!, title: "B", in: .today(space))
    let records = RecordingRecoveryPages([])
    let set = ShellWindowSet(engine: engine, sidebar: sidebar, recoveryPageSource: records)
    let host = set.openWindow()
    host.window?.isReleasedWhenClosed = false
    host.peek.animator.drivesDisplayLink = false
    defer { host.close() }
    host.activate(node: first)
    host.peek.open(URL(string: "https://example.invalid/peek")!, from: try XCTUnwrap(host.currentTab))
    let tab = try XCTUnwrap(host.peek.session?.tab)
    engine.setDocumentTitle(tab, "Title")
    let writes = records.writes
    engine.setDocumentTitle(tab, "Title")
    XCTAssertEqual(records.writes, writes)
    host.peek.animator.settleNow()
    host.activate(node: second)
    XCTAssertEqual(records.pages.first?.sourceNode, first)
    engine.closeTab(tab, mode: .skipUnloadHandlers)
    XCTAssertTrue(records.pages.isEmpty)
  }

  func testLaunchOfferIsCapturedBeforeLiveWritesAndDismissesOnce() throws {
    _ = NSApplication.shared
    let engine = InMemoryEngine()
    let old = ShellRecoveryPage(title: "Old", url: URL(string: "https://example.invalid/old")!, kind: .littleArkt)
    let records = RecordingRecoveryPages([old])
    engine.crashedSession.simulateCrashedExit()
    let set = ShellWindowSet(engine: engine, sidebar: StubSidebar.sample(), recoveryPageSource: records)
    set.beginSessionRecovery(engine.crashedSession)
    let little = set.openLittleArkt(url: URL(string: "https://example.invalid/live")!)
    let host = set.openWindow()
    host.window?.isReleasedWhenClosed = false
    defer { little.window.close(); host.close() }
    let panel = try XCTUnwrap(host.rootView.subviews.compactMap { $0 as? RestorePagesView }.first)
    XCTAssertTrue(panel.rowLabels.contains { $0.stringValue.contains("Old") })
    XCTAssertEqual(records.pages, [old])
    XCTAssertEqual(engine.crashedSession.dismissals, 0)
    panel.dismissPressed()
    panel.dismissPressed()
    XCTAssertEqual(engine.crashedSession.dismissals, 1)
  }

  // Shell contract only: reuse the record store and model #803's persistent marker on a fresh fake engine.
  // This does not exercise a Chromium or database roundtrip; persistence has its own reopen test.
  func testUnansweredOfferSurvivesLiveChangesAndCleanQuitAcrossLaunches() throws {
    _ = NSApplication.shared
    let sidebar = StubSidebar()
    let space = sidebar.addSpace(title: "Test")
    let node = sidebar.addTab(url: URL(string: "https://example.invalid/source")!, title: "Source", in: .today(space))
    let crashed = [page("crashed-peek", source: node),
      ShellRecoveryPage(title: "Crashed window", url: URL(string: "https://example.invalid/crashed-window")!,
                        kind: .littleArkt)]
    let records = RecordingRecoveryPages(crashed)
    let firstEngine = InMemoryEngine()
    firstEngine.crashedSession.simulateCrashedExit()
    let first = ShellWindowSet(engine: firstEngine, sidebar: sidebar, recoveryPageSource: records)
    let host = first.openWindow()
    host.window?.isReleasedWhenClosed = false
    host.peek.animator.drivesDisplayLink = false
    first.beginSessionRecovery(firstEngine.crashedSession)
    let offer = try XCTUnwrap(host.rootView.subviews.compactMap { $0 as? RestorePagesView }.first)
    XCTAssertTrue(offer.rowLabels.contains { $0.stringValue.contains("crashed-peek") })
    XCTAssertTrue(offer.rowLabels.contains { $0.stringValue.contains("Crashed window") })
    host.activate(node: node)
    host.peek.open(URL(string: "https://example.invalid/live-peek")!, from: try XCTUnwrap(host.currentTab))
    let little = first.openLittleArkt(url: URL(string: "https://example.invalid/live-window")!)
    let liveTab = try XCTUnwrap(little.shownTab)
    firstEngine.navigate(liveTab, to: URL(string: "https://example.invalid/changed")!)
    XCTAssertEqual(firstEngine.crashedSession.dismissals, 0)
    XCTAssertEqual(records.pages, crashed, "Live events must not overwrite the unanswered snapshot")
    first.finishSessionRecovery(cleanQuit: true)
    XCTAssertEqual(records.pages, crashed, "A clean quit must not clear the unanswered snapshot")
    XCTAssertEqual(firstEngine.crashedSession.dismissals, 0)
    little.window.close()
    host.close()

    let secondEngine = InMemoryEngine()
    secondEngine.crashedSession.simulateCrashedExit() // #803 retains the unanswered marker across launch.
    let second = ShellWindowSet(engine: secondEngine, sidebar: sidebar, recoveryPageSource: records)
    let nextHost = second.openWindow()
    nextHost.window?.isReleasedWhenClosed = false
    defer { second.littleArkts.forEach { $0.window.close() }; nextHost.close() }
    second.beginSessionRecovery(secondEngine.crashedSession)
    XCTAssertTrue(secondEngine.crashedSession.lastSessionCrashed)
    XCTAssertEqual(secondEngine.crashedSession.dismissals, 0)
    let repeated = try XCTUnwrap(nextHost.rootView.subviews.compactMap { $0 as? RestorePagesView }.first)
    XCTAssertTrue(repeated.rowLabels.contains { $0.stringValue.contains("crashed-peek") })
    XCTAssertTrue(repeated.rowLabels.contains { $0.stringValue.contains("Crashed window") })
    repeated.restorePressed()
    XCTAssertEqual(secondEngine.crashedSession.dismissals, 1)
    XCTAssertEqual(nextHost.peek.session.flatMap { secondEngine.snapshot(of: $0.tab)?.url?.path }, "/crashed-peek")
    XCTAssertEqual(second.littleArkts.count, 1)
  }

  func testUnansweredOfferIsNotClearedByCleanQuitWithoutLiveWrites() throws {
    _ = NSApplication.shared
    let engine = InMemoryEngine()
    engine.crashedSession.simulateCrashedExit()
    let old = ShellRecoveryPage(title: "Old", url: URL(string: "https://example.invalid/old")!, kind: .littleArkt)
    let records = RecordingRecoveryPages([old])
    let set = ShellWindowSet(engine: engine, sidebar: StubSidebar.sample(), recoveryPageSource: records)
    let host = set.openWindow()
    host.window?.isReleasedWhenClosed = false
    defer { host.close() }
    set.beginSessionRecovery(engine.crashedSession)
    _ = try XCTUnwrap(host.rootView.subviews.compactMap { $0 as? RestorePagesView }.first)
    XCTAssertEqual(engine.crashedSession.dismissals, 0)
    set.finishSessionRecovery(cleanQuit: true)
    XCTAssertEqual(records.pages, [old])
    XCTAssertEqual(engine.crashedSession.dismissals, 0)
  }

  func testPreOfferChangesAndCancelledQuitPreserveCrashedRecords() throws {
    _ = NSApplication.shared
    let engine = InMemoryEngine()
    engine.crashedSession.simulateCrashedExit()
    let old = ShellRecoveryPage(title: "Old", url: URL(string: "https://example.invalid/old")!, kind: .littleArkt)
    let records = RecordingRecoveryPages([old])
    let set = ShellWindowSet(engine: engine, sidebar: StubSidebar.sample(), recoveryPageSource: records)
    let live = set.openLittleArkt(url: URL(string: "https://example.invalid/live")!)
    defer { live.window.close() }
    XCTAssertEqual(records.pages, [old])
    set.finishSessionRecovery(cleanQuit: true)
    set.finishSessionRecovery(cleanQuit: false)
    XCTAssertEqual(records.pages, [old])
    set.beginSessionRecovery(engine.crashedSession)
    let host = set.openWindow()
    host.window?.isReleasedWhenClosed = false
    defer { host.close() }
    let panel = try XCTUnwrap(host.rootView.subviews.compactMap { $0 as? RestorePagesView }.first)
    panel.dismissPressed()
    XCTAssertEqual(records.pages.map(\.url.path), ["/live"])
  }

  func testAnsweredOfferRefreshesLiveRecordsAndCleanQuitClears() throws {
    _ = NSApplication.shared
    for restore in [false, true] {
      let engine = InMemoryEngine()
      engine.crashedSession.simulateCrashedExit()
      let old = ShellRecoveryPage(title: "Old", url: URL(string: "https://example.invalid/old")!, kind: .littleArkt)
      let records = RecordingRecoveryPages([old])
      let set = ShellWindowSet(engine: engine, sidebar: StubSidebar.sample(), recoveryPageSource: records)
      let host = set.openWindow()
      host.window?.isReleasedWhenClosed = false
      defer { set.littleArkts.forEach { $0.window.close() }; host.close() }
      set.beginSessionRecovery(engine.crashedSession)
      let panel = try XCTUnwrap(host.rootView.subviews.compactMap { $0 as? RestorePagesView }.first)
      let live = set.openLittleArkt(url: URL(string: "https://example.invalid/live")!)
      XCTAssertEqual(records.pages, [old])
      XCTAssertEqual(engine.crashedSession.dismissals, 0)
      if restore { panel.restorePressed() } else { panel.dismissPressed() }
      XCTAssertEqual(engine.crashedSession.dismissals, 1)
      XCTAssertFalse(engine.crashedSession.lastSessionCrashed)
      XCTAssertTrue(records.pages.contains { $0.url.path == "/live" }, "Answer must refresh current live pages")
      let tab = try XCTUnwrap(live.shownTab)
      engine.navigate(tab, to: URL(string: "https://example.invalid/after-answer")!)
      XCTAssertTrue(records.pages.contains { $0.url.path == "/after-answer" })
      set.finishSessionRecovery(cleanQuit: true)
      XCTAssertTrue(records.pages.isEmpty)
    }
  }

  func testEmptyFilteredOfferAcknowledgesAndResumesRecording() {
    _ = NSApplication.shared
    let sidebar = StubSidebar()
    let space = sidebar.addSpace(title: "Test")
    let deleted = sidebar.addTab(url: URL(string: "https://example.invalid/source")!, title: "Source", in: .today(space))
    sidebar.removeNode(deleted)
    let records = RecordingRecoveryPages([page("orphan", source: deleted)])
    let engine = InMemoryEngine()
    engine.crashedSession.simulateCrashedExit()
    let set = ShellWindowSet(engine: engine, sidebar: sidebar, recoveryPageSource: records)
    _ = set.openLittleArkt(url: URL(string: "https://example.invalid/before-notice")!)
    let host = set.openWindow()
    host.window?.isReleasedWhenClosed = false
    defer { set.littleArkts.forEach { $0.window.close() }; host.close() }
    set.beginSessionRecovery(engine.crashedSession)
    XCTAssertEqual(engine.crashedSession.dismissals, 1)
    XCTAssertEqual(records.pages.map(\.url.path), ["/before-notice"])
    XCTAssertFalse(engine.crashedSession.lastSessionCrashed)
    XCTAssertFalse(host.rootView.subviews.contains { $0 is RestorePagesView })
    _ = set.openLittleArkt(url: URL(string: "https://example.invalid/live")!)
    XCTAssertEqual(records.pages.map(\.url.path), ["/before-notice", "/live"])
    set.finishSessionRecovery(cleanQuit: true)
    XCTAssertTrue(records.pages.isEmpty)
  }

  func testCancelledQuitRebuildsRecordsAfterSuspendedChanges() throws {
    _ = NSApplication.shared
    let engine = InMemoryEngine()
    let records = RecordingRecoveryPages([])
    let set = ShellWindowSet(engine: engine, sidebar: StubSidebar.sample(), recoveryPageSource: records)
    let closed = set.openLittleArkt(url: URL(string: "https://example.invalid/closed")!)
    let surviving = set.openLittleArkt(url: URL(string: "https://example.invalid/surviving")!)
    defer { closed.window.close(); surviving.window.close() }
    let tab = try XCTUnwrap(surviving.shownTab)
    let beforeQuit = records.pages
    // The App freezes writes until Chromium's potentially cancellable teardown finishes.
    records.isSuspended = true
    closed.window.close()
    let updatedURL = URL(string: "https://example.invalid/updated")!
    engine.navigate(tab, to: updatedURL)
    engine.setDocumentTitle(tab, "Updated")
    XCTAssertEqual(records.pages, beforeQuit)

    records.isSuspended = false
    set.finishSessionRecovery(cleanQuit: false)
    // No further page event is needed to repair the snapshot after cancellation.
    XCTAssertEqual(records.pages, [ShellRecoveryPage(title: "Updated", url: updatedURL, kind: .littleArkt)])
  }

  /// #1070: the list names the entry of each page the quit archived, so a launch after a crash offers a page only when
  /// the Archive lacks it. After "Stay" the name stays until the next quit: the entry may still be on disk.
  func testAQuitNamesTheArchiveEntriesInTheRecordsAlsoAfterACancelledQuit() throws {
    _ = NSApplication.shared
    let records = RecordingRecoveryPages([])
    let set = ShellWindowSet(engine: InMemoryEngine(), sidebar: StubSidebar.sample(), recoveryPageSource: records)
    var entries: [UUID] = []
    var takenBack: [UUID] = []
    set.onLittleArktArchive = { _ in entries.append(UUID()); return entries.last }
    set.onLittleArktTakeBack = { takenBack.append($0); return true }
    let little = set.openLittleArkt(url: URL(string: "https://example.invalid/live")!)
    defer { little.window.close() }
    XCTAssertEqual(records.pages.map(\.archiveEntry), [nil])

    set.archiveLittleArktsForTermination()
    XCTAssertEqual(entries.count, 1)
    XCTAssertEqual(records.pages.map(\.archiveEntry), [entries[0]])
    records.isSuspended = true

    set.takeBackLittleArktsAfterCancelledQuit()
    records.isSuspended = false
    set.finishSessionRecovery(cleanQuit: false)
    XCTAssertEqual(takenBack, entries)
    XCTAssertEqual(records.pages.map(\.archiveEntry), [entries[0]], "until the entry has left the disk")

    set.archiveLittleArktsForTermination()
    XCTAssertEqual(records.pages.map(\.archiveEntry), [entries[1]])
  }

  func testAPrivateLittleArktPageIsNotRecorded() throws {
    _ = NSApplication.shared
    let records = RecordingRecoveryPages([])
    let set = ShellWindowSet(engine: InMemoryEngine(), sidebar: StubSidebar.sample(), recoveryPageSource: records)
    set.littleArktConfigure = { $0.isPrivate = true }
    let little = set.openLittleArkt(url: URL(string: "https://example.invalid/private")!)
    defer { little.window.close() }

    XCTAssertNotNil(little.shownTab)
    XCTAssertTrue(records.pages.isEmpty)
  }

  func testCleanQuitClearsRecordsButCancelledQuitDoesNot() {
    _ = NSApplication.shared
    let records = RecordingRecoveryPages([])
    let set = ShellWindowSet(engine: InMemoryEngine(), sidebar: StubSidebar.sample(), recoveryPageSource: records)
    let little = set.openLittleArkt(url: URL(string: "https://example.invalid/live")!)
    defer { little.window.close() }
    XCTAssertEqual(records.pages.count, 1)
    set.finishSessionRecovery(cleanQuit: false)
    XCTAssertEqual(records.pages.count, 1)
    if let tab = little.shownTab {
      set.engine.navigate(tab, to: URL(string: "https://example.invalid/resumed")!)
    }
    XCTAssertEqual(records.pages.first?.url.path, "/resumed")
    set.finishSessionRecovery(cleanQuit: true)
    XCTAssertTrue(records.pages.isEmpty)
    if let tab = little.shownTab {
      set.engine.navigate(tab, to: URL(string: "https://example.invalid/after-quit")!)
    }
    little.window.close()
    XCTAssertTrue(records.pages.isEmpty)
  }
}

@MainActor
private final class RecordingRecoveryPages: RecoveryPageSource {
  var writes = 0
  var isSuspended = false
  private var storedPages: [ShellRecoveryPage]
  var pages: [ShellRecoveryPage] {
    get { storedPages }
    set {
      guard !isSuspended else { return }
      storedPages = newValue
      writes += 1
    }
  }
  init(_ pages: [ShellRecoveryPage]) { storedPages = pages }
}
