import AppKit
import Testing
@testable import ShellUI

/// The split button's glyphs take the segment's text tone (#734): the main button's text on its graphite or
/// ivory fill (#1196), `primaryText` on the quiet fill. The chooser has no title, so its chevron depends on the tint
/// alone.
@MainActor
struct LittleArktTopBarTintTests {
  private func bar(accent: Bool, appearance: NSAppearance.Name) -> LittleArktTopBar {
    let bar = LittleArktTopBar(frame: NSRect(x: 0, y: 0, width: 420, height: 40))
    bar.appearance = NSAppearance(named: appearance)
    bar.configure(host: "example.com", fullURL: "https://example.com/", secure: true,
                  openLabel: accent ? "Open in Studio" : "Open as Tab", openHelp: "", accent: accent,
                  swatch: accent ? [.srgb(hex: 0x3366CC)] : [])
    bar.updateLayer()
    return bar
  }

  private func sRGB(_ color: NSColor?) -> [CGFloat]? {
    guard let color = color?.usingColorSpace(.sRGB) else { return nil }
    return [color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent]
  }

  @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
  func `the chooser chevron has the text's tone on the main button`(appearance: NSAppearance.Name) {
    let bar = bar(accent: true, appearance: appearance)
    let flavor = ThemeFlavor(appearance: NSAppearance(named: appearance)!)
    let expected = sRGB(ShellTokens.mainButtonText.resolve(flavor).littleArktColor)
    #expect(expected != nil)
    #expect(sRGB(bar.chooserButton.contentTintColor) == expected)
    #expect(sRGB(bar.chooserButton.contentTintColor) == sRGB(bar.openButton.contentTintColor))
  }

  @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
  func `the chooser chevron follows the window on the quiet fill`(appearance: NSAppearance.Name) {
    let bar = bar(accent: false, appearance: appearance)
    let flavor = ThemeFlavor(appearance: NSAppearance(named: appearance)!)
    let expected = sRGB(ShellTokens.primaryText.resolve(flavor).littleArktColor)
    #expect(expected != nil)
    #expect(sRGB(bar.chooserButton.contentTintColor) == expected)
    #expect(sRGB(bar.chooserButton.contentTintColor) == sRGB(bar.openButton.contentTintColor))
  }

  /// The segments do not reach under the divider: without the button's fill there the window shows through it.
  @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
  func `the divider is a line on the button's own fill`(appearance: NSAppearance.Name) {
    let flavor = ThemeFlavor(appearance: NSAppearance(named: appearance)!)
    for (accent, fill, text, alpha) in [
      (true, ShellTokens.mainButton, ShellTokens.mainButtonText, 0.24),
      (false, ShellTokens.controlFill1, ShellTokens.primaryText, 0.10),
    ] {
      let bar = bar(accent: accent, appearance: appearance)
      bar.layoutSubtreeIfNeeded()
      var line = text.resolve(flavor)
      line.alpha = alpha
      #expect(bar.divider.backgroundColor == fill.resolve(flavor).cgColor)
      #expect(bar.dividerLine.backgroundColor == line.cgColor)
      #expect(bar.dividerLine.frame == bar.divider.bounds && bar.divider.bounds.width == 1)
    }
  }

  @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
  func `each segment takes the button's steps`(appearance: NSAppearance.Name) {
    let flavor = ThemeFlavor(appearance: NSAppearance(named: appearance)!)
    let main = bar(accent: true, appearance: appearance), quiet = bar(accent: false, appearance: appearance)
    for button in [main.openButton, main.chooserButton] {
      #expect([button.restFill, button.hoverFill, button.pressedFill] == [
        ShellTokens.mainButton, ShellTokens.mainButtonHovered, ShellTokens.mainButtonPressed,
      ].map { $0.resolve(flavor) })
    }
    for button in [quiet.openButton, quiet.chooserButton] {
      #expect([button.restFill, button.hoverFill, button.pressedFill] == [
        ShellTokens.controlFill1, ShellTokens.controlFill2, ShellTokens.controlFill3].map { $0.resolve(flavor) })
    }
  }
}
