import AppKit
import Testing

@testable import ShellUI

@MainActor
struct BoostSwatchTests {
  private func makeSwatch(_ color: BoostPageColor, _ appearance: NSAppearance.Name = .aqua) -> BoostSwatch {
    let swatch = BoostSwatch(color: color)
    swatch.appearance = NSAppearance(named: appearance)
    swatch.frame = NSRect(x: 0, y: 0, width: BoostMetrics.swatch, height: BoostMetrics.swatch)
    return swatch
  }

  /// The smallest distance in OKLab between any two of `colors`.
  private func smallestDistance(_ colors: [RGBA]) -> Double {
    let labs = colors.map(ThemeGradient.oklab)
    var smallest = Double.infinity
    for (index, a) in labs.enumerated() {
      for b in labs[(index + 1)...] {
        smallest = min(smallest, ((a.l - b.l) * (a.l - b.l) + (a.a - b.a) * (a.a - b.a)
          + (a.b - b.b) * (a.b - b.b)).squareRoot())
      }
    }
    return smallest
  }

  @Test(arguments: [ThemeFlavor.light, .dark])
  func noTwoPageColorsLookTheSame(flavor: ThemeFlavor) {
    #expect(smallestDistance(BoostPageColor.allCases.map { $0.token.resolve(flavor) }) > 0.022)
  }

  @Test func theDarkSwatchesAreEasyToTellApart() {
    #expect(smallestDistance(BoostPageColor.allCases.map(\.swatch.dark)) > 0.06)
  }

  @Test(arguments: [ThemeFlavor.light, .dark])
  func thePageTextIsReadable(flavor: ThemeFlavor) {
    for color in BoostPageColor.allCases {
      let page = color.token.resolve(flavor)
      for text in [color.text, color.secondaryText].map({ $0.resolve(flavor) }) {
        var opaque = text
        opaque.alpha = 1
        #expect(Contrast.ratio(.mix(page, opaque, text.alpha), page) >= Contrast.minimumText, "\(color)")
      }
    }
  }

  @Test func aSwatchShowsThePageColorInLightAndItsOwnInDark() {
    for color in BoostPageColor.allCases {
      let light = makeSwatch(color), dark = makeSwatch(color, .darkAqua)
      light.layout()
      dark.layout()
      #expect(light.disc.fillColor == color.token.light.cgColor)
      #expect(dark.disc.fillColor == color.swatch.dark.cgColor)
    }
  }

  @Test func theChosenRingMovesInsideTheFocusRing() throws {
    let swatch = makeSwatch(.paper)
    swatch.isChosen = true
    swatch.isTabStop = true
    swatch.layout()
    #expect(!swatch.ring.isHidden)
    #expect(try reach(swatch) == 6)

    #expect(swatch.becomeFirstResponder())
    swatch.layout()
    #expect(!swatch.ring.isHidden)
    #expect(try reach(swatch) == 3)
    #expect(-swatch.keyboardFocusRing.frame.minX - KeyboardFocusRingView.lineWidth == 4)

    #expect(swatch.resignFirstResponder())
    swatch.layout()
    #expect(try reach(swatch) == 6)
  }

  /// How far the outer edge of the chosen ring is from the swatch.
  private func reach(_ swatch: BoostSwatch) throws -> CGFloat {
    -(try #require(swatch.ring.path).boundingBoxOfPath.minX) + swatch.ring.lineWidth / 2
  }
}
