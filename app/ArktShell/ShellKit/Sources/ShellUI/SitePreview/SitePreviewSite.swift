import Foundation

/// The kinds of site a preview knows (#650, BH-030), each with its own switch in Settings.
public enum SitePreviewKind: String, CaseIterable, Sendable {
  case mail, calendar

  /// The card's title and the row in Settings.
  var title: String {
    switch self {
    case .mail: "Mail"
    case .calendar: "Calendar"
    }
  }

  /// How many items the card has room for.
  var maximumItems: Int {
    switch self {
    case .mail: 4
    case .calendar: 3
    }
  }
}

/// A supported site: one mail site and one calendar site (design/previews/README.md, "First supported sites").
struct SitePreviewSite: Equatable, Sendable {
  var kind: SitePreviewKind
  var host: String
  /// Reads the site's items in its open page and returns them as the JSON `SitePreviewItems` takes. Nil until it was
  /// written and tried on the real site with an engine that can run it (#650): the card then shows a picture.
  var script: String?

  static let all = [
    SitePreviewSite(kind: .mail, host: "mail.google.com"),
    SitePreviewSite(kind: .calendar, host: "calendar.google.com"),
  ]

  /// The site of `page`, over https only, on exactly its host and its standard port.
  static func site(of page: URL, in sites: [SitePreviewSite] = all) -> SitePreviewSite? {
    guard page.scheme?.lowercased() == "https", page.port == nil || page.port == 443 else { return nil }
    let host = page.host()?.lowercased() // not shown
    return sites.first { $0.host == host }
  }
}
