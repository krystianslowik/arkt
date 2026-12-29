import AppKit
import Archive
@testable import CoreBridge
import EngineAPI
@testable import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// One Undo after "Clear Today Tabs", in a window and on the Library's board (#1271): what it says, and whether an
/// older close goes with the same press.
@MainActor
final class UndoAfterAClearTests: XCTestCase {
  private var source: ModelSidebarSource!
  private var set: ShellWindowSet!
  private var work: SpaceID!
  private var home: SpaceID!
  private var older: NodeID!
  private var kept: [ArchivedItem] = []
  /// Rows the Archive does not give back.
  private var lost: Swift.Set<NodeID> = []

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    var sidebar = SidebarModel.Sidebar()
    home = sidebar.addSpace(title: "Home")
    work = sidebar.addSpace(title: "Work")
    older = try sidebar.addTab(url: EngineWorld.url("older"), title: "older", in: .today(work), at: nil)
    source = ModelSidebarSource(sidebar: sidebar, now: { EngineWorld.now })
    let engine = InMemoryEngine()
    set = ShellWindowSet(engine: engine, sidebar: source, hostLookup: { [engine] in engine.host(of: $0) })
    set.configure = { [unowned self] in ($0.onArchive, $0.onReopenArchived) = (archive, reopen) }
    (kept, lost) = ([], [])
  }

  override func tearDown() async throws {
    set.closeAllForTesting()
    set = nil
    source = nil
  }

  private var archive: @MainActor ([NodeID]) -> Void {
    { [unowned self] in kept += source.archive($0, reason: .manual, at: EngineWorld.now) }
  }

  private var reopen: @MainActor ([ReturningRow]) -> [NodeID: NodeID] {
    { [unowned self] rows in
      let items = Dictionary(kept.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
      let back = source.restore(rows.filter { !lost.contains($0.node) }, from: items, fallbackSpace: home)
      kept.removeAll { back[$0.id] != nil }
      return back.mapValues(\.nodeID)
    }
  }

  private var today: [NodeID] { source.children(of: .today(work)) }

  private func addTabs(_ names: String...) throws -> [NodeID] {
    try names.map { try source.addTab(url: EngineWorld.url($0), title: $0, in: .today(work), at: nil) }
  }

  private func openWindow() -> ShellWindowController { set.openWindow(opensFirstTab: false) }

  private func clear(_ window: ShellWindowController) {
    window.perform(.clearToday, on: work)
    window.settlePendingClear()                                 // without its exit motion
  }

  private func board() -> SpacesSectionController {
    let section = set.makeSpacesSection()
    section.announce = { _ in }
    (section.onArchive, section.onReopenArchived) = (archive, reopen)
    section.open(startsOver: true)
    return section
  }

  // MARK: Taken back already

  /// Cleared on the board, taken back and cleared again in the window: the board's Undo has nothing to say.
  private func boardAfterATakenBackClear() -> SpacesSectionController {
    let window = openWindow(), section = board()
    section.perform(.clearToday, on: work)
    XCTAssertEqual(section.toasts.current?.text, "Archived 1 tab", "fixture")
    window.reopenClosedTab(nil)
    XCTAssertEqual(today, [older], "fixture")
    clear(window)
    XCTAssertTrue(today.isEmpty, "fixture")
    return section
  }

  func testTheBoardSaysNothingOfAClearTakenBackInTheWindow() {
    let section = boardAfterATakenBackClear()
    section.undo()
    XCTAssertNotEqual(section.toasts.current?.text, ToastText.restoreFailed)
  }

  func testNorDoesTheBoardsMessage() {
    let section = boardAfterATakenBackClear()
    section.toasts.performAction()
    XCTAssertNotEqual(section.toasts.current?.text, ToastText.restoreFailed)
  }

  // MARK: Fallen off the window's stack

  /// A move, a Clear on the board, then enough closes in the window that it forgets that Clear.
  private func boardAfterAForgottenClear() throws -> (SpacesSectionController, NodeID) {
    let pin = try source.addTab(url: EngineWorld.url("pin"), title: "pin", in: .pinned(work), at: nil)
    let window = openWindow(), section = board()
    section.move([pin], toSpace: home)
    section.perform(.clearToday, on: work)
    for index in 0..<ReopenStack.defaultCapacity {
      _ = try addTabs("later \(index)")
      clear(window)
    }
    return (section, pin)
  }

  func testTheBoardSaysThatAForgottenClearCannotComeBack() throws {
    let (section, pin) = try boardAfterAForgottenClear()
    section.undo()
    XCTAssertEqual(section.toasts.current?.text, ToastText.restoreFailed)
    XCTAssertEqual(source.spaceID(containing: pin), home, "the move waits for the next press")

    section.undo()
    XCTAssertEqual(source.spaceID(containing: pin), work)
  }

  // MARK: Older items

  func testCommandZStopsAtAClearThatCannotComeBack() throws {
    let window = openWindow()
    clear(window)
    let newer = try addTabs("newer")
    clear(window)
    lost = Swift.Set(newer)

    window.reopenClosedTab(nil)
    XCTAssertEqual(window.toasts.current?.text, ToastText.restoreFailed)
    XCTAssertTrue(today.isEmpty, "the older Clear waits for the next press")

    window.reopenClosedTab(nil)
    XCTAssertEqual(today, [older])
  }

  func testUndoOnTheBoardStopsThereToo() throws {
    let section = board()
    section.perform(.clearToday, on: work)
    let newer = try addTabs("newer")
    section.perform(.clearToday, on: work)
    lost = Swift.Set(newer)

    section.undo()
    XCTAssertEqual(section.toasts.current?.text, ToastText.restoreFailed)
    XCTAssertTrue(today.isEmpty)

    section.undo()
    XCTAssertEqual(today, [older])
  }

  // MARK: Some back, and a Space that went

  func testSomeTabsBackIsNoFailure() throws {
    for usesBoard in [false, true] {
      let added = try addTabs("a", "b")
      let window = openWindow(), section = board()
      if usesBoard { section.perform(.clearToday, on: work) } else { clear(window) }
      lost = [added[1]]
      if usesBoard { section.undo() } else { window.reopenClosedTab(nil) }
      XCTAssertNotNil(source.node(added[0]), "board \(usesBoard)")
      XCTAssertNil(source.node(added[1]))
      XCTAssertNotEqual(window.toasts.current?.text, ToastText.restoreFailed)
      XCTAssertNotEqual(section.toasts.current?.text, ToastText.restoreFailed)
      lost = []
      window.close()
    }
  }

  func testTheTabsOfADeletedSpaceComeBackElsewhere() throws {
    for usesBoard in [false, true] {
      work = try source.addSpace(title: "Gone \(usesBoard)")
      let added = try addTabs("a")
      let window = openWindow(), section = board()
      if usesBoard { section.perform(.clearToday, on: work) } else { clear(window) }
      _ = source.removeSpace(work, at: EngineWorld.now)
      XCTAssertNil(source.space(work), "fixture")
      if usesBoard { section.undo() } else { window.reopenClosedTab(nil) }
      XCTAssertNotNil(source.node(added[0]), "board \(usesBoard)")
      XCTAssertNotEqual(window.toasts.current?.text, ToastText.restoreFailed)
      XCTAssertNotEqual(section.toasts.current?.text, ToastText.restoreFailed)
      window.close()
    }
  }
}
