import AppKit
@testable import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// Little Arkt archive (#355): the user's close (close button, Cmd-W) and the idle timer archive the page under the
/// Little Arkt source (BH-138, KB-080, BH-137); a page that closes its own popup archives nothing; a quit archives the
/// open pages once, as it starts (#1070); and Reopen Closed Tab brings the last closed Little Arkt window back at its
/// last frame.
@MainActor
final class LittleArktArchiveTests: XCTestCase {
  private var sets: [ShellWindowSet] = []
  private let popupURL = URL(string: "arkt-test://page/SignIn")!
  private var clock = Date(timeIntervalSinceReferenceDate: 900_000_000)
  private var archived: [LittleArktClosedWindow] = []
  private var takenBack: [UUID] = []
  /// Archive entries the take-back refuses (restored from the Archive meanwhile).
  private var restoredEntries: Set<UUID> = []
  private var archiveIDs: [UUID] = []

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    archived = []
    takenBack = []
    restoredEntries = []
    archiveIDs = []
  }

  // XCTest keeps each test case object until the run ends: release the windows too, not only hide them (#805).
  override func tearDown() async throws {
    for set in sets {
      for controller in set.controllers { controller.close() }
      for little in set.littleArkts { little.window.close() }
    }
    for set in sets { set.closeAllForTesting() }
    sets = []
  }

  private func makeSet() throws -> (set: ShellWindowSet, engine: InMemoryEngine) {
    let engine = InMemoryEngine()
    let world = try EngineWorld.make()
    let source = ModelSidebarSource(sidebar: world.sidebar, now: { EngineWorld.now })
    let set = ShellWindowSet(engine: engine, sidebar: source, hostLookup: { [engine] in engine.host(of: $0) })
    set.littleArktReduceMotion = { false }
    set.littleArktConfigure = { $0.drivesDisplayLink = false }           // motion is stepped by hand
    set.littleArktNow = { [unowned self] in self.clock }
    set.littleArktIsInUse = { _ in false }
    set.onLittleArktArchive = { [unowned self] page in
      self.archived.append(page)
      let id = UUID()
      self.archiveIDs.append(id)
      return id
    }
    set.onLittleArktTakeBack = { [unowned self] id in
      guard !self.restoredEntries.contains(id) else { return false }
      self.takenBack.append(id)
      return true
    }
    engine.windowHostProvider = { [weak set] request in
      guard let set else { preconditionFailure("the set outlives the test") }
      return set.host(for: request)
    }
    sets.append(set)
    return (set, engine)
  }

  private func openPopup(_ engine: InMemoryEngine, _ set: ShellWindowSet) throws
    -> (LittleArktWindowController, EngineWindowID, TabID) {
    let request = EngineWindowRequest(kind: .page, bounds: nil, profile: EngineProfileID("default"),
                                      initialURL: popupURL, isPopup: true)
    let id = try XCTUnwrap(engine.openEngineWindow(request))
    let little = try XCTUnwrap(set.littleArkts.first { $0.engineWindow == id })
    let tab = try XCTUnwrap(engine.activeTab(in: id))
    engine.finishLoad(tab, title: "Sign in")
    little.finishMotion()
    return (little, id, tab)
  }

  // MARK: Archive on close (BH-138, KB-080)

  func testTheCloseButtonArchivesThePageUnderLittleArkt() throws {
    let (set, engine) = try makeSet()
    let (little, id, _) = try openPopup(engine, set)

    little.window.performClose(nil)
    little.finishMotion()

    XCTAssertFalse(engine.windowIDs.contains(id))
    XCTAssertTrue(little.isClosed)
    XCTAssertEqual(archived.map(\.url), [popupURL])
    XCTAssertEqual(archived.map(\.title), ["Sign in"])
    XCTAssertEqual(archived.map(\.isIdle), [false])
  }

  func testCommandWArchivesThePage() throws {
    let (set, engine) = try makeSet()
    let (little, _, _) = try openPopup(engine, set)

    little.closeTab(nil)
    little.finishMotion()

    XCTAssertEqual(archived.map(\.url), [popupURL])
    XCTAssertEqual(archived.first?.isIdle, false)
  }

  func testThePageClosingItsPopupIsNotArchived() throws {
    let (set, engine) = try makeSet()
    let (little, id, _) = try openPopup(engine, set)

    engine.closeWindow(id)                                  // window.close() in the page
    little.finishMotion()

    XCTAssertTrue(little.isClosed)
    XCTAssertTrue(archived.isEmpty)
    XCTAssertFalse(set.canReopenClosedLittleArkt, "nothing the user closed")
  }

  func testTheEnginesCloseForAQuitAddsNoEntryOfItsOwn() throws {
    let (set, engine) = try makeSet()
    let (little, id, _) = try openPopup(engine, set)

    engine.engineCloseWindow(id, reason: .appQuit)
    little.finishMotion()

    XCTAssertTrue(little.isClosed)
    XCTAssertTrue(archived.isEmpty)
  }

  func testALeaveSitePromptTheUserConfirmsStillArchives() throws {
    let (set, engine) = try makeSet()
    let (little, id, tab) = try openPopup(engine, set)
    engine.holdClose(tab)

    little.closeTab(nil)
    XCTAssertTrue(archived.isEmpty, "nothing archived while the page asks")
    XCTAssertTrue(engine.answerDialog(tab, accept: true))
    little.finishMotion()

    XCTAssertFalse(engine.windowIDs.contains(id))
    XCTAssertEqual(archived.map(\.url), [popupURL])
  }

  func testACancelledLeaveSitePromptForgetsTheClose() throws {
    let (set, engine) = try makeSet()
    let (little, id, tab) = try openPopup(engine, set)
    engine.holdClose(tab)
    little.closeTab(nil)
    XCTAssertTrue(engine.answerDialog(tab, accept: false))   // the user stays

    engine.closeWindow(id)                                  // later the page closes itself
    XCTAssertTrue(engine.answerDialog(tab, accept: true))
    little.finishMotion()

    XCTAssertTrue(little.isClosed)
    XCTAssertTrue(archived.isEmpty, "a close the user cancelled is not archived later")
  }

  func testAQuitWhileALeaveSitePromptIsUpArchivesNothing() throws {
    let (set, engine) = try makeSet()
    let (little, id, tab) = try openPopup(engine, set)
    engine.holdClose(tab)
    little.closeTab(nil)                                    // the prompt is up

    engine.engineEndWindow(id, reason: .appQuit)
    little.finishMotion()

    XCTAssertTrue(little.isClosed)
    XCTAssertTrue(archived.isEmpty, "the quit closed it, not the user's Cmd-W")
    XCTAssertFalse(set.canReopenClosedLittleArkt)
  }

  func testOpenInWhileALeaveSitePromptIsUpArchivesNothing() throws {
    let (set, engine) = try makeSet()
    let (little, id, tab) = try openPopup(engine, set)
    engine.holdClose(tab)
    little.closeTab(nil)                                    // the prompt is up

    little.openIn()                                         // Open in instead: the Cmd-W is no longer the intent
    little.finishMotion()                                   // the engine does not move a closing tab: it stays here
    little.finishMotion()
    XCTAssertTrue(engine.answerDialog(tab, accept: true))   // the prompt resolves and the window goes
    little.finishMotion()

    XCTAssertFalse(engine.windowIDs.contains(id))
    XCTAssertTrue(little.isClosed)
    XCTAssertTrue(archived.isEmpty, "Open in replaced the close; nothing goes to the Archive")
    XCTAssertFalse(set.canReopenClosedLittleArkt)
  }

  /// Open in New Window while a leave-site prompt is up, and the new window cannot take the page: the page comes back
  /// here with the close still held, and Leave archives it as the user's Cmd-W (#900 review).
  func testAFailedOpenInNewWindowKeepsTheCloseHeldAtALeaveSitePrompt() throws {
    let (set, engine) = try makeSet()
    let (little, id, tab) = try openPopup(engine, set)
    little.onOpenInNewWindow = { _, _, _ in false }           // the new window cannot take the page
    engine.holdClose(tab)
    little.closeTab(nil)                                    // the prompt is up

    little.openInNewWindow()
    little.finishMotion()                                   // the fade ends; the move fails
    XCTAssertTrue(little.isOpen, "the page came back")
    little.finishMotion()
    XCTAssertTrue(engine.answerDialog(tab, accept: true))   // Leave
    little.finishMotion()

    XCTAssertFalse(engine.windowIDs.contains(id))
    XCTAssertTrue(little.isClosed)
    XCTAssertEqual(archived.map(\.url), [popupURL], "the close the user asked for still archives")
    XCTAssertTrue(set.canReopenClosedLittleArkt)
  }

  /// Leave answered during the 0.12 s Open in New Window fade: the window closes for the user's Cmd-W, so its page is
  /// archived as if the fade had not started (#902).
  func testLeaveDuringTheOpenInNewWindowFadeArchivesTheHeldClose() throws {
    let (set, engine) = try makeSet()
    let (little, id, tab) = try openPopup(engine, set)
    engine.holdClose(tab)
    little.closeTab(nil)                                    // the prompt is up
    little.openInNewWindow()
    XCTAssertEqual(little.phaseName, .handingOff, "the fade runs")

    XCTAssertTrue(engine.answerDialog(tab, accept: true))   // Leave
    little.finishMotion()

    XCTAssertFalse(engine.windowIDs.contains(id))
    XCTAssertTrue(little.isClosed)
    XCTAssertEqual(archived.map(\.url), [popupURL])
    XCTAssertEqual(archived.map(\.isIdle), [false])
    XCTAssertTrue(set.canReopenClosedLittleArkt)
    XCTAssertTrue(set.controllers.isEmpty, "no new window for a page that is gone")
  }

  /// The same fade, but a quit or an extension ends the window: not the close the user asked for.
  func testAnotherCloseDuringTheOpenInNewWindowFadeArchivesNothing() throws {
    for reason in [WindowCloseReason.appQuit, .extension] {
      let (set, engine) = try makeSet()
      let (little, id, tab) = try openPopup(engine, set)
      engine.holdClose(tab)
      little.closeTab(nil)
      little.openInNewWindow()

      engine.engineEndWindow(id, reason: reason)
      little.finishMotion()

      XCTAssertTrue(little.isClosed, "\(reason)")
      XCTAssertTrue(archived.isEmpty, "\(reason)")
      XCTAssertFalse(set.canReopenClosedLittleArkt, "\(reason)")
    }
  }

  /// Open in replaces the held close at once, so Leave during its fade archives nothing.
  func testLeaveDuringTheOpenInFadeArchivesNothing() throws {
    let (set, engine) = try makeSet()
    let (little, _, tab) = try openPopup(engine, set)
    engine.holdClose(tab)
    little.closeTab(nil)
    little.openIn()                                         // no main window: the fade, not the flight
    XCTAssertEqual(little.phaseName, .handingOff, "the fade runs")

    XCTAssertTrue(engine.answerDialog(tab, accept: true))
    little.finishMotion()

    XCTAssertTrue(little.isClosed)
    XCTAssertTrue(archived.isEmpty)
    XCTAssertFalse(set.canReopenClosedLittleArkt)
  }

  // MARK: Quit (#1070)

  func testAQuitArchivesEveryOpenPageOnceBeforeTheWindowsClose() throws {
    let (set, engine) = try makeSet()
    let (_, first, _) = try openPopup(engine, set)
    let lookup = set.openLittleArkt(url: URL(string: "arkt-test://page/Lookup")!)
    let second = try XCTUnwrap(lookup.engineWindow)

    set.archiveLittleArktsForTermination()
    let urls = archived.map(\.url)
    set.archiveLittleArktsForTermination()                  // the quit is asked for again
    for id in [first, second] { engine.engineCloseWindow(id, reason: .appQuit) }
    set.littleArkts.forEach { $0.finishMotion() }

    XCTAssertEqual(urls, [popupURL, URL(string: "arkt-test://page/Lookup")!], "before any window closed")
    XCTAssertEqual(archived.count, 2, "each page once")
    XCTAssertEqual(archived.map(\.isIdle), [false, false])
    XCTAssertTrue(set.littleArkts.isEmpty)
    XCTAssertTrue(takenBack.isEmpty)
  }

  func testACancelledQuitTakesTheEntriesBackAndTheNextQuitArchivesAgain() throws {
    let (set, engine) = try makeSet()
    let (little, _, _) = try openPopup(engine, set)

    set.archiveLittleArktsForTermination()
    set.takeBackLittleArktsAfterCancelledQuit()
    XCTAssertEqual(takenBack, archiveIDs, "no entry stays")
    XCTAssertTrue(little.isOpen)
    set.takeBackLittleArktsAfterCancelledQuit()
    XCTAssertEqual(takenBack.count, 1)

    set.archiveLittleArktsForTermination()
    XCTAssertEqual(archived.count, 2)
    XCTAssertEqual(takenBack, [archiveIDs[0]], "the second quit's entry stays")
  }

  /// A window that went with the quit before it was cancelled: its page is gone, so its entry is what is left of it.
  func testACancelledQuitKeepsTheEntryOfAWindowThatIsGone() throws {
    let (set, engine) = try makeSet()
    let (_, gone, _) = try openPopup(engine, set)
    _ = try openPopup(engine, set)
    set.archiveLittleArktsForTermination()
    engine.engineCloseWindow(gone, reason: .appQuit)        // still fading out as the quit is cancelled

    set.takeBackLittleArktsAfterCancelledQuit()

    XCTAssertEqual(takenBack, [archiveIDs[1]])
  }

  /// The page closed itself after the quit started, its window is still there: the entry is what is left of it.
  func testACancelledQuitKeepsTheEntryOfAPageThatIsGone() throws {
    let (set, engine) = try makeSet()
    let (little, _, tab) = try openPopup(engine, set)
    set.archiveLittleArktsForTermination()
    engine.closeTab(tab)
    XCTAssertNil(little.pageLostByQuit, "fixture: no page")

    set.takeBackLittleArktsAfterCancelledQuit()

    XCTAssertTrue(takenBack.isEmpty)
  }

  /// Cmd-W, then Cmd-Q while the window animates out: one entry, from whichever comes first, and Cmd-Shift-T takes back
  /// that one after a cancelled quit.
  func testAQuitDuringTheUsersCloseArchivesOnce() throws {
    for engineReason in [WindowCloseReason.appQuit, .userClose] {
      let (set, engine) = try makeSet()
      archived = []
      let (little, id, _) = try openPopup(engine, set)
      little.closeTab(nil)
      XCTAssertEqual(little.phaseName, .closing, "fixture: the motion runs")

      set.archiveLittleArktsForTermination()
      engine.engineEndWindow(id, reason: engineReason)
      little.finishMotion()

      XCTAssertTrue(little.isClosed, "\(engineReason)")
      XCTAssertEqual(archived.map(\.url), [popupURL], "\(engineReason)")
    }
  }

  func testAUserCloseGoesOnAfterACancelledQuitAndArchivesOnce() throws {
    let (set, engine) = try makeSet()
    let (little, _, _) = try openPopup(engine, set)
    little.closeTab(nil)
    set.archiveLittleArktsForTermination()
    set.takeBackLittleArktsAfterCancelledQuit()

    little.finishMotion()

    XCTAssertTrue(little.isClosed)
    XCTAssertEqual(archived.count - takenBack.count, 1, "one entry is left")
    XCTAssertEqual(takenBack, [archiveIDs[0]])
    XCTAssertTrue(set.canReopenClosedLittleArkt)
  }

  /// Closed by its page, the window still fades out as the quit starts.
  func testAQuitDoesNotArchiveAPopupThatClosedItself() throws {
    let (set, engine) = try makeSet()
    let (little, id, _) = try openPopup(engine, set)
    engine.closeWindow(id)                                  // window.close() in the page
    XCTAssertFalse(little.isClosed, "fixture: fading out")

    set.archiveLittleArktsForTermination()

    XCTAssertTrue(archived.isEmpty)
  }

  /// Open in's fade ends after the quit started: the page has a Today row now, and its Archive entry goes.
  func testAPageThatMovesToTheMainWindowDuringAQuitLeavesTheArchive() throws {
    let (set, engine) = try makeSet()
    let (little, _, tab) = try openPopup(engine, set)
    little.openIn()                                         // no main window: the fade, then a new window takes it
    XCTAssertEqual(little.phaseName, .handingOff)

    set.archiveLittleArktsForTermination()
    XCTAssertEqual(archived.map(\.url), [popupURL], "still in the small window")
    little.finishMotion()

    XCTAssertTrue(set.controllers.contains { $0.currentTab == tab }, "fixture: the page moved")
    XCTAssertEqual(takenBack, archiveIDs)
  }

  /// A page in the air to the main window has its Today row already.
  func testAQuitDuringTheFlightArchivesNothing() throws {
    let (set, engine) = try makeSet()
    let main = set.openWindow()
    main.window?.contentView?.layoutSubtreeIfNeeded()
    let (little, _, _) = try openPopup(engine, set)
    little.mainWindowConditions = { _ in LittleArktFlightConditions() }
    little.snapshotSource = { _ in nil }
    little.openIn()
    XCTAssertEqual(little.phaseName, .flying, "fixture")

    set.archiveLittleArktsForTermination()

    XCTAssertTrue(archived.isEmpty)
    little.flight?.abort(.closeRequested)
  }

  /// Popups of blank and incognito windows open as private windows, never in Little Arkt: a quit has none to archive.
  func testAQuitArchivesNoPrivatePage() throws {
    for kind in [ShellWindowSet.WindowKind.blank, .incognito] {
      let (set, engine) = try makeSet()
      let window = set.openWindow(opensFirstTab: false, kind: kind)
      window.openPrivately(try XCTUnwrap(URL(string: "https://example.com/private")))
      let opener = try XCTUnwrap(window.engineWindow)
      _ = engine.openEngineWindow(EngineWindowRequest(kind: .page, openerWindow: opener, bounds: nil,
                                                      profile: EngineProfileID("default"), initialURL: popupURL,
                                                      isPopup: true))
      XCTAssertEqual(set.controllers.filter(\.isPrivateWindow).count, 2, "fixture: the popup is a private window")

      set.archiveLittleArktsForTermination()

      XCTAssertTrue(archived.isEmpty, "\(kind)")
    }
  }

  /// Were a private page to get here anyway, neither a quit nor a close by hand keeps it.
  func testAPrivatePageInLittleArktIsNeverArchived() throws {
    let (set, engine) = try makeSet()
    let (little, _, _) = try openPopup(engine, set)
    little.isPrivate = true

    set.archiveLittleArktsForTermination()
    little.closeTab(nil)
    little.finishMotion()

    XCTAssertTrue(little.isClosed)
    XCTAssertTrue(archived.isEmpty)
  }

  /// No page loaded yet: no entry from a quit, as from a close by hand.
  func testAWindowWithoutAPageIsNotArchived() throws {
    let (set, engine) = try makeSet()
    let id = try XCTUnwrap(engine.openEngineWindow(EngineWindowRequest(
      kind: .page, bounds: nil, profile: EngineProfileID("default"), isPopup: true)))
    let little = try XCTUnwrap(set.littleArkts.first)
    XCTAssertNil(engine.activeTab(in: id).flatMap { engine.snapshot(of: $0)?.url }, "fixture: no address")

    set.archiveLittleArktsForTermination()
    XCTAssertTrue(archived.isEmpty, "quit")
    set.takeBackLittleArktsAfterCancelledQuit()
    little.closeTab(nil)
    little.finishMotion()

    XCTAssertTrue(archived.isEmpty, "close by hand")
  }

  // MARK: Idle (BH-137)

  func testIdleWindowsAreCandidatesFromTheirLastActivity() throws {
    let (set, engine) = try makeSet()
    let start = clock
    let (little, _, _) = try openPopup(engine, set)

    XCTAssertEqual(set.littleArktIdleCandidates().map(\.id), [little.id])
    XCTAssertEqual(set.littleArktIdleCandidates().first?.lastActiveAt, start)

    clock = start.addingTimeInterval(3600)
    little.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
    XCTAssertEqual(set.littleArktIdleCandidates().first?.lastActiveAt, start.addingTimeInterval(3600),
                   "leaving the window counts as activity")
  }

  func testAWindowInUseAPagePlayingSoundOrAskingBeforeLeavingIsNoCandidate() throws {  // BH-076
    let (set, engine) = try makeSet()
    let (inUse, _, _) = try openPopup(engine, set)
    let (audible, _, audibleTab) = try openPopup(engine, set)
    let (holding, _, holdingTab) = try openPopup(engine, set)
    let (calling, _, callingTab) = try openPopup(engine, set)
    let (idle, _, idleTab) = try openPopup(engine, set)
    set.littleArktIsInUse = { $0 === inUse }
    engine.listenForLeaving(idleTab)                            // it wants to know that it closes, it does not ask
    engine.setAudible(audibleTab, true)
    engine.holdClose(holdingTab)
    engine.setMediaUse(callingTab, .microphone)                 // #117: a quiet call

    XCTAssertEqual(set.littleArktIdleCandidates().map(\.id), [idle.id])
    _ = (audible, holding, calling)
  }

  /// #996: the tools of an inspected page would go with the window, and their console.
  func testAWindowWithOpenDeveloperToolsIsNotClosedAsIdle() throws {
    let (set, engine) = try makeSet()
    let (inspected, inspectedWindow, tab) = try openPopup(engine, set)
    let (idle, _, _) = try openPopup(engine, set)
    engine.dockTools(of: tab, .right)
    XCTAssertTrue(engine.hasOpenTools(tab))
    XCTAssertNotEqual(engine.snapshot(of: tab)?.wouldHoldClose, true, "the tools alone keep it")
    XCTAssertEqual(set.littleArktIdleCandidates().map(\.id), [idle.id])
    set.closeIdleLittleArkts([inspected.id])
    XCTAssertTrue(engine.windowIDs.contains(inspectedWindow), "tools opened after the pass picked it")

    engine.undockTools(of: tab)
    XCTAssertEqual(Set(set.littleArktIdleCandidates().map(\.id)), [inspected.id, idle.id])
  }

  func testIdleTimeStartsAgainWhenAPageStopsPlaying() throws {  // not closed the moment the sound ends
    let (set, engine) = try makeSet()
    let start = clock
    let (little, _, tab) = try openPopup(engine, set)
    engine.setAudible(tab, true)
    clock = start.addingTimeInterval(7 * 3600)
    XCTAssertTrue(set.littleArktIdleCandidates().isEmpty)

    engine.setAudible(tab, false)
    clock = start.addingTimeInterval(7 * 3600 + 60)

    XCTAssertEqual(set.littleArktIdleCandidates().map(\.id), [little.id])
    XCTAssertEqual(set.littleArktIdleCandidates().first?.lastActiveAt, start.addingTimeInterval(7 * 3600),
                   "the last pass that saw it playing")
  }

  func testClosingIdleWindowsArchivesThemAsIdle() throws {
    let (set, engine) = try makeSet()
    let (idle, idleWindow, _) = try openPopup(engine, set)
    let (kept, keptWindow, _) = try openPopup(engine, set)

    set.closeIdleLittleArkts([idle.id])
    idle.finishMotion()

    XCTAssertFalse(engine.windowIDs.contains(idleWindow))
    XCTAssertTrue(engine.windowIDs.contains(keptWindow))
    XCTAssertFalse(kept.isClosed)
    XCTAssertEqual(archived.map(\.url), [popupURL])
    XCTAssertEqual(archived.map(\.isIdle), [true])
  }

  /// Its page asks after all: nobody is there to answer, so the window stays, without a question.
  func testAnIdleWindowWhosePageAsksAfterAllStays() throws {
    let (set, engine) = try makeSet()
    engine.reportsLeaveSiteDialogs = true
    let (idle, idleWindow, tab) = try openPopup(engine, set)
    engine.listenForLeaving(tab)
    XCTAssertEqual(set.littleArktIdleCandidates().map(\.id), [idle.id])
    engine.onClientCall = { [weak engine] in
      if case .closeWindow(idleWindow) = $0 { engine?.holdClose(tab) }
    }

    set.closeIdleLittleArkts([idle.id])
    idle.finishMotion()

    XCTAssertEqual(engine.dialogAnswers.map(\.accepted), [false])
    XCTAssertTrue(engine.windowIDs.contains(idleWindow))
    XCTAssertFalse(idle.isClosed)
    XCTAssertTrue(archived.isEmpty)
    XCTAssertTrue(set.littleArktIdleCandidates().isEmpty, "it may ask, so the timer leaves it alone")
  }

  // MARK: Reopen Closed Tab (Cmd-Shift-T)

  /// Close Little Arkt Windows (#356) is the user's close too: a hidden window (Hide All) closes without the motion
  /// and is archived and reopenable, like a window on screen.
  func testCloseLittleArktWindowsArchivesHiddenWindowsAndTheyCanBeReopened() throws {
    let (set, engine) = try makeSet()
    let (hidden, hiddenID, _) = try openPopup(engine, set)
    hidden.window.orderOut(nil)
    let (shown, shownID, _) = try openPopup(engine, set)

    set.littleArktMenus.closeAllWindows(nil)

    XCTAssertTrue(hidden.isClosed, "the hidden window closes at once, without the motion")
    XCTAssertFalse(engine.windowIDs.contains(hiddenID))
    shown.finishMotion()
    XCTAssertTrue(shown.isClosed)
    XCTAssertFalse(engine.windowIDs.contains(shownID))
    XCTAssertEqual(archived.map(\.url), [popupURL, popupURL], "both pages go to the Archive")
    XCTAssertEqual(archived.map(\.isIdle), [false, false])

    XCTAssertNotNil(set.reopenClosedLittleArkt(), "Cmd-Shift-T brings the last one back")
    let reopened = try XCTUnwrap(set.reopenClosedLittleArkt(), "and the hidden one after it")
    let tab = try XCTUnwrap(reopened.engineWindow.flatMap { engine.activeTab(in: $0) })
    XCTAssertEqual(engine.snapshot(of: tab)?.url, popupURL)
    XCTAssertEqual(takenBack.count, 2)
  }

  func testReopenBringsTheLastClosedLittleArktBackAtItsLastFrame() throws {
    let (set, engine) = try makeSet()
    let (first, _, _) = try openPopup(engine, set)
    let (second, _, _) = try openPopup(engine, set)
    let frame = CGRect(x: 120, y: 140, width: 420, height: 520)
    second.window.setFrame(frame, display: false)
    first.closeTab(nil)
    first.finishMotion()
    second.closeTab(nil)
    second.finishMotion()
    XCTAssertTrue(set.canReopenClosedLittleArkt)

    let reopened = try XCTUnwrap(set.reopenClosedLittleArkt())

    XCTAssertEqual(reopened.window.frame, frame, "at its last frame")
    let id = try XCTUnwrap(reopened.engineWindow)
    let tab = try XCTUnwrap(engine.activeTab(in: id))
    XCTAssertEqual(engine.snapshot(of: tab)?.url, popupURL)
    XCTAssertEqual(takenBack.count, 1, "its Archive entry is taken back")
    XCTAssertTrue(set.canReopenClosedLittleArkt, "the earlier close is next")
    XCTAssertNotNil(set.reopenClosedLittleArkt())
    XCTAssertFalse(set.canReopenClosedLittleArkt)
    XCTAssertNil(set.reopenClosedLittleArkt())
  }

  func testCommandShiftTInALittleArktWindowReopensTheLastClosedOne() throws {
    let (set, engine) = try makeSet()
    let (closing, _, _) = try openPopup(engine, set)
    let (other, _, _) = try openPopup(engine, set)
    let item = NSMenuItem(title: "Reopen Closed Tab", action: #selector(ShellWindowController.reopenClosedTab(_:)),
                          keyEquivalent: "t")
    XCTAssertFalse(other.validateMenuItem(item), "nothing to reopen yet")
    closing.closeTab(nil)
    closing.finishMotion()
    XCTAssertTrue(other.validateMenuItem(item))

    other.reopenClosedTab(nil)

    XCTAssertEqual(set.littleArkts.count, 2)
    XCTAssertFalse(set.canReopenClosedLittleArkt)
  }

  func testReopenInAMainWindowWithNothingOfItsOwnReopensTheLittleArkt() throws {
    let (set, engine) = try makeSet()
    let main = set.openWindow()
    let (little, _, _) = try openPopup(engine, set)
    XCTAssertFalse(main.canReopenClosed)
    little.closeTab(nil)
    little.finishMotion()
    let item = NSMenuItem(title: "Reopen Closed Tab", action: #selector(ShellWindowController.reopenClosedTab(_:)),
                          keyEquivalent: "t")
    XCTAssertTrue(main.validateMenuItem(item))

    main.reopenClosedTab(nil)

    XCTAssertEqual(set.littleArkts.count, 1)
    XCTAssertFalse(set.canReopenClosedLittleArkt)
  }

  func testReopenSkipsAWindowWhoseEntryWasRestoredFromTheArchive() throws {
    let (set, engine) = try makeSet()
    let (first, _, _) = try openPopup(engine, set)
    let (second, _, _) = try openPopup(engine, set)
    let firstFrame = CGRect(x: 100, y: 100, width: 400, height: 500)
    first.window.setFrame(firstFrame, display: false)
    first.closeTab(nil)
    first.finishMotion()
    second.closeTab(nil)
    second.finishMotion()
    restoredEntries = [archiveIDs[1]]                       // the second page is a Today row now

    let reopened = try XCTUnwrap(set.reopenClosedLittleArkt())

    XCTAssertEqual(reopened.window.frame, firstFrame, "the earlier window came back instead")
    XCTAssertEqual(takenBack, [archiveIDs[0]])
    XCTAssertFalse(set.canReopenClosedLittleArkt)
  }

  // MARK: Reopen in a blank or incognito window (#726)

  /// Cmd-Shift-T in a blank or incognito window reopens only that window's own closes: with none, it reopens no
  /// Little Arkt, takes back no Archive entry, and the menu item is off.
  func testReopenInAPrivateWindowWithNothingOfItsOwnReopensNothing() throws {
    for presentation in [SidebarPresentation.blank, .incognito] {
      let (set, engine) = try makeSet()
      let (little, _, _) = try openPopup(engine, set)
      little.closeTab(nil)
      little.finishMotion()
      XCTAssertTrue(set.canReopenClosedLittleArkt, "\(presentation): a closed Little Arkt is there to reopen")
      takenBack = []
      let window = set.openPrivateWindow(privateURL, as: presentation, near: nil)
      XCTAssertTrue(window.isPrivateWindow)
      XCTAssertFalse(window.canReopenClosed, "\(presentation): nothing of its own")
      XCTAssertFalse(window.validateMenuItem(reopenItem()), "\(presentation): the item is off")

      window.reopenClosedTab(nil)

      XCTAssertTrue(set.littleArkts.isEmpty, "\(presentation): no normal Little Arkt comes back")
      XCTAssertTrue(takenBack.isEmpty, "\(presentation): no Archive entry is taken back")
      XCTAssertTrue(set.canReopenClosedLittleArkt, "\(presentation): the closed Little Arkt stays for a normal window")
      window.window?.performClose(nil)
    }
  }

  /// A blank or incognito window with a close of its own reopens that close, and still leaves the Little Arkt alone.
  func testReopenInAPrivateWindowReopensItsOwnClose() throws {
    for presentation in [SidebarPresentation.blank, .incognito] {
      let (set, engine) = try makeSet()
      let (little, _, _) = try openPopup(engine, set)
      little.closeTab(nil)
      little.finishMotion()
      takenBack = []
      let window = set.openPrivateWindow(privateURL, as: presentation, near: nil)
      window.peek.reduceMotion = { false }
      let peekURL = URL(string: "arkt-test://page/PrivatePeek")!
      window.rememberClosedPeek(ClosedPeek(parked: nil, sourceNode: nil, url: peekURL, linkOffset: .zero),
                                withSource: false)
      XCTAssertTrue(window.validateMenuItem(reopenItem()), "\(presentation): its own close is there to reopen")

      window.reopenClosedTab(nil)

      let session = try XCTUnwrap(window.peek.session, "\(presentation): its own close came back")
      XCTAssertEqual(engine.snapshot(of: session.tab)?.url, peekURL)
      XCTAssertTrue(set.littleArkts.isEmpty, "\(presentation): no normal Little Arkt comes back")
      XCTAssertTrue(takenBack.isEmpty, "\(presentation): no Archive entry is taken back")
      XCTAssertFalse(window.canReopenClosed)
      XCTAssertFalse(window.validateMenuItem(reopenItem()), "\(presentation): nothing of its own is left")

      window.reopenClosedTab(nil)

      XCTAssertTrue(set.littleArkts.isEmpty, "\(presentation): a second Cmd-Shift-T does not fall through either")
      XCTAssertTrue(takenBack.isEmpty)
      window.peek.animator.settleNow()
      window.window?.performClose(nil)
    }
  }

  /// Control: a normal window with nothing of its own still reopens the last closed Little Arkt and takes back its
  /// Archive entry (#355).
  func testReopenInANormalWindowStillReopensTheLittleArktAndTakesBackItsEntry() throws {
    let (set, engine) = try makeSet()
    let main = set.openWindow()
    XCTAssertFalse(main.isPrivateWindow)
    let (little, _, _) = try openPopup(engine, set)
    little.closeTab(nil)
    little.finishMotion()
    XCTAssertFalse(main.canReopenClosed)
    XCTAssertTrue(main.validateMenuItem(reopenItem()))

    main.reopenClosedTab(nil)

    let reopened = try XCTUnwrap(set.littleArkts.first, "the last closed Little Arkt comes back")
    let id = try XCTUnwrap(reopened.engineWindow)
    XCTAssertEqual(engine.activeTab(in: id).flatMap { engine.snapshot(of: $0)?.url }, popupURL)
    XCTAssertEqual(takenBack, [archiveIDs[0]], "its Archive entry is taken back")
    XCTAssertFalse(main.validateMenuItem(reopenItem()))
  }

  private let privateURL = URL(string: "arkt-test://page/Private")!

  private func reopenItem() -> NSMenuItem {
    NSMenuItem(title: "Reopen Closed Tab", action: #selector(ShellWindowController.reopenClosedTab(_:)),
               keyEquivalent: "t")
  }

  // MARK: Reopen with no key window (the app's router)

  func testTheRouterReopensTheLastLittleArktWhenNoWindowTakesTheAction() throws {
    let (set, engine) = try makeSet()
    let (little, _, _) = try openPopup(engine, set)
    let router = ReopenClosedRouter(windows: { set }, responder: { _ in nil })
    let item = NSMenuItem(title: "Reopen Closed Tab", action: #selector(ShellWindowController.reopenClosedTab(_:)),
                          keyEquivalent: "t")
    XCTAssertFalse(router.validateMenuItem(item))
    little.closeTab(nil)
    little.finishMotion()
    XCTAssertTrue(set.littleArkts.isEmpty, "no window left")
    XCTAssertTrue(router.validateMenuItem(item))

    router.reopenClosedTab(item)

    XCTAssertEqual(set.littleArkts.count, 1)
    XCTAssertFalse(router.validateMenuItem(item))
  }

  func testTheRouterLeavesTheActionToTheWindowThatTakesIt() throws {
    let (set, engine) = try makeSet()
    let (closing, _, _) = try openPopup(engine, set)
    let (key, _, _) = try openPopup(engine, set)
    var asked = 0
    key.onReopenClosed = { asked += 1 }
    let router = ReopenClosedRouter(windows: { set }, responder: { _ in key })
    closing.closeTab(nil)
    closing.finishMotion()

    router.reopenClosedTab(nil)

    XCTAssertEqual(asked, 1, "the key Little Arkt window handled it")
    XCTAssertEqual(set.littleArkts.count, 1)
  }
}
