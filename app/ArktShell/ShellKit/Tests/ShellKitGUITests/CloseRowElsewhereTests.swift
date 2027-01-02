import AppKit
import Archive
@testable import CoreBridge
import EngineAPI
@testable import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// Closing a Today row whose page is open in another window. A page that would ask before it closes is asked there;
/// every other one goes with its row, as before.
@MainActor
final class CloseRowElsewhereTests: XCTestCase {
  private var engine: InMemoryEngine!
  private var source: ModelSidebarSource!
  private var set: ShellWindowSet!
  private var space: SpaceID!
  private var rows: [NodeID] = []
  private var here: ShellWindowController!, other: ShellWindowController!
  /// The pages that were closed without a chance to ask.
  private var unasked: [TabID] = []
  private var archived: [UUID: ArchivedItem] = [:]

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    var sidebar = SidebarModel.Sidebar()
    space = sidebar.addSpace(title: "Work")
    rows = try (0..<6).map {
      try sidebar.addTab(url: URL(string: "https://example.com/\($0)")!, title: "T\($0)", in: .today(space))
    }
    engine = InMemoryEngine()
    engine.reportsLeaveSiteDialogs = true
    source = ModelSidebarSource(sidebar: sidebar)
    set = ShellWindowSet(engine: engine, sidebar: source, hostLookup: { [engine] in engine!.host(of: $0) })
    set.configure = { [unowned self] in
      $0.onArchive = { [unowned self] in
        for item in source.archive($0, reason: .manual, at: .now) { archived[item.id] = item }
      }
      $0.onReopenArchived = { [unowned self] in
        let back = source.restore($0, from: archived, fallbackSpace: space)
        back.keys.forEach { archived[$0] = nil }
        return back.mapValues(\.nodeID)
      }
    }
    (here, other) = (set.openWindow(opensFirstTab: false), set.openWindow(opensFirstTab: false))
    here.activate(node: rows[0])
    here.window?.makeKeyAndOrderFront(nil)
    engine.onClientCall = { [unowned self] in
      if case .closeTab(let tab, .skipUnloadHandlers) = $0 { unasked.append(tab) }
    }
  }

  override func tearDown() async throws {
    engine.onClientCall = nil
    set.closeAllForTesting()
    (here, other, set, source, engine) = (nil, nil, nil, nil, nil)
  }

  /// Opens `row` in the other window, behind its tab `rows[1]`.
  private func openBehind(_ row: NodeID, asks: Bool = true) throws -> TabID {
    other.activate(node: row)
    let page = try XCTUnwrap(other.tabsByNode[row])
    if asks { engine.holdClose(page) }
    other.activate(node: rows[1])
    XCTAssertFalse(other.visibleNodes.contains(row))
    return page
  }

  private var today: [NodeID] { source.children(of: .today(space)) }

  private func without(_ gone: NodeID...) -> [NodeID] { rows.filter { !gone.contains($0) } }

  private func expectAsked(_ row: NodeID, _ page: TabID, _ way: String, line: UInt = #line) {
    XCTAssertEqual(today.contains(row), true, "\(way): the row waits", line: line)
    XCTAssertFalse(unasked.contains(page), "\(way): closed without a question", line: line)
    XCTAssertEqual(engine.snapshot(of: page)?.isClosing, true, "\(way): asked", line: line)
    XCTAssertEqual(other.visibleNodes, [row], "\(way): the page that asks is shown", line: line)
    XCTAssertNotNil(other.javaScriptDialogs.pending[page], "\(way): the question", line: line)
    XCTAssertNotNil(other.javaScriptDialogs.panel(for: page), "\(way): the question is on screen", line: line)
    XCTAssertTrue(frontWindow === other.window, "\(way): the window comes forward", line: line)
  }

  /// The frontmost of the two windows.
  private var frontWindow: NSWindow? {
    NSApp.orderedWindows.first { $0 === here.window || $0 === other.window }
  }

  // MARK: Every way to close one row

  func testEveryCloseOfOneRowAsksInTheWindowOfItsPage() throws {
    let row = rows[3]
    let page = try openBehind(row)
    let ways: [(String, @MainActor () throws -> Void)] = [
      ("the close button", { [here] in here!.sidebarController.onClose?(row) }),
      ("the menu", { [here] in here!.perform(.archive([row])) }),
      ("the tab switcher", { [here] in here!.tabSwitcher.onClose(row) }),
    ]
    for (way, close) in ways {
      other.activate(node: rows[1])
      here.window?.makeKeyAndOrderFront(nil)
      XCTAssertTrue(frontWindow === here.window)
      try close()
      expectAsked(row, page, way)

      XCTAssertTrue(engine.answerDialog(page, accept: false))
      XCTAssertEqual(today, rows, "\(way): Stay keeps the row")
      XCTAssertEqual(other.tabsByNode[row], page, "\(way): and its page")
      XCTAssertEqual(engine.snapshot(of: page)?.isClosing, false)
      XCTAssertTrue(other.pendingArchives.isEmpty)
    }
    here.close(node: row)
    XCTAssertTrue(engine.answerDialog(page, accept: true))
    XCTAssertEqual(today, without(row), "Leave archives the row")
    XCTAssertNil(engine.snapshot(of: page))
    XCTAssertEqual(here.currentNode, rows[0], "this window stays on its tab")
  }

  func testAPageWithoutAQuestionGoesAtOnceAndItsWindowStaysBehind() throws {
    let page = try openBehind(rows[3], asks: false)
    here.close(node: rows[3])
    XCTAssertEqual(today, without(rows[3]))
    XCTAssertNil(engine.snapshot(of: page))
    XCTAssertEqual(other.visibleNodes, [rows[1]])
    XCTAssertTrue(frontWindow === here.window)
  }

  func testTheClosedRowComesBackInTheWindowThatAsked() throws {
    let page = try openBehind(rows[3])
    here.close(node: rows[3])
    XCTAssertTrue(here.reopenStack.isEmpty, "the page asks: the other window has the close now")
    XCTAssertTrue(engine.answerDialog(page, accept: true))
    XCTAssertEqual(other.reopenStack.archivedNodes, [rows[3]])
    XCTAssertTrue(here.reopenStack.isEmpty)
  }

  // MARK: After the question

  /// The question covered what the other window showed: it is back once the page is gone.
  func testTheOtherWindowGoesBackToItsTab() throws {
    let page = try openBehind(rows[3])
    here.close(node: rows[3])
    XCTAssertTrue(engine.answerDialog(page, accept: true))
    XCTAssertEqual(other.visibleNodes, [rows[1]])
    XCTAssertEqual(other.currentNode, rows[1])
  }

  func testTheOtherWindowGoesBackToItsSpace() throws {
    let second = try source.addSpace(title: "Two", after: nil)
    let far = try source.addTab(url: URL(string: "https://example.com/far")!, title: "Far", in: .today(second))
    let page = try openBehind(rows[3])
    other.activate(node: far)
    here.close(node: rows[3])
    expectAsked(rows[3], page, "another Space")
    XCTAssertEqual(other.currentSpace, space)
    XCTAssertTrue(engine.answerDialog(page, accept: true))
    XCTAssertEqual(other.currentSpace, second)
    XCTAssertEqual(other.visibleNodes, [far])
  }

  /// The page belongs to another profile than the one the other window shows.
  func testTheOtherWindowGoesBackFromAPageOfAnotherProfile() throws {
    set.closeAllForTesting()
    var sidebar = SidebarModel.Sidebar()
    let work = try sidebar.addProfile(name: "Work")
    let home = sidebar.addSpace(title: "Home"), office = sidebar.addSpace(title: "Office", profile: work)
    let near = try (0..<2).map {
      try sidebar.addTab(url: URL(string: "https://example.com/h\($0)")!, title: "H", in: .today(home))
    }
    let far = try (0..<2).map {
      try sidebar.addTab(url: URL(string: "https://example.com/w\($0)")!, title: "W", in: .today(office))
    }
    engine.openProfiles.insert(EngineProfileID(work))
    source = ModelSidebarSource(sidebar: sidebar)
    set = ShellWindowSet(engine: engine, sidebar: source, hostLookup: { [engine] in engine!.host(of: $0) })
    set.configure = { [unowned self] in
      $0.onArchive = { [unowned self] in source.archive($0, reason: .manual, at: .now) }
    }
    (here, other) = (set.openWindow(opensFirstTab: false), set.openWindow(opensFirstTab: false))
    here.activate(node: near[0])
    other.activate(node: far[0])
    let page = try XCTUnwrap(other.tabsByNode[far[0]])
    engine.holdClose(page)
    other.activate(node: near[1])
    here.close(node: far[0])
    XCTAssertEqual(other.visibleNodes, [far[0]])
    XCTAssertTrue(engine.answerDialog(page, accept: true))
    XCTAssertEqual(other.currentSpace, home)
    XCTAssertEqual(other.visibleNodes, [near[1]])
  }

  /// The user is on the page already when its question comes: a neighbor follows, not an empty card.
  func testAPageShownBeforeItsQuestionLeavesItsNeighbor() throws {
    engine.reportsLeaveSiteDialogs = false
    let page = try openBehind(rows[3])
    here.close(node: rows[3])
    other.activate(node: rows[3])
    other.handle(.dialogRequested(JavaScriptDialog(
      id: DialogID(), tab: page, kind: .beforeUnload, title: "Leave site?", message: "", defaultPromptText: nil,
      acceptTitle: "Leave", cancelTitle: "Stay")))
    XCTAssertTrue(engine.answerDialog(page, accept: true))
    XCTAssertEqual(other.visibleNodes, [rows[4]])
  }

  /// The user closed the row there and went to another tab: a close from here shows that question again.
  func testARowThatAsksInTheOtherWindowAlreadyComesForward() throws {
    let page = try openBehind(rows[3])
    other.close(node: rows[3])
    other.activate(node: rows[1])
    here.window?.makeKeyAndOrderFront(nil)
    here.close(node: rows[3])
    expectAsked(rows[3], page, "asking already")
    XCTAssertTrue(engine.answerDialog(page, accept: true))
    XCTAssertEqual(other.visibleNodes, [rows[1]])
    XCTAssertEqual(other.reopenStack.archivedNodes, [rows[3]])
    XCTAssertTrue(here.reopenStack.isEmpty)
  }

  /// Another tab chosen while the page asks stays.
  func testATabChosenDuringTheQuestionStays() throws {
    let page = try openBehind(rows[3])
    here.close(node: rows[3])
    other.activate(node: rows[5])
    XCTAssertTrue(engine.answerDialog(page, accept: true))
    XCTAssertEqual(other.visibleNodes, [rows[5]])
  }

  /// The row's neighbor is the tab this window shows: it stays here with its page.
  func testTheTabShownHereStaysHere() throws {
    other.activate(node: rows[3])
    let page = try XCTUnwrap(other.tabsByNode[rows[3]])
    engine.holdClose(page)
    for isShownThere in [false, true] {
      if !isShownThere { other.activate(node: rows[1]) } else { other.activate(node: rows[3]) }
      here.activate(node: rows[4])
      let mine = try XCTUnwrap(here.currentTab)
      here.close(node: rows[3])
      XCTAssertTrue(engine.answerDialog(page, accept: isShownThere))
      XCTAssertEqual(here.currentTab, mine, "shown there: \(isShownThere)")
      XCTAssertEqual(here.tabsByNode[rows[4]], mine)
    }
    XCTAssertEqual(today, without(rows[3]))
    XCTAssertEqual(other.currentNode, rows[5], "the next one that no other window shows")
  }

  /// The same for a close in the window itself.
  func testCommandWPassesOverATabAnotherWindowShows() throws {
    other.activate(node: rows[3])
    here.activate(node: rows[4])
    let mine = try XCTUnwrap(here.currentTab)
    other.closeTab(nil)
    XCTAssertEqual(today, without(rows[3]))
    XCTAssertEqual(here.currentTab, mine)
    XCTAssertEqual(other.currentNode, rows[5])
  }

  // MARK: Pages that hold a close and do not ask

  /// Most pages hold their close for a moment and go without a question: nobody sees the other window.
  func testAPageThatHoldsItsCloseAndNeverAsksGoesUnseen() throws {
    engine.reportsLeaveSiteDialogs = false
    let pages = try rows[2...4].map { try openBehind($0) }
    here.closeAll(Array(rows[2...4]))
    XCTAssertEqual(today, rows, "the pages run their handlers")
    for page in pages {
      XCTAssertNil(here.toasts.current, "the toast comes once")
      XCTAssertTrue(engine.answerDialog(page, accept: true))
    }
    XCTAssertEqual(today, without(rows[2], rows[3], rows[4]))
    XCTAssertTrue(frontWindow === here.window)
    XCTAssertEqual(other.visibleNodes, [rows[1]])
    XCTAssertEqual(here.currentNode, rows[0])
    XCTAssertEqual(here.toasts.current?.text, "Archived 3 tabs")
    XCTAssertEqual(here.reopenStack.archivedNodes, [rows[2], rows[3], rows[4]], "the Undo is here")
    XCTAssertTrue(other.reopenStack.isEmpty)
    XCTAssertTrue(other.parkedTabs.isEmpty, "no copies are left")
  }

  /// The engine says that the pages only listen for their end: the rows go at once, and the pages still hear it.
  func testPagesThatOnlyListenGoWithTheirRowsAndFinish() throws {
    let pages = try rows[2...4].map { try openBehind($0, asks: false) }
    pages.forEach(engine.listenForLeaving)
    here.closeAll(Array(rows[2...4]))
    XCTAssertEqual(today, without(rows[2], rows[3], rows[4]))
    XCTAssertEqual(here.toasts.current?.text, "Archived 3 tabs")
    XCTAssertTrue(unasked.isEmpty, "their handlers run")
    XCTAssertTrue(frontWindow === here.window)
    XCTAssertEqual(other.visibleNodes, [rows[1]])
    waitUntil("the pages are gone") { pages.allSatisfy { self.engine.snapshot(of: $0) == nil } }
    here.toasts.performAction()
    XCTAssertEqual(today, rows)
  }

  /// The window goes before its page is done: nothing closed, so there is nothing to reopen.
  func testAWindowThatGoesBeforeItsPageIsDoneLeavesNothingToReopen() throws {
    engine.reportsLeaveSiteDialogs = false
    _ = try openBehind(rows[3])
    here.close(node: rows[3])
    XCTAssertEqual(here.reopenStack.archivedNodes, [rows[3]])
    engine.engineEndWindow(try XCTUnwrap(other.engineWindow), reason: .userClose)
    XCTAssertEqual(today, rows)
    XCTAssertTrue(here.reopenStack.isEmpty)
  }

  // MARK: Several rows

  /// Cmd-W with several rows selected.
  func testASelectionAsksForItsPageAndArchivesTheRest() throws {
    let page = try openBehind(rows[3])
    let outline = try XCTUnwrap(here.sidebarController.currentPage?.outlineController)
    for row in [rows[2], rows[3], rows[4]] {
      outline.handleClick(row: outline.row(for: row), modifiers: .command)
    }
    outline.handleClick(row: outline.row(for: rows[0]), modifiers: .command)
    XCTAssertEqual(here.sidebarController.selectedNodes, [rows[2], rows[3], rows[4]])
    here.closeTab(nil)
    expectAsked(rows[3], page, "Cmd-W")
    XCTAssertEqual(today, without(rows[2], rows[4]))
    XCTAssertEqual(here.reopenStack.archivedNodes, [rows[2], rows[4]])
    XCTAssertEqual(here.toasts.current?.text, "Archived 2 tabs", "what the Undo here brings back")
    XCTAssertTrue(engine.answerDialog(page, accept: true))
    XCTAssertEqual(today, without(rows[2], rows[3], rows[4]))
    XCTAssertEqual(here.toasts.current?.text, "Archived 2 tabs", "the other window has the third")
    here.toasts.performAction()
    XCTAssertEqual(today, without(rows[3]))
    XCTAssertTrue(other.reopenClosed())
    XCTAssertEqual(Set(today), Set(rows))
  }

  /// The same in one window: the row that waits is not counted until it is gone.
  func testTheToastCountsOnlyTheRowsThatWent() throws {
    here.activate(node: rows[3])
    let page = try XCTUnwrap(here.tabsByNode[rows[3]])
    engine.holdClose(page)
    here.activate(node: rows[0])
    here.closeAll([rows[2], rows[3], rows[4]])
    XCTAssertEqual(here.toasts.current?.text, "Archived 2 tabs")
    XCTAssertTrue(engine.answerDialog(page, accept: true))
    XCTAssertEqual(here.toasts.current?.text, "Archived 3 tabs", "one Undo brings all three back")
    here.toasts.performAction()
    XCTAssertEqual(today, rows)
    XCTAssertTrue(here.reopenStack.isEmpty)
  }

  /// Undo while one page still asks brings back what the toast said; the row that asks keeps its own way back.
  func testUndoWhileARowAsksLeavesThatRowItsOwnEntry() throws {
    here.activate(node: rows[3])
    let page = try XCTUnwrap(here.tabsByNode[rows[3]])
    engine.holdClose(page)
    here.activate(node: rows[0])
    here.closeAll([rows[2], rows[3], rows[4]])
    XCTAssertEqual(here.toasts.current?.text, "Archived 2 tabs")
    here.toasts.performAction()
    XCTAssertEqual(today, rows)
    XCTAssertEqual(here.tabsByNode[rows[3]], page)
    XCTAssertNotNil(here.javaScriptDialogs.pending[page])
    XCTAssertTrue(engine.answerDialog(page, accept: true))
    XCTAssertEqual(today, without(rows[3]))
    XCTAssertTrue(here.reopenClosed())
    XCTAssertEqual(today, rows)
    XCTAssertTrue(here.parkedTabs.isEmpty)
  }

  func testTheToastDoesNotCountARowTheUserKeeps() throws {
    here.activate(node: rows[3])
    let page = try XCTUnwrap(here.tabsByNode[rows[3]])
    engine.holdClose(page)
    here.activate(node: rows[0])
    here.closeAll([rows[2], rows[3]])
    XCTAssertNil(here.toasts.current, "one tab went")
    XCTAssertTrue(engine.answerDialog(page, accept: false))
    XCTAssertNil(here.toasts.current)
    XCTAssertTrue(here.reportedClears.isEmpty)
  }

  /// Each answer shows the next question; after the last one the window is back on its tab, whatever the order.
  func testSeveralQuestionsEndOnTheTabShownBeforeTheFirst() throws {
    for (closed, isReversed) in [([rows[2], rows[3]], false), ([rows[4], rows[5]], true)] {
      let pages = try closed.map { try openBehind($0) }
      here.closeAll(closed)
      for page in isReversed ? pages.reversed() : pages { XCTAssertTrue(engine.answerDialog(page, accept: true)) }
      XCTAssertEqual(other.visibleNodes, [rows[1]], "the latest first: \(isReversed)")
      XCTAssertTrue(other.reopenStack.archivedNodes.isSuperset(of: closed))
    }
    XCTAssertTrue(here.reopenStack.isEmpty)
  }

  /// The current tab closes too: the tab shown next is not the one that waits, whose page would move here.
  func testTheNextTabIsNotOneThatWaitsInAnotherWindow() throws {
    let page = try openBehind(rows[3])
    here.activate(node: rows[2])
    here.closeAll([rows[2], rows[3]])
    expectAsked(rows[3], page, "both")
    XCTAssertEqual(today, without(rows[2]))
    XCTAssertEqual(here.currentNode, rows[4])
  }

  func testTwoClosesQuicklyAfterEachOtherWaitForTheirOwnAnswers() throws {
    let first = try openBehind(rows[3]), second = try openBehind(rows[4])
    here.close(node: rows[3])
    here.close(node: rows[3])                                   // the same row again
    here.close(node: rows[4])
    expectAsked(rows[4], second, "the second row")
    XCTAssertEqual(engine.snapshot(of: first)?.isClosing, true)
    XCTAssertEqual(today, rows)
    XCTAssertTrue(engine.answerDialog(second, accept: true))
    XCTAssertEqual(today, without(rows[4]), "the first row has its own question")
    XCTAssertEqual(other.visibleNodes, [rows[3]], "and it is shown next")
    XCTAssertNotNil(other.javaScriptDialogs.panel(for: first))
    XCTAssertTrue(engine.answerDialog(first, accept: false))
    XCTAssertEqual(today, without(rows[4]))
    XCTAssertTrue(unasked.allSatisfy { $0 != first && $0 != second })
  }

  // MARK: The other window

  func testAMinimizedWindowComesBackToAsk() throws {
    let page = try openBehind(rows[3])
    let window = try XCTUnwrap(other.window)
    window.miniaturize(nil)
    waitUntil("the window is minimized") { window.isMiniaturized }
    here.close(node: rows[3])
    waitUntil("the window is back") { !window.isMiniaturized && window.isVisible }
    waitUntil("the question is on screen") { self.other.javaScriptDialogs.panel(for: page) != nil }
    expectAsked(rows[3], page, "minimized")
  }

  /// The window goes while its page asks: nothing waits any more, and the row stays as after any closed window.
  func testTheWindowClosingMeanwhileLeavesTheRow() throws {
    let page = try openBehind(rows[3])
    here.close(node: rows[3])
    engine.engineEndWindow(try XCTUnwrap(other.engineWindow), reason: .userClose)
    XCTAssertNil(engine.snapshot(of: page))
    XCTAssertEqual(today, rows)
    here.close(node: rows[3])
    XCTAssertEqual(today, without(rows[3]), "nothing holds the row now")
  }

  /// The window is being closed already and asks: the row's close joins that question.
  func testAWindowThatIsAskingAlreadyIsNotAskedTwice() throws {
    let page = try openBehind(rows[3])
    other.window?.performClose(nil)
    XCTAssertEqual(engine.snapshot(of: page)?.isClosing, true)
    here.close(node: rows[3])
    expectAsked(rows[3], page, "closing")
    XCTAssertTrue(engine.answerDialog(page, accept: false))
    XCTAssertEqual(today, rows)
    XCTAssertTrue(other.pendingArchives.isEmpty)
  }

  // MARK: Splits and Peeks

  func testASplitWithAPaneThatWouldAsk() throws {
    try source.addToSplit(.existing(rows[5]), target: rows[4], at: 1, orientation: .horizontal)
    guard case .split(let split)? = source.parent(of: rows[4]) else { return XCTFail("no split") }
    other.activate(node: rows[5])
    let pane = try XCTUnwrap(other.tabsByNode[rows[5]])
    engine.holdClose(pane)
    other.activate(node: rows[1])
    here.close(node: split)
    XCTAssertNotNil(source.node(split))
    XCTAssertFalse(unasked.contains(pane))
    XCTAssertTrue(other.visibleNodes.contains(rows[5]))
    XCTAssertTrue(engine.answerDialog(pane, accept: true))
    XCTAssertNil(source.node(split))
  }

  /// A question keeps one pane's page in the first window while the other window shows the split, so each window has a
  /// page that would ask. Both ask, one after the other.
  func testASplitWithAPageInEachWindowAsksInBoth() throws {
    for answer in [true, false] {
      let pair = answer ? [rows[2], rows[3]] : [rows[4], rows[5]]
      try source.addToSplit(.existing(pair[1]), target: pair[0], at: 1, orientation: .horizontal)
      guard case .split(let split)? = source.parent(of: pair[0]) else { return XCTFail("no split") }
      here.activate(node: pair[0])
      let first = try XCTUnwrap(here.tabsByNode[pair[0]]), second = try XCTUnwrap(here.tabsByNode[pair[1]])
      engine.holdClose(first)
      engine.holdClose(second)
      here.close(node: pair[0])
      other.activate(node: pair[1])
      XCTAssertTrue(engine.answerDialog(first, accept: false))
      XCTAssertEqual(here.tabsByNode[pair[0]], first, "fixture")
      XCTAssertEqual(other.tabsByNode[pair[1]], second, "fixture")

      here.close(node: split)
      XCTAssertTrue(engine.answerDialog(first, accept: true))
      XCTAssertNotNil(source.node(split), "the other page asks first")
      XCTAssertEqual(engine.snapshot(of: second)?.isClosing, true)
      XCTAssertNotNil(other.javaScriptDialogs.panel(for: second))
      XCTAssertNotNil(here.currentTab, "this window shows a tab meanwhile")
      XCTAssertTrue(engine.answerDialog(second, accept: answer))
      XCTAssertEqual(source.node(split) == nil, answer)
      XCTAssertEqual(engine.snapshot(of: second) == nil, answer)
      XCTAssertFalse(unasked.contains(second))
      XCTAssertEqual(other.reopenStack.archivedNodes.contains(split), answer)
      XCTAssertFalse(here.reopenStack.archivedNodes.contains(split))
    }
  }

  /// Archive Below on a pane closes the panes below it one by one; the one that waits is not counted.
  func testArchiveBelowInASplitAsksForItsPane() throws {
    for (index, row) in rows[3...].enumerated() {
      try source.addToSplit(.existing(row), target: rows[2], at: index + 1, orientation: .horizontal)
    }
    other.activate(node: rows[4])
    let pane = try XCTUnwrap(other.tabsByNode[rows[4]])
    engine.holdClose(pane)
    other.activate(node: rows[1])
    here.perform(.archiveBelow(rows[2]))
    XCTAssertNil(source.node(rows[3]))
    XCTAssertNil(source.node(rows[5]))
    XCTAssertNotNil(source.node(rows[4]))
    XCTAssertFalse(unasked.contains(pane))
    XCTAssertEqual(Set(here.reopenStack.archivedNodes), [rows[3], rows[5]])
    XCTAssertTrue(engine.answerDialog(pane, accept: true))
    XCTAssertNil(source.node(rows[4]))
  }

  /// A Peek closes with its page and has no question of its own: its window shows it, and nothing closes.
  func testAPeekThatWouldAskIsShownAndKept() throws {
    for isHidden in [true, false] {
      let page = try openBehind(rows[3], asks: false)
      other.activate(node: rows[3])
      other.peek.open(URL(string: "https://example.com/peek")!, from: page)
      let peek = try XCTUnwrap(other.peek.session).tab
      engine.holdClose(peek)
      if isHidden { other.activate(node: rows[1]) }
      here.window?.makeKeyAndOrderFront(nil)
      here.close(node: rows[3])
      XCTAssertEqual(today, rows)
      XCTAssertEqual(other.peek.session?.tab, peek, "hidden before: \(isHidden)")
      XCTAssertEqual(engine.snapshot(of: page)?.isClosing, false)
      XCTAssertTrue(frontWindow === other.window)
      XCTAssertFalse(unasked.contains(peek))
      engine.closeTab(peek, mode: .skipUnloadHandlers)
    }
  }

  /// From there every close works as always: the row can go with its Peek, and once the Peek is closed, from either
  /// window.
  func testTheRowOfAShownPeekCanStillBeClosed() throws {
    let ways: [(String, @MainActor (NodeID) -> Void)] = [
      ("the close button in front", { [other] in other!.sidebarController.onClose?($0) }),
      ("the menu in front", { [other] in other!.perform(.archive([$0])) }),
      ("Cmd-W in front, the Peek first", { [other] _ in
        other!.closeTab(nil)
        waitUntil("the Peek is closed") { other!.peek.session == nil }
        other!.closeTab(nil)
      }),
      ("the first window, once the Peek is closed", { [here, other] in
        other!.closeTab(nil)
        waitUntil("the Peek is closed") { other!.peek.session == nil }
        here!.close(node: $0)
      }),
    ]
    for (row, (way, close)) in zip(rows[2...], ways) {
      let page = try openBehind(row, asks: false)
      other.activate(node: row)
      other.peek.open(URL(string: "https://example.com/peek")!, from: page)
      let peek = try XCTUnwrap(other.peek.session).tab
      engine.holdClose(peek)
      other.activate(node: rows[1])
      here.close(node: row)
      XCTAssertTrue(today.contains(row), way)
      XCTAssertEqual(other.peek.session?.tab, peek, "\(way): the hidden Peek is shown")
      close(row)
      XCTAssertFalse(today.contains(row), way)
      XCTAssertNil(engine.snapshot(of: page), way)
      XCTAssertNil(engine.snapshot(of: peek), way)
    }
  }
}
