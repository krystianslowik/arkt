import EngineAPI
import Foundation
import Testing
@testable import ShellUI

/// Bookmarks as command bar results (#639, design/command-bar/README.md, "Bookmarks"). Synthetic data.
@MainActor
struct CommandBarBookmarksTests {
  private typealias Results = CommandBarResults

  private func mark(_ title: String, _ url: String, _ folders: [String] = []) -> Results.Bookmark {
    .init(url: URL(string: url)!, title: title, folders: folders)
  }

  private func tab(_ title: String, _ url: String, node: NodeID = NodeID()) -> Results.OpenTab {
    .init(node: node, title: title, url: URL(string: url)!)
  }

  private func rows(_ query: String, menus: Bool = false, _ build: (inout Results.Input) -> Void) -> [Results.Result] {
    var input = Results.Input()
    input.searchesMenus = menus
    build(&input)
    return Results.grouped(query: query, input: input)
  }

  private func bookmarks(_ rows: [Results.Result]) -> [Results.Result] { rows.filter { $0.group == .bookmarks } }

  // MARK: Rows

  @Test func aRowHasTitleAddressAndFolders() throws {
    let url = "https://garden.example/moss"
    let found = rows("moss") { $0.bookmarks = [mark("Moss care", url, ["Imported", "Reading", "Later"])] }
    let row = try #require(bookmarks(found).first)
    #expect(row.kind == .bookmark(URL(string: url)!))
    #expect(row.displayTitle == "Moss care")
    #expect(row.secondaryText == "garden.example/moss")
    #expect(row.secondaryTextIsAddress)
    #expect(row.folderPath == "Reading > Later", "the import's own folder says nothing")
    #expect(row.verb == "Open" && row.symbolName == "bookmark" && row.removalID == nil)
    #expect(row.commandBarLabel(position: 1, of: 2)
      == "Moss care, garden.example/moss, Reading > Later, bookmark, 1 of 2")
    #expect(Results.groupHeaders(of: found) == [0: "Bookmarks", 1: "Search"])
  }

  @Test func theGroupIsBetweenHistoryAndExtensionsWithThreeRows() {
    let found = rows("moss") {
      $0.openTabs = [tab("Moss", "https://a.example")]
      $0.folders = [.init(node: NodeID(), title: "Moss", tabCount: 1)]
      $0.history = [.init(title: "Moss", url: URL(string: "https://b.example")!)]
      $0.bookmarks = (1...9).map { mark("Moss \($0)", "https://c.example/\($0)") }
      $0.extensions = [.init(id: "x", name: "Moss", description: "")]
      $0.commands = [.init(id: .init("m"), title: "Moss", menus: "View")]
    }
    #expect(found.map(\.group) == [.tabs, .folders, .history, .bookmarks, .bookmarks, .bookmarks, .extensions,
                                   .commands, .search])
    #expect(bookmarks(found).map(\.title) == ["Moss 1", "Moss 2", "Moss 3"], "the engine's order")
  }

  @Test func theEmptyFieldHasNone() {
    #expect(bookmarks(rows("  ") { $0.bookmarks = [mark("Moss", "https://a.example")] }).isEmpty)
  }

  /// Title first, then the address, then a folder's name; an engine match the shell cannot explain comes last.
  @Test func theBestMatchComesFirst() {
    let found = rows("moss") {
      $0.bookmarks = [mark("Unexplained", "https://u.example"), mark("By folder", "https://f.example", ["Moss"]),
                      mark("By address", "https://moss.example"), mark("On moss", "https://o.example"),
                      mark("Moss care", "https://t.example")]
    }
    #expect(bookmarks(found).map(\.title) == ["Moss care", "On moss", "By address"])
    let rest = rows("moss") {
      $0.bookmarks = [mark("Unexplained", "https://u.example"), mark("By folder", "https://f.example", ["Moss"])]
    }
    #expect(bookmarks(rest).map(\.title) == ["By folder", "Unexplained"])
  }

  /// Every import is in the folder "Imported", which no row shows: an engine that finds bookmarks by it would answer
  /// "imp" with all of them.
  @Test func theImportsOwnFolderFindsNothing() {
    let marks = [mark("Moss care", "https://a.example/", ["Imported"]),
                 mark("Fern", "https://b.example/", ["Imported", "Reading"]),
                 mark("Import rules", "https://c.example/", ["Imported"]),
                 mark("Oak", "https://d.example/", ["Imported", "Imported"]),
                 mark("Unexplained", "https://u.example/", ["Work"])]
    #expect(bookmarks(rows("imp") { $0.bookmarks = marks }).map(\.title) == ["Import rules", "Oak", "Unexplained"])
    #expect(bookmarks(rows("moss imported") { $0.bookmarks = [marks[0]] }).isEmpty, "one word by that folder alone")
    var answer = CommandBarBookmarkAnswer()
    answer.take(marks, for: "im")
    #expect(answer.bookmarks(for: "imp") == [marks[2], marks[3]])
  }

  /// A "javascript:" bookmark would run in the page on screen after Cmd-L.
  @Test(arguments: ["javascript:alert(1)", "JavaScript:alert(1)", "data:text/html,moss", "chrome://settings/",
                    "view-source:https://a.example", "blob:https://a.example/1"])
  func onlyPagesAreShown(_ address: String) {
    #expect(bookmarks(rows("moss") { $0.bookmarks = [mark("Moss", address)] }).isEmpty)
  }

  // MARK: Equal addresses

  @Test func equalAddressesAreOneRow() {
    let found = rows("moss") {
      $0.bookmarks = [mark("On moss", "https://a.example/"), mark("Moss care", "https://a.example/"),
                      mark("Moss map", "https://b.example/")]
    }
    #expect(bookmarks(found).map(\.title) == ["Moss care", "Moss map"], "the better match stays")
  }

  @Test func anOpenTabAndAHistoryPageOnScreenWin() {
    let found = rows("moss") {
      $0.openTabs = [tab("Moss tab", "https://a.example/")]
      $0.history = [.init(title: "Moss page", url: URL(string: "https://b.example/")!)]
      $0.bookmarks = [mark("Moss 1", "https://a.example/"), mark("Moss 2", "https://b.example/"),
                      mark("Moss 3", "https://c.example/")]
    }
    #expect(found.map(\.title) == ["Moss tab", "Moss page", "Moss 3", "moss"])
  }

  /// The bookmark has the user's own name, the tab the page's: the text finds only the bookmark, and it switches.
  @Test func aBookmarkOfATabWithAnotherNameSwitchesToTheTab() throws {
    let node = NodeID()
    let found = rows("moss") {
      $0.openTabs = [tab("Inbox (3)", "https://a.example/", node: node)]
      $0.bookmarks = [mark("Moss club mail", "https://a.example/")]
    }
    let row = try #require(bookmarks(found).first)
    #expect(row.kind == .switchTo(node) && row.title == "Moss club mail" && row.verb == "Switch to Tab")
  }

  @Test func thePageOnScreenIsNotOffered() {
    let node = NodeID()
    let found = rows("moss") {
      $0.currentTab = node
      $0.openTabs = [tab("Moss", "https://a.example/", node: node)]
      $0.bookmarks = [mark("Moss", "https://a.example/")]
    }
    #expect(found.map(\.group) == [.search])
  }

  // MARK: Selection

  @Test func aBookmarkIsNeverSelectedByItself() {
    let one: (inout Results.Input) -> Void = { $0.bookmarks = [mark("Moss", "https://a.example/")] }
    for menus in [false, true] {
      let found = rows("moss", menus: menus, one)
      #expect(found.map(\.group) == [.bookmarks, .search])
      #expect(Results.initialSelection(of: found, isEmptyField: false, searchesMenus: menus) == 1)
    }
  }

  @Test func theSelectedRowIsFollowedWhenBookmarksCome() {
    let before = rows("moss") { $0.openTabs = [tab("Moss", "https://t.example")] }
    let after = Array(before[..<1]) + bookmarks(rows("moss") {
      $0.bookmarks = [mark("Moss 1", "https://a.example/"), mark("Moss 2", "https://b.example/")]
    }) + before[1...]
    #expect(Results.selectionAfterBookmarks(0, of: before, in: after, initial: 0) == 0)
    #expect(Results.selectionAfterBookmarks(1, of: before, in: after, initial: 0) == 3, "the Search for row")
    #expect(Results.selectionAfterBookmarks(2, of: after, in: before, initial: 0) == 0,
            "its bookmark is gone: not whatever took its place")
    #expect(Results.keptSelection(1, of: before, in: after, initial: 0) == 0, "no other change puts it on a bookmark")
  }

  // MARK: Answers

  @Test func theLastAnswerStaysForTheTextsItMatches() {
    var answer = CommandBarBookmarkAnswer()
    let moss = mark("Moss care", "https://a.example/")
    let mole = mark("Mole", "https://b.example/", ["Imported", "Garden"])
    let odd = mark("Odd", "https://c.example/")
    answer.take([moss, mole, odd], for: "mo")
    #expect(answer.bookmarks(for: "mo") == [moss, mole, odd], "the engine's own rule for its own text")
    #expect(answer.bookmarks(for: "mos") == [moss])
    #expect(answer.bookmarks(for: "gard") == [mole], "found by its folder")
    #expect(answer.bookmarks(for: "fern").isEmpty, "nothing of an old text")
    #expect(answer.bookmarks(for: "").isEmpty)
    answer.take([], for: "mos")
    #expect(answer.bookmarks(for: "mo").isEmpty)
  }

  /// Every group full: 21 rows and 7 headers.
  @Test func sevenFullGroupsAre993High() {
    #expect(CommandBarGeometry.height(rowCount: 21, headers: Set(stride(from: 0, to: 21, by: 3))) == 993)
  }
}
