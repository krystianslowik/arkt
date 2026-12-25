import AppKit
import Testing
@testable import ShellUI

/// The first run's buttons, option and light or dark choice as design/look-2027 draws them (#1198).
@MainActor
struct FirstRunControlsTests {
  private static func appearance(_ flavor: ThemeFlavor, contrast: Bool = false) -> OnboardingAppearance {
    OnboardingAppearance(flavor: flavor, reduceMotion: true, increaseContrast: contrast)
  }

  @Test func aButtonHasTheSizeOfTheTable() {
    let size = ControlStyle.Size.firstRun
    #expect([size.height, size.corner, size.padding, size.fontSize] == [40, 14, 18, 15])
    #expect([size.icon, size.iconToText, size.minWidth] == [18, 8, 96])
    let short = PillButton(style: .neutral, title: "Skip", appearance: Self.appearance(.light))
    #expect(short.intrinsicContentSize == NSSize(width: 96, height: 40))
  }

  @Test(arguments: [ThemeFlavor.light, .dark])
  func buttonsTakeTheSharedColorsInTheFirstRunsOwnFlavor(flavor: ThemeFlavor) {
    let main = PillButton(style: .primary, title: "Continue", appearance: Self.appearance(flavor))
    let other = PillButton(style: .neutral, title: "Skip", appearance: Self.appearance(flavor))
    #expect(main.displayedFill == ShellTokens.mainButton.resolve(flavor))
    #expect(other.displayedFill == ShellTokens.controlFill1.resolve(flavor))
    #expect(main.displayedFill != BrandTokens.accent.resolve(flavor), "no mustard button")
  }

  @Test func aFooterButtonThatIsOffIsHidden() {
    let back = PillButton(style: .quiet, title: "Back", appearance: Self.appearance(.light))
    #expect(back.intrinsicContentSize.height == 34)
    back.isEnabled = false
    #expect(back.layer?.opacity == 0)
    back.isEnabled = true
    #expect(back.layer?.opacity == 1)
  }

  /// The entrance ends at the opacity of the button's own state, not at 1.
  @Test(arguments: [false, true])
  func aRevealedButtonThatIsOffStaysDimmed(reduceMotion: Bool) throws {
    let content = OnboardingStepView.Content(
      step: .importData, title: "Bring your browser", titleRole: .importTitle,
      secondary: .init(title: "Start fresh", identifier: "test.fresh", isEnabled: true),
      primary: .init(title: "Importing...", identifier: "test.import", isEnabled: false))
    let step = OnboardingStepView(content: content, appearance: Self.appearance(.light), compact: false)
    step.frame = NSRect(x: 0, y: 0, width: 1120, height: 720)
    step.reveal(reduceMotion: reduceMotion, firstReveal: false)
    #expect(step.primaryButton?.layer?.opacity == ControlStyle.offOpacity)
    #expect(step.secondaryButton?.layer?.opacity == 1)
    let left = try #require(step.secondaryButton).frame, right = try #require(step.primaryButton).frame
    #expect(right.minX - left.maxX == ControlStyle.gap)
    #expect(abs((left.minX + right.maxX) / 2 - 560) <= 0.5, "centered")
  }

  @Test func theLightOrDarkChoiceIsASoftTrackWithAPlateOneGapSmaller() throws {
    let view = AppearanceSegmentView(appearance: Self.appearance(.light))
    view.frame = NSRect(origin: .zero, size: view.intrinsicContentSize)
    view.layout()
    #expect(view.frame.size == NSSize(width: 136, height: 36))
    #expect(view.thumbFrame == CGRect(x: 4, y: 4, width: 64, height: 28))
    #expect(view.layer?.cornerRadius == 12)
    let plate = try #require(view.layer?.sublayers?.first { $0 is ShadowPathLayer })
    #expect(plate.cornerRadius == 8 && plate.cornerCurve == .continuous)
    #expect(plate.borderWidth == 0)
  }

  @Test(arguments: [ThemeFlavor.light, .dark])
  func theChosenSegmentIsAPlateInTheSurfacesToneWithReadableText(flavor: ThemeFlavor) {
    let plate = AppearanceSegmentView.plate(Self.appearance(flavor))
    #expect(plate.alpha == 1)
    #expect(plate != ShellTokens.mainButton.resolve(flavor))
    #expect(Contrast.ratio(BrandTokens.brandTextPrimary.resolve(flavor), plate) >= 4.5)
  }

