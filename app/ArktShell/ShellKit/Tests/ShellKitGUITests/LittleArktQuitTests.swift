import AppKit
import Archive
import CoreBridge
import CoreTestSupport
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// A quit with a Little Arkt window open whose Archive entry cannot be written asks first (#1128): the real window set,
/// Archive coordinator and quit gate, wired as `AppSession` wires them, on a store that can refuse writes.
@MainActor
final class LittleArktQuitTests: XCTestCase {
  private let popupURL = URL(string: "arkt-test://page/SignIn")!
  private var engine: InMemoryEngine!
  private var source: ModelSidebarSource!
  private var set: ShellWindowSet!
  private var store: FakeArchiveStore!
  private var archive: ArchiveCoordinator!
  private var records: RecoveryRecords!
  private var quit: LittleArktQuit!
  private let gate = QuitWarningGate()

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    engine = InMemoryEngine()
    source = ModelSidebarSource(sidebar: try EngineWorld.make().sidebar, now: { EngineWorld.now })
    store = FakeArchiveStore()
    records = RecoveryRecords()
    let sleeper = ManualSleeper()                           // no retry and no flush timeout runs by itself
    archive = ArchiveCoordinator(source: source, store: store, blockingFlushIsBounded: false,
                                 sleep: sleeper.sleep)
    set = ShellWindowSet(engine: engine, sidebar: source, hostLookup: { [engine] in engine?.host(of: $0) },
                         recoveryPageSource: records)
    set.littleArktReduceMotion = { false }
    set.littleArktConfigure = { $0.drivesDisplayLink = false }           // motion is stepped by hand
    set.onLittleArktArchive = { [archive] page in
      archive?.archiveLittleArkt(url: page.url, title: page.title, reason: page.isIdle ? .auto : .manual).id
    }
    set.onLittleArktTakeBack = { [archive] id in archive?.takeBackLittleArkt(id) ?? false }
    engine.windowHostProvider = { [weak set] request in
      guard let set else { preconditionFailure("the set outlives the test") }
      return set.host(for: request)
    }
    quit = LittleArktQuit(windows: set, archive: archive)
  }

  // XCTest keeps each test case object until the run ends: release the windows too, not only hide them (#805).
  override func tearDown() async throws {
    for controller in set.controllers { controller.close() }
    for little in set.littleArkts { little.window.close() }
    set.closeAllForTesting()
    quit = nil
    set = nil
    archive = nil
    engine = nil
    source = nil
  }

  private func openPopup() throws -> (little: LittleArktWindowController, window: EngineWindowID, tab: TabID) {
    let id = try XCTUnwrap(engine.openEngineWindow(EngineWindowRequest(
      kind: .page, bounds: nil, profile: EngineProfileID("default"), initialURL: popupURL, isPopup: true)))
    let little = try XCTUnwrap(set.littleArkts.first { $0.engineWindow == id })
    let tab = try XCTUnwrap(engine.activeTab(in: id))
    engine.finishLoad(tab, title: "Sign in")
    little.finishMotion()
    return (little, id, tab)
  }

  /// The steps of a quit up to its question, as both builds take them.
  private func askToQuit(warns: Bool = false) async -> QuitWarningGate.Decision {
    let decision = gate.begin(.init(warns: warns, hasUnsaved: quit.hasUnsavedEntries))
    guard decision == .save else { return decision }
    await quit.saveBeforeQuestion()
    return gate.saved(isUnsaved: archive.hasFailedSave, .init(warns: warns))
  }

  private func cancel() {
    XCTAssertEqual(gate.reply(confirmed: false), .stop)
    quit.cancelled()
  }

  /// The quit goes on: the last attempt to write, as in `AppSession.flush()`.
  private func finishQuit() async {
    set.archiveLittleArktsForTermination()
    quit.finishSessionRecovery(cleanQuit: true)
    await archive.flush()
    quit.entriesFlushed()
  }

  private func storedURLs() async -> [URL] {
    await store.stored.values.compactMap { item in
      if case .tab(let tab) = item.snapshot.kind { tab.url } else { nil }
    }
  }

  private func rows(at url: URL) -> Int {
    source.sidebar.nodes.values.filter { node in
      if case .tab(let tab) = node.kind { tab.url == url } else { false }
    }.count
  }

  // MARK: The store refuses writes

  func testAPageThatCannotBeArchivedIsAskedAbout() async throws {
    _ = try openPopup()
    await store.setFailsAdds(true)

    let decision = await askToQuit()

    XCTAssertEqual(decision, .ask(.unsavedChanges(downloads: 0)), "nothing else is unsaved")
  }

  func testCancelLeavesNoEntryAndTheNextQuitAsksAgain() async throws {
    let (little, _, _) = try openPopup()
    await store.setFailsAdds(true)
    _ = await askToQuit()

    cancel()
    XCTAssertTrue(archive.pendingItems.isEmpty)
    XCTAssertFalse(archive.isFailing)
    XCTAssertTrue(little.isOpen)
    await store.setFailsAdds(false)
    await archive.flush()
    let stored = await storedURLs()
    XCTAssertEqual(stored, [], "the entry does not land later")

    await store.setFailsAdds(true)
    let decision = await askToQuit()
    XCTAssertEqual(decision, .ask(.unsavedChanges(downloads: 0)))
    XCTAssertEqual(archive.pendingItems.count, 1)
  }

  func testQuittingAnywayKeepsTheRecoveryList() async throws {
    let (_, window, _) = try openPopup()
    await store.setFailsAdds(true)
    _ = await askToQuit()
    XCTAssertEqual(gate.reply(confirmed: true), .proceed)

    await finishQuit()
    engine.engineCloseWindow(window, reason: .appQuit)
    set.littleArkts.forEach { $0.finishMotion() }

    XCTAssertEqual(records.pages.map(\.url), [popupURL])
    XCTAssertEqual(archive.pendingItems.count, 1, "one entry was tried, before and after the question")
  }

  /// The entry has no row, so the sidebar is saved while it fails, before the question and at the end (#1138), and the
  /// question still comes. The saves ask as `AppSession` does; the autosaver itself is not linked here.
  func testTheSidebarIsSavedWhileAPageCannotBeArchived() async throws {
    _ = try openPopup()
    let space = try XCTUnwrap(source.spaceOrder.first)
    await store.setFailsAdds(true)
    var saved: Sidebar?
    _ = try source.addTab(url: URL(string: "arkt-test://page/New")!, title: "New", in: .today(space))

    XCTAssertEqual(gate.begin(.init(hasUnsaved: quit.hasUnsavedEntries)), .save)
    await quit.saveBeforeQuestion()
    if await archive.flushPendingAdds() { saved = source.sidebar }         // `SidebarAutosaver.beforeSave`
    XCTAssertEqual(saved, source.sidebar)
    XCTAssertEqual(gate.saved(isUnsaved: archive.hasFailedSave, .init()), .ask(.unsavedChanges(downloads: 0)))
    XCTAssertEqual(gate.reply(confirmed: true), .proceed)

    _ = try source.addTab(url: URL(string: "arkt-test://page/Newer")!, title: "Newer", in: .today(space))
    set.archiveLittleArktsForTermination()
    let archived = archive.flushBlocking()
    XCTAssertFalse(archived, "fixture: the store still refuses")
    if archived || !archive.holdsBackSidebar { saved = source.sidebar }    // `AppSession.flushBlocking()`
    XCTAssertEqual(saved, source.sidebar)
    XCTAssertEqual(archive.pendingItems.count, 1)
  }

  // MARK: The store works

  func testAPageThatIsArchivedIsNotAskedAboutAndTheListIsClearedAfterTheWrite() async throws {
    _ = try openPopup()
    let decision = await askToQuit()
    XCTAssertEqual(decision, .proceed)

    await finishQuit()

    let stored = await storedURLs()
    XCTAssertEqual(stored, [popupURL])
    XCTAssertTrue(records.pages.isEmpty)
  }

  /// The first attempt failed, the one of the termination flush lands: the list goes only then.
  func testTheListIsClearedOnlyOnceTheEntryLanded() async throws {
    _ = try openPopup()
    await store.setFailsAdds(true)
    _ = await askToQuit()
    XCTAssertEqual(gate.reply(confirmed: true), .proceed)
    set.archiveLittleArktsForTermination()

    quit.finishSessionRecovery(cleanQuit: true)
    XCTAssertEqual(records.pages.map(\.url), [popupURL], "the only copy on disk")
    await store.setFailsAdds(false)
    await archive.flush()
    quit.entriesFlushed()

    XCTAssertTrue(records.pages.isEmpty)
    let stored = await storedURLs()
    XCTAssertEqual(stored, [popupURL])
  }

  func testCancelOnTheQuitWarningTakesTheEntryOutOfTheStore() async throws {
    let (little, _, _) = try openPopup()
    let decision = await askToQuit(warns: true)
    XCTAssertEqual(decision, .ask(.quit(windowIsOpen: true)))
    var stored = await storedURLs()
    XCTAssertEqual(stored, [popupURL], "fixture: written before the question")

    cancel()
    await archive.flush()

    stored = await storedURLs()
    XCTAssertEqual(stored, [])
    XCTAssertTrue(little.isOpen)
  }

  // MARK: The page changes while the question shows

  func testAPageClosedDuringTheQuestionHasOneEntry() async throws {
    for quits in [true, false] {
      let (little, _, _) = try openPopup()
      _ = await askToQuit(warns: true)

      little.closeTab(nil)
      little.finishMotion()
      XCTAssertTrue(little.isClosed, "fixture")
      if quits {
        XCTAssertEqual(gate.reply(confirmed: true), .proceed)
        set.archiveLittleArktsForTermination()
      } else {
        cancel()
      }
      await archive.flush()

      let stored = await storedURLs()
      XCTAssertEqual(stored, [popupURL], "quits \(quits)")
      try await store.removeAll()
    }
  }

  func testAPageMovedToAMainWindowDuringTheQuestionIsARowOnly() async throws {
    let (little, _, tab) = try openPopup()
    _ = await askToQuit(warns: true)
    little.openIn()                                         // no main window: the fade, then a new window takes it
    little.finishMotion()
    XCTAssertTrue(set.controllers.contains { $0.currentTab == tab }, "fixture: the page moved")

    XCTAssertEqual(gate.reply(confirmed: true), .proceed)
    await finishQuit()

    let stored = await storedURLs()
    XCTAssertEqual(stored, [])
    XCTAssertEqual(rows(at: popupURL), 1)
  }

  /// In the air to the main window as the quit starts: it has its Today row already, so its entry goes.
  func testAPageInFlightAsTheQuitStartsIsARowOnly() async throws {
    let main = set.openWindow()
    main.window?.contentView?.layoutSubtreeIfNeeded()
    let (little, _, _) = try openPopup()
    little.mainWindowConditions = { _ in LittleArktFlightConditions() }
    little.snapshotSource = { _ in nil }
    _ = await askToQuit(warns: true)
    little.openIn()
    XCTAssertEqual(little.phaseName, .flying, "fixture")

    set.archiveLittleArktsForTermination()
    await archive.flush()

    let stored = await storedURLs()
    XCTAssertEqual(stored, [])
    XCTAssertEqual(rows(at: popupURL), 1)
    little.flight?.abort(.closeRequested)
  }

  /// The page went on to another address: the entry the quit leaves is the page the window shows, once.
  func testAPageThatNavigatedDuringTheQuestionIsArchivedAsItIsNow() async throws {
    let next = URL(string: "arkt-test://page/Next")!
    for closes in [false, true] {
      let (little, _, tab) = try openPopup()
      _ = await askToQuit(warns: true)
      engine.navigate(tab, to: next)
      if closes {
        little.closeTab(nil)
        little.finishMotion()
      }
      XCTAssertEqual(gate.reply(confirmed: true), .proceed)
      set.archiveLittleArktsForTermination()
      await archive.flush()

      let stored = await storedURLs()
      XCTAssertEqual(stored, [next], "closes \(closes)")
      little.window.close()
      little.finishMotion()
      try await store.removeAll()
    }
  }

  func testCancelAfterThePageNavigatedLeavesNoEntry() async throws {
    let (little, _, tab) = try openPopup()
    _ = await askToQuit(warns: true)
    engine.navigate(tab, to: URL(string: "arkt-test://page/Next")!)

    cancel()
    await archive.flush()

    let stored = await storedURLs()
    XCTAssertEqual(stored, [])
    XCTAssertTrue(little.isOpen)
  }

  /// A logout does not wait for the answer: its blocking save finds the entry the question's save made.
  func testALogoutDuringTheQuestionMakesNoSecondEntry() async throws {
    _ = try openPopup()
    _ = await askToQuit(warns: true)

    set.archiveLittleArktsForTermination()
    XCTAssertTrue(archive.flushBlocking())

    let stored = await storedURLs()
    XCTAssertEqual(stored, [popupURL])
    let adds = await store.addCalls.count
    XCTAssertEqual(adds, 1)
  }

  func testWithoutALittleArktPageNothingIsUnsaved() async {
    let decision = await askToQuit()
    XCTAssertEqual(decision, .proceed)
    let calls = await store.calls
    XCTAssertEqual(calls, [])
  }
}

@MainActor
private final class RecoveryRecords: RecoveryPageSource {
  var pages: [ShellRecoveryPage] = []
}
