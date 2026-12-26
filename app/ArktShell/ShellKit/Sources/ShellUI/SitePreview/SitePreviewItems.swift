import Foundation

/// What a site's reader found, cleaned (#650). The text comes from a page, so it is untrusted: limited in size, one
/// line each, shown as plain text only, and a link counts only on the site's own host.
struct SitePreviewItems: Equatable, Sendable {
  struct Item: Equatable, Sendable {
    /// The sender, or the event's title.
    var title: String
    /// The subject; empty for an event.
    var subject = ""
    /// The first line of the mail, or the event's place.
    var detail = ""
    /// When the mail came, or the event's start.
    var time = ""
    /// The event's end.
    var end = ""
    var isUnread = false
    /// The item's own address, for a click on its row.
    var url: URL?
  }

  var items: [Item]
  /// Nil when the reader does not say; the card then shows no count.
  var unread: Int?
  /// The account, or "Today, 3 events".
  var summary: String

  static let maximumBytes = 64_000
  static let maximumLength = 200

  private struct Reply: Decodable {
    struct Entry: Decodable {
      var title: String?
      var subject: String?
      var detail: String?
      var time: String?
      var end: String?
      var unread: Bool?
      var url: String?
    }
    var items: [Entry]
    var unread: Int?
    var summary: String?
  }

  /// Nil for a reply that is too large or not what the reader promises: the card falls back to a picture.
  init?(json: String, site: SitePreviewSite) {
    guard json.utf8.count <= Self.maximumBytes,
          let reply = try? JSONDecoder().decode(Reply.self, from: Data(json.utf8)) else { return nil }
    let entries = reply.items.lazy.map { entry in
      Item(title: Self.line(entry.title), subject: Self.line(entry.subject), detail: Self.line(entry.detail),
           time: Self.line(entry.time), end: Self.line(entry.end), isUnread: entry.unread ?? false,
           url: Self.link(entry.url, site: site))
    }.filter { !$0.title.isEmpty || !$0.subject.isEmpty }
    items = Array(entries.prefix(site.kind.maximumItems))
    // Items without a single usable text: the site changed. An empty list is an answer, "Inbox zero".
    if items.isEmpty, !reply.items.isEmpty { return nil }
    unread = site.kind == .mail ? reply.unread.map { max($0, 0) } : nil
    summary = Self.line(reply.summary)
  }

  /// "12", "1,204", "9,999+".
  static func count(_ unread: Int) -> String {
    unread > 9_999 ? "9,999+" : unread.formatted(.number.locale(Locale(identifier: "en_US")))
  }

  /// One line without control characters, and without the marks that turn the text around them.
  private static func line(_ text: String?) -> String {
    guard let text else { return "" }
    let visible = text.prefix(4 * maximumLength).unicodeScalars.filter {
      $0.properties.isWhitespace || ($0.properties.generalCategory != .control && !$0.properties.isBidiControl)
    }
    let words = String(String.UnicodeScalarView(visible)).split(whereSeparator: \.isWhitespace)
    return String(words.joined(separator: " ").prefix(maximumLength))
  }

  private static func link(_ text: String?, site: SitePreviewSite) -> URL? {
    guard let url = text.flatMap({ URL(string: $0) }), url.user() == nil, url.password() == nil,
          SitePreviewSite.site(of: url, in: [site]) != nil else { return nil }
    return url
  }
}
