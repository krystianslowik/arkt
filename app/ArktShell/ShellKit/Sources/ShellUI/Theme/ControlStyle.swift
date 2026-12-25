import AppKit
import SwiftUI

/// The one place for the sizes, corners, paddings, gaps and state colors of the controls (#1196,
/// design/look-2027/README.md, "Shared values"). No view sets its own (`ControlStyleLintTests`).
///
/// Corner = half the height minus 6, side padding = half the height minus 2: a control centered in a larger one always
/// has the outer corner minus the gap, so the two curves run parallel. The curve is the system's continuous corner,
/// never a circular one: `cornerCurve = .continuous` on a layer, `path(in:corner:)` for borders, rings, shadows and
/// masks.
enum ControlStyle {
  // MARK: - Sizes

  struct Size: Equatable, Sendable {
    var height: CGFloat
    var fontSize: CGFloat
    /// The glyph of an icon button and of a text button with an icon.
    var icon: CGFloat
    var iconToText: CGFloat
    var minWidth: CGFloat

    var corner: CGFloat { ControlStyle.corner(height: height) }
    var padding: CGFloat { height / 2 - 2 }
    /// The side with an icon has 2 less.
    var iconPadding: CGFloat { padding - 2 }
    /// A picker's side with the up-down glyph has 4 less.
    var arrowPadding: CGFloat { padding - 4 }
  }

  /// Inside a row or a bar.
  static let small = Size(height: 24, fontSize: 12, icon: 12, iconToText: 4, minWidth: 48)
  static let normal = Size(height: 28, fontSize: 13, icon: 14, iconToText: 6, minWidth: 64)
  /// Icon buttons of the sidebar bar and the title bars.
  static let large = Size(height: 32, fontSize: 14, icon: 16, iconToText: 6, minWidth: 72)
  /// The Toolbar's icon buttons: as wide as `large`, as high as `small`.
  static let toolbarButton = CGSize(width: 32, height: 24)
  static let toolbar = Size(height: 24, fontSize: 12, icon: 14, iconToText: 4, minWidth: 48)

  static func corner(height: CGFloat) -> CGFloat { max(smallestCorner, height / 2 - 6) }
  /// The corner of a mark too small for the rule (the X of 16 on a Favorite tile).
  static let smallestCorner: CGFloat = 4

  /// A field's corner follows its height.
  static func fieldCorner(height: CGFloat) -> CGFloat { corner(height: height) }

  // MARK: - Corners of the shared shapes

  /// Key caps, chips, tags, count badges and site icons' tiles.
  static let smallCorner: CGFloat = 6
  /// Rows in panels, whatever their height.
  static let rowCorner: CGFloat = 10
  /// Sidebar rows, their drop slot and the address field, all 34 high.
  static let sidebarRowCorner = corner(height: 34)
  /// The 36 bars: find, zoom, toast, status.
  static let barCorner = corner(height: barHeight)
  /// Settings groups, recessed lists, Favorites and rows of 44 outside a panel.
  static let groupCorner: CGFloat = 12
  /// A favicon of 16.
  static let faviconCorner: CGFloat = 4

  // MARK: - Gaps

  /// Between text buttons, and between a text button and a picker.
  static let gap: CGFloat = 8
  /// Between icon buttons.
  static let iconGap: CGFloat = 2
  static let barHeight: CGFloat = 36
  /// A bar's side beside text, and beside a button of 28.
  static let barPadding: CGFloat = 12
  static let barButtonPadding: CGFloat = 4

  // MARK: - Key caps

  static let keyCapHeight: CGFloat = 20
  static let keyCapFontSize: CGFloat = 11
  static let keyCapPadding: CGFloat = 5
  static let keyCapGap: CGFloat = 3

  // MARK: - Focus ring

  static let ringWidth = ShellTokens.focusRingWidth
  /// The surface shows between a control and its ring.
  static let ringGap: CGFloat = 2
  /// In a 36 bar, so the ring of a button of 28 ends at the bar's edge.
  static let barRingGap: CGFloat = 1

  // MARK: - States

  /// A text button and a picker shrink to this while pressed; an icon button's glyph to `iconPressScale`.
  static let pressScale: CGFloat = 0.97
  static let iconPressScale: CGFloat = 0.92
  static let hoverDuration: CFTimeInterval = 0.12
  static let offOpacity: Float = 0.42
  static let iconOffOpacity: Float = 0.38

