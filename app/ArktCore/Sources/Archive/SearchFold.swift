import Foundation

/// How every search of the app compares names (#1262): without case, accents and full-width forms, and with the Latin
/// letters that Unicode does not count as accented ones written plainly, so "zolw" finds "\u{17C}\u{F3}\u{142}w". A
/// short list instead of the system's "Latin-ASCII", which rewrites other scripts too.
///
/// The results are composed, so they can be compared byte by byte.
public enum SearchFold {
  /// The letters, in lower case.
  public static let letters: [Unicode.Scalar: String] = [
    "\u{142}": "l", "\u{F8}": "o", "\u{111}": "d", "\u{127}": "h", "\u{131}": "i", "\u{E6}": "ae", "\u{153}": "oe",
    "\u{DF}": "ss",
  ]

  /// A title, a name or what the user typed to find one.
  public static func name(_ text: String) -> String {
    if isASCII(text) { return text.lowercased() }
    let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
      .precomposedStringWithCanonicalMapping
    guard folded.unicodeScalars.contains(where: { letters[$0] != nil }) else { return folded }
    var plain = ""
    for scalar in folded.unicodeScalars {
      if let letter = letters[scalar] { plain += letter } else { plain.unicodeScalars.append(scalar) }
    }
    return plain
  }

  /// An address as stored, with an encoded host, or what the user typed to find one: the letters stay. Lower case and
  /// not a folded one, which makes "ss" of "\u{DF}".
  public static func address(_ text: String) -> String {
    if isASCII(text) { return text.lowercased() }
    return text.lowercased().folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
      .precomposedStringWithCanonicalMapping
  }

  /// A host as it is shown, or what the user typed to find one: only case is ignored, so a look-alike is not found by
  /// its plain name (#732).
  public static func shownHost(_ text: String) -> String {
    isASCII(text) ? text.lowercased() : text.lowercased().precomposedStringWithCanonicalMapping
  }

  private static func isASCII(_ text: String) -> Bool { text.utf8.allSatisfy { $0 < 0x80 } }
}
