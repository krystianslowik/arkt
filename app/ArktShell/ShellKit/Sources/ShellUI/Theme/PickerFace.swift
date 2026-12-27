import AppKit

/// What a picker looks like (#1196, design/look-2027/README.md): the text button's soft rectangle and steps, the choice
/// in regular weight and the up-down glyph. The buttons that own it differ (`SettingsPopUpButton`, `ShellPopUpButton`),
/// the face does not.
@MainActor
final class PickerFace: CALayer {
  private let label = ControlLabelLayer()
  private let arrows = CALayer()
  private let picture = CALayer()
  static let symbol = "chevron.up.chevron.down"
  static let arrowBox: CGFloat = 12
  static let arrowGap: CGFloat = 6
  /// A picture before the choice, and the gap after it.
  static let pictureBox: CGFloat = 18
  static let pictureGap: CGFloat = 8

  nonisolated override init() {
    super.init()
    MainActor.assumeIsolated {
      cornerCurve = .continuous
      addSublayer(label)
      addSublayer(arrows)
      addSublayer(picture)
    }
  }

  nonisolated override init(layer: Any) { super.init(layer: layer) }

  @available(*, unavailable)
  nonisolated required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  static func font(_ size: ControlStyle.Size) -> NSFont { .systemFont(ofSize: size.fontSize) }

  static func width(of title: String, size: ControlStyle.Size) -> CGFloat {
    let text = ceil((title as NSString).size(withAttributes: [.font: font(size)]).width)
    return size.padding + text + arrowGap + arrowBox + size.arrowPadding
  }

  static func fill(hovering: Bool, pressing: Bool, enabled: Bool) -> TokenPair {
    ControlStyle.fill(.neutral, hovering: hovering, pressing: pressing, enabled: enabled) ?? ShellTokens.controlFill1
  }

  /// Draws the picker in `bounds` of its button.
  func show(_ title: String, size: ControlStyle.Size, in bounds: CGRect, hovering: Bool, pressing: Bool, enabled: Bool,
            fading: Bool, flavor: ThemeFlavor, scale: CGFloat, image: NSImage? = nil) {
    let fill = Self.fill(hovering: hovering, pressing: pressing, enabled: enabled).resolve(flavor).cgColor
    if fading {
      ArchiveMotion.animate(self, "backgroundColor", to: fill, duration: ControlStyle.hoverDuration)
    } else {
      removeAnimation(forKey: "backgroundColor")
    }
    let font = Self.font(size)
    let text = NSAttributedString(string: title, attributes: [
      .font: font, .foregroundColor: ShellTokens.primaryText.resolve(flavor).nsColor(),
    ])
    let glyph = SymbolImageCache.shared.symbol(Self.symbol, box: Self.arrowBox, weight: .medium,
                                               color: ShellTokens.controlIcon.resolve(flavor), scale: scale)
    ArchiveMotion.set {
      backgroundColor = fill
      cornerRadius = size.corner
      borderWidth = ControlStyle.increaseContrast() ? 1 : 0
      borderColor = AlertTokens.increasedContrastEdge.resolve(flavor).cgColor
      self.bounds = CGRect(origin: .zero, size: bounds.size)
      position = CGPoint(x: bounds.midX, y: bounds.midY)
      let arrowX = bounds.width - size.arrowPadding - Self.arrowBox
      let textX = size.padding + (image == nil ? 0 : Self.pictureBox + Self.pictureGap)
      picture.contents = image.map { Self.drawn($0, flavor: flavor, scale: scale) } ?? nil
      picture.contentsScale = scale
      picture.contentsGravity = .resizeAspect
      picture.frame = CGRect(x: size.padding, y: ((bounds.height - Self.pictureBox) / 2 * scale).rounded() / scale,
                             width: Self.pictureBox, height: Self.pictureBox)
      label.show(text, in: CGSize(width: max(0, arrowX - Self.arrowGap), height: bounds.height), x: textX,
                 inset: 0,
                 baseline: ControlStyle.baseline(height: bounds.height, capHeight: font.capHeight, scale: scale),
                 scale: scale)
      arrows.contents = glyph.layerContents(forContentsScale: scale)
      arrows.contentsScale = scale
      arrows.contentsGravity = .resizeAspect
      arrows.frame = CGRect(x: arrowX, y: ((bounds.height - Self.arrowBox) / 2 * scale).rounded() / scale,
                            width: Self.arrowBox, height: Self.arrowBox)
    }
  }

  /// A symbol takes the color of the other glyphs; an app's icon keeps its own.
  private static func drawn(_ image: NSImage, flavor: ThemeFlavor, scale: CGFloat) -> Any? {
    guard image.isTemplate else { return image.layerContents(forContentsScale: scale) }
    let color = ShellTokens.controlIcon.resolve(flavor).nsColor()
    let tinted = NSImage(size: image.size, flipped: false) { rect in
      image.draw(in: rect)
      color.set()
      rect.fill(using: .sourceIn)
      return true
    }
    return tinted.layerContents(forContentsScale: scale)
  }

