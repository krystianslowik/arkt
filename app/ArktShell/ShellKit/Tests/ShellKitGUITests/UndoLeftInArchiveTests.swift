import AppKit
@testable import CoreBridge
import EngineAPI
@testable import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// An Undo of a Clear that brings nothing back says that the tabs are still in the Archive (#1271).
@MainActor
final class UndoLeftInArchiveTests: XCTestCase {
  private var source: ModelSidebarSource!
  private var set: ShellWindowSet!
  private var work: SpaceID!

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    var sidebar = SidebarModel.Sidebar()
    work = sidebar.addSpace(title: "Work")
    for name in ["first", "second"] {
      _ = try sidebar.addTab(url: EngineWorld.url(name), title: name, in: .today(work), at: nil)
    }
    source = ModelSidebarSource(sidebar: sidebar, now: { EngineWorld.now })
    let engine = InMemoryEngine()
    set = ShellWindowSet(engine: engine, sidebar: source, hostLookup: { [engine] in engine.host(of: $0) })
  }

  override func tearDown() async throws {
    set.closeAllForTesting()
    set = nil
    source = nil
  }

  private var archive: @MainActor ([NodeID]) -> Void {
    { [source] in _ = source!.archive($0, reason: .manual, at: EngineWorld.now) }
  }

  /// A window whose Archive gives nothing back, after a Clear of two tabs.
  private func clearedWindow() -> ShellWindowController {
    let window = set.openWindow(opensFirstTab: false)
    window.onArchive = archive
    window.onReopenArchived = { _ in [:] }
    window.perform(.clearToday, on: work)
    window.settlePendingClear()                                 // without its exit motion
    XCTAssertEqual(window.toasts.current?.text, "Archived 2 tabs", "fixture")
    return window
  }

  func testTheUndoOfTheMessageSaysSo() {
    let window = clearedWindow()
    window.toasts.performAction()
    XCTAssertEqual(window.toasts.current?.text, ToastText.restoreFailed)
  }

  func testCommandZSaysSo() {
    let window = clearedWindow()
    window.reopenClosedTab(nil)
    XCTAssertEqual(window.toasts.current?.text, ToastText.restoreFailed)
  }

  /// Without a browser window: the message's Undo, then the Edit menu's.
  private func clearedBoard() -> SpacesSectionController {
    let section = set.makeSpacesSection()
    section.announce = { _ in }
    section.onArchive = archive
    section.onReopenArchived = { _ in [:] }
    section.open(startsOver: true)
    section.perform(.clearToday, on: work)
    XCTAssertEqual(section.toasts.current?.text, "Archived 2 tabs", "fixture")
    return section
  }

  func testTheUndoOfTheBoardsMessageSaysSo() {
    let section = clearedBoard()
    section.toasts.performAction()
    XCTAssertEqual(section.toasts.current?.text, ToastText.restoreFailed)
  }

  func testUndoOnTheBoardSaysSo() {
    let section = clearedBoard()
    section.undo()
    XCTAssertEqual(section.toasts.current?.text, ToastText.restoreFailed)
  }
}
