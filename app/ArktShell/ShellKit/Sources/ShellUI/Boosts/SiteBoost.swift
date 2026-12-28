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
  /// The schemes of the pages the user let it run on: "https", "http" or both. It runs on no others.
  public var scriptSchemes: Set<String> = []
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

  /// What is typed waits for the user's word. An emptied script stops at once: nothing needs no permission.
  mutating func typeScript(_ text: String) {
    if text.isBlank {
      script = ""
      scriptSchemes = []
      scriptDraft = nil
    } else {
      scriptDraft = text == script ? nil : text
    }
  }

  /// The user lets the shown script run on the site's pages with `scheme`: a new text only there.
  mutating func runScript(on scheme: String) {
    if scriptDraft != nil { scriptSchemes = [] }
    script = shownScript
    scriptDraft = nil
    scriptSchemes.insert(scheme)
  }

  /// Whether what the code pane shows still waits for the user's word on pages with `scheme`.
  func scriptWaits(on scheme: String?) -> Bool {
    scriptDraft != nil || !script.isBlank && !(scheme.map(scriptSchemes.contains) ?? false)
  }

  /// The script a page with `scheme` gets.
  func runningScript(on scheme: String) -> String { isOn && scriptSchemes.contains(scheme) ? script : "" }

  /// Nothing to keep: such a Boost is not stored.
  var isEmpty: Bool {
    pageColorName == nil && fontName == nil && hidden.isEmpty && css.isBlank && script.isBlank
      && (scriptDraft ?? "").isBlank
  }

  /// "Paper color, serif font, 2 hidden, CSS"
  var summary: String {
    var parts = [pageColor.map { "\($0.rawValue) color" }, font.map { "\($0.rawValue) font" }].compactMap { $0 }
    if !hidden.isEmpty { parts.append("\(hidden.count) hidden") }
    if !css.isBlank { parts.append("CSS") }
    if !shownScript.isBlank {
      parts.append(scriptDraft == nil && !scriptSchemes.isEmpty ? "JavaScript" : "JavaScript not run yet")
    }
    let text = parts.isEmpty ? "No changes" : parts.joined(separator: ", ")
    return text.prefix(1).uppercased() + text.dropFirst()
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
