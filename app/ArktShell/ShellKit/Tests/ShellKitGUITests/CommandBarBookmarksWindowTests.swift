import AppKit
import EngineAPI
import EngineAPITestSupport
import XCTest
@_spi(Smoke) @testable import ShellUI

/// Bookmarks in the open bar (#639): when an answer may change the rows, what stays selected, and the row's look. The
/// answers are given by hand; nothing waits on a clock.
@MainActor
final class CommandBarBookmarksWindowTests: XCTestCase {
  private var shell: ShellWindowController!
  private var bar: CommandBarController!
  private typealias Reply = CheckedContinuation<[CommandBarResults.Bookmark], Never>
  private var pending: [(query: String, limit: Int, reply: Reply)] = []

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    shell = ShellWindowController(engine: InMemoryEngine(), sidebar: StubSidebar.sample())
    let window = try XCTUnwrap(shell.window)
    window.setFrame(NSRect(x: 100, y: 100, width: 1280, height: 800), display: true)
    shell.showWindow(nil)
    window.makeKeyAndOrderFront(nil)
    bar = CommandBarController(parent: window)
    bar.isMouseDown = { false }
    bar.bookmarksProvider = { [unowned self] query, limit in
      await withCheckedContinuation { pending.append((query, limit, $0)) }
    }
    bar.prewarm()
    bar.toggle(.newTab)
  }

  override func tearDown() async throws {
    for request in pending { request.reply.resume(returning: []) }
    pending = []
    bar.invalidate()
    shell.close()
    bar = nil
    shell = nil
  }

  private func mark(_ title: String, _ path: String, _ folders: [String] = []) -> CommandBarResults.Bookmark {
    .init(url: URL(string: "https://garden.example/\(path)")!, title: title, folders: folders)
  }

  /// Types `text`, and gives the request for it time to arrive (bounded main-actor turns).
  private func type(_ text: String) async throws {
    bar.setQueryForTesting(text)
    for _ in 0..<10_000 where pending.last?.query != text { await Task.yield() }
    XCTAssertEqual(pending.last?.query, text)
  }

  /// Answers the oldest request and lets the bar take it.
  private func answer(_ bookmarks: [CommandBarResults.Bookmark]) async {
    pending.removeFirst().reply.resume(returning: bookmarks)
    for _ in 0..<50 { await Task.yield() }
  }

  private var titles: [String] { bar.results.map(\.title) }
  private var selected: Int { bar.barView.table.selectedRow }

  /// Return does what it did before the answer came.
  func testTheSearchRowStaysSelectedWhenABookmarkComes() async throws {
    var opened: [URL] = []
    bar.onOpen = { url, _ in opened.append(url) }
    try await type("moss")
    XCTAssertEqual(pending.first?.limit, CommandBarBookmarkAnswer.limit)
    XCTAssertEqual(titles, ["moss"])
    await answer([mark("Moss care", "moss")])
    XCTAssertEqual(titles, ["Moss care", "moss"])
    XCTAssertEqual(bar.groupHeaders, [0: "Bookmarks", 1: "Search"])
    XCTAssertEqual(selected, 1)
    XCTAssertEqual(bar.panel.frame.height, CommandBarGeometry.height(rowCount: 2, headers: [0, 1]))
    bar.commit()
    XCTAssertEqual(opened, [URLInputParser.searchURL(for: "moss")])
  }

  func testReturnOpensABookmarkTheUserSelected() async throws {
    var opened: [URL] = []
    bar.onOpen = { url, _ in opened.append(url) }
    try await type("moss")
    await answer([mark("Moss care", "moss")])
    XCTAssertTrue(bar.control(bar.barView.field, textView: NSTextView(),
                              doCommandBy: #selector(NSResponder.moveUp(_:))))
    XCTAssertEqual(selected, 0)
    bar.commit()
    XCTAssertEqual(opened, [URL(string: "https://garden.example/moss")!])
  }

  func testALateAnswerForOlderTextIsDropped() async throws {
    try await type("moss")
    try await type("fern")
    await answer([mark("Moss care", "moss")])
    XCTAssertEqual(titles, ["fern"])
    await answer([mark("Fern care", "fern")])
    XCTAssertEqual(titles, ["Fern care", "fern"])
  }

  /// An older text's answer that comes last does not take the place of the one for the text in the field.
  func testALateAnswerDoesNotReplaceTheNewerOne() async throws {
    try await type("moss")
    try await type("fern")
    pending.swapAt(0, 1)
    await answer([mark("Fern care", "fern")])
    XCTAssertEqual(titles, ["Fern care", "fern"])
    await answer([mark("Moss care", "moss")])
    XCTAssertEqual(titles, ["Fern care", "fern"])
    try await type("fern c")
    XCTAssertEqual(titles, ["Fern care", "fern c"], "and it is still the one kept for the next key")
  }

  func testAnAnswerAfterTheBarClosedOrOpenedAgainIsDropped() async throws {
    try await type("moss")
    bar.hide()
    bar.toggle(.newTab)
    await answer([mark("Moss care", "moss")])
    XCTAssertFalse(titles.contains("Moss care"))
    try await type("moss")
    XCTAssertEqual(titles, ["moss"], "nothing is kept from the show before")
  }

  /// The group does not go and come back with the next key.
  func testABookmarkThatStillMatchesStaysUntilTheNextAnswer() async throws {
    try await type("mos")
    await answer([mark("Moss care", "moss"), mark("Mosaic", "mosaic")])
    try await type("moss")
    XCTAssertEqual(titles, ["Moss care", "moss"])
    XCTAssertEqual(selected, 1, "not selected by itself here either")
    await answer([mark("Moss care", "moss")])
    XCTAssertEqual(titles, ["Moss care", "moss"])
  }

  /// The engine answers with nothing while its bookmarks are still being read.
  func testAnEmptyAnswerMovesNothing() async throws {
    try await type("moss")
    let frame = bar.panel.frame
    let rows = bar.results
    await answer([])
    XCTAssertEqual(bar.results, rows)
    XCTAssertEqual(bar.panel.frame, frame)
    XCTAssertEqual(selected, 0)
  }

  /// An answer that changes no bookmark builds no rows: over many tabs that is work with every key.
  func testAnAnswerWithTheSameBookmarksBuildsNoRows() async throws {
    var builds = 0
    bar.openTabsProvider = { builds += 1; return [] }
    try await type("mos")
    XCTAssertEqual(builds, 1)
    await answer([])
    XCTAssertEqual(builds, 1, "none before, none now")
    try await type("moss")
    await answer([mark("Moss care", "moss")])
    XCTAssertEqual(builds, 3)
    try await type("moss c")
    await answer([mark("Moss care", "moss")])
    XCTAssertEqual(builds, 4, "the kept one is the answer")
    try await type("moss ca")
    await answer([])
    XCTAssertEqual(builds, 6)
    XCTAssertEqual(titles, ["moss ca"])
  }

  /// A press on a row and its release are on the same row.
  func testNoRowMovesWhileTheMouseIsDown() async throws {
    try await type("moss")
    bar.isMouseDown = { true }
    await answer([mark("Moss care", "moss")])
    XCTAssertEqual(titles, ["moss"])
  }

  /// A bookmark request does not end the one for search suggestions, and the other way round.
  func testBookmarksAndSuggestionsBothArrive() async throws {
    var suggest: CheckedContinuation<[String], Never>?
    bar.suggestionsProvider = { _ in await withCheckedContinuation { suggest = $0 } }
    try await type("moss")
    for _ in 0..<10_000 where suggest == nil { await Task.yield() }
    try XCTUnwrap(suggest).resume(returning: ["moss garden"])
    for _ in 0..<50 { await Task.yield() }
    await answer([mark("Moss care", "moss")])
    XCTAssertEqual(titles, ["Moss care", "moss", "moss garden"])
    XCTAssertEqual(selected, 1)
  }

  /// The bookmarks land above it: the user's suggestion stays selected, not the place it had.
  func testASelectedSuggestionStaysSelectedWhenABookmarkComes() async throws {
    var opened: [URL] = []
    bar.onOpen = { url, _ in opened.append(url) }
    bar.suggestionsProvider = { _ in ["moss garden", "moss green"] }
    try await type("moss")
    for _ in 0..<10_000 where titles.count < 3 { await Task.yield() }
    XCTAssertEqual(titles, ["moss", "moss garden", "moss green"])
    bar.barView.table.selectRowIndexes([1], byExtendingSelection: false)
    await answer([mark("Moss care", "moss")])
    XCTAssertEqual(titles, ["Moss care", "moss", "moss garden", "moss green"])
    XCTAssertEqual(selected, 2)
    bar.commit()
    XCTAssertEqual(opened, [URLInputParser.searchURL(for: "moss garden")])
  }

  /// The folders stand where a history row has its time, at most 160 wide; the selected row shows its verb.
  func testTheRowShowsItsFoldersUntilItIsSelected() async throws {
    try await type("moss")
    await answer([mark("Moss care", "moss", ["Imported", "Reading"]),
                  mark("Moss", "deep", Array(repeating: "A folder with a long name", count: 6)),
                  mark("Moss map", "map")])
    bar.barView.layoutSubtreeIfNeeded()
    func cell(_ row: Int) throws -> CommandBarCellView {
      let view = bar.barView.table.view(atColumn: 0, row: row, makeIfNecessary: true)
      let cell = try XCTUnwrap(view as? CommandBarCellView)
      cell.needsLayout = true
      cell.layoutSubtreeIfNeeded()
      return cell
    }
    let first = try cell(0), deep = try cell(1), plain = try cell(2)
    XCTAssertEqual(first.trailingText.stringValue, "Reading")
    XCTAssertEqual(deep.trailingText.frame.width,
                   CommandBarGeometry.maximumFolderPathWidth + 2 * CommandBarGeometry.labelInset)
    XCTAssertEqual(deep.trailingText.lineBreakMode, .byTruncatingHead, "the inner folder stays")
    XCTAssertEqual(deep.trailingText.alignment, .right, "it ends where the other rows end")
    XCTAssertFalse(deep.subtitle.isHidden, "the address keeps its place")
    XCTAssertTrue(plain.trailingText.isHidden)
    bar.barView.table.selectRowIndexes([0], byExtendingSelection: false)
    XCTAssertEqual(try cell(0).trailingText.stringValue, "Open")
    XCTAssertEqual(try cell(3).trailingText.lineBreakMode, .byTruncatingTail)
  }

  // MARK: The window's own bar

  /// A window asks its engine, a private one too, and asking writes nothing.
  func testAWindowFindsImportedBookmarks() async throws {
    let engine = InMemoryEngine()
    _ = await engine.importBookmarks([EngineImportContract.bookmark("Moss care", url: "https://garden.example/moss",
                                                                    path: ["Reading"])])
    let before = engine.imports.bookmarks
    for isIncognito in [false, true] {
      let shell = ShellWindowController(engine: engine, sidebar: StubSidebar.sample(), opensFirstTab: !isIncognito)
      defer { shell.close() }
      if isIncognito { shell.makeIncognito() }
      shell.showWindow(nil)
      let bar = shell.commandBar
      bar.toggle(.newTab)
      bar.setQueryForTesting("moss")
      for _ in 0..<10_000 where bar.results.count < 2 { await Task.yield() }
      XCTAssertEqual(bar.results.map { $0.title }, ["Moss care", "moss"])
      XCTAssertEqual(bar.results.first?.folderPath, "Reading")
      bar.hide()
    }
    XCTAssertEqual(engine.imports.bookmarks, before)
  }
}