  /// The step's text and buttons stand on the Space's own gradient, for every family and appearance.
  @Test(arguments: [ThemeFlavor.light, .dark], [ThemeFlavor.light, .dark])
  func textShowsOnEverySpaceColor(system: ThemeFlavor, chosen: ThemeFlavor) {
    for family in SpaceThemeCatalog.families {
      let theme = ThemeContrast.drawn(family.theme(chosen), in: ThemeContext(appearance: system)), tone = theme.flavor
      #expect(tone == chosen, "\(family.title) keeps its own tone")
      // The chosen segment's plate is opaque, one color made from the middle of the gradient, as the step sets it.
      var appearance = Self.appearance(tone)
      appearance.spaceColor = ThemeGradient.sample(theme.baseColors, at: 0.5)
      let plate = AppearanceSegmentView.plate(appearance)
      let onPlate = Contrast.ratio(BrandTokens.brandTextPrimary.resolve(tone), plate)
      #expect(plate.alpha == 1 && onPlate >= 4.5, "\(family.title) chosen segment \(onPlate)")
      for step in 0...10 {
        let color = ThemeGradient.sample(theme.baseColors, at: Double(step) / 10)
        let fill = BrandTokens.composite(ShellTokens.controlFill1.resolve(tone), over: color)
        let label = BrandTokens.composite(ShellTokens.primaryText.resolve(tone), over: fill)
        #expect(Contrast.ratio(BrandTokens.brandTextPrimary.resolve(tone), color) >= 4.5, "\(family.title) text")
        #expect(Contrast.ratio(label, fill) >= 4.5, "\(family.title) Skip")
        #expect(Contrast.ratio(BrandTokens.brandTextPrimary.resolve(tone), fill) >= 4.5, "\(family.title) other")
      }
    }
  }

  @Test func onASpaceColorAllTextIsPrimaryAndHasNoHalo() {
    var appearance = Self.appearance(.dark)
    let skip = PillButton(style: .quiet, title: "Skip setup", appearance: appearance)
    #expect(skip.displayedTitleColor == ShellTokens.secondaryText.dark)
    appearance.spaceColor = .srgb(hex: 0x3D3420)
    #expect(appearance.textSecondary == appearance.textPrimary)
    #expect(appearance.halo.isEmpty)
    skip.appearanceModel = appearance
    #expect(skip.displayedTitleColor == ShellTokens.primaryText.dark)
    #expect(skip.drawnTitleColor == ShellTokens.primaryText.dark.nsColor())
  }

  @Test(arguments: [ThemeFlavor.light, .dark])
  func swatchesShowOneLightColorEachInBothAppearances(flavor: ThemeFlavor) {
    let row = SwatchRowView(appearance: Self.appearance(flavor))
    let imported = SpaceThemeInfo(baseColors: [.srgb(hex: 0x102030), .srgb(hex: 0x405060)], isDark: true)
    row.configure(OnboardingTheme.imported(theme: imported, name: "Home", appearance: flavor))
    #expect(row.swatchViews.first?.drawnColors == imported.baseColors.map(\.cgColor), "its own gradient")
    for (view, family) in zip(row.swatchViews.dropFirst(), SpaceThemeCatalog.families) {
      #expect(Set(view.drawnColors) == Set(family.light.baseColors.suffix(1).map(\.cgColor)), "\(family.title)")
    }
  }

  @Test func theLineIsAsWideAsTheName() {
    let field = SpaceNameField(appearance: Self.appearance(.light))
    field.frame = NSRect(x: 0, y: 0, width: 640, height: 80)
    field.configure(name: "", placeholder: "Space 1")
    field.layout()
    let short = field.underlineFrame
    #expect(short.height == 2 && abs(short.midX - 320) <= 0.5)
    field.configure(name: "Reading list", placeholder: "Space 1")
    #expect(field.underlineFrame.width > short.width + 40)
    field.configure(name: String(repeating: "W", count: 40), placeholder: "Space 1")
    #expect(field.underlineFrame.width == 640)
  }

  @Test func increaseContrastDrawsAnEdge() {
    for contrast in [false, true] {
      let segments = AppearanceSegmentView(appearance: Self.appearance(.light, contrast: contrast))
      #expect(segments.layer?.borderWidth == (contrast ? 1 : 0))
    }
  }

  @Test func theOptionIsASoftRow() {
    let option = OptionPillView(title: "Open the Chrome Web Store when setup ends", appearance: Self.appearance(.light))
    option.frame = NSRect(origin: .zero, size: option.intrinsicContentSize)
    option.layout()
    let corners = (option.layer?.sublayers ?? []).map(\.cornerRadius)
    #expect(option.frame.height == 46)
    #expect(corners.contains(12) && !corners.contains(23))
  }
}
