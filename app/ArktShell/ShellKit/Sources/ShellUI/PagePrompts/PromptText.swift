import EngineAPI
import Foundation

/// The words of a page prompt that are not Arkt's own (design/page-prompts): who asks, and texts a page, a server or a
/// device chose. Those are hostile: they are cut to a length, stand on one line, and hold no character that hides or
/// turns text around. They are only ever drawn as plain text.
enum PromptText {
  static let nameLimit = 80
  static let sentenceLimit = 400
  /// Longer than any host can be, so a name is never cut.
  static let hostLimit = 260

  /// `text` on one line, at most `limit` characters, without controls and invisible formatting. A joiner stays where a
  /// script or an emoji needs it, between two visible characters.
  static func clean(_ text: String, limit: Int = nameLimit) -> String {
    var result = String.UnicodeScalarView()
    var marks = 0
    // Enough for `limit` characters of any real text, whatever the length of `text`.
    for scalar in text.unicodeScalars.prefix(limit * 8) {
      switch scalar.properties.generalCategory {
      case .control, .lineSeparator, .paragraphSeparator, .spaceSeparator:
        if let last = result.last, last != " " { result.append(" ") }
        marks = 0
      case .format:
        guard isJoiner(scalar), let last = result.last, last != " ", !isJoiner(last) else { continue }
        result.append(scalar)
      case .privateUse, .surrogate, .unassigned:
        continue
      case .nonspacingMark, .enclosingMark:
        // A pile of marks draws over the lines above and below.
        marks += 1
        if marks <= 4 { result.append(scalar) }
      default:
        marks = 0
        result.append(scalar)
      }
    }
    while let last = result.last, last == " " || isJoiner(last) { result.removeLast() }
    let line = String(result)
    guard line.count > limit else { return line }
    return line.prefix(limit - 1).trimmingCharacters(in: .whitespaces) + "\u{2026}"
  }

  private static func isJoiner(_ scalar: Unicode.Scalar) -> Bool { scalar.value == 0x200C || scalar.value == 0x200D }

  // MARK: Who asks

  /// The site as the prompt names it; never empty, never cut. The port shows when it is not the usual one, because
  /// another port is another site.
  static func name(of site: PromptSite) -> String {
    switch site {
    case .origin(let url):
      guard var host = HostDisplay.host(of: url), !host.isEmpty else { return unnamed }
      // An IPv6 address reads apart from its port only in brackets.
      if host.contains(":"), !host.hasPrefix("[") { host = "[\(host)]" }
      let usual = switch url.scheme?.lowercased() { case "https": 443; case "http": 80; default: -1 }
      guard let port = url.port, port != usual else { return host }
      return "\(host):\(port)"
    case .extension(let name):
      let name = clean(name)
      return name.isEmpty ? "An extension" : "\(name), Extension"
    case .localFile: return "A file on this Mac"
    case .proxy(let host):
      let host = clean(host, limit: hostLimit)
      return host.isEmpty ? "The proxy" : "The proxy \(host)"
    case .unnamed: return unnamed
    }
  }

  private static let unnamed = "This page"

  /// Who asks in a sheet: a frame of another site names both, its own first.
  static func asker(_ prompt: PagePrompt) -> String {
    let site = name(of: prompt.site)
    guard let page = prompt.pageSite, page != prompt.site else { return site }
    return "\(site), on a page of \(name(of: page))"
  }
}
