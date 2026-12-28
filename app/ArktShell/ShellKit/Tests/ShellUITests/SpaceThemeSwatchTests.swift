import Foundation
import Testing
@testable import ShellUI

/// The circles of the row in the menu of a Space (#1271): which are there, which is selected, what a pick gives.
@MainActor
struct SpaceThemeSwatchTests {
  private static let own = SpaceThemeInfo(baseColors: [.srgb(hex: 0x264A7A), .srgb(hex: 0xD69A6E)], isDark: true)
  private static let base: [SpaceThemeCatalog.Swatch] = [.plain] + (0..<6).map { .family($0) }

  private func info(_ theme: SpaceThemeInfo?, kept: SpaceThemeInfo? = nil) -> SidebarSpaceInfo {
    SidebarSpaceInfo(id: SpaceID(), title: "A", profile: "default", theme: theme ?? StubSidebar.defaultTheme,
                     usesDefaultTheme: theme == nil, keptTheme: kept)
  }

  @Test func withoutAThemeTheFirstCircleIsSelected() {
    #expect(SpaceThemeCatalog.swatches(for: info(nil)) == Self.base)
    #expect(SpaceThemeCatalog.selectedSwatch(for: info(nil)) == .plain)
  }

  @Test(arguments: 0..<6, [ThemeFlavor.light, .dark])
  func aFamilyIsSelectedInEitherVersion(index: Int, flavor: ThemeFlavor) {
    let space = info(SpaceThemeCatalog.families[index].theme(flavor))
    #expect(SpaceThemeCatalog.selectedSwatch(for: space) == .family(index))
    #expect(SpaceThemeCatalog.swatches(for: space) == Self.base)
    #expect(!SpaceThemeCatalog.isCustom(space))
  }

  @Test func aThemeOfOnesOwnIsTheLastCircle() {
    let space = info(Self.own)
    #expect(SpaceThemeCatalog.swatches(for: space) == Self.base + [.custom])
    #expect(SpaceThemeCatalog.selectedSwatch(for: space) == .custom)
    #expect(SpaceThemeCatalog.customTheme(for: space) == Self.own)
  }

  @Test func aKeptThemeStaysAsACircleThatIsNotSelected() {
    let space = info(SpaceThemeCatalog.paper, kept: Self.own)
    #expect(SpaceThemeCatalog.swatches(for: space) == Self.base + [.custom])
    #expect(SpaceThemeCatalog.selectedSwatch(for: space) == .family(2))
    #expect(SpaceThemeCatalog.theme(of: .custom, for: space, flavor: .light) == Self.own)
  }

  /// The theme in use wins over an older kept one: there is one circle, never two.
  @Test func theThemeInUseIsTheCircleWhenBothExist() {
    var newer = Self.own
    newer.opacity = 0.5
    let space = info(newer, kept: Self.own)
    #expect(SpaceThemeCatalog.swatches(for: space).filter { $0 == .custom }.count == 1)
    #expect(SpaceThemeCatalog.customTheme(for: space) == newer)
  }

  @Test func aPickTakesTheVersionForTheLook() {
    let space = info(nil)
    #expect(SpaceThemeCatalog.theme(of: .plain, for: space, flavor: .dark) == nil)
    #expect(SpaceThemeCatalog.theme(of: .family(1), for: space, flavor: .light) == SpaceThemeCatalog.families[1].light)
    #expect(SpaceThemeCatalog.theme(of: .family(1), for: space, flavor: .dark) == SpaceThemeCatalog.families[1].dark)
  }
}