  /// The fill of a text button, a picker or a quiet button in a state; nil: none.
  static func fill(_ kind: ArchivePillButton.Style, hovering: Bool, pressing: Bool, enabled: Bool) -> TokenPair? {
    let step = !enabled ? 0 : pressing ? 2 : hovering ? 1 : 0
    switch kind {
    case .primary where enabled:
      return [ShellTokens.mainButton, ShellTokens.mainButtonHovered, ShellTokens.mainButtonPressed][step]
    case .primary, .neutral, .destructive:
      return [ShellTokens.controlFill1, ShellTokens.controlFill2, ShellTokens.controlFill3][step]
    case .plate:
      return enabled ? ShellTokens.controlPlate : ShellTokens.controlFill1
    case .quiet, .quietDestructive:
      return step == 0 ? nil : [ShellTokens.controlFill1, ShellTokens.controlFill2][step - 1]
    }
  }

  /// The step laid over an opaque plate while the pointer is on it or presses it.
  static func plateOverlay(hovering: Bool, pressing: Bool) -> TokenPair? {
    pressing ? ShellTokens.controlFill2 : hovering ? ShellTokens.controlFill1 : nil
  }

  static func text(_ kind: ArchivePillButton.Style, hovering: Bool, pressing: Bool, enabled: Bool) -> TokenPair {
    let filled = enabled && (hovering || pressing)
    switch kind {
    case .primary: return enabled ? ShellTokens.mainButtonText : ShellTokens.primaryText
    case .neutral, .plate: return ShellTokens.primaryText
    case .destructive: return AlertTokens.destructiveOnFill
    case .quiet: return filled ? ShellTokens.primaryText : ShellTokens.secondaryText
    case .quietDestructive: return filled ? AlertTokens.destructiveOnFill : AlertTokens.destructiveText
    }
  }

  /// An icon button's fill; one that is on, or whose popover is open, keeps the first step.
  static func iconFill(hovering: Bool, pressing: Bool, isOn: Bool) -> TokenPair? {
    pressing ? ShellTokens.controlFill2 : hovering || isOn ? ShellTokens.controlFill1 : nil
  }

  /// The box a symbol is drawn in, for an icon of `icon`: the system's crosses, arrows and chevrons fill their box to
  /// the edge, unlike the other glyphs.
  static func glyphBox(_ symbol: String, icon: CGFloat) -> CGFloat {
    let share: CGFloat = switch symbol {
    case "xmark": 0.68
    case "plus", "minus": 0.86
    case _ where symbol.hasPrefix("chevron"): 0.74
    default: 1
    }
    return (icon * share).rounded()
  }

  static func glyphWeight(_ size: Size) -> NSFont.Weight { size.icon >= large.icon ? .regular : .medium }

  /// Test seam: AppKit's setting unless overridden.
  @MainActor static var increaseContrast: @MainActor () -> Bool = {
    NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
  }

  // MARK: - Shape and text

  /// The continuous rounded rectangle; the corner is cut to what fits.
  static func path(in rect: CGRect, corner: CGFloat) -> CGPath {
    let radius = max(0, min(corner, min(rect.width, rect.height) / 2))
    return Path(roundedRect: rect, cornerRadius: radius, style: .continuous).cgPath
  }

  /// The same shape for `draw(_:)`.
  static func bezier(in rect: CGRect, corner: CGFloat) -> NSBezierPath {
    NSBezierPath(cgPath: path(in: rect, corner: corner))
  }

  /// Gives `layer` the continuous corner.
  static func round(_ layer: CALayer?, corner: CGFloat) {
    layer?.cornerRadius = corner
    layer?.cornerCurve = .continuous
  }

  /// The distance from a control's top to its baseline that puts capitals on the middle, on a whole pixel of a display
  /// of `scale`: one baseline for a size, whatever the word.
  static func baseline(height: CGFloat, capHeight: CGFloat, scale: CGFloat) -> CGFloat {
    ((height + capHeight) / 2 * scale).rounded() / scale
  }
}

extension ControlStyle.Size {
  static let small = ControlStyle.small
  static let normal = ControlStyle.normal
}
