import AppKit

public enum ThemeFlavor: Sendable {
  case light, dark

  /// `.darkAqua` (and its high-contrast/vibrant variants) map to `.dark`, everything else to `.light`.
  @MainActor
  public init(appearance: NSAppearance) {
    self = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
  }
}

public struct TokenPair: Sendable, Equatable {
  public let light: RGBA
  public let dark: RGBA
  public init(light: RGBA, dark: RGBA) { self.light = light; self.dark = dark }
  public func resolve(_ flavor: ThemeFlavor) -> RGBA { flavor == .light ? light : dark }
}

/// Arc's approach: chrome is black/white at low alpha over the Space theme.
/// Levels follow Arc's token levels; Arkt owns the values and may diverge.
public enum ShellTokens {
  public static let cardBorder = TokenPair(light: .black(0.10), dark: .white(0.20))       // FloatingScrimBorder
  public static let cardShadow = TokenPair(light: .black(0.20), dark: .black(0))           // Shadow
  /// The hover-revealed sidebar floating over the page (BH-004). Unlike the card it needs a shadow in dark too: its
  /// edge sits on page content, not on the theme. TODO(measure): RT-10.
  public static let sidebarOverlayShadow = TokenPair(light: .black(0.22), dark: .black(0.45))
  /// The floating sidebar's lift, 2 pt down: `sidebarOverlayShadow` at the reveal's blur, which the conceal clears too.
  public static let sidebarOverlayLiftShadow = ShadowToken(color: sidebarOverlayShadow,
                                                           radius: SidebarRevealMotion.shadowRadius, offsetY: 2)
  /// Icon-only (idle page dots, bottom-bar symbols, the hover close X): WCAG non-text 3:1 over every shipped
  /// Space theme and row fill. Raised from Arc's 0.30 / 0.45 (#72), and light from 0.48 to 0.49 for the Blossom
  /// family's sRGB pink stop (#310); worst cases are the close X on a hovered row over that stop (light) and on
  /// `tabCurrent` over the Dev theme's light stop (dark).
  public static let sidebarForeground = TokenPair(light: .black(0.49), dark: .white(0.57))
  public static let sidebarItemBackground = TokenPair(light: .p3(hex: 0x0E0F10, alpha: 0.05), dark: .p3(hex: 0xFAFBFF, alpha: 0.10))
  public static let sidebarItemHovered = TokenPair(light: .p3(hex: 0x0E0F10, alpha: 0.10), dark: .p3(hex: 0xFAFBFF, alpha: 0.15))
  /// Fill of the letter tile for rows and favorites without a favicon; `primaryText` is drawn on it. Light keeps
  /// `sidebarItemHovered`; dark darkens instead of lightening (#153): the lighter chip held the letter below 4.5:1
  /// on `tabCurrent` over the Dev theme's light stop even at white 1.0.
  public static let letterTileFill = TokenPair(light: .p3(hex: 0x0E0F10, alpha: 0.10), dark: .p3(hex: 0x0E0F10, alpha: 0.15))
  /// Text (row titles, row symbols, the active page dot): WCAG AA 4.5:1 over every shipped Space theme and row
  /// fill. Dark raised from Arc's 0.80 (#146); the worst case is `tabCurrent` over the Dev theme's light stop.
  public static let primaryText = TokenPair(light: .p3(hex: 0x0E0F10, alpha: 0.90), dark: .white(0.84))
  /// Text (Space title, URL bar label, toolbar buttons): WCAG AA 4.5:1 over every shipped Space theme, the URL bar
  /// fills and the toolbar strip. Raised from Arc's 0.50 / 0.50 (#72), and light from 0.64 to 0.65 for the Blossom
  /// family's sRGB pink stop (#310), then to 0.66 for the Personal sample's pink stop darkened by its grain (the
  /// texture multiplies, #120); the worst case is the hovered URL bar (`sidebarItemHovered`) over that stop (light)
  /// and the Dev theme's light stop (dark).
  public static let secondaryText = TokenPair(light: .black(0.66), dark: .white(0.76))
  // Tab cell states (C3 tests these levels).
  public static let tabCurrent = TokenPair(light: .white(0.85), dark: .p3(hex: 0xFAFBFF, alpha: 0.20))
  public static let tabContentVisible = TokenPair(light: .white(0.70), dark: .p3(hex: 0xFAFBFF, alpha: 0.15))
  /// Rows of a multi-selection, except the current one. The same values as `tabContentVisible`, picked for #625.
  public static let tabMultiSelected = TokenPair(light: .white(0.70), dark: .p3(hex: 0xFAFBFF, alpha: 0.15))
  public static let tabPrevious = TokenPair(light: .white(0.32), dark: .p3(hex: 0xFAFBFF, alpha: 0.08))
  public static let tabPreviousHovered = TokenPair(light: .white(0.50), dark: .p3(hex: 0xFAFBFF, alpha: 0.12))
  public static let tabPressed = TokenPair(light: .p3(hex: 0x0E0F10, alpha: 0.065), dark: .p3(hex: 0xFAFBFF, alpha: 0.065))
  public static let tabCurrentShadow = TokenPair(light: .black(0.20), dark: .black(0))
  /// The lift under the current tab row, the current Favorite tile and the selected Archive row. Arc's geometry is
  /// not known (#77); this is the one place to change it.
  public static let rowLiftShadow = ShadowToken(color: tabCurrentShadow, radius: 2, offsetY: 1)
  /// The content card's lift, which Little Arkt's flight carries too. Arc's geometry is not known (#77).
  public static let cardLiftShadow = ShadowToken(color: cardShadow, radius: 3, offsetY: 1)
  // Command bar, hybrid design (#371, design/command-bar/README.md): a glass bar in both appearances. Text pairs are
  // measured against the opaque surface (`commandBarSurfaceOpaque`, the lightest and darkest fill the glass takes),
  // not the blurred backdrop (`ShellTokensContrastTests`).
  /// The glass fill laid over the blur. Translucent; Reduce Transparency draws `commandBarSurfaceOpaque` instead.
  public static let commandBarSurface = TokenPair(light: .srgb(hex: 0xFDFCF9, alpha: 0.86),
                                                  dark: .srgb(hex: 0x292C2A, alpha: 0.84))
  public static let commandBarSurfaceOpaque = TokenPair(light: BrandTokens.Palette.porcelain,
                                                        dark: .srgb(hex: 0x262927))
  /// Query text, titles, the selected pill's count: the design's `--strong`.
  public static let commandBarText = TokenPair(light: BrandTokens.Palette.graphite, dark: BrandTokens.Palette.porcelain)
  /// Row titles at rest, the magnifier, key cap labels: `--ink-2`.
  public static let commandBarSecondaryText = TokenPair(light: .srgb(hex: 0x202321, alpha: 0.72),
                                                        dark: .srgb(hex: 0xFAF9F5, alpha: 0.72))
  /// Host and path, trailing captions, group headers, the hint strip: `--ink-3`, raised from the prototype's .44 / .36
  /// to 4.5:1 on the opaque surface and on every fill a row puts under it.
  public static let commandBarTertiaryText = TokenPair(light: .srgb(hex: 0x202321, alpha: 0.68),
                                                       dark: .srgb(hex: 0xFAF9F5, alpha: 0.62))
  /// Hairlines between field, list and hint strip: `--hair`. Decorative.
  public static let commandBarDivider = TokenPair(light: .srgb(hex: 0x202321, alpha: 0.09),
                                                  dark: .srgb(hex: 0xFFFFFF, alpha: 0.07))
  /// The 1 pt inner edge of the glass. Decorative.
  public static let commandBarInnerEdge = TokenPair(light: .srgb(hex: 0xFFFFFF, alpha: 0.70),
                                                    dark: .srgb(hex: 0xFFFFFF, alpha: 0.09))
  /// The 0.5 pt outer edge. Decorative.
  public static let commandBarBorder = TokenPair(light: .srgb(hex: 0x202321, alpha: 0.18),
                                                 dark: .srgb(hex: 0x000000, alpha: 0.60))
  /// The selected (and hovered) row's fill: `--sel`.
  public static let commandBarSelectedRow = TokenPair(light: .srgb(hex: 0x202321, alpha: 0.07),
                                                      dark: .srgb(hex: 0xFFFFFF, alpha: 0.10))
  /// The scrim over the window behind the bar: black 28 % in dark; graphite 10 % in light, where the light screenshot
  /// shows the page barely dimmed.
  public static let commandBarScrim = TokenPair(light: .srgb(hex: 0x202321, alpha: 0.10),
                                                dark: .srgb(hex: 0x0A0B0A, alpha: 0.28))
  // Quick lookup bar (Little Arkt): the command bar's look before the hybrid design; always a dark surface.
  public static let lookupSurface = RGBA.p3(hex: 0x1C1C20, alpha: 0.98)
  public static let lookupText = RGBA.white(0.80)
  public static let lookupSecondaryText = RGBA.white(0.33)
  public static let lookupDivider = RGBA.white(0.10)
  public static let lookupSelectedRow = RGBA.white(0.10)
  public static let lookupBorder = RGBA.white(0.10)
  // Toasts (E3a): dark text on a light fill over light themes, light text on a dark fill over dark ones.
  public static let toastSurface = TokenPair(light: .white(0.96), dark: .p3(hex: 0x1C1C20, alpha: 0.96))  // TODO(measure)
  public static let toastText = TokenPair(light: .p3(hex: 0x0E0F10, alpha: 0.90), dark: .white(0.85))
  // Toolbar over the page (KB-018, BH-032): an opaque strip in the card, a hairline below it.
  /// Arc 1.168 draws the strip on the content card's own surface (sRGB #878787 in the one dark theme measured, window
  /// not key). Not applied: `secondaryText` reaches only about 2.8:1 there and Arc's own placeholder 2.75:1, below
  /// 4.5:1, so Arkt keeps these opaque surfaces (accessibility first, see `ShellTokensContrastTests`). Light, a key
  /// window and other themes were not measured.
  public static let toolbarSurface = TokenPair(light: .white(1), dark: .p3(hex: 0x1C1C20, alpha: 1))
  /// The Toolbar's 1 pt hairline. Dark: Arc 1.168, about white 5 % over the strip, measured in a non-key dark 2x
  /// window (a key window may draw it brighter). Light: not measured, the card border's level.
  public static let toolbarHairline = TokenPair(light: .black(0.10), dark: .white(0.05))
  /// The sidebar hairline between pinned and Today. Dark: Arc 1.168, about white 7.5 % over the sidebar, measured in a
  /// non-key dark 2x window. Light: not measured, the hovered item level as before. Decorative, no contrast minimum.
  public static let sidebarDivider = TokenPair(light: .p3(hex: 0x0E0F10, alpha: 0.10), dark: .white(0.075))
  /// Floating overlays (the tab switcher; the alerts design's `overlayShadow`): 18 / 48 and 3 / 10 drops (CSS blur,
  /// so radius 24 and 5), plus `overlayEdge`.
  public static let overlayShadow = ShadowToken(color: TokenPair(light: .black(0.22), dark: .black(0.55)), radius: 24,
                                                offsetY: 18,
                                                contactColor: TokenPair(light: .black(0.10), dark: .black(0.30)),
                                                contactRadius: 5, contactOffsetY: 3)
  /// The 0.5 pt edge of a floating overlay.
  public static let overlayEdge = TokenPair(light: .black(0.12), dark: .white(0.20))
  /// Small floating pills (the sidebar overflow pill; the alerts design's `toastShadow`): 8 / 24 and 1 / 3 drops,
  /// plus `toastEdge`.
  public static let toastShadow = ShadowToken(color: TokenPair(light: .black(0.16), dark: .black(0.45)), radius: 12,
                                              offsetY: 8,
                                              contactColor: TokenPair(light: .black(0.08), dark: .black(0.30)),
                                              contactRadius: 1.5, contactOffsetY: 1)
  /// The 0.5 pt edge of a toast-style pill.
  public static let toastEdge = TokenPair(light: .black(0.10), dark: .white(0.14))
  /// The Space theme creator's popover (#410): porcelain (`BrandTokens.surfaceBrand`'s light) in light, a step above
  /// graphite in dark, so it lifts off the window. Opaque; `primaryText` and `secondaryText` read on it
  /// (`ShellTokensContrastTests`).
  public static let themePopoverSurface = TokenPair(light: .srgb(hex: 0xFAF9F5), dark: .srgb(hex: 0x262927))
  // Drag hint and focus ring (#641, #642, design/drag-hint-focus-ring/README.md): the ink tone, graphite where the
  // text is dark and porcelain where it is light. Over a Space they resolve with the Space's text tone (the sidebar's
  // appearance follows it); over the page card (the Split View drop zone) and on Settings, with the window's.
  /// A drop target's fill: the sidebar row highlight, the Favorites band and the Split View zone.
  public static let dragHint = TokenPair(light: .srgb(hex: 0x202321, alpha: 0.12),
                                         dark: .srgb(hex: 0xFAF9F5, alpha: 0.12))
  /// A drop target's 1 pt edge, inside its corner radius, and the sidebar's insert line.
  public static let dragHintEdge = TokenPair(light: .srgb(hex: 0x202321, alpha: 0.45),
                                             dark: .srgb(hex: 0xFAF9F5, alpha: 0.45))
  /// The keyboard focus ring of the chrome and Settings: `BrandTokens.focusRing` at 85 %, `focusRingWidth` wide. 3:1
  /// over every shipped Space and row fill and over `surfaceBrand` (`HintAndFocusTokensTests`).
  public static let focusRing = TokenPair(light: .srgb(hex: 0x202321, alpha: 0.85),
                                          dark: .srgb(hex: 0xFAF9F5, alpha: 0.85))
  public static let focusRingWidth: CGFloat = 3
  // Controls (#1196, design/look-2027/README.md): graphite over a light surface, near white over a dark one.
  /// A row under the pointer in a panel, a field.
  public static let controlFill0 = TokenPair(light: .p3(hex: 0x0E0F10, alpha: 0.05),
                                             dark: .p3(hex: 0xFAFBFF, alpha: 0.07))
  /// A text button at rest; an icon button under the pointer, on or open; key caps and chips.
  public static let controlFill1 = TokenPair(light: .p3(hex: 0x0E0F10, alpha: 0.10),
                                             dark: .p3(hex: 0xFAFBFF, alpha: 0.13))
  /// A text button under the pointer, a pressed icon button.
  public static let controlFill2 = TokenPair(light: .p3(hex: 0x0E0F10, alpha: 0.15),
                                             dark: .p3(hex: 0xFAFBFF, alpha: 0.18))
  /// A pressed text button.
  public static let controlFill3 = TokenPair(light: .p3(hex: 0x0E0F10, alpha: 0.20),
                                             dark: .p3(hex: 0xFAFBFF, alpha: 0.23))
  /// An icon button's glyph at rest. Over a Space the sidebar keeps `sidebarForeground`.
  public static let controlIcon = TokenPair(light: .black(0.60), dark: .white(0.66))
  /// The main button: graphite where the surface's text is dark, ivory where it is light. It follows the surface's text
  /// tone, not the system setting.
  public static let mainButton = TokenPair(light: BrandTokens.Palette.graphite, dark: BrandTokens.Palette.porcelain)
  public static let mainButtonHovered = TokenPair(light: .srgb(hex: 0x303431), dark: .srgb(hex: 0xFFFFFF))
  public static let mainButtonPressed = TokenPair(light: .srgb(hex: 0x000000), dark: .srgb(hex: 0xDEDDD8))
  public static let mainButtonText = TokenPair(light: BrandTokens.Palette.porcelain, dark: BrandTokens.Palette.graphite)
  /// The small opaque plate of a button that lies on a Space color.
  public static let controlPlate = TokenPair(light: BrandTokens.Palette.porcelain, dark: .srgb(hex: 0x262927))
  // Increase Contrast (#640, design/increase-contrast/README.md): fills stay as they are; each filled state of the
  // main window's chrome gets a 1 pt edge, drawn as a layer border so nothing changes size.
  /// The 1 pt edge under Increase Contrast. The one value for the whole shell: Settings, the Archive, the dialogs and
  /// the toasts forward to it.
  public static let increasedContrastEdge = TokenPair(light: .black(0.20), dark: .white(0.20))
  public static let increasedContrastEdgeWidth: CGFloat = 1
  /// The focused Split View pane's ring under Increase Contrast, outside the card: the ink tone, stronger in dark,
  /// where a 1 pt edge at 20 % is too weak to tell which pane has focus.
  public static let splitPaneFocusRing = TokenPair(light: .srgb(hex: 0x202321, alpha: 0.50),
                                                   dark: .srgb(hex: 0xFAF9F5, alpha: 0.60))
  public static let splitPaneFocusRingWidth: CGFloat = 2
  // Page loading (#649, design/page-loading/README.md).
  /// The loading line on a card's top edge: the ink tone, the same over every Space theme.
  public static let loadingEdge = TokenPair(light: .srgb(hex: 0x202321, alpha: 0.62),
                                            dark: .srgb(hex: 0xFAF9F5, alpha: 0.72))
  /// The same line under Increase Contrast.
  public static let loadingEdgeIncreasedContrast = TokenPair(light: .srgb(hex: 0x202321, alpha: 0.85),
                                                             dark: .srgb(hex: 0xFAF9F5, alpha: 0.85))
  // Space theme background (C6).
  /// Texture overlay alpha at noiseFactor 1: the texture multiplies the gradient by `mix(1, texel, alpha)` with alpha
  /// the noiseFactor itself (parity estimate, PARITY(NEEDS-RUNTIME-CHECK)); each texture's strength is in its texels
  /// (`ThemeTexture`), not in this scale (#120).
  public static let themeTextureMaxOpacity = 1.0
}
