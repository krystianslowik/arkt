import AppKit

/// Archive and New Tab in the sidebar's bottom bar. Their right-click menus open in the chrome's flavor, also right
/// after a Space switch (`applyPendingSidebarAppearance()`).
@MainActor
final class SidebarBarButton: NSButton {
  override func menu(for event: NSEvent) -> NSMenu? {
    applyPendingSidebarAppearance()
    return super.menu(for: event)
  }

  override func accessibilityPerformShowMenu() -> Bool {
    applyPendingSidebarAppearance()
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
