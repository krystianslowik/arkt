import Testing
@testable import ShellUI

/// Text and buttons of a page without a page on every color its card can have (design/look-2027/README.md,
/// "Contrast rule"): the shipped themes, with an overlay and every texture too, hard single colors with every texture,
/// and the private backdrop, in light and dark.
/// An overlay on a hard color can be past what `ThemeContrast` can mend, here as in the sidebar.
@MainActor
struct PageNoticeContrastTests {
  static let themes: [(String, SpaceThemeInfo)] = {
    let hard: [(String, UInt32)] = [("white", 0xFFFFFF), ("black", 0x000000), ("middle grey", 0x808080),
                                    ("yellow", 0xFFD60A), ("red", 0xFF3B30), ("blue", 0x0A5CFF)]
    let themes = SpaceThemeCatalog.families.flatMap { [($0.title + " light", $0.light), ($0.title + " dark", $0.dark)] }
    let single = hard.map { ($0.0, SpaceThemeInfo(baseColors: [.srgb(hex: $0.1)], isDark: false)) }
    let covered = themes.map { name, theme in
      var covered = theme
      covered.overlayColors = [.black(0.2), .white(0.1)]
      return (name + " with overlay", covered)
    }
    let plain = single + themes + covered
    return plain + plain.flatMap { name, theme in
      ThemeTexture.allCases.map { texture in
        var textured = theme
        textured.texture = texture.rawValue
        textured.noiseFactor = 1
        return (name + " with " + texture.rawValue, textured)
      }
    }
  }()

  /// Colors along the drawn gradient, with its overlay and the texture's mean over it.
  static func colors(_ theme: SpaceThemeInfo) -> [RGBA] {
    let factor = theme.meanTextureFactor
    return (0...10).map { step in
      let position = Double(step) / 10
      var color = ThemeGradient.sample(theme.baseColors, at: position)
      if !theme.overlayColors.isEmpty {
        color = BrandTokens.composite(ThemeGradient.sample(theme.overlayColors, at: position), over: color)
      }
      return RGBA(red: color.red * factor, green: color.green * factor, blue: color.blue * factor, alpha: 1,
                  space: color.space)
    }
  }

  @Test(arguments: [ThemeFlavor.light, .dark], [false, true])
  func textAndButtonsShowOnEveryTheme(appearance: ThemeFlavor, increased: Bool) {
    let context = ThemeContext(appearance: appearance, increaseContrast: increased), least = increased ? 7 : 4.5
    let backdrop = ("private backdrop", PrivateBackdrop.theme(for: appearance))
    for (name, stored) in Self.themes + [backdrop] {
      let theme = PageNoticeView.readable(ThemeContrast.drawn(stored, in: context), increaseContrast: increased)
      let tone = theme.flavor
      for color in Self.colors(theme) {
        let text = BrandTokens.composite(ShellTokens.primaryText.resolve(tone), over: color)
        #expect(Contrast.ratio(text, color) >= least - 0.005, "text on \(name)")
        for fill in [ShellTokens.mainButton, ShellTokens.mainButtonHovered, ShellTokens.mainButtonPressed] {
          #expect(Contrast.ratio(fill.resolve(tone), color) >= 3, "main button on \(name)")
        }
      }
    }
  }

  /// The second button's plate is opaque, so its label has the same contrast on every color.
  @Test(arguments: [ThemeFlavor.light, .dark])
  func theSecondButtonsLabelShowsOnItsPlate(tone: ThemeFlavor) {
    let plate = ShellTokens.controlPlate.resolve(tone)
    #expect(plate.alpha == 1)
    for step in [RGBA.white(0), ShellTokens.controlFill1.resolve(tone), ShellTokens.controlFill2.resolve(tone)] {
      let fill = BrandTokens.composite(step, over: plate)
      let label = BrandTokens.composite(ShellTokens.primaryText.resolve(tone), over: fill)
      #expect(Contrast.ratio(label, fill) >= 4.5)
    }
  }

  /// Only a texture that costs the text its contrast is weakened, and no more than needed.
  @Test func theTextureIsAsStrongAsTheTextAllows() {
    let shipped = SpaceThemeCatalog.defaultFamily.light
    #expect(PageNoticeView.readable(shipped, increaseContrast: false) == shipped, "no texture, no change")
    func textured(_ hex: UInt32, isDark: Bool) -> SpaceThemeInfo {
      SpaceThemeInfo(baseColors: [.srgb(hex: hex)], texture: "tweed", noiseFactor: 1, isDark: isDark)
    }
    let white = textured(0xFFFFFF, isDark: false), night = textured(0x202020, isDark: true)
    #expect(PageNoticeView.readable(white, increaseContrast: false) == white, "enough contrast to spare")
    #expect(PageNoticeView.readable(night, increaseContrast: false) == night, "it helps light text")
    let middle = ThemeContrast.drawn(textured(0x909090, isDark: false), in: ThemeContext(appearance: .light))
    #expect(middle.flavor == .light && PageNoticeView.textContrast(on: middle) < 4.5, "fixture: too much texture")
    let shown = PageNoticeView.readable(middle, increaseContrast: false)
    #expect(shown.noiseFactor < 1 && shown.baseColors == middle.baseColors && shown.texture == "tweed")
    #expect(PageNoticeView.textContrast(on: shown) >= 4.5)
    var stronger = shown
    stronger.noiseFactor += 0.01
    #expect(PageNoticeView.textContrast(on: stronger) < 4.5, "the strongest step that holds")
  }
}
