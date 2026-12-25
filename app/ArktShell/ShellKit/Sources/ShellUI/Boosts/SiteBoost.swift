import Foundation

/// The user's changes to one site (#645), as the shell shows and edits them.
public struct SiteBoost: Equatable, Sendable {
  public struct Hidden: Equatable, Sendable {
    public var selector: String
    public var name: String

    public init(selector: String, name: String) {
      self.selector = selector
      self.name = name
    }
  }

  /// The site as the engine names it (`EngineBoosts.site(of:)`).
  public let site: String
  public var isOn = true
  /// `BoostPageColor` and `BoostFont` by name: a name this build does not know is kept, and does nothing.
  public var pageColorName: String?
  public var fontName: String?
  public var hidden: [Hidden] = []
  public var css = ""
  /// The script the user let run.
  public var script = ""
  /// What the user typed since; it runs once the user says so.
  public var scriptDraft: String?

  public init(site: String) { self.site = site }

  /// The site as the user reads it, by the shell's one rule for hosts; the port of a site that has one stays.
  var shownSite: String { Self.shown(site) }

  static func shown(_ site: String) -> String {
    guard let colon = site.lastIndex(of: ":"), site[site.index(after: colon)...].allSatisfy(\.isNumber) else {
      return HostDisplay.text(forHost: site)
    }
    return HostDisplay.text(forHost: String(site[..<colon])) + site[colon...]
  }

  var pageColor: BoostPageColor? {
    get { pageColorName.flatMap(BoostPageColor.init) }
    set { pageColorName = newValue?.rawValue }
  }

  var font: BoostFont? {
    get { fontName.flatMap(BoostFont.init) }
    set { fontName = newValue?.rawValue }
  }

  /// What the code pane shows.
  var shownScript: String { scriptDraft ?? script }

  mutating func typeScript(_ text: String) { scriptDraft = text == script ? nil : text }

  mutating func runScript() {
    script = shownScript
    scriptDraft = nil
  }

  /// Nothing to keep: such a Boost is not stored.
  var isEmpty: Bool {
    pageColorName == nil && fontName == nil && hidden.isEmpty && css.isBlank && script.isBlank
      && (scriptDraft ?? "").isBlank
  }

  /// "Paper, Serif, 2 hidden, CSS"
  var summary: String {
    var parts = [pageColor?.title, font?.title].compactMap { $0 }
    if !hidden.isEmpty { parts.append("\(hidden.count) hidden") }
    if !css.isBlank { parts.append("CSS") }
    if !script.isBlank { parts.append("JavaScript") }
    if !(scriptDraft ?? "").isBlank { parts.append("JavaScript not run yet") }
    return parts.isEmpty ? "No changes" : parts.joined(separator: ", ")
  }
}

extension String {
  var isBlank: Bool { allSatisfy(\.isWhitespace) }
}

public enum BoostPageColor: String, CaseIterable, Sendable {
  case paper, sage, sky, lilac, rose, sand, night

  var title: String { rawValue.capitalized }
}

public enum BoostFont: String, CaseIterable, Sendable {
  case sans, serif, mono

  var title: String { rawValue.capitalized }

  /// The faces a page takes, in CSS.
  var family: String {
    switch self {
    case .sans: "-apple-system, system-ui, sans-serif"
    case .serif: "ui-serif, \"New York\", Georgia, serif"
    case .mono: "ui-monospace, \"SF Mono\", Menlo, monospace"
    }
  }
}
