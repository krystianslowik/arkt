import AppKit
import Archive
import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// A name typed in the sidebar while its row is archived before Return (#1153). An archive the user starts takes the
/// name with it; auto-archive leaves the row alone while the name field is open.
@MainActor
final class RenameArchiveTests: XCTestCase {
  private var engine: InMemoryEngine!
  private var source: ModelSidebarSource!
  private var coordinator: ArchiveCoordinator!
  private var set: ShellWindowSet!
  private var controller: ShellWindowController!
  private var archived: [ArchivedItem] = []
  private var clock = Date(timeIntervalSinceReferenceDate: 800_000_000)
  private var work: UUID!
  private var today: [UUID] = []
  private var pinned: UUID!
  /// Today, after the tabs: a folder with a tab, and a split with three panes.
  private var folder: UUID!
  private var inner: UUID!
  private var split: UUID!
  private var panes: [UUID] = []

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    var sidebar = SidebarModel.Sidebar()
    let work = sidebar.addSpace(title: "Work")
    self.work = work
    let start = clock
    func add(_ title: String, in location: SidebarModel.Location) throws -> UUID {
      try sidebar.addTab(url: Self.url(title), title: title, lastActiveAt: start, in: location)
    }
    pinned = try add("P", in: .pinned(work))
    today = try (0..<4).map { try add("T\($0)", in: .today(work)) }
    let folder = try sidebar.addFolder(title: "F", in: .today(work))
    self.folder = folder
    inner = try add("I", in: .folder(folder))
    let split = try sidebar.addSplit(orientation: .horizontal, widthFactors: [0.4, 0.3, 0.3], in: .today(work))
    self.split = split
    panes = try (0..<3).map { try add("S\($0)", in: .split(split)) }
    let engine = InMemoryEngine()
    self.engine = engine
    source = ModelSidebarSource(sidebar: sidebar, now: { [unowned self] in clock })
    let coordinator = ArchiveCoordinator(source: source, store: DiscardingArchiveStore(),
                                         now: { [unowned self] in clock })
    self.coordinator = coordinator
    set = ShellWindowSet(engine: engine, sidebar: source, hostLookup: { [engine] in engine.host(of: $0) })
    set.configure = { [unowned self] window in
      window.onArchive = { [unowned self] in archived += coordinator.archive($0, reason: .manual) }
      window.onRemoveSpace = { [unowned self] in archived += coordinator.removeSpace($0) }
      window.onReopenArchived = { [unowned window] rows in
        coordinator.restoreRecent(rows, fallbackSpace: window.currentSpace).mapValues(\.nodeID)
      }
    }
    controller = set.openWindow()
    controller.window?.setFrame(NSRect(x: 0, y: 0, width: 1200, height: 900), display: false)
    controller.window?.contentView?.layoutSubtreeIfNeeded()
  }

  override func tearDown() async throws {
    for window in set.controllers { window.close() }
    controller = nil
    set = nil
    coordinator = nil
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

  private func press(_ command: Selector) throws {
    let editor = try XCTUnwrap(controller.window?.firstResponder as? NSTextView)
    XCTAssertTrue(editor.isFieldEditor)
    editor.doCommand(by: command)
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
    try press(#selector(NSResponder.insertNewline(_:)))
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

  func testEscapeBeforeCommandWDiscardsTheTypedName() throws {
    controller.activate(node: today[1])
    try type(on: today[1])
    try press(#selector(NSResponder.cancelOperation(_:)))
    controller.closeTab(nil)
    XCTAssertEqual(archived.map(\.title), ["T1"])
  }

  /// Undo brings the row back with the name that was typed, and the name is in the saved sidebar.
  func testUndoBringsTheRowBackWithTheTypedName() throws {
    var saved: SidebarModel.Sidebar?
    source.onDidChange = { saved = $0 }
    controller.activate(node: today[1])
    try type(on: today[1])
    try pressCommandW()
    XCTAssertNil(source.node(today[1]))
    XCTAssertTrue(controller.reopenClosed())
    XCTAssertEqual(customTitle(today[1]), "Typed")
    XCTAssertEqual(source.children(of: .today(work)).firstIndex(of: today[1]), 1, "at its old place")
    XCTAssertEqual(saved, source.sidebar)
  }

  /// A Split View's name is not in the Archive's list, but it comes back with the split.
  func testArchivingASplitKeepsItsTypedName() throws {
    controller.activate(node: today[0])
    try type(on: split)
    controller.closeAll([split])
    XCTAssertNil(source.node(split), "archived")
    XCTAssertTrue(controller.reopenClosed())
    XCTAssertEqual(source.splitTitle(split), "Typed")
  }

  /// Closing one pane leaves the split's row, so its name field stays open.
  func testArchivingAPaneLeavesTheNameFieldOfItsSplitOpen() throws {
    controller.activate(node: today[0])
    try type(on: split)
    controller.close(node: panes[0])
    XCTAssertEqual(archived.map(\.id), [panes[0]])
    XCTAssertEqual(try outline().renamingNode, split)
    try press(#selector(NSResponder.insertNewline(_:)))
    XCTAssertEqual(source.splitTitle(split), "Typed")
  }

  /// Closing one of two panes ends the split, and the name typed for it goes with it: nothing is left to carry it.
  func testArchivingOneOfTwoPanesEndsTheSplitAndItsNameField() throws {
    controller.activate(node: today[0])
    controller.close(node: panes[0])
    try type(on: split)
    controller.close(node: panes[1])
    XCTAssertNil(source.node(split), "the split ended")
    XCTAssertEqual(source.parent(of: panes[2]), .today(work), "its last tab stays")
    XCTAssertNil(customTitle(panes[2]))
    XCTAssertNil(try outline().renamingNode)
    XCTAssertEqual(archived.map(\.title), ["S0", "S1"])
  }

  func testDeletingAFolderKeepsItsTypedName() throws {
    controller.activate(node: today[0])
    try type(on: folder)
    controller.deleteFolder(folder)
    XCTAssertEqual(archived.map(\.title), ["Typed"])
  }

  func testDeletingAFolderKeepsTheNameTypedOnATabInIt() throws {
    controller.activate(node: today[0])
    _ = try outline().expandAncestors(of: inner)
    try type(on: inner)
    controller.deleteFolder(folder)
    XCTAssertNil(source.node(inner), "archived with its folder")
    _ = try source.restore(try XCTUnwrap(archived.first), fallbackSpace: work)
    XCTAssertEqual(customTitle(inner), "Typed")
  }

  func testClearKeepsTheTypedNameAndUndoBringsItBack() throws {
    controller.activate(node: today[0])
    try type(on: today[1])
    controller.clearTodayTabs(nil)
    controller.settlePendingClear()
    XCTAssertEqual(source.children(of: .today(work)), [today[0]], "the shown tab stays")
    XCTAssertEqual(archived.first { $0.id == today[1] }?.title, "Typed")
    XCTAssertTrue(controller.reopenClosed())
    XCTAssertEqual(customTitle(today[1]), "Typed")
    XCTAssertEqual(source.children(of: .today(work)), today + [folder, split])
  }

  /// The name field is open in one window, the row is closed in another.
  func testAnArchiveInAnotherWindowKeepsTheTypedName() throws {
    controller.activate(node: today[0])
    let other = set.openWindow(opensFirstTab: false)
    controller.window?.makeKeyAndOrderFront(nil)
    try type(on: today[1])
    other.close(node: today[1])
    XCTAssertEqual(archived.map(\.title), ["Typed"])
    XCTAssertNil(try outline().renamingNode)
  }

  /// The way a pinned tab goes to the Archive: with its Space.
  func testDeletingTheSpaceKeepsTheNameTypedOnAPinnedTab() throws {
    controller.activate(node: today[0])
    try type(on: pinned)
    controller.onRemoveSpace?(work)
    XCTAssertEqual(archived.first?.id, pinned)
    XCTAssertEqual(archived.first?.title, "Typed")
  }

  /// Rows that stay are not touched: archiving one tab leaves the name field on another open.
  func testArchivingAnotherRowLeavesTheNameFieldOpen() throws {
    controller.activate(node: today[0])
    try type(on: today[1])
    controller.close(node: today[2])
    XCTAssertEqual(archived.map(\.id), [today[2]])
    XCTAssertEqual(try outline().renamingNode, today[1])
    XCTAssertNil(customTitle(today[1]))
  }

  // MARK: Auto-archive

  private func autoArchive() -> [ArchivedItem] {
    coordinator.runAutoArchive(startedAt: .distantPast, settings: ArchiveSettings(), exempt: set.autoArchiveExempt)
  }

  /// Auto-archive takes the other idle rows, and this one in a later pass, once its name is saved.
  func testAutoArchiveLeavesATabAloneWhileItsNameIsTyped() throws {
    controller.activate(node: today[0])
    try type(on: today[1])
    clock += 60 * 24 * 3600
    XCTAssertEqual(Set(autoArchive().map(\.id)), [today[2], today[3], split])
    XCTAssertEqual(try outline().renamingNode, today[1], "the name field is still open")
    try press(#selector(NSResponder.insertNewline(_:)))
    XCTAssertEqual(autoArchive().map(\.title), ["Typed"])
  }

  func testAutoArchiveLeavesASplitAloneWhileItsNameIsTyped() throws {
    controller.activate(node: today[0])
    try type(on: split)
    clock += 60 * 24 * 3600
    XCTAssertEqual(Set(autoArchive().map(\.id)), Set(today[1...]))
    XCTAssertEqual(try outline().renamingNode, split)
  }
}
