import AppKit

/// Colors of the Archive that ShellTokens and BrandTokens do not have (design/archive-search, section 9).
/// Everything else on it reuses ShellTokens, SidebarMetrics and BrandTokens.
public enum ArchiveTokens {
  /// The search match highlight: mustard at 35 % behind the matched title text. A fill, never text.
  public static let matchHighlight = TokenPair(light: BrandTokens.Palette.mustard.atAlpha(0.35),
                                               dark: BrandTokens.Palette.mustard.atAlpha(0.35))
  /// The recessed field of the dialogs' and Settings' lists.
  public static let listField = TokenPair(light: .p3(hex: 0x0E0F10, alpha: 0.035), dark: .black(0.14))
  /// A Space chip's fill: the Space's color at this alpha over the window surface.
  public static let chipTintAlpha = 0.16
  /// Destructive titles (Clear Archive, the confirmation's Clear Archive button). The alerts design's
  /// `AlertTokens.destructiveText`: 6.20:1 on porcelain, 8.71:1 on graphite.
  public static let destructiveText = TokenPair(light: .srgb(hex: 0xB3261E), dark: .srgb(hex: 0xFFAAA2))
  /// The 1 pt edge of the search field, chips and list field under Increase Contrast: the shell's.
  public static let increasedContrastEdge = ShellTokens.increasedContrastEdge

  /// A Space chip's opaque fill over `surface`.
  public static func chipFill(_ color: RGBA, over surface: RGBA) -> RGBA {
    BrandTokens.composite(color.atAlpha(chipTintAlpha), over: surface)
  }
}

/// Geometry of the Archive in the Library window, in points (design/look-2027/README.md, group 8). The views are
/// flipped: y grows downwards.
enum ArchiveMetrics {
  static let fieldHeight = ControlStyle.large.height
  static let filterButtonSize = ControlStyle.large.height
  static let fieldToFilterButton: CGFloat = 8
  static let footerHeight: CGFloat = 44

  /// The list's margins in the section, and the row's own padding: chips and headings start where a row's tile does.
  static let listLeading: CGFloat = 10
  static let listTrailing: CGFloat = 12
  static let rowPadding: CGFloat = 10
  /// Above the chips or the banner, and below them.
  static let stripAbove: CGFloat = 4
  static let stripBelow: CGFloat = 8

  static let chipHeight = ControlStyle.small.height
  static let chipRadius = ShellRadius.small
  static let chipRemoveSize: CGFloat = 16
  static let chipSpacing: CGFloat = 8
  static let bannerRadius = ControlStyle.groupCorner
  /// The banner's glyph tile.
  static let bannerTileRadius = ControlStyle.corner(height: 32)

  /// The fill of a row; 1 pt separates two.
  static let rowHeight: CGFloat = 44
  static let rowPitch: CGFloat = 45
  static let rowRadius = ControlStyle.groupCorner
  static let dayHeight: CGFloat = 35
  static let firstDayHeight: CGFloat = 25
  static let dayToRow: CGFloat = 5
  static let dayToDate: CGFloat = 8
  static let childHeight: CGFloat = 32
  static let childIndent: CGFloat = 50
  static let childIcon: CGFloat = 18
  static let childIconToTitle: CGFloat = 9
  static let loadingRowHeight: CGFloat = 30

  static let tile: CGFloat = 28
  static let tileRadius = ControlStyle.corner(height: tile)
  static let tileGlyph: CGFloat = 20
  static let favicon: CGFloat = 16
  /// Between the tile, the title, the row's button and the time.
  static let rowGap: CGFloat = 11
  static let timeWidth: CGFloat = 52
  static let dotSize: CGFloat = 7

  static let footerLeading: CGFloat = 20
  static let footerTrailing: CGFloat = 16
  static let countToRestore: CGFloat = 12
  static let pillHeight = ControlStyle.normal.height
  static let smallPillHeight = ControlStyle.small.height
  static let toastAboveFooter: CGFloat = 16
  /// Auto-load starts when the list shows a row this close to its end.
  static let autoLoadDistance = 10
}

extension RGBA {
  /// The same color at `alpha`.
  func atAlpha(_ alpha: Double) -> RGBA { RGBA(red: red, green: green, blue: blue, alpha: alpha, space: space) }
}
