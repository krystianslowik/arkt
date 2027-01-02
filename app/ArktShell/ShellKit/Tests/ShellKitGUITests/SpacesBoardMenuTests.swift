import AppKit
import Archive
@testable import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// The menu of a Space at the head of its column on the board (#1271), with a browser window and without one.
@MainActor
final class SpacesBoardMenuTests: XCTestCase {
  private var engine: InMemoryEngine!
  private var source: ModelSidebarSource!
  private var set: ShellWindowSet!
  private var section: SpacesSectionController!
  private var host: NSWindow!
  private let pasteboard = NSPasteboard.withUniqueName()
  private var archived: [NodeID] = []
  private var removed: [SpaceID] = []
  private var home: SpaceID!, work: SpaceID!, empty: SpaceID!
  private var pin: NodeID!, today: NodeID!

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    var sidebar = SidebarModel.Sidebar()
    home = sidebar.addSpace(title: "Home")
    _ = try sidebar.addTab(url: Self.url("home"), title: "Home page", in: .today(home))
    work = sidebar.addSpace(title: "Work")
    pin = try sidebar.addTab(url: Self.url("pin"), title: "Pin", in: .pinned(work))
    today = try sidebar.addTab(url: Self.url("today"), title: "Today", in: .today(work))
    empty = sidebar.addSpace(title: "Empty")
    openBoard(sidebar)
  }

  private func openBoard(_ sidebar: SidebarModel.Sidebar) {
    engine = InMemoryEngine()
    source = ModelSidebarSource(sidebar: sidebar)
    set = ShellWindowSet(engine: engine, sidebar: source, hostLookup: { [engine] in engine!.host(of: $0) })
    section = set.makeSpacesSection()
    section.announce = { _ in }
    section.isOnScreen = { true }
    section.linkPasteboard = pasteboard
    section.onArchive = { [unowned self] in archived += $0 }
    section.onRemoveSpace = { [unowned self] in removed.append($0) }
    host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 600), styleMask: [.titled], backing: .buffered,
                    defer: false)
    host.isReleasedWhenClosed = false
    host.contentView = section.view
    section.open(startsOver: true)
    host.contentView?.layoutSubtreeIfNeeded()
  }

  override func tearDown() async throws {
    closeBoard()
    pasteboard.releaseGlobally()
  }

  private func closeBoard() {
    if let sheet = host.attachedSheet { host.endSheet(sheet) }
    host.close()
    set.closeAllForTesting()
    (host, set, section, source, engine) = (nil, nil, nil, nil, nil)
  }

  private static func url(_ path: String) -> URL { URL(string: "https://example.com/\(path)")! }

  private func menu(of space: SpaceID) throws -> NSMenu {
    let column = try XCTUnwrap(section.column(of: space))
    let event = try XCTUnwrap(NSEvent.mouseEvent(
      with: .rightMouseDown, location: column.convert(NSPoint(x: column.titleField.frame.midX, y: column.headRect.midY),
                                                      to: nil),
      modifierFlags: [], timestamp: 0, windowNumber: host.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
      pressure: 1))
    return try XCTUnwrap(column.menu(for: event), "no menu at the head")
  }

  private func choose(_ title: String, of space: SpaceID) throws {
    let menu = try menu(of: space), index = menu.indexOfItem(withTitle: title)
    XCTAssertEqual(menu.item(at: index)?.isEnabled, true, title)
    menu.performActionForItem(at: index)
  }

  private func disabled(_ space: SpaceID) throws -> [String] {
    try menu(of: space).items.filter { !$0.isEnabled && !$0.isSeparatorItem && !$0.isAlternate }.map(\.title)
  }

  func testTheMenuHasNoCollapseAndNoKeys() throws {
    let window = set.openWindow(opensFirstTab: false)
    XCTAssertEqual(window.currentSpace, home)
    let menu = try menu(of: home)
    XCTAssertEqual(menu.accessibilityLabel(), "Home, Space Options")
    XCTAssertNil(menu.item(withTitle: "Collapse Pinned"))
    XCTAssertTrue(menu.items.allSatisfy(\.keyEquivalent.isEmpty))
  }

  func testBelowTheHeadIsNotTheMenuOfTheSpace() throws {
    let column = try XCTUnwrap(section.column(of: empty))
    XCTAssertFalse(column.headRect.contains(NSPoint(x: 20, y: column.headRect.maxY + 1)))
    let title = NSPoint(x: column.titleField.frame.midX, y: column.titleField.frame.midY)
    XCTAssertTrue(column.hitTest(column.convert(title, to: column.superview)) === column)
  }

  // MARK: With a browser window

  func testNewTabGoesToTheSpaceInTheWindowUsedLast() throws {
    let window = set.openWindow(opensFirstTab: false)
    try choose("New Tab", of: work)
    XCTAssertEqual(window.currentSpace, work)
    XCTAssertTrue(window.commandBar.isVisible)
    XCTAssertEqual(set.controllers.count, 1)
  }

  func testMoveStaysOnTheBoard() throws {
    let window = set.openWindow(opensFirstTab: false)
    try choose("Move Left", of: work)
    XCTAssertEqual(source.spaceOrder, [work, home, empty])
    XCTAssertEqual(window.currentSpace, home)
  }

  // MARK: Without one

  func testNewTabOpensAWindowWhenThereIsNone() throws {
    XCTAssertTrue(set.controllers.isEmpty)
    try choose("New Tab", of: work)
    XCTAssertEqual(set.controllers.map(\.currentSpace), [work])
  }

  func testTheRestNeedsNoWindow() throws {
    XCTAssertEqual(try disabled(work), ["Reset Pinned Tabs"])
    XCTAssertEqual(try disabled(empty), ["Reset Pinned Tabs", "Clear Today Tabs", "Copy All Links", "Move Right"])
    try choose("Copy All Links", of: work)
    XCTAssertEqual(pasteboard.string(forType: .string), "https://example.com/pin\nhttps://example.com/today")
    try choose("Clear Today Tabs", of: work)
    XCTAssertEqual(archived, [today])
    try choose("Move Right", of: work)
    XCTAssertEqual(source.spaceOrder, [home, empty, work])
    XCTAssertTrue(set.controllers.isEmpty)
  }

  // MARK: Undo of a Clear, where the user clicked

  /// Archives and brings back as the app does, for the board and for every window opened after this.
  private func keepArchive() {
    var items: [ArchivedItem] = []
    let archive: @MainActor ([NodeID]) -> Void = { [unowned self] in
      items += source.archive($0, reason: .manual, at: .now)
    }
    let reopen: @MainActor ([ReturningRow]) -> [NodeID: NodeID] = { [unowned self] rows in
      let kept = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
      let back = source.restore(rows, from: kept, fallbackSpace: home)
      items.removeAll { back[$0.id] != nil }
      return back.mapValues(\.nodeID)
    }
    (section.onArchive, section.onReopenArchived) = (archive, reopen)
    set.configure = { ($0.onArchive, $0.onReopenArchived) = (archive, reopen) }
  }

  func testUndoOnTheBoardBringsTheTabsBackWithoutAWindow() throws {
    let second = try source.addTab(url: Self.url("second"), title: "Second", in: .today(work), at: nil)
    let before = source.children(of: .today(work))
    XCTAssertEqual(Swift.Set(before), [today, second])
    keepArchive()
    try choose("Clear Today Tabs", of: work)
    XCTAssertTrue(source.children(of: .today(work)).isEmpty)
    XCTAssertEqual(section.toasts.current?.text, "Archived 2 tabs")
    section.toasts.performAction()
    XCTAssertEqual(source.children(of: .today(work)), before)
    XCTAssertNil(section.toasts.current)
    XCTAssertTrue(set.controllers.isEmpty)
  }

  /// One tab too: the board has no other place that says so. The browser window shows nothing.
  func testWithAWindowTheMessageIsStillOnTheBoard() throws {
    keepArchive()
    let window = set.openWindow(opensFirstTab: false)
    try choose("Clear Today Tabs", of: work)
    XCTAssertTrue(source.children(of: .today(work)).isEmpty)
    XCTAssertEqual(section.toasts.current?.text, "Archived 1 tab")
    XCTAssertNil(window.toasts.current)
    section.toasts.performAction()
    XCTAssertEqual(source.children(of: .today(work)), [today])
  }

  func testUndoTakesAClearAndMovesInOrder() throws {
    keepArchive()
    section.move([pin], toSpace: empty)
    try choose("Clear Today Tabs", of: work)
    section.undo()
    XCTAssertEqual(source.children(of: .today(work)), [today], "the Clear came last")
    XCTAssertEqual(source.spaceID(containing: pin), empty)
    section.undo()
    XCTAssertEqual(source.spaceID(containing: pin), work)
  }

  func testUndoStillWorksWhenTheWindowIsClosed() throws {
    keepArchive()
    let second = try source.addTab(url: Self.url("second"), title: "Second", in: .today(work), at: nil)
    let before = source.children(of: .today(work))
    let window = set.openWindow(opensFirstTab: false)
    try choose("Clear Today Tabs", of: work)
    XCTAssertTrue(source.children(of: .today(work)).isEmpty)
    window.close()
    XCTAssertTrue(set.controllers.isEmpty)
    section.toasts.performAction()
    XCTAssertEqual(source.children(of: .today(work)), before)
    XCTAssertTrue(before.contains(second))
  }

  /// Something may still hold the closed window: the Undo goes past it and loads no page there.
  func testUndoLeavesAClosedWindowAlone() throws {
    keepArchive()
    let window = set.openWindow(opensFirstTab: false)
    _ = try openBehind(today, in: window)
    try choose("Clear Today Tabs", of: work)
    XCTAssertTrue(source.children(of: .today(work)).isEmpty)
    window.close()
    XCTAssertTrue(set.controllers.isEmpty)
    let pages = window.tabsByNode
    section.toasts.performAction()
    XCTAssertEqual(source.children(of: .today(work)), [today])
    XCTAssertEqual(window.tabsByNode, pages)
  }

  /// Taken back in the window first: the board has nothing to undo there and goes on to the move before it.
  func testAClearTakenBackInTheWindowIsNotUndoneAgain() throws {
    keepArchive()
    let window = set.openWindow(opensFirstTab: false)
    section.move([pin], toSpace: empty)
    try choose("Clear Today Tabs", of: work)
    window.reopenClosedTab(nil)
    XCTAssertEqual(source.children(of: .today(work)), [today])
    section.undo()
    XCTAssertEqual(source.children(of: .today(work)), [today])
    XCTAssertEqual(source.spaceID(containing: pin), work)
  }

  /// Move A, Clear, move B. B's tab is gone since, so Undo goes on to the Clear, not to A.
  func testUndoPassesADeadMoveButNotTheClearBeforeIt() throws {
    keepArchive()
    let other = try source.addTab(url: Self.url("other"), title: "Other", in: .pinned(home), at: nil)
    section.move([pin], toSpace: empty)
    try choose("Clear Today Tabs", of: work)
    section.move([other], toSpace: empty)
    _ = source.archive([other], reason: .manual, at: .now)
    section.undo()
    XCTAssertEqual(source.children(of: .today(work)), [today])
    XCTAssertEqual(source.spaceID(containing: pin), empty)
  }

  /// A page that asks before it closes: nothing is said until the user left it, and nothing at all when they stay.
  func testAPageThatAsksIsCountedOnceItIsLeft() throws {
    keepArchive()
    let window = set.openWindow(opensFirstTab: false)
    let page = try openBehind(today, in: window)
    engine.holdClose(page)
    try choose("Clear Today Tabs", of: work)
    XCTAssertNil(section.toasts.current)
    XCTAssertTrue(engine.answerDialog(page, accept: false))
    XCTAssertNil(section.toasts.current)
    XCTAssertEqual(source.children(of: .today(work)), [today])

    try choose("Clear Today Tabs", of: work)
    XCTAssertTrue(engine.answerDialog(page, accept: true))
    XCTAssertEqual(section.toasts.current?.text, "Archived 1 tab")
    section.toasts.performAction()
    XCTAssertEqual(source.children(of: .today(work)), [today])
  }

  // MARK: Another profile

  /// A window shows the Spaces of every profile (#611), so no item of such a Space is off for its profile.
  func testASpaceOfAnotherProfileHasTheSameItems() throws {
    var sidebar = SidebarModel.Sidebar()
    let mine = sidebar.addSpace(title: "Mine")
    let client = sidebar.addSpace(title: "Client", profile: "client")
    let late = sidebar.addSpace(title: "Late", profile: "client")
    let tab = try sidebar.addTab(url: Self.url("client"), title: "Client page", in: .today(client))
    closeBoard()
    home = mine
    openBoard(sidebar)
    keepArchive()
    let window = set.openWindow(opensFirstTab: false)
    XCTAssertEqual(window.sidebarController.spaces, [mine, client, late])
    window.linkPasteboard = pasteboard

    XCTAssertEqual(try disabled(client), ["Reset Pinned Tabs"])
    try choose("Copy All Links", of: client)
    XCTAssertEqual(pasteboard.string(forType: .string), "https://example.com/client")
    try choose("Clear Today Tabs", of: client)
    XCTAssertTrue(source.children(of: .today(client)).isEmpty)
    section.toasts.performAction()
    XCTAssertEqual(source.children(of: .today(client)), [tab])
    try choose("Move Right", of: client)
    XCTAssertEqual(source.spaceOrder, [mine, late, client])
  }

  /// The window opened for it shows the Spaces of every profile.
  func testWithoutAWindowASpaceOfAnotherProfileTakesANewTabToo() throws {
    var sidebar = SidebarModel.Sidebar()
    home = sidebar.addSpace(title: "Mine")
    let client = sidebar.addSpace(title: "Client", profile: "client")
    closeBoard()
    openBoard(sidebar)
    XCTAssertTrue(set.controllers.isEmpty)
    XCTAssertFalse(try disabled(client).contains("New Tab"))
    XCTAssertFalse(try disabled(client).contains("Move Left"), "the Space of another profile is a neighbour")
  }

  // MARK: Two windows

  /// Opens `node` in `window` and goes back to the tab of Home. Returns the page behind.
  private func openBehind(_ node: NodeID, in window: ShellWindowController) throws -> TabID {
    window.activate(node: node)
    let page = try XCTUnwrap(window.tabsByNode[node])
    window.activate(node: try XCTUnwrap(source.children(of: .today(home)).first))
    XCTAssertFalse(window.visibleNodes.contains(node))
    return page
  }

  func testClearLeavesWhatAnotherWindowShowsOrPlays() throws {
    keepArchive()
    let first = set.openWindow(opensFirstTab: false), other = set.openWindow(opensFirstTab: false)
    XCTAssertTrue(set.primaryRegular === first)
    other.activate(node: today)
    XCTAssertTrue(try disabled(work).contains("Clear Today Tabs"), "shown in the other window")
    let page = try openBehind(today, in: other)
    XCTAssertFalse(try disabled(work).contains("Clear Today Tabs"))
    engine.setAudible(page, true)
    XCTAssertTrue(try disabled(work).contains("Clear Today Tabs"), "plays in the other window")
  }

  /// A row whose page would ask before it closes stays, when a Clear cannot ask it (another window, or in a folder).
  func testClearFromEveryPlaceLeavesAPageThatWouldAsk() throws {
    keepArchive()
    let spare = try source.addTab(url: Self.url("spare"), title: "Spare", in: .today(work))
    let first = set.openWindow(opensFirstTab: false), other = set.openWindow(opensFirstTab: false)
    engine.holdClose(try openBehind(today, in: other))
    try choose("Clear Today Tabs", of: work)
    XCTAssertEqual(source.children(of: .today(work)), [today], "from the board")
    XCTAssertEqual(source.node(spare) == nil, true)

    let again = try source.addTab(url: Self.url("again"), title: "Again", in: .today(work))
    first.perform(.clearToday, on: work)
    XCTAssertNil(source.node(again))
    XCTAssertEqual(source.children(of: .today(work)), [today], "from the sidebar menu")

    first.sidebarController.showSpace(work)
    let third = try source.addTab(url: Self.url("third"), title: "Third", in: .today(work))
    first.clearTodayTabs(nil)
    first.settlePendingClear()                              // the rows leave the sidebar first
    XCTAssertNil(source.node(third))
    XCTAssertEqual(source.children(of: .today(work)), [today], "from Clear itself")
  }

  private func folderWithAPageThatWouldAsk(openIn window: ShellWindowController) throws -> NodeID {
    let folder = try source.addFolder(title: "Forms", in: .today(work), at: nil)
    let form = try source.addTab(url: Self.url("form"), title: "Form", in: .folder(folder))
    engine.holdClose(try openBehind(form, in: window))
    return folder
  }

  func testClearLeavesAFolderWithAPageThatWouldAskInItsOwnWindow() throws {
    keepArchive()
    let window = set.openWindow(opensFirstTab: false)
    let folder = try folderWithAPageThatWouldAsk(openIn: window)
    window.perform(.clearToday, on: work)
    XCTAssertEqual(source.children(of: .today(work)), [folder])
    XCTAssertNil(source.node(today))
  }

  func testClearLeavesAFolderWithAPageThatWouldAskInAnotherWindow() throws {
    keepArchive()
    _ = set.openWindow(opensFirstTab: false)
    let other = set.openWindow(opensFirstTab: false)
    let folder = try folderWithAPageThatWouldAsk(openIn: other)
    try choose("Clear Today Tabs", of: work)
    XCTAssertEqual(source.children(of: .today(work)), [folder])
    XCTAssertNil(source.node(today))
  }

  /// Taken back in the window, the Clear leaves the board's Undo off.
  func testAClearTakenBackElsewhereLeavesNoBoardUndo() throws {
    keepArchive()
    try choose("Clear Today Tabs", of: work)
    XCTAssertEqual(section.board.canUndo?(), true)
    _ = try source.addTab(url: Self.url("kept"), title: "Kept", in: .today(work))
    let restored = section.onReopenArchived?([ReturningRow(node: today, location: .today(work), order: [today])])
    XCTAssertEqual(restored?.isEmpty, false)
    XCTAssertEqual(section.board.canUndo?(), false)
  }

  func testResetPinnedTabsFromAnotherWindowsMenuReachesThePage() throws {
    let first = set.openWindow(opensFirstTab: false), other = set.openWindow(opensFirstTab: false)
    let page = try openBehind(pin, in: other)
    engine.navigate(page, to: Self.url("elsewhere"))
    engine.finishLoad(page, title: "Elsewhere")
    XCTAssertTrue(first.spaceMenuState(of: work).canResetPinned)
    first.linkPasteboard = pasteboard
    first.perform(.copyAllLinks(markdown: false), on: work)
    XCTAssertEqual(pasteboard.string(forType: .string)?.contains("/elsewhere"), true)
    first.perform(.resetPinnedTabs, on: work)
    XCTAssertEqual(engine.snapshot(of: page)?.url, Self.url("pin"))
  }

  // MARK: Profile (#610)

  private func profiles(of space: SpaceID) throws -> [NSMenuItem] {
    try menu(of: space).item(withTitle: "Profile")?.submenu?.items.filter { !$0.isSectionHeader } ?? []
  }

  /// Profile shows with more than one profile, also when every Space is in one; never while the engine has only one.
  func testProfileListsEveryProfileOnceTheEngineHasThem() throws {
    engine.offersProfiles = true
    XCTAssertNil(try menu(of: work).item(withTitle: "Profile"))
    let idle = try source.mutate { try $0.addProfile(name: "Idle") }
    XCTAssertEqual(try profiles(of: work).map(\.title), ["Default", "Idle"])
    XCTAssertEqual(try profiles(of: work).map(\.state), [.on, .off])
    let heading = try XCTUnwrap(try menu(of: work).item(withTitle: "Profile")?.submenu?.items.first)
    XCTAssertTrue(heading.isSectionHeader)
    XCTAssertEqual(heading.title, "Websites see you as")
    let window = set.openWindow(opensFirstTab: false)
    XCTAssertEqual(window.spaceMenuState(of: work).profiles.map(\.id), ["default", idle])
    engine.offersProfiles = false
    XCTAssertNil(try menu(of: work).item(withTitle: "Profile"))
    XCTAssertTrue(window.spaceMenuState(of: work).profiles.isEmpty)
  }

  /// The question of Settings, on the window of the Library, with a browser window open and without one.
  func testTheBoardAsksOnItsOwnWindowBeforeAnotherProfile() throws {
    engine.offersProfiles = true
    let idle = try source.mutate { try $0.addProfile(name: "Idle") }
    for space in [work!, home!] {
      let question = try XCTUnwrap(set.profileMover.question(for: space, to: idle))
      let choice = try XCTUnwrap(try profiles(of: space).last)
      _ = section.perform(try XCTUnwrap(choice.action), with: choice)
      XCTAssertEqual(source.space(space)?.profile, "default", "not before the answer")
      XCTAssertNotNil(host.attachedSheet)
      XCTAssertTrue(set.controllers.allSatisfy { $0.window?.attachedSheet == nil })
      XCTAssertTrue(try disabled(space).contains("Profile"), "one question at a time")
      let sheet = try XCTUnwrap(set.profileMover.sheet(on: host))
      XCTAssertEqual(sheet.view.content, question.content)
      sheet.view.primaryButton.performClick(nil)
      waitUntil("the change") { self.source.space(space)?.profile == idle }
      waitUntil("the sheet gone") { self.host.attachedSheet == nil }
      XCTAssertEqual(try profiles(of: space).map(\.state), [.off, .on])
      _ = set.openWindow(opensFirstTab: false)
    }
  }

  /// The board and a browser window ask about the same Space: the first answer counts, and the other question goes.
  func testTheBoardAndAWindowEachHaveTheirQuestion() throws {
    engine.offersProfiles = true
    let idle = try source.mutate { try $0.addProfile(name: "Idle") }
    let late = try source.mutate { try $0.addProfile(name: "Late") }
    let window = set.openWindow(opensFirstTab: false)
    section.perform(.setProfile(idle), on: home)
    window.perform(.setProfile(late), on: work)
    let onBoard = try XCTUnwrap(set.profileMover.sheet(on: host))
    try XCTUnwrap(set.profileMover.sheet(on: window.window)).view.cancelButton?.performClick(nil)
    XCTAssertNil(window.window?.attachedSheet)
    XCTAssertTrue(host.attachedSheet === onBoard.window, "it waits for its own answer")

    window.perform(.setProfile(late), on: home)
    onBoard.view.primaryButton.performClick(nil)
    waitUntil("the change") { self.source.space(self.home)?.profile == idle }
    XCTAssertNil(host.attachedSheet)
    XCTAssertNil(window.window?.attachedSheet, "asked about a profile Home no longer has")
    XCTAssertEqual(source.space(work)?.profile, "default")
  }

  /// In a browser window its own window asks and says what failed; the Space's own profile asks nothing.
  func testAWindowAsksAndTellsWhenTheProfileDoesNotOpen() throws {
    engine.offersProfiles = true
    let idle = try source.mutate { try $0.addProfile(name: "Idle") }
    engine.failingProfiles = [EngineProfileID(idle)]
    let window = set.openWindow(opensFirstTab: false)
    var asked: [NSWindow?] = [], told: [String] = []
    set.profileMover.askForSpace = { _, window, answer in
      asked.append(window)
      answer(true)
    }
    set.profileMover.tell = { [weak window] text, on in          // the window holds the mover
      told.append(text)
      XCTAssertTrue(on === window?.window)
    }
    window.perform(.setProfile("default"), on: work)
    XCTAssertTrue(asked.isEmpty)
    window.perform(.setProfile(idle), on: work)
    XCTAssertEqual(asked, [window.window])
    waitUntil("the failure") { told == ["The Idle profile didn't open, so Work keeps its profile."] }
    XCTAssertEqual(source.space(work)?.profile, "default")
  }

  func testResetPinnedTabsReachesTheWindowThatHasThePage() throws {
    let first = set.openWindow(opensFirstTab: false), other = set.openWindow(opensFirstTab: false)
    XCTAssertTrue(set.primaryRegular === first)
    let page = try openBehind(pin, in: other)
    XCTAssertTrue(try disabled(work).contains("Reset Pinned Tabs"))
    engine.navigate(page, to: Self.url("elsewhere"))
    engine.finishLoad(page, title: "Elsewhere")
    try choose("Reset Pinned Tabs", of: work)
    XCTAssertEqual(engine.snapshot(of: page)?.url, Self.url("pin"))
  }

  // MARK: Delete

  func testDeleteAsksOnTheLibraryWindow() throws {
    try choose("Delete Space...", of: work)
    let sheet = try XCTUnwrap(section.spaceRemovalSheet)
    XCTAssertTrue(host.attachedSheet === sheet.window)
    XCTAssertEqual(try disabled(home).contains("Delete Space..."), true, "one question at a time")
    XCTAssertTrue(removed.isEmpty)
    sheet.view.primaryButton.performClick(nil)
    XCTAssertEqual(removed, [work])
    XCTAssertNil(section.spaceRemovalSheet)
  }

  func testCancelKeepsTheSpace() throws {
    try choose("Delete Space...", of: work)
    try XCTUnwrap(section.spaceRemovalSheet?.view.cancelButton).performClick(nil)
    XCTAssertTrue(removed.isEmpty)
    XCTAssertNil(section.spaceRemovalSheet)
    XCTAssertNil(host.attachedSheet)
  }

  // MARK: Rename

  private func type(_ text: String, in space: SpaceID, then selector: Selector) throws {
    try choose("Rename", of: space)
    let column = try XCTUnwrap(section.column(of: space))
    XCTAssertTrue(column.isRenaming)
    let editor = try XCTUnwrap(column.titleField.currentEditor() as? NSTextView)
    XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: column.column.title.utf16.count))
    editor.insertText(text, replacementRange: editor.selectedRange())
    editor.doCommand(by: selector)
    XCTAssertFalse(column.isRenaming)
  }

  func testReturnSavesTheName() throws {
    try type("  Studio ", in: work, then: #selector(NSResponder.insertNewline(_:)))
    XCTAssertEqual(source.space(work)?.title, "Studio")
    XCTAssertTrue(host.firstResponder === section.column(of: work)?.table)
    XCTAssertTrue(set.controllers.isEmpty, "the name is edited here")
  }

  func testEscapeAndAnEmptyNameKeepTheOldOne() throws {
    try type("Studio", in: work, then: #selector(NSResponder.cancelOperation(_:)))
    XCTAssertEqual(source.space(work)?.title, "Work")
    XCTAssertEqual(section.column(of: work)?.titleField.stringValue, "Work")
    try type("  ", in: work, then: #selector(NSResponder.insertNewline(_:)))
    XCTAssertEqual(source.space(work)?.title, "Work")
  }

  /// The board is read again while a name is being typed: the text stays.
  func testAChangeOfTheBoardLeavesTheTypingAlone() throws {
    try choose("Rename", of: work)
    let column = try XCTUnwrap(section.column(of: work))
    let editor = try XCTUnwrap(column.titleField.currentEditor() as? NSTextView)
    editor.insertText("Stu", replacementRange: editor.selectedRange())
    source.setIcon(home, to: .symbol("star"))
    section.flush(animated: false)
    XCTAssertTrue(column.isRenaming)
    XCTAssertEqual(editor.string, "Stu")
  }
}
