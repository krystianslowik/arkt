/// The colors a Boost gives a page (design/boosts/README.md, "Tokens"): each follows the appearance, and so does the
/// text on it, but for Night, which is dark in both.
enum BoostTokens {
  static let pageColorPaper = TokenPair(light: .srgb(hex: 0xF4ECDA), dark: .srgb(hex: 0x2B2620))
  static let pageColorSage = TokenPair(light: .srgb(hex: 0xDCE7DA), dark: .srgb(hex: 0x232B25))
  static let pageColorSky = TokenPair(light: .srgb(hex: 0xDCE6F2), dark: .srgb(hex: 0x222831))
  static let pageColorLilac = TokenPair(light: .srgb(hex: 0xE6DEF0), dark: .srgb(hex: 0x2A2530))
  static let pageColorRose = TokenPair(light: .srgb(hex: 0xF2DEDE), dark: .srgb(hex: 0x2F2526))
  static let pageColorSand = TokenPair(light: .srgb(hex: 0xE9E1D2), dark: .srgb(hex: 0x2A2721))
  static let pageColorNight = TokenPair(light: .srgb(hex: 0x202321), dark: .srgb(hex: 0x202321))
  static let pageText = TokenPair(light: BrandTokens.Palette.graphite, dark: BrandTokens.Palette.porcelain)
  static let pageTextSecondary = TokenPair(light: .srgb(hex: 0x202321, alpha: 0.64),
                                           dark: .srgb(hex: 0xFAF9F5, alpha: 0.68))
  static let pageTextOnNight = TokenPair(light: BrandTokens.Palette.porcelain, dark: BrandTokens.Palette.porcelain)
  static let pageTextOnNightSecondary = TokenPair(light: .srgb(hex: 0xFAF9F5, alpha: 0.68),
                                                  dark: .srgb(hex: 0xFAF9F5, alpha: 0.68))
  /// Keeps the dark swatches visible on the dark panel.
  static let swatchEdge = TokenPair(light: .black(0.18), dark: .white(0.28))
}

extension BoostPageColor {
  var token: TokenPair {
    switch self {
    case .paper: BoostTokens.pageColorPaper
    case .sage: BoostTokens.pageColorSage
    case .sky: BoostTokens.pageColorSky
    case .lilac: BoostTokens.pageColorLilac
    case .rose: BoostTokens.pageColorRose
    case .sand: BoostTokens.pageColorSand
    case .night: BoostTokens.pageColorNight
    }
  }

  var text: TokenPair { self == .night ? BoostTokens.pageTextOnNight : BoostTokens.pageText }
  var secondaryText: TokenPair {
    self == .night ? BoostTokens.pageTextOnNightSecondary : BoostTokens.pageTextSecondary
  }
}
