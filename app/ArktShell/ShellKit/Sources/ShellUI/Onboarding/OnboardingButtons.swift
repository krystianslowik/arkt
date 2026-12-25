import AppKit

extension ControlStyle.Size {
  /// The first run's buttons (design/look-2027/README.md, "Shared values"): larger, as they stand under its headline.
  static let firstRun = ControlStyle.Size(height: 40, fontSize: 15, icon: 18, iconToText: 8, minWidth: 96)
  /// Back and Skip setup at the window's edges.
  static let firstRunFooter = ControlStyle.Size(height: 34, fontSize: 14, icon: 16, iconToText: 6, minWidth: 0)
}

/// A button of the first run: the shared text button at its size, in the first run's own light or dark. Unlike the
/// other text buttons it takes the keyboard focus also without Full Keyboard Access, so Tab walks a step.
@MainActor
final class PillButton: ArchivePillButton {
  var appearanceModel: OnboardingAppearance {
    didSet {
      guard appearanceModel != oldValue else { return }
      flavor = appearanceModel.flavor
      super.updateLayer()
    }
  }
  var onPress: (@MainActor () -> Void)?

  /// The text starts this far inside the frame.
  var textInset: CGFloat { metrics.padding }

  init(style: Style, title: String, appearance: OnboardingAppearance) {
    appearanceModel = appearance
    super.init(style: style, title: title, metrics: style == .quiet ? .firstRunFooter : .firstRun)
    flavor = appearance.flavor
    if style == .quiet { disabledOpacity = 0 }        // a footer button that is off is hidden and keeps its place
    target = self
    action = #selector(pressed(_:))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var acceptsFirstResponder: Bool { isEnabled }
  override var canBecomeKeyView: Bool { isEnabled && !isHidden }
  /// The footer's links have the typeface of the text beside them.
  override var titleFont: NSFont {
    style == .quiet ? BrandType.font(for: BrandType.Role.quiet.style(compact: false)) : super.titleFont
  }
  /// A footer link on a Space's color: secondary text is too weak there.
  override var displayedTitleColor: RGBA {
    style == .quiet && appearanceModel.spaceColor != nil ? ShellTokens.primaryText.resolve(appearanceModel.flavor)
      : super.displayedTitleColor
  }
  /// Every change of state restyles at once. A pass of the display would undo a fade of the whole button.
  override func updateLayer() {}

  @objc private func pressed(_ sender: Any?) { onPress?() }
}
