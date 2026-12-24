import AppKit
import Archive
import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// A name typed in the sidebar while its row is archived before Return (#1153): the name goes with the row.
@MainActor
final class RenameArchiveTests: XCTestCase {
  private var engine: InMemoryEngine!
  private var source: ModelSidebarSource!
  private var controller: ShellWindowController!
  private var archived: [ArchivedItem] = []
  private var work: UUID!
  private var today: [UUID] = []
  private var pinned: UUID!

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    var sidebar = SidebarModel.Sidebar()
    work = sidebar.addSpace(title: "Work")
    pinned = try sidebar.addTab(url: Self.url("p"), title: "P", in: .pinned(work))
    today = try (0..<4).map { try sidebar.addTab(url: Self.url("t\($0)"), title: "T\($0)", in: .today(work)) }
    engine = InMemoryEngine()
    let source = ModelSidebarSource(sidebar: sidebar)
    self.source = source
    controller = ShellWindowController(engine: engine, sidebar: source)
    controller.window?.setFrame(NSRect(x: 0, y: 0, width: 1200, height: 900), display: false)
    controller.onArchive = { [weak self] ids in
      self?.archived += source.archive(ids, reason: .manual, at: Date(timeIntervalSinceReferenceDate: 0))
    }
    controller.showWindow(nil)
    controller.window?.contentView?.layoutSubtreeIfNeeded()
  }

  override func tearDown() async throws {
    controller.close()
    controller = nil
    engine = nil
    source = nil
    archived = []
  }

  private static func url(_ path: String) -> URL { URL(string: "https://example.com/\(path)")! }

  private func outline() throws -> SidebarOutlineController {
    try XCTUnwrap(controller.sidebarController.currentPage?.outlineController)
  }

  /// Opens the name field on `node`'s row and types "Typed" without Return.
  private func type(on node: UUID) throws {
    let outline = try outline()
    XCTAssertTrue(outline.beginRename(node))
    let cell = try XCTUnwrap(outline.outlineView.view(atColumn: 0, row: outline.row(for: node), makeIfNecessary: false)
      as? SidebarTabCellView)
    let editor = try XCTUnwrap(cell.renameField?.currentEditor() as? NSTextView)
    XCTAssertTrue(controller.window?.firstResponder === editor)
    editor.insertText("Typed", replacementRange: editor.selectedRange())
  }

  /// Cmd-W's menu item has no target: its action goes up the responder chain, here from the open name field.
  private func pressCommandW() throws {
    let responder = try XCTUnwrap(controller.window?.firstResponder)
    XCTAssertTrue(responder.tryToPerform(#selector(ShellWindowController.closeTab(_:)), with: nil))
  }

  private func customTitle(_ node: UUID) -> String? {
    guard case .tab(let tab)? = source.sidebar.nodes[node]?.kind else { return nil }
    return tab.customTitle
  }

  func testCommandWOnTheCurrentTabKeepsTheTypedName() throws {
    controller.activate(node: today[1])
    try type(on: today[1])
    try pressCommandW()
    XCTAssertEqual(archived.map(\.id), [today[1]], "archived")
    XCTAssertEqual(archived.map(\.title), ["Typed"])
    XCTAssertNil(try outline().renamingNode)
  }

  /// The control: a name saved with Return before Cmd-W is in the Archive.
  func testCommandWAfterReturnKeepsTheName() throws {
    controller.activate(node: today[1])
    try type(on: today[1])
    try XCTUnwrap(controller.window?.firstResponder as? NSTextView).insertNewline(nil)
    controller.closeTab(nil)
    XCTAssertEqual(archived.map(\.title), ["Typed"])
  }

  /// The page holds its close at a leave-site prompt, so the row is archived later than the key press.
  func testCommandWOnAPageThatHoldsItsCloseKeepsTheTypedName() throws {
    controller.activate(node: today[1])
    let tab = try XCTUnwrap(controller.engineTab(of: today[1]))
    engine.holdClose(tab)
    try type(on: today[1])
    try pressCommandW()
    XCTAssertEqual(archived.map(\.id), [], "the prompt holds it")
    XCTAssertEqual(try outline().renamingNode, today[1], "the name field is still open")
    XCTAssertTrue(engine.answerDialog(tab, accept: true))
    XCTAssertEqual(archived.map(\.id), [today[1]], "archived once the page closed")
    XCTAssertEqual(archived.map(\.title), ["Typed"])
  }

  /// A pinned tab keeps its row; only its page closes.
  func testCommandWOnAPinnedTabKeepsTheTypedName() throws {
    controller.activate(node: pinned)
    try type(on: pinned)
    try pressCommandW()
    XCTAssertNil(controller.engineTab(of: pinned), "its page closed")
    XCTAssertEqual(archived.map(\.id), [])
    XCTAssertEqual(try outline().renamingNode, pinned, "the name field is still open")
    controller.window?.makeFirstResponder(nil)
    XCTAssertEqual(customTitle(pinned), "Typed")
  }

  /// Two selected rows without open pages, one of them being renamed: Cmd-W archives both at once.
  func testCommandWOnASelectionKeepsTheTypedName() throws {
    controller.activate(node: today[0])
    let outline = try outline()
    outline.handleClick(row: outline.row(for: today[1]), modifiers: .command)
    outline.handleClick(row: outline.row(for: today[2]), modifiers: .command)
    outline.handleClick(row: outline.row(for: today[0]), modifiers: .command)
    try type(on: today[1])
    try pressCommandW()
    XCTAssertTrue(archived.contains { $0.id == today[1] }, "archived")
    XCTAssertEqual(archived.first { $0.id == today[1] }?.title, "Typed")
  }

  /// The row goes while its page is not open and another tab is shown, as auto-archive or another window takes it.
  func testARowArchivedFromElsewhereKeepsTheTypedName() throws {
    controller.activate(node: today[0])
    try type(on: today[1])
    controller.onArchive?([today[1]])
    XCTAssertEqual(archived.map(\.title), ["Typed"])
  }
}