  /// The pressed scale, as a text button's.
  func setPressed(_ pressed: Bool) {
    let scale = pressed && !ArchiveMotion.reduceMotion() ? ControlStyle.pressScale : 1
    guard transform.m11 != scale else { return }
    ArchiveMotion.animate(self, "transform", to: NSValue(caTransform3D: CATransform3DMakeScale(scale, scale, 1)),
                          duration: ArchiveMotion.pressDuration)
  }
}

/// A native pop-up button with the shared look, for a host that works with its menu items (the page info rows).
@MainActor
final class ShellPopUpButton: NSPopUpButton {
  let size: ControlStyle.Size
  private let face = PickerFace()
  private var hovering = false
  private var pressing = false
  private var tracking: NSTrackingArea?
  /// Written before the choice on the button, never in the menu: "Show: ".
  var titlePrefix = "" { didSet { invalidateIntrinsicContentSize(); needsLayout = true } }
  /// Shown while no item is chosen: a value that is not among the choices.
  var unselectedTitle = "" { didSet { invalidateIntrinsicContentSize(); needsLayout = true } }
  /// The text on the button when it differs from the menu's ("Safari", not "Safari..."); nil: the choice's title.
  var shownTitle: String? { didSet { invalidateIntrinsicContentSize(); needsLayout = true } }
  /// The choice's picture stands on the button too.
  var showsImage = false { didSet { invalidateIntrinsicContentSize(); needsLayout = true } }
  private var drawnTitle: String { titlePrefix + (shownTitle ?? titleOfSelectedItem ?? unselectedTitle) }
  private var drawnImage: NSImage? { showsImage ? selectedItem?.image : nil }
  private(set) lazy var keyboardFocusRing = KeyboardFocusRingView.attach(outside: self, radius: size.corner)

  init(size: ControlStyle.Size) {
    self.size = size
    super.init(frame: .zero, pullsDown: false)
    let cell = ShellPopUpCell(textCell: "", pullsDown: false)
    cell.onHighlight = { [weak self] in self?.setPressed($0) }
    self.cell = cell
    isBordered = false
    focusRingType = .none
    wantsLayer = true
    layer?.masksToBounds = false
    font = PickerFace.font(size)
    layer?.addSublayer(face)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var mouseDownCanMoveWindow: Bool { false }
  override var wantsUpdateLayer: Bool { true }
  override func updateLayer() { restyle() }
  override var isEnabled: Bool { didSet { restyle() } }

  override var intrinsicContentSize: NSSize {
    NSSize(width: PickerFace.width(of: drawnTitle, size: size)
             + (drawnImage == nil ? 0 : PickerFace.pictureBox + PickerFace.pictureGap), height: size.height)
  }

  /// The fill drawn now, for tests.
  var displayedFill: RGBA {
    PickerFace.fill(hovering: hovering, pressing: pressing, enabled: isEnabled).resolve(archiveFlavor)
  }

  func restyle(fading: Bool = false) {
    face.show(drawnTitle, size: size, in: bounds, hovering: hovering, pressing: pressing,
              enabled: isEnabled, fading: fading && window != nil, flavor: archiveFlavor, scale: shellBackingScale,
              image: drawnImage)
    ArchiveMotion.set { layer?.opacity = isEnabled ? 1 : ControlStyle.offOpacity }
  }

  override func layout() {
    super.layout()
    restyle()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    restyle()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    restyle()
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    guard tracking == nil else { return }
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                              owner: self)
    addTrackingArea(area)
    tracking = area
  }

  override func mouseEntered(with event: NSEvent) { setHovering(true) }
  override func mouseExited(with event: NSEvent) { setHovering(false) }
  func setHovering(_ now: Bool) {
    guard now != hovering else { return }
    hovering = now
    restyle(fading: true)
  }

  /// Follows the cell's highlight, so it stays while the menu is open.
  private func setPressed(_ now: Bool) {
    guard now != pressing else { return }
    pressing = now
    restyle()
    face.setPressed(now)
  }

  override func becomeFirstResponder() -> Bool {
    let became = super.becomeFirstResponder()
    if became { keyboardFocusRing.setFocused(true) }
    return became
  }

  override func resignFirstResponder() -> Bool {
    let resigned = super.resignFirstResponder()
    if resigned { keyboardFocusRing.setFocused(false) }
    return resigned
  }
}

/// Draws nothing, `PickerFace` is the button, and reports the highlight.
@MainActor
final class ShellPopUpCell: NSPopUpButtonCell {
  var onHighlight: (@MainActor (Bool) -> Void)?

  override var isHighlighted: Bool {
    didSet { onHighlight?(isHighlighted) }
  }

  override func accessibilityValue() -> Any? {
    let button = controlView as? ShellPopUpButton
    return button?.indexOfSelectedItem == -1 ? button?.unselectedTitle : super.accessibilityValue()
  }

  /// AppKit's own tracking and `NSButton.highlight(_:)` go past the property.
  override func highlight(_ flag: Bool, withFrame cellFrame: NSRect, in controlView: NSView) {
    super.highlight(flag, withFrame: cellFrame, in: controlView)
    onHighlight?(flag)
  }

  override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {}
  override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {}
}
