import Testing
@testable import ShellUI

/// Text and the main button of a page without a page on every color its card can have (design/look-2027/README.md,
/// "Contrast rule"): the shipped themes, with an overlay and a texture too, and hard single colors, in light and dark.
/// An overlay on a hard color can be past what `ThemeContrast` can mend, here as in the sidebar.
struct PageNoticeContrastTests {
  static let themes: [(String, SpaceThemeInfo)] = {
    let hard: [(String, UInt32)] = [("white", 0xFFFFFF), ("black", 0x000000), ("middle grey", 0x808080),
                                    ("yellow", 0xFFD60A), ("red", 0xFF3B30), ("blue", 0x0A5CFF)]
    let themes = SpaceThemeCatalog.families.flatMap { [($0.title + " light", $0.light), ($0.title + " dark", $0.dark)] }
    let single = hard.map { ($0.0, SpaceThemeInfo(baseColors: [.srgb(hex: $0.1)], isDark: false)) }
    return single + themes.flatMap { name, theme in
      var covered = theme
      covered.overlayColors = [.black(0.2), .white(0.1)]
      covered.texture = "grain"
      covered.noiseFactor = 1
      return [(name, theme), (name + " with overlay and texture", covered)]
    }
  }()

  /// Colors along the drawn gradient, its overlay included. The texture is a multiply of near-white grains the
  /// contrast rule leaves out, as in the sidebar.
  static func colors(_ theme: SpaceThemeInfo) -> [RGBA] {
    (0...10).map { step in
      let position = Double(step) / 10
      let base = ThemeGradient.sample(theme.baseColors, at: position)
      guard !theme.overlayColors.isEmpty else { return base }
      return BrandTokens.composite(ThemeGradient.sample(theme.overlayColors, at: position), over: base)
    }
  }

  @Test(arguments: [ThemeFlavor.light, .dark], [false, true])
  func textAndMainButtonShowOnEveryTheme(appearance: ThemeFlavor, increased: Bool) {
    let context = ThemeContext(appearance: appearance, increaseContrast: increased)
    for (name, stored) in Self.themes {
      let theme = ThemeContrast.drawn(stored, in: context), tone = theme.flavor
      for color in Self.colors(theme) {
        let text = BrandTokens.composite(ShellTokens.primaryText.resolve(tone), over: color)
        #expect(Contrast.ratio(text, color) >= (increased ? 7 : 4.5) - 0.005, "text on \(name)")
        for fill in [ShellTokens.mainButton, ShellTokens.mainButtonHovered, ShellTokens.mainButtonPressed] {
          #expect(Contrast.ratio(fill.resolve(tone), color) >= 3, "main button on \(name)")
        }
      }
    }
  }
}
