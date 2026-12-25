import AppKit

/// The one icon button (#1196, design/look-2027/README.md): a soft rectangle that shows only under the pointer, while
/// pressed and while on, with the glyph in `controlIcon` at rest and `primaryText` otherwise. The bars, rows, toasts
/// and panels subclass it for what they do (menus, fades, long press) and set nothing of its look.
///
/// Fill and glyph are layers, so a new color is one layer property and never a display pass: a Space switch recolors
/// the sidebar's buttons inside one of its frames (#275). A real `NSButton`, so Space, VoiceOver's press and the key
/// view loop work.
@MainActor
public class ShellIconButton: NSButton {
  private let plate = CALayer()
  private let glyph = CALayer()
  private var shownImage: NSImage?

  /// The glyph; nil: the host sets `image` itself.
  var symbolName: String? { didSet { if symbolName != oldValue { restyle() } } }
  /// Where the glyph comes from (tests pass their own cache to count what is drawn).
  var symbols = SymbolImageCache.shared
  var size = ControlStyle.small { didSet { if size != oldValue { restyle() } } }
  /// The glyph's color at rest, where it is not the shared one (the sidebar over a Space).
  var restColor = ShellTokens.controlIcon { didSet { restyle() } }
  /// An opaque surface under the steps, for a button that floats over a page; nil: none.
  var surface: TokenPair? { didSet { restyle() } }
  /// The surface's hairline, which keeps it apart from a page of its own color.
  var surfaceEdge = ShellTokens.overlayEdge { didSet { restyle() } }
  /// Toggled on, or its popover is open: the first step stays.
  var isLit = false { didSet { if isLit != oldValue { restyle() } } }
  /// The host's flavor, for one that recolors before its appearance changes; nil follows the appearance.
  var iconFlavor: ThemeFlavor? { didSet { if iconFlavor != oldValue { flavorChanged() } } }
  /// Where the pointer counts: most windows only while key, panels and toasts always.
  var hoverScope = NSTrackingArea.Options.activeInKeyWindow {
    didSet { if hoverScope != oldValue { hoverArea.map(removeTrackingArea); hoverArea = nil; updateTrackingAreas() } }
  }
  var pressReducesMotion: @MainActor () -> Bool = { ArchiveMotion.reduceMotion() }
  private(set) var isHovering = false
  private(set) var isPressing = false
  private var hoverArea: NSTrackingArea?
  private(set) var hasFocusRing = false
  /// Lifts the button over its neighbors while the ring shows: they stand closer than the ring reaches.
  var ringRaisesHost = true
  var ringGap = ControlStyle.ringGap
  /// Shown while the button has keyboard focus.
  private(set) lazy var keyboardFocusRing = KeyboardFocusRingView.attach(
    outside: self, radius: corner, gap: ringGap, raisesHost: ringRaisesHost)

  public override class var cellClass: AnyClass? {
    get { ShellIconButtonCell.self }
    set { super.cellClass = newValue }
  }

