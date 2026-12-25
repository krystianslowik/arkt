import EngineAPI
import Foundation

/// The style sheet of a Boost. Each choice is a rule of its own, so one that a page's engine rejects leaves the others,
/// and the user's CSS comes last: it wins, and a brace left open in it swallows nothing of the rest.
enum BoostStyle {
  /// What the engine applies.
  static func content(of boost: SiteBoost, runsScripts: Bool) -> BoostContent {
    BoostContent(site: boost.site, css: css(of: boost),
                 script: runsScripts && !boost.script.isBlank ? boost.script : "")
  }

  static func css(of boost: SiteBoost) -> String {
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
    if !boost.css.isBlank { rules.append(boost.css) }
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

  /// Whether `text` can only be a selector: it comes from a page's names, and must not end its rule and begin another.
  static func isSelector(_ text: String) -> Bool {
    guard !text.isBlank, text.count <= 2_000, text.last != "\\", !text.contains("/*"),
          !text.contains(where: { "{};@<".contains($0) || $0.isNewline }) else { return false }
    var open: [Character] = [], quote: Character?, escaped = false
    for character in text {
      if escaped { escaped = false; continue }
      if character == "\\" { escaped = true; continue }
      if let current = quote {
        if character == current { quote = nil }
        continue
      }
      switch character {
      case "\"", "'": quote = character
      case "(": open.append(")")
      case "[": open.append("]")
      case ")", "]": if open.popLast() != character { return false }
      default: break
      }
    }
    return quote == nil && open.isEmpty
  }
}
