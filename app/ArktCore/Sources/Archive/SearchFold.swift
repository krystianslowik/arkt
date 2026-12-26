import Foundation

/// How every search of the app compares names (#1262): without case, accents and full-width forms, and with the Latin
/// letters that Unicode does not count as accented ones written plainly, so "zolw" finds "\u{17C}\u{F3}\u{142}w". A
/// short list instead of the system's "Latin-ASCII", which rewrites other scripts too.
public enum SearchFold {
  /// The letters after case is folded. "\u{DF}" is not here: folding its case makes it "ss".
  public static let letters: [Unicode.Scalar: String] = [
    "\u{142}": "l", "\u{F8}": "o", "\u{111}": "d", "\u{127}": "h", "\u{131}": "i", "\u{E6}": "ae", "\u{153}": "oe",
  ]

  /// A title, a name or what the user typed.
  public static func name(_ text: String) -> String {
    let folded = address(text)
    guard folded.unicodeScalars.contains(where: { letters[$0] != nil }) else { return folded }
    var plain = ""
    for scalar in folded.unicodeScalars {
      if let letter = letters[scalar] { plain += letter } else { plain.unicodeScalars.append(scalar) }
    }
    return plain
  }

  /// A host or an address: the letters stay, so one written with them is not found by its plain look-alike.
  public static func address(_ text: String) -> String {
    if text.utf8.allSatisfy({ $0 < 0x80 }) { return text.lowercased() }
    return text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
  }
}
