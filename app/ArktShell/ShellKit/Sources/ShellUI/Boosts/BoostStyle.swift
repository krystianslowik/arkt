import EngineAPI
import Foundation

/// The shell's style sheet of a Boost. Each choice is a rule of its own, so one that a page's engine rejects leaves the
/// others. The user's CSS is a sheet of its own: a brace left open in it swallows nothing of this one.
enum BoostStyle {
  /// What the engine applies.
  static func content(of boost: SiteBoost, runsScripts: Bool) -> BoostContent {
    let script = runsScripts && !boost.scriptSchemes.isEmpty && !boost.script.isBlank ? boost.script : ""
    return BoostContent(site: boost.site, generatedCSS: generatedCSS(of: boost),
                        css: boost.css.isBlank ? "" : boost.css, script: script,
                        scriptSchemes: script.isEmpty ? [] : boost.scriptSchemes)
  }

  static func generatedCSS(of boost: SiteBoost) -> String {
    var rules: [String] = []
    if let color = boost.pageColor {
      rules.append(colorRules(color, .light))
      if color.token.light != color.token.dark || color.text.light != color.text.dark {
        rules.append("@media (prefers-color-scheme: dark) {\n\(colorRules(color, .dark))\n}")
      }
    }
    if let font = boost.font {
      // Code keeps its face, and an icon font would turn into letters.
      rules.append("""
        body, body :not(:where(pre, pre *, code, kbd, samp, i, svg, svg *, [class*="icon"])) \
        { font-family: \(font.family) !important; }
        """)
    }
    rules += boost.hidden.map(\.selector).filter(isSelector).map { "\($0)\n{ display: none !important; }" }
    return rules.joined(separator: "\n")
  }

  private static func colorRules(_ color: BoostPageColor, _ flavor: ThemeFlavor) -> String {
    let scheme = color == .night || flavor == .dark ? "dark" : "light"
    return """
      html { color-scheme: \(scheme) !important; }
      html, body { background: \(value(color.token, flavor)) !important; \
      color: \(value(color.text, flavor)) !important; }
      body :where(main, article, section, header, footer, nav, aside) { background-color: transparent !important; }
      body :where(p, li, dt, dd, h1, h2, h3, h4, h5, h6, blockquote, td, th) { color: inherit !important; }
      body :where(small, time, figcaption) { color: \(value(color.secondaryText, flavor)) !important; }
      """
  }

  /// `rgb(244 236 218 / 1)`
  static func value(_ token: TokenPair, _ flavor: ThemeFlavor) -> String {
    let color = token.resolve(flavor)
    func byte(_ value: Double) -> Int { Int((value * 255).rounded()) }
    return "rgb(\(byte(color.red)) \(byte(color.green)) \(byte(color.blue)) / \((color.alpha * 100).rounded() / 100))"
  }

  /// What may stand before an open parenthesis. A `url(` ends at the first `)`, whatever quotes are in it, so the
  /// count of the brackets would be wrong; the list also refuses one written with an escape.
  private static let functions = ["is", "where", "not", "has", "nth-child", "nth-last-child", "nth-of-type",
                                  "nth-last-of-type", "lang", "dir"].map { ":\($0)" }

  /// Whether `text` can only be a selector: it comes from a page's names, and must not end its rule and begin another.
  static func isSelector(_ text: String) -> Bool {
    guard !text.isBlank, text.count <= 2_000, text.last != "\\", !text.contains("/*"),
          !text.contains(where: { "{};@<".contains($0) || $0.isNewline }) else { return false }
    var open: [Character] = [], quote: Character?, escaped = false
    for (index, character) in zip(text.indices, text) {
      if escaped { escaped = false; continue }
      if character == "\\" { escaped = true; continue }
      if let current = quote {
        if character == current { quote = nil }
        continue
      }
      switch character {
      case "\"", "'": quote = character
      case "(":
        let before = text[..<index].lowercased()
        guard functions.contains(where: before.hasSuffix) else { return false }
        open.append(")")
      case "[": open.append("]")
      case ")", "]": if open.popLast() != character { return false }
      default: break
      }
    }
    return quote == nil && open.isEmpty
  }
}

extension BoostElement {
  static let longestName = 100

  /// As the shell takes it from a page, which chose the name and could choose anything: the name is one short line
  /// without control characters or marks that turn the direction of the text around it. Nil when the frame is no
  /// rectangle.
  var cleaned: BoostElement? {
    let edges = [frame.origin.x, frame.origin.y, frame.width, frame.height]
    guard edges.allSatisfy(\.isFinite) else { return nil }
    var element = self
    let turns: Set<UInt32> = [0x061C, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E,
                              0x2066, 0x2067, 0x2068, 0x2069]
    let scalars = name.unicodeScalars.map { $0.properties.isWhitespace ? " " : $0 }
      .filter { $0.properties.generalCategory != .control && !turns.contains($0.value) }
    let line = String(String.UnicodeScalarView(scalars)).split(separator: " ").joined(separator: " ")
    element.name = line.isEmpty ? "Element"
      : line.count > Self.longestName ? line.prefix(Self.longestName - 1) + "\u{2026}" : line
    return element
  }
}
