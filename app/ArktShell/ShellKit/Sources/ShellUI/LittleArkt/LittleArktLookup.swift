import AppKit

/// The quick lookup bar's copy and screen geometry (#354, docs/design/little-arkt.md "Quick lookup"). Pure values, so
/// they are unit-tested away from the window server; the bar itself is `LittleArktLookupController`.
public enum LittleArktLookup {
  /// The tag before the input.
  public static let tag = "Little Arkt"
  /// The field's visible placeholder: the command bar's, unchanged.
  public static let placeholder = CommandBarView.placeholder
  /// The field's accessibility label, as the design's VoiceOver note words it.
  public static let fieldLabel = "Little Arkt: \(placeholder)"
  /// File > New Little Arkt Window (KB-044).
  public static let menuTitle = "New Little Arkt Window"
  /// The Settings > Links row (BH-131); off by default (decision 2026-10-25).
  public static let settingLabel = "Open Little Arkt when I press \u{2325}\u{2318}N"
  /// Under the switch when another app holds the combination.
  public static let conflictMessage = "\u{2325}\u{2318}N is used by another app."
  /// Under the switch, which is off again, when macOS refused the combination for another reason.
  public static let failureMessage = "\u{2325}\u{2318}N could not be turned on."

  /// The panel on the current screen: the command bar's measures, centered. `screen` is a visible frame in screen
  /// coordinates. The lookup has no groups.
  public static func frame(in screen: CGRect, rowCount: Int) -> CGRect {
    CommandBarGeometry.frame(in: screen, typicalHeight: CommandBarGeometry.lookupTypicalHeight, rowCount: rowCount,
                             headers: [])
  }
}