  public override init(frame: NSRect) {
    super.init(frame: frame)
    title = ""
    isBordered = false
    bezelStyle = .regularSquare
    setButtonType(.momentaryChange)
    imagePosition = .imageOnly
    focusRingType = .none
    autoresizingMask = []
    wantsLayer = true
    layer?.masksToBounds = false
    plate.cornerCurve = .continuous
    layer?.addSublayer(plate)
    layer?.addSublayer(glyph)
    IncreasedContrast.observe(self, selector: #selector(displayOptionsChanged(_:)))
  }

  convenience init(symbol: String, label: String, size: ControlStyle.Size) {
    self.init(frame: NSRect(x: 0, y: 0, width: size.height, height: size.height))
    self.size = size
    setNameAndToolTip(label)
    symbolName = symbol
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  // MARK: Look

  var corner: CGFloat { ControlStyle.corner(height: bounds.height > 0 ? bounds.height : size.height) }
  var drawnFlavor: ThemeFlavor { iconFlavor ?? archiveFlavor }

  /// The step drawn now (nil: none), for tests.
  var displayedFill: RGBA? {
    guard isEnabled else { return surface?.resolve(drawnFlavor) }
    let step = ControlStyle.iconFill(hovering: isHovering, pressing: isPressing, isOn: isLit)?.resolve(drawnFlavor)
    guard let surface = surface?.resolve(drawnFlavor) else { return step }
    return step.map { BrandTokens.composite($0, over: surface) } ?? surface
  }

  /// The glyph's color now, for tests.
  var displayedGlyphColor: RGBA {
    (isEnabled && (isHovering || isPressing || isLit) ? ShellTokens.primaryText : restColor).resolve(drawnFlavor)
  }

  /// The glyph on screen.
  public override var image: NSImage? {
    get { shownImage }
    set {
      guard newValue !== shownImage else { return }
      shownImage = newValue
      ArchiveMotion.set {
        glyph.contents = newValue?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        placeGlyph()
      }
    }
  }

  private func glyphImage(_ color: RGBA) -> NSImage? {
    symbolName.map {
      symbols.symbol($0, box: ControlStyle.glyphBox($0, icon: size.icon), weight: ControlStyle.glyphWeight(size),
                     color: color, scale: shellBackingScale)
    }
  }

  /// The glyph at rest in `flavor`, drawn into the cache ahead of a flip.
  func glyphImage(_ flavor: ThemeFlavor) -> NSImage? { glyphImage(restColor.resolve(flavor)) }

  /// The glyph in the colors of now; a subclass with more to draw calls super.
  func restyle(fading: Bool = false) {
    if symbolName != nil { image = glyphImage(displayedGlyphColor) }
    let fill = displayedFill
    let increased = fill != nil && ControlStyle.increaseContrast()
    let hairline = surface == nil ? nil : surfaceEdge.resolve(drawnFlavor)
    let color = (fill ?? .black(0)).cgColor
    if fading, window != nil {
      ArchiveMotion.animate(plate, "backgroundColor", to: color, duration: ControlStyle.hoverDuration)
    } else {
      plate.removeAnimation(forKey: "backgroundColor")
    }
    ArchiveMotion.set {
      plate.backgroundColor = color
      IncreasedContrast.setEdge(on: plate, increased: increased, flavor: drawnFlavor, otherwiseWidth: 0.5,
                                color: hairline)
      glyph.opacity = isEnabled ? 1 : ControlStyle.iconOffOpacity
    }
  }

  /// The host's flavor changed. A subclass that waits until it shows overrides it.
  func flavorChanged() {
    restyle()
    if hasFocusRing { keyboardFocusRing.flavor = iconFlavor }
  }

  private func placeGlyph() {
    guard let size = shownImage?.size else { return }
    let scale = shellBackingScale
    func snapped(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
    glyph.bounds = CGRect(origin: .zero, size: size)
    glyph.position = CGPoint(x: snapped((bounds.width - size.width) / 2) + size.width / 2,
                             y: snapped((bounds.height - size.height) / 2) + size.height / 2)
  }

  private func placeLayers() {
    ArchiveMotion.set {
      plate.frame = bounds
      plate.cornerRadius = corner
      placeGlyph()
    }
  }

  public override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    placeLayers()
  }

  public override func layout() {
    super.layout()
    placeLayers()
  }

  public override var wantsUpdateLayer: Bool { true }
  public override func updateLayer() {}
  public override var intrinsicContentSize: NSSize { NSSize(width: size.height, height: size.height) }
  public override var isEnabled: Bool { didSet { if isEnabled != oldValue { restyle() } } }
  public override var mouseDownCanMoveWindow: Bool { false }

  public override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    if iconFlavor == nil { restyle() }
  }

  /// Increase Contrast went on or off: a button with its host's flavor hears of it only here.
  @objc private func displayOptionsChanged(_ note: Notification) { restyle() }

  public override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    restyle()
    placeLayers()
  }

  // MARK: Pointer

  public override func updateTrackingAreas() {
    super.updateTrackingAreas()
    guard hoverArea == nil else { return }       // `.inVisibleRect` follows the frame; added once
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .inVisibleRect, hoverScope], owner: self)
    addTrackingArea(area)
    hoverArea = area
  }

  public override func mouseEntered(with event: NSEvent) { setHovering(true) }
  public override func mouseExited(with event: NSEvent) { setHovering(false) }

  /// A button that hides under the pointer gets no exit.
  public override func viewDidHide() {
    super.viewDidHide()
    setHovering(false)
  }

  func setHovering(_ hovering: Bool) {
    guard hovering != isHovering else { return }
    isHovering = hovering
    restyle(fading: true)
  }

  /// Follows the cell's highlight: the pressed step at once, the glyph at 0.92 (Reduce Motion: the step only).
  func setPressed(_ pressed: Bool) {
    guard pressed != isPressing, isEnabled || !pressed else { return }
    isPressing = pressed
    restyle()
    let scale = pressed && !pressReducesMotion() ? ControlStyle.iconPressScale : 1
    guard glyph.transform.m11 != scale else { return }
    ArchiveMotion.animate(glyph, "transform", to: NSValue(caTransform3D: CATransform3DMakeScale(scale, scale, 1)),
                          duration: ControlStyle.hoverDuration)
  }

  // MARK: Keyboard focus

  public override func becomeFirstResponder() -> Bool {
    let became = super.becomeFirstResponder()
    if became { focusChanged(true) }
    return became
  }

  public override func resignFirstResponder() -> Bool {
    let resigned = super.resignFirstResponder()
    if resigned { focusChanged(false) }
    return resigned
  }

  /// Keyboard focus came or went.
  func focusChanged(_ focused: Bool) {
    hasFocusRing = focused
    keyboardFocusRing.flavor = iconFlavor
    keyboardFocusRing.setFocused(focused)
  }
}

/// Draws nothing and reports highlight changes to its button.
@MainActor
class ShellIconButtonCell: NSButtonCell {
  override var isHighlighted: Bool {
    didSet { (controlView as? ShellIconButton)?.setPressed(isHighlighted) }
  }

  /// AppKit's own tracking and `NSButton.highlight(_:)` go past the property.
  override func highlight(_ flag: Bool, withFrame cellFrame: NSRect, in controlView: NSView) {
    super.highlight(flag, withFrame: cellFrame, in: controlView)
    (controlView as? ShellIconButton)?.setPressed(flag)
  }

  override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {}
}
