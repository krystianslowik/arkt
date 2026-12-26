import AppKit

/// An icon button of the sidebar's bottom bar: Archive, Library, Extensions, New Tab.
///
/// Menus opened from it are in the chrome's flavor, also right after a Space switch
/// (`applyPendingSidebarAppearance()`).
@MainActor
public class SidebarBarButton: ShellIconButton {
  public override class var cellClass: AnyClass? {
    get { SidebarBarButtonCell.self }
    set { super.cellClass = newValue }
  }

  /// Its popover is open: the button stays lit.
  public var isOpen: Bool {
    get { isLit }
    set { isLit = newValue }
  }

  public override init(frame: NSRect) {
    super.init(frame: frame)
    size = ControlStyle.large
    restColor = ShellTokens.sidebarForeground
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  /// What the press opens follows the appearance.
  public override func mouseDown(with event: NSEvent) {
    applyPendingSidebarAppearance()
    super.mouseDown(with: event)
  }

  public override func performClick(_ sender: Any?) {
    applyPendingSidebarAppearance()
    super.performClick(sender)
  }

  public override func menu(for event: NSEvent) -> NSMenu? {
    applyLookToMenu()
    return super.menu(for: event)
  }

  /// The menu gets the chrome's look itself: opened by VoiceOver it would take the app's, not the button's.
  fileprivate func applyLookToMenu() {
    applyPendingSidebarAppearance()
    menu?.appearance = effectiveAppearance
  }
}

/// The button's accessibility element is its cell, so VoiceOver's press and Show Menu come here first, not to
/// `performClick` and `menu(for:)`.
@MainActor
final class SidebarBarButtonCell: ShellIconButtonCell {
  override func accessibilityPerformPress() -> Bool {
    controlView?.applyPendingSidebarAppearance()
    return super.accessibilityPerformPress()
  }

  override func accessibilityPerformShowMenu() -> Bool {
    (controlView as? SidebarBarButton)?.applyLookToMenu()
    return super.accessibilityPerformShowMenu()
  }
}

extension NSView {
  /// Called before the sidebar's chrome opens something that inherits its appearance (a menu, a drop highlight): a
  /// Space switch leaves the appearance for after it rests (`SidebarContainerView.setFlavor`), and what opens before
  /// then must not take the old one. Outside the sidebar this does nothing.
  func applyPendingSidebarAppearance() {
    var view: NSView? = self
    while let current = view {
      if let container = current as? SidebarContainerView { return container.applyAppearance() }
      view = current.superview
    }
  }
}
