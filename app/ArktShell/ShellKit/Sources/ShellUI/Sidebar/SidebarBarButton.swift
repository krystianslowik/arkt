import AppKit

/// A glyph button of the sidebar's bottom bar: Archive, Library, Extensions, New Tab.
///
/// A Space switch recolors all four inside one of its frames (#275), where a new `image` on a plain `NSButton` costs a
/// layout and display pass each. Here the glyph is a layer, so a new color is one layer property. AppKit still draws
/// the pressed and the disabled look; it gets the new image when it next draws one of them.
///
/// Menus opened from it are in the chrome's flavor, also right after a switch (`applyPendingSidebarAppearance()`).
@MainActor
public class SidebarBarButton: NSButton {
  private let glyph = CALayer()
  /// The image shown by `glyph` that AppKit's own drawing does not have yet.
  private var undrawnImage: NSImage?

  public override class var cellClass: AnyClass? {
    get { SidebarBarButtonCell.self }
    set { super.cellClass = newValue }
  }

  public override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.addSublayer(glyph)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  private var isPlain: Bool { isEnabled && !isHighlighted }

  public override var image: NSImage? {
    get { undrawnImage ?? super.image }
    set {
      if isPlain, let newValue, newValue.size == super.image?.size {
        undrawnImage = newValue
      } else {
        if !isPlain { applyPendingSidebarAppearance() }      // recolored while pressed: AppKit's look follows it
        undrawnImage = nil
        super.image = newValue
      }
      showGlyph()
    }
  }

  private func showGlyph() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    glyph.contents = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    placeGlyph()
    CATransaction.commit()
  }

  private func placeGlyph() {
    guard let cell = cell as? NSButtonCell else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    glyph.frame = cell.imageRect(forBounds: bounds)
    CATransaction.commit()
  }

  public override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    placeGlyph()
  }

  public override func draw(_ dirtyRect: NSRect) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    glyph.isHidden = !isPlain
    CATransaction.commit()
    guard !isPlain else { return }
    if let undrawnImage {
      self.undrawnImage = nil
      super.image = undrawnImage
    }
    super.draw(dirtyRect)
  }

  /// AppKit's pressed look follows the appearance.
  public override func mouseDown(with event: NSEvent) {
    applyPendingSidebarAppearance()
    super.mouseDown(with: event)
  }

  public override func performClick(_ sender: Any?) {
    applyPendingSidebarAppearance()
    super.performClick(sender)
  }

  public override func menu(for event: NSEvent) -> NSMenu? {
    applyPendingSidebarAppearance()
    return super.menu(for: event)
  }
}

/// The button's accessibility element is its cell, so VoiceOver's press comes here and not to `performClick`. So does
/// its Show Menu, which asks the button (`menu(for:)`) on macOS 27 but not on macOS 26.
@MainActor
final class SidebarBarButtonCell: NSButtonCell {
  override func accessibilityPerformPress() -> Bool {
    controlView?.applyPendingSidebarAppearance()
    return super.accessibilityPerformPress()
  }

  override func accessibilityPerformShowMenu() -> Bool {
    controlView?.applyPendingSidebarAppearance()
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
