import Foundation
import SidebarModel
import Testing

/// What of a tab's back and forward list is stored, and where a tab opens in it (#612).
@Suite struct SavedTabHistoryTests {
  private let time = Date(timeIntervalSinceReferenceDate: 800_000_000)

  private func url(_ name: String) -> URL { URL(string: "https://\(name).example/")! }

  private func list(_ addresses: [String], at current: Int) throws -> SavedTabHistory {
    try #require(SavedTabHistory(entries: addresses.map { .init(url: url($0), title: $0) }, current: current,
                                 changed: time))
  }

  @Test func onePageAloneIsNotStored() {
    #expect(SavedTabHistory(entries: [.init(url: url("a"))], current: 0, changed: time) == nil)
    #expect(SavedTabHistory(entries: [], current: 0, changed: time) == nil)
    #expect(SavedTabHistory(entries: [.init(url: url("a")), .init(url: url("b"))], current: 2, changed: time) == nil)
  }

  @Test func userNamesAndPasswordsAreNotStored() throws {
    let secret = URL(string: "https://user:word@a.example/page?q=1#top")!
    let saved = try #require(SavedTabHistory(entries: [.init(url: secret), .init(url: url("b"))], current: 1,
                                             changed: time))
    #expect(saved.entries[0].url.absoluteString == "https://a.example/page?q=1#top")
  }

  @Test func onlyPagesAndFilesAreStoredAndTheIndexFollows() throws {
    let all = ["data:text/plain,x", "https://a.example/", "arkt://settings", "https://b.example/", "about:blank",
               "https://c.example/"].map { SavedTabHistory.Entry(url: URL(string: $0)!) }
    let saved = try #require(SavedTabHistory(entries: all, current: 3, changed: time))
    #expect(saved.entries.map(\.url) == [url("a"), url("b"), url("c")])
    #expect(saved.current == 1)
  }

  /// A page that is not stored ends the list: what lay ahead of it has no place any more.
  @Test func aPageThatIsNotStoredEndsTheList() throws {
    let all = ["https://a.example/", "about:blank", "https://c.example/"].map {
      SavedTabHistory.Entry(url: URL(string: $0)!)
    }
    let saved = try #require(SavedTabHistory(entries: all, current: 1, changed: time))
    #expect(saved.entries.map(\.url) == [url("a")])
    #expect(saved.current == 0)
  }

  @Test func removingAnAddressTakesEveryEntryWithIt() throws {
    let saved = try list(["a", "b", "a", "c"], at: 3)
    let left = try #require(saved.removing([url("a")]))
    #expect(left.entries.map(\.url) == [url("b"), url("c")])
    #expect(left.current == 1)
    #expect(left.changed == time)
    #expect(saved.removing([url("a"), url("b")]) == nil)
  }

  @Test func aTabOpensAtTheAddressOfItsRow() throws {
    let saved = try list(["pin", "b", "c"], at: 2)
    let pinned = try #require(saved.opening(url("pin")))
    #expect(pinned.current == 0 && pinned.entries.count == 3)

    let elsewhere = try #require(saved.opening(url("new")))
    #expect(elsewhere.entries.map(\.url) == [url("pin"), url("b"), url("c"), url("new")])
    #expect(elsewhere.current == 3)

    // The nearest of two, and the row's own spelling of the address.
    let twice = try list(["a", "b", "c", "a"], at: 2)
    let signedIn = URL(string: "https://user@a.example/")!
    let opened = try #require(twice.opening(signedIn))
    #expect(opened.current == 3 && opened.entries[3].url == signedIn && opened.entries[0].url == url("a"))
  }

  @Test func theFarthestEntriesGoFirst() throws {
    let saved = try list((0..<120).map { "p\($0)" }, at: 100)
    let limited = try #require(try saved.limited())
    #expect(limited.entries.count == 50)
    #expect(limited.entries[limited.current].url == url("p100"))
    #expect(limited.entries.last?.url == url("p119"))
    #expect(limited.entries.first?.url == url("p70"))
  }

  @Test func theSizeLimitHoldsAndKeepsTheCurrentEntry() throws {
    let long = String(repeating: "x", count: 3_000)
    let all = (0..<40).map { SavedTabHistory.Entry(url: url("p\($0)"), title: long) }
    let saved = try #require(SavedTabHistory(entries: all, current: 20, changed: time))
    let limited = try #require(try saved.limited())
    #expect(try SidebarStorageFormat.makeEncoder().encode(limited.entries).count <= SavedTabHistory.maximumBytes + 1)
    #expect(limited.entries.count == 10)
    #expect(limited.entries[limited.current].url == url("p20"))
    #expect(try saved.limited(bytes: 1_000) == nil)
  }

  @Test func anIndexOutsideTheListDoesNotDecode() {
    let body = Data(#"{"changed":0,"current":2,"entries":[{"title":"","url":"https://a.example/"}]}"#.utf8)
    #expect(throws: DecodingError.self) { try JSONDecoder().decode(SavedTabHistory.self, from: body) }
  }
}
