import Foundation
import Testing
@testable import ShellUI

/// What a site preview takes from a page (#650): which sites, and how the untrusted reply is cleaned.
struct SitePreviewItemsTests {
  private static let mail = SitePreviewSite(kind: .mail, host: "mail.google.com", script: "read()")
  private static let calendar = SitePreviewSite(kind: .calendar, host: "calendar.google.com", script: "read()")

  private static func json(_ value: [String: Any]) throws -> String {
    String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)
  }

  private static func site(_ address: String) throws -> SitePreviewSite? {
    SitePreviewSite.site(of: try #require(URL(string: address)))
  }

  @Test func onlyTheExactHostOverHTTPSIsASupportedSite() throws {
    #expect(try Self.site("https://mail.google.com/mail/u/0/")?.kind == .mail)
    #expect(try Self.site("https://CALENDAR.google.com/")?.kind == .calendar)
    #expect(try Self.site("https://mail.google.com:443/")?.kind == .mail)
    for other in ["http://mail.google.com/", "https://mail.google.com.example.com/", "https://google.com/",
                  "https://xmail.google.com/", "https://example.com/mail.google.com", "about:blank",
                  "https://mail.google.com:8443/"] {
      #expect(try Self.site(other) == nil, "\(other)")
    }
  }

  @Test func aMailReplyIsReadInOrderAndCutToFour() throws {
    let entries = (1...6).map { ["title": "Sender \($0)", "subject": "S\($0)", "time": "9:4\($0)", "unread": $0 == 1] }
    let reply = try Self.json(["items": entries, "unread": 12, "summary": "a@b.example"])
    let items = try #require(SitePreviewItems(json: reply, site: Self.mail))
    #expect(items.items.map(\.title) == ["Sender 1", "Sender 2", "Sender 3", "Sender 4"])
    #expect(items.items.map(\.isUnread) == [true, false, false, false])
    #expect(items.unread == 12)
    #expect(items.summary == "a@b.example")
  }

  @Test func aCalendarShowsThreeEventsAndNoCount() throws {
    let entries = (1...5).map { ["title": "Event \($0)", "time": "9:30", "end": "10:00", "detail": "Hut"] }
    let items = try #require(SitePreviewItems(json: Self.json(["items": entries, "unread": 5]), site: Self.calendar))
    #expect(items.items.count == 3)
    #expect(items.unread == nil)
  }

  @Test func textIsOneCleanShortLine() throws {
    let entry = ["title": "  Hut\n\twarden\u{202E}\u{0007} ", "subject": String(repeating: "x", count: 5_000),
                 "detail": "<b>bold</b>"]
    let item = try #require(SitePreviewItems(json: Self.json(["items": [entry]]), site: Self.mail)?.items.first)
    #expect(item.title == "Hut warden")
    #expect(item.subject.count == SitePreviewItems.maximumLength)
    #expect(item.detail == "<b>bold</b>", "plain text, never read as markup")
  }

  @Test(arguments: ["https://example.com/", "http://mail.google.com/1", "javascript:alert(1)", "file:///etc/hosts",
                    "https://user:pw@mail.google.com/1", "https://calendar.google.com/", "/relative", "",
                    "https://mail.google.com:8443/1"])
  func aLinkAwayFromTheSiteIsDropped(_ link: String) throws {
    let reply = try Self.json(["items": [["title": "A", "url": link]]])
    let item = try #require(SitePreviewItems(json: reply, site: Self.mail)?.items.first)
    #expect(item.url == nil)
  }

  @Test func aLinkOnTheSiteIsKept() throws {
    let reply = try Self.json(["items": [["title": "A", "url": "https://mail.google.com/mail/u/0/#inbox/1"]]])
    #expect(SitePreviewItems(json: reply, site: Self.mail)?.items.first?.url?.fragment() == "inbox/1")
  }

  @Test func anEmptyListIsAnAnswerAndAWrongReplyIsNot() throws {
    #expect(SitePreviewItems(json: #"{"items":[],"unread":0}"#, site: Self.mail)?.items.isEmpty == true)
    for wrong in ["", "null", "[]", "{}", #"{"items":"x"}"#, #"{"items":[{"title":" ","subject":""}]}"#] {
      #expect(SitePreviewItems(json: wrong, site: Self.mail) == nil, "\(wrong)")
    }
    let large = try Self.json(["items": [["title": String(repeating: "x", count: SitePreviewItems.maximumBytes)]]])
    #expect(SitePreviewItems(json: large, site: Self.mail) == nil)
  }

  @Test func countsAreShortened() {
    #expect(SitePreviewItems.count(12) == "12")
    #expect(SitePreviewItems.count(1_204) == "1,204")
    #expect(SitePreviewItems.count(9_999) == "9,999")
    #expect(SitePreviewItems.count(10_000) == "9,999+")
  }

  /// No reader ships until it was tried on the real site; the card shows a picture until then.
  @Test func theShippedSitesHaveNoReaderYet() {
    #expect(SitePreviewSite.all.map(\.kind) == SitePreviewKind.allCases)
    #expect(SitePreviewSite.all.allSatisfy { $0.script == nil })
  }
}
