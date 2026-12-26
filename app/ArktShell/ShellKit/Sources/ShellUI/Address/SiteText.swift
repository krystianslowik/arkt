import AppKit

/// How the shell shortens a site's name where the name tells people whom they trust: the address bars, Little Arkt's
/// top bar, the link status pill, permission questions and download rows. The registrable domain stays whole for as
/// long as it fits, because it says who runs the site.
///
/// What goes, in this order:
/// 1. The path, query and fragment, from their middle. Their first character stays before the ellipsis
///    ("example.com/…"), so the ellipsis never reads as more of the host.
/// 2. The scheme and any user info ("bank.example@").
/// 3. Whole labels from the start of the host ("…example.com"). A label is never cut there: "…google.com" would
///    otherwise also stand for "not-google.com".
/// 4. Only when the domain alone is too wide: its middle. Its start stays, so it cannot pass for its own ending.
///
/// An address without a site ("data:", "about:") loses its end, so text chosen by a page never stands alone.
///
/// Cut by characters in reading order, not by the text system's truncation, so a right-to-left host is cut at the same
/// labels. Set `baseWritingDirection` to left to right on a field that holds only an address.
struct SiteText: Equatable {
  /// The scheme and user info.
  private(set) var prefix = ""
  private(set) var host = ""
  private(set) var port = ""
  /// The path, query and fragment; the whole text of an address without a site.
  private(set) var rest = ""

  /// Longest part measured; the middle of anything longer is left out at once. A `data:` URL can be megabytes.
  static let maxCharacters = 1024
  private static let ellipsis = "\u{2026}"

  init(host: String, prefix: String = "", port: String = "", rest: String = "") {
    self.host = host
    self.prefix = Self.clipped(prefix)
    self.port = port
    self.rest = Self.clipped(rest)
  }

  /// Text that names no site; it loses its end.
  init(plain: String) {
    rest = plain.count > Self.maxCharacters ? plain.prefix(Self.maxCharacters) + Self.ellipsis : plain
  }

  /// A whole address as `HostDisplay.address(_:)` writes it.
  init(address: String) {
    // The address inside these is the page's own.
    let outer = ["view-source:", "blob:"].first { address.lowercased().hasPrefix($0) } ?? ""
    let inner = address.dropFirst(outer.count)
    guard let separator = inner.range(of: "://"), StatusPillText.isScheme(inner[..<separator.lowerBound]) else {
      self.init(plain: address)
      return
    }
    let end = inner[separator.upperBound...].firstIndex { "/?#".contains($0) } ?? inner.endIndex
    let start = inner[separator.upperBound..<end].lastIndex(of: "@").map(inner.index(after:)) ?? separator.upperBound
    let site = StatusPillText.split(hostAndPort: inner[start..<end])
    self.init(host: String(site.host), prefix: outer + inner[..<start], port: String(site.port),
              rest: String(inner[end...]))
  }

  /// A host, with a port or without, or a whole address: what `HostDisplay.hostOrAddress(_:)` returns and how the
  /// engine names an origin.
  init(hostOrAddress text: String) {
    let isIPv6 = text.allSatisfy { $0.isHexDigit || ":.".contains($0) }
    let site = StatusPillText.split(hostAndPort: text[...])
    let hasPort = site.port.count > 1 && site.port.dropFirst().allSatisfy { $0.isASCII && $0.isNumber }
    if !text.contains(":") || isIPv6 {
      self.init(host: text)
    } else if site.host.hasPrefix("[") || hasPort && !site.host.contains(where: { ":/".contains($0) }) {
      self.init(host: String(site.host), port: String(site.port))
    } else {
      self.init(address: text)
    }
  }

  var text: String { prefix + host + port + rest }

  /// The longest form that `width` holds in a one-line label with `font`.
  func fitted(width: CGFloat, font: NSFont) -> String {
    fitted { Self.width(of: $0, font: font) <= width }
  }

  /// The width a one-line label needs for `text`, with the cell's 2 pt inset per side.
  static func width(of text: String, font: NSFont) -> CGFloat {
    ceil((text as NSString).size(withAttributes: [.font: font]).width) + 4
  }

  /// The longest form that `fits`. A form shorter than one that fits must fit too.
  func fitted(_ fits: (String) -> Bool) -> String {
    guard !fits(text) else { return text }
    let characters = Array(rest)
    guard !host.isEmpty else {
      func cut(_ count: Int) -> String {
        prefix.isEmpty ? characters.prefix(count) + Self.ellipsis : prefix + Self.middle(characters, keeping: count)
      }
      return cut(Self.largest(from: 1, through: characters.count - 1) { fits(cut($0)) } ?? 0)
    }

    let site = prefix + host + port
    func shortened(_ count: Int) -> String { site + Self.middle(characters, keeping: count) }
    if let count = Self.largest(from: 1, through: characters.count - 1, where: { fits(shortened($0)) }) {
      return shortened(count)
    }
    // From here on the path is gone; its mark stays where there is room for it.
    let mark = characters.count > 1 ? String(characters[0]) + Self.ellipsis : ""
    func marked(_ name: String) -> String { fits(name + mark) ? name + mark : name }
    if prefix.isEmpty, fits(host + port) { return marked(host + port) }

    let labels = host.split(separator: ".", omittingEmptySubsequences: false)
    let domain = PeekRouting.registrableDomain(host).split(separator: ".").count + (host.hasSuffix(".") ? 1 : 0)
    func name(_ count: Int) -> String { Self.ellipsis + labels.suffix(count).joined(separator: ".") + port }
    let most = prefix.isEmpty ? labels.count - 1 : labels.count
    if let count = Self.largest(from: domain, through: most, where: { fits(name($0)) }) { return marked(name(count)) }

    let whole = Array(labels.suffix(domain).joined(separator: ".") + port)
    let count = Self.largest(from: 2, through: whole.count - 1) { fits(Self.middle(whole, keeping: $0)) }
    return Self.middle(whole, keeping: count ?? 0)
  }

  private static func middle(_ characters: [Character], keeping count: Int) -> String {
    characters.prefix((count + 1) / 2) + ellipsis + characters.suffix(count / 2)
  }

  /// The largest value of the range that `fits`, when every smaller one fits too; nil when none does.
  private static func largest(from first: Int, through last: Int, where fits: (Int) -> Bool) -> Int? {
    var low = first, high = last
    while low <= high {
      let half = low + (high - low) / 2
      if fits(half) { low = half + 1 } else { high = half - 1 }
    }
    return low > first ? low - 1 : nil
  }

  private static func clipped(_ text: String) -> String {
    guard text.count > maxCharacters else { return text }
    return text.prefix(maxCharacters / 2) + ellipsis + text.suffix(maxCharacters / 2)
  }
}
