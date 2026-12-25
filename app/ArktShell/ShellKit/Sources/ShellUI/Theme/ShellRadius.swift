import CoreGraphics

/// Corner radii for the chrome, named by role (#620, values of design/look-2027/README.md since #1196). Surfaces set a
/// radius from this scale, from `ControlStyle` or from their own metric enum, never from a number at the assignment
/// (`CornerRadiusLintTests`, `ControlStyleLintTests`). Changing a value here moves every surface of that role at once.
public enum ShellRadius {
  /// Key caps, chips, tags, count badges and small buttons.
  public static let small = ControlStyle.smallCorner
  /// Controls of 28: text buttons, pickers, the dialog input, the Little Arkt split button.
  public static let control = ControlStyle.normal.corner
  /// Rows in panels.
  public static let panelRow = ControlStyle.rowCorner
  /// Rows of 34: the sidebar's, their drop slot, the address field.
  public static let row = ControlStyle.sidebarRowCorner
  /// Recessed fields that hold rows or text: Settings groups, the Archive list, the dialog list, the import field.
  public static let field = ControlStyle.groupCorner
  /// Empty-state tiles (Archive, Library, Extensions, Settings) and other glyph tiles.
  public static let tile = ControlStyle.groupCorner
  /// The web content card and the cards that preview one (`ShellMetrics.cardCornerRadius`); the engine clips the page
  /// to it.
  public static let card: CGFloat = 10
  /// The 36 bars (find, zoom, toasts), multi-line toasts and Little Arkt's window.
  public static let bar = ControlStyle.barCorner
  /// Floating panels over the window.
  public static let popover: CGFloat = 16
  /// Sheets and alerts. 16 with the panels (#1197).
  public static let sheet: CGFloat = 14
  /// Half the height: marks whose round shape is their meaning (switches, dots, progress), never a button.
  public static func pill(height: CGFloat) -> CGFloat { height / 2 }
}
