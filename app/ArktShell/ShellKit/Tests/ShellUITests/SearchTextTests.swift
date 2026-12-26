import EngineAPI
import Foundation
import Testing

@testable import ShellUI

/// #1262: letters that are no accented ones for Unicode are found by plain ones, in names only.
struct SearchTextTests {
  private static let turtle = "\u{17B}\u{F3}\u{142}w b\u{142}otny"
  private static let lookalike = URL(string: "https://\u{142}odz.example/")!

  @Test func theLettersAreFoldedInSmallAndCapital() {
    #expect(SearchText.fold("\u{142}\u{F8}\u{111}\u{127}\u{131}\u{E6}\u{153}\u{DF}") == "lodhiaeoess")
    #expect(SearchText.fold("\u{141}\u{D8}\u{110}\u{126}I\u{C6}\u{152}\u{1E9E}") == "lodhiaeoess")
    #expect(SearchText.fold(Self.turtle) == "zolw blotny")
    #expect(SearchText.fold("\u{4E2D}\u{6587} \u{41C}\u{438}\u{440}") == "\u{4E2D}\u{6587} \u{43C}\u{438}\u{440}",
            "no other script")
  }

  private func marked(_ query: String, in title: String) -> [String] {
    SearchMatch(in: title).ranges(of: query).map { String(title[$0]) }
  }

  @Test func theMarkCoversTheRightLetters() {
    #expect(marked("zolw", in: Self.turtle) == ["\u{17B}\u{F3}\u{142}w"])
    let title = "Encyclop\u{E6}dia: \u{C6}sir, Stra\u{DF}e"
    #expect(marked("paed", in: title) == ["p\u{E6}d"])
    #expect(marked("aesir", in: title) == ["\u{C6}sir"])
    #expect(marked("sir", in: title) == ["sir"], "what follows a letter that became two")
    #expect(marked("strasse", in: title) == ["Stra\u{DF}e"])
    #expect(marked("e", in: "\u{E6}e") == ["\u{E6}", "e"], "a part marks the whole letter")
    #expect(marked("s", in: "\u{DF}s") == ["\u{DF}", "s"], "and marks it once")
    #expect(marked("e", in: "\u{1F422} e\u{301}e") == ["e\u{301}", "e"])
    #expect(marked("x", in: "").isEmpty)
    #expect(marked("", in: title).isEmpty)
  }

  @Test func theCommandBarMarksWordStarts() {
    func marked(_ query: String, _ title: String) -> [String] {
      CommandBarTitleMatch.wordStartRanges(of: query, in: title).map { String(title[$0]) }
    }
    #expect(marked("blo zol", Self.turtle) == ["b\u{142}o", "\u{17B}\u{F3}\u{142}"])
    #expect(marked("aes", "Old \u{C6}sir") == ["\u{C6}s"])
    #expect(marked("e", "\u{E6} e") == ["e"], "not the second half of a letter")
  }

  @Test func theCommandBarFindsTheTitleAndNotTheAddress() {
    let titled = CommandBarResults.MatchText(title: Self.turtle, url: URL(string: "https://pond.example/")!)
    #expect(WordStartMatch("zolw").quality(titled) == 0)
    #expect(WordStartMatch("blot \u{17C}\u{F3}\u{142}w").quality(titled) == 1)
    let host = CommandBarResults.MatchText(title: "Map", url: Self.lookalike)
    #expect(WordStartMatch("lodz").quality(host) == nil)
    #expect(WordStartMatch("\u{142}odz").quality(host) == 2)
  }

  @Test func theLookupFindsTheTitleAndNotTheHost() {
    let pond = URL(string: "https://pond.example/")!
    let tabs = [CommandBarResults.OpenTab(node: NodeID(), title: Self.turtle, url: pond),
                CommandBarResults.OpenTab(node: NodeID(), title: "Map", url: Self.lookalike)]
    func found(_ query: String) -> [String] {
      CommandBarResults.make(query: query, openTabs: tabs).compactMap { row in
        if case .switchTo = row.kind { row.title } else { nil }
      }
    }
    #expect(found("olw blo") == [Self.turtle])
    #expect(found("lodz").isEmpty)
    #expect(found("\u{141}odz") == ["Map"])
  }

  @Test func theShortcutSearchFolds() {
    let entry = ShortcutCatalog.Entry(title: "\u{141}\u{105}cze", actionID: nil, keys: [], spoken: "None")
    let sections = [ShortcutCatalog.Section(title: "Any", entries: [entry])]
    #expect(ShortcutCatalog.filter(sections, query: "lacze").count == 1)
    #expect(ShortcutCatalog.filter(sections, query: "lacza").isEmpty)
  }
}
