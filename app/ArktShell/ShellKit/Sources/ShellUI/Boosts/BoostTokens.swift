/// The colors a Boost gives a page (design/boosts/README.md, "Tokens"): each follows the appearance, and so does the
/// text on it, but for Night, which is dark in both.
enum BoostTokens {
  static let pageColorPaper = TokenPair(light: .srgb(hex: 0xF4ECDA), dark: .srgb(hex: 0x38352E))
  static let pageColorSage = TokenPair(light: .srgb(hex: 0xDCE7DA), dark: .srgb(hex: 0x20342A))
  static let pageColorSky = TokenPair(light: .srgb(hex: 0xDCE6F2), dark: .srgb(hex: 0x1F3046))
  static let pageColorLilac = TokenPair(light: .srgb(hex: 0xE6DEF0), dark: .srgb(hex: 0x332A48))
  static let pageColorRose = TokenPair(light: .srgb(hex: 0xF2DEDE), dark: .srgb(hex: 0x43282D))
  static let pageColorSand = TokenPair(light: .srgb(hex: 0xE6D3AE), dark: .srgb(hex: 0x45341A))
  static let pageColorNight = TokenPair(light: .srgb(hex: 0x202321), dark: .srgb(hex: 0x202321))
  static let pageText = TokenPair(light: BrandTokens.Palette.graphite, dark: BrandTokens.Palette.porcelain)
  static let pageTextSecondary = TokenPair(light: .srgb(hex: 0x202321, alpha: 0.68),
                                           dark: .srgb(hex: 0xFAF9F5, alpha: 0.68))
  static let pageTextOnNight = TokenPair(light: BrandTokens.Palette.porcelain, dark: BrandTokens.Palette.porcelain)
  static let pageTextOnNightSecondary = TokenPair(light: .srgb(hex: 0xFAF9F5, alpha: 0.68),
                                                  dark: .srgb(hex: 0xFAF9F5, alpha: 0.68))
  // The dark page colors are too dark to tell apart in a small circle: the swatches show these instead.
  static let swatchPaper = TokenPair(light: pageColorPaper.light, dark: .srgb(hex: 0xB8AC92))
  static let swatchSage = TokenPair(light: pageColorSage.light, dark: .srgb(hex: 0x5F8468))
  static let swatchSky = TokenPair(light: pageColorSky.light, dark: .srgb(hex: 0x567BA3))
  static let swatchLilac = TokenPair(light: pageColorLilac.light, dark: .srgb(hex: 0x8169A6))
  static let swatchRose = TokenPair(light: pageColorRose.light, dark: .srgb(hex: 0xA6686E))
  static let swatchSand = TokenPair(light: pageColorSand.light, dark: .srgb(hex: 0x8A7446))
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

  /// What the panel's swatch shows: the page color, but for the dark ones, which are lighter there.
  var swatch: TokenPair {
    switch self {
    case .paper: BoostTokens.swatchPaper
    case .sage: BoostTokens.swatchSage
    case .sky: BoostTokens.swatchSky
    case .lilac: BoostTokens.swatchLilac
    case .rose: BoostTokens.swatchRose
    case .sand: BoostTokens.swatchSand
    case .night: BoostTokens.pageColorNight
    }
  }

  var text: TokenPair { self == .night ? BoostTokens.pageTextOnNight : BoostTokens.pageText }
  var secondaryText: TokenPair {
    self == .night ? BoostTokens.pageTextOnNightSecondary : BoostTokens.pageTextSecondary
  }
}
