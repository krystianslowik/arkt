import AppKit

/// The Extensions control in the sidebar's bottom bar, shown only for an engine that runs extensions
/// (`EngineExtensions`; week-3 Decision 10). A click opens and closes the Extensions panel
/// (`ExtensionsPanelController`, design/extensions direction C), which also shows the empty state, so the button is
/// always enabled. While the panel is up the button stays lit.
@MainActor
public final class ExtensionsButton: SidebarBarButton {
  static let symbolName = "puzzlepiece.extension"

  /// The panel is open.
  public var isOpen: Bool {
    get { isLit }
    set { isLit = newValue }
  }

  /// The chrome's flavor, set by the sidebar; nil follows the appearance.
  var flavor: ThemeFlavor? {
    get { iconFlavor }
    set { iconFlavor = newValue }
  }

  public init() {
    super.init(frame: .zero)
    symbolName = Self.symbolName
    setNameAndToolTip("Extensions")   // [I] product wording
    setAccessibilityIdentifierWithCell(AXID.Sidebar.extensions)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}
