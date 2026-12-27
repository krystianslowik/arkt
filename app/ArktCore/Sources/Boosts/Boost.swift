import Foundation

/// The user's changes to one site (#645): page color, font, hidden elements, CSS and JavaScript. Data only: what the
/// names of a color or a font mean, and how a page gets them, is the shell's and the engine's. A color or font this
/// build does not know stays in it; a field of a newer build goes once this build saves the Boost.
public struct Boost: Hashable, Sendable, Codable {
  /// An element the user hid.
  public struct Hidden: Hashable, Sendable, Codable {
    public var selector: String
    /// What the list calls it ("Newsletter banner").
    public var name: String

    public init(selector: String, name: String) {
      self.selector = selector
      self.name = name
    }
  }

  /// The site as the engine names it; one Boost per site.
  public let site: String
  /// Off keeps everything and applies nothing.
  public var isOn: Bool
  /// Nil: the site's own.
  public var pageColor: String?
  /// Nil: the site's own.
  public var font: String?
  public var hidden: [Hidden]
  public var css: String
  /// The script the user let run.
  public var script: String
  /// The schemes of the pages it was let run on, sorted; it runs on no others.
  public var scriptSchemes: [String]
  /// A script the user typed and has not let run yet; nil when there is none beside `script`.
  public var scriptDraft: String?

  public init(site: String, isOn: Bool = true, pageColor: String? = nil, font: String? = nil, hidden: [Hidden] = [],
              css: String = "", script: String = "", scriptSchemes: [String] = [], scriptDraft: String? = nil) {
    self.site = site
    self.isOn = isOn
    self.pageColor = pageColor
    self.font = font
    self.hidden = hidden
    self.css = css
    self.script = script
    self.scriptSchemes = scriptSchemes
    self.scriptDraft = scriptDraft
  }

  /// A field that is missing has its default. A field of another type fails the whole Boost: `BoostStore` then keeps
  /// the row as it is, where a default would take the user's code away with the next save.
  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    self.init(site: try values.decode(String.self, forKey: .site),
              isOn: try values.decodeIfPresent(Bool.self, forKey: .isOn) ?? true,
              pageColor: try values.decodeIfPresent(String.self, forKey: .pageColor),
              font: try values.decodeIfPresent(String.self, forKey: .font),
              hidden: try values.decodeIfPresent([Hidden].self, forKey: .hidden) ?? [],
              css: try values.decodeIfPresent(String.self, forKey: .css) ?? "",
              script: try values.decodeIfPresent(String.self, forKey: .script) ?? "",
              scriptSchemes: try values.decodeIfPresent([String].self, forKey: .scriptSchemes) ?? [],
              scriptDraft: try values.decodeIfPresent(String.self, forKey: .scriptDraft))
  }
}

/// Where Boosts are kept. `Persistence.BoostStore` conforms.
public protocol BoostStoring: Sendable {
  /// Every readable Boost, by site.
  func loadBoosts() async throws -> [Boost]
  /// Stores `boost` in place of the one of its site.
  func save(_ boost: Boost, at date: Date) async throws
  /// Deletes the Boost of `site`; there is none afterwards.
  func removeBoost(of site: String) async throws
}
