import AppKit
import EngineAPI
import Motion

/// The Little Arkt top bar (docs/design/little-arkt.md, Layout): 40 pt, the traffic lights at x 12, the lock and the
/// page's host from x 80, then Copy Link and the "Open in <Space>" split button 8 pt from the right edge. The bar
/// drags the window. AppKit views with frames set directly; no Auto Layout.
@MainActor
final class LittleArktTopBar: WindowDragView {
  let lockView = NSImageView()
  let hostLabel = NSTextField(labelWithString: "")
  let copyButton = LittleArktIconButton(symbol: "link", label: LittleArktCopy.copyLink)
  let openButton = LittleArktSegmentButton()
  let chooserButton = LittleArktSegmentButton()
  /// The page's camera, microphone and screen sign (#117), left of Copy Link.
  let mediaSign = MediaUseSign()
  private let split = NSView()
  let divider = CALayer()
  let dividerLine = CALayer()

  /// The main button's fill ("Open in <Space>"), or the quiet style for a popup's "Open as Tab".
  private(set) var usesAccent = true
  private var swatchColors: [RGBA] = []
  private var site = SiteText(plain: "")

  static let hostX: CGFloat = 80
  static let rightInset: CGFloat = 8
  static let controlHeight = ControlStyle.normal.height
  static let gap = ControlStyle.gap

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    lockView.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: nil)
    lockView.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
    // Read by VoiceOver before the host: nothing else says that the connection is secure.
    lockView.setAccessibilityLabelWithCell(LittleArktCopy.secure)
    hostLabel.font = ShellType.bodyEmphasis.font
    hostLabel.lineBreakMode = .byTruncatingHead    // `layout` shortens the host by `SiteText` before this can
    hostLabel.baseWritingDirection = .leftToRight
    hostLabel.cell?.truncatesLastVisibleLine = true
    hostLabel.setAccessibilityIdentifierWithCell(AXID.LittleArkt.host)
    copyButton.setAccessibilityIdentifier(AXID.LittleArkt.copyLink)
    copyButton.setNameAndToolTip(LittleArktCopy.copyLink)
    openButton.font = LittleArktSegmentButton.labelFont
    openButton.imagePosition = .imageLeading
    openButton.setAccessibilityIdentifier(AXID.LittleArkt.open)
    chooserButton.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: 9, weight: .bold))
    chooserButton.imagePosition = .imageOnly
    chooserButton.title = ""                         // NSButton's default title would draw over the chevron
    chooserButton.setAccessibilityLabelWithCell(LittleArktCopy.chooseSpace)
    chooserButton.setAccessibilityHelpWithCell("Command-Option-O")
    chooserButton.toolTip = LittleArktCopy.chooseSpace
    chooserButton.setAccessibilityIdentifier(AXID.LittleArkt.chooser)
    split.wantsLayer = true
    split.layer?.cornerRadius = LittleArktSegmentButton.cornerRadius
    split.layer?.cornerCurve = .continuous
    split.layer?.masksToBounds = true
    divider.addSublayer(dividerLine)
    split.layer?.addSublayer(divider)
    split.addSubview(openButton)
    split.addSubview(chooserButton)
    for view in [lockView, hostLabel, mediaSign, copyButton, split] as [NSView] { addSubview(view) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var wantsUpdateLayer: Bool { true }

  /// The host, its full URL as help and tooltip, and the primary action's label and swatch. `securityNote`: page info's
  /// words for a connection that is not secure. The bar draws no sign for it, so VoiceOver reads it before the host, in
  /// the text's value as in the address bar.
  func configure(host: String, fullURL: String, secure: Bool, securityNote: String? = nil,
                 mediaUse: TabMediaUse = [], openLabel: String, openHelp: String, accent: Bool, swatch: [RGBA]) {
    site = SiteText(hostOrAddress: host)
    hostLabel.stringValue = host
    hostLabel.toolTip = fullURL
    lockView.isHidden = !secure
    mediaSign.use = mediaUse
    hostLabel.setAccessibilityValueWithCell([securityNote, host, mediaUse.spoken].compactMap { $0 }
      .joined(separator: ", "))
    hostLabel.setAccessibilityHelpWithCell(fullURL)
    openButton.title = openLabel
    openButton.setAccessibilityHelpWithCell(openHelp)
    openButton.toolTip = openHelp
    usesAccent = accent
    swatchColors = swatch
    openButton.image = accent && !swatch.isEmpty ? Self.swatchImage(swatch) : nil
    needsDisplay = true
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let height = bounds.height
    let y = ((height - Self.controlHeight) / 2).rounded()
    let openWidth = openButton.contentWidth + 2 * ControlStyle.normal.padding
    let chooserWidth = Self.controlHeight
    let splitWidth = openWidth + 1 + chooserWidth
    let splitX = bounds.maxX - Self.rightInset - splitWidth
    split.frame = CGRect(x: splitX, y: y, width: splitWidth, height: Self.controlHeight)
    openButton.frame = CGRect(x: 0, y: 0, width: openWidth, height: Self.controlHeight)
    chooserButton.frame = CGRect(x: openWidth + 1, y: 0, width: chooserWidth, height: Self.controlHeight)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    divider.frame = CGRect(x: openWidth, y: 0, width: 1, height: Self.controlHeight)
    dividerLine.frame = divider.bounds
    CATransaction.commit()
    copyButton.frame = CGRect(x: splitX - Self.gap - Self.controlHeight, y: y, width: Self.controlHeight,
                              height: Self.controlHeight)
    lockView.frame = CGRect(x: Self.hostX, y: ((height - 12) / 2).rounded(), width: 12, height: 12)
    let labelX = lockView.isHidden ? Self.hostX : lockView.frame.maxX + 7
    let labelHeight = ceil(hostLabel.intrinsicContentSize.height)
    var labelEnd = copyButton.frame.minX - 8
    if !mediaSign.use.isEmpty {
      let name = site.nameWidths(font: ShellType.bodyEmphasis.font)
      let detail = MediaUseSign.detail(of: mediaSign.use, room: labelEnd - labelX, space: 8, whole: name.whole,
                                       least: name.least) ?? .dot
      labelEnd = mediaSign.place(maxX: labelEnd, midY: height / 2, detail) - 8
    }
    let labelWidth = max(0, labelEnd - labelX)
    hostLabel.frame = CGRect(x: labelX, y: ((height - labelHeight) / 2).rounded(), width: labelWidth,
                             height: labelHeight)
    let shown = labelWidth > 0 ? site.fitted(width: labelWidth, font: ShellType.bodyEmphasis.font) : site.text
    if hostLabel.stringValue != shown { hostLabel.stringValue = shown }
  }

  override func updateLayer() {
    let flavor = ThemeFlavor(appearance: effectiveAppearance)
    let kind: ArchivePillButton.Style = usesAccent ? .primary : .neutral
    func fill(hovering: Bool = false, pressing: Bool = false) -> RGBA {
      ControlStyle.fill(kind, hovering: hovering, pressing: pressing, enabled: true)?.resolve(flavor) ?? .black(0)
    }
    let text = ControlStyle.text(kind, hovering: false, pressing: false, enabled: true).resolve(flavor)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    let edge = ControlStyle.increaseContrast()
    split.layer?.borderWidth = edge ? 1 : 0
    split.layer?.borderColor = AlertTokens.increasedContrastEdge.resolve(flavor).cgColor
    // The segments bring their own fill, so a hovered step never lies on another one; the divider between them has the
    // fill at rest under its line, or the window would show through.
    var line = text
    line.alpha = usesAccent ? 0.24 : 0.10
    divider.backgroundColor = fill().cgColor
    dividerLine.backgroundColor = line.cgColor
    CATransaction.commit()
    for button in [openButton, chooserButton] {
      // The ring sits on the segment's fill: on the main button it takes the text's tone, the other flavor's ink; on
      // the quiet fill it follows the window.
      button.keyboardFocusRing.flavor = usesAccent ? (flavor == .light ? .dark : .light) : nil
      button.textColor = text.littleArktColor
      button.setFills(rest: fill(), hovered: fill(hovering: true), pressed: fill(pressing: true))
    }
    mediaSign.flavor = flavor
    hostLabel.textColor = ShellTokens.primaryText.resolve(flavor).littleArktColor
    lockView.contentTintColor = ShellTokens.secondaryText.resolve(flavor).littleArktColor
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }

  /// The target Space's theme as a 10 pt swatch with 3 pt corners and a hairline (the prototype's `.sw`).
  static func swatchImage(_ colors: [RGBA]) -> NSImage {
    NSImage(size: NSSize(width: 10, height: 10), flipped: false) { swatch in
      let path = ControlStyle.bezier(in: swatch.insetBy(dx: 0.25, dy: 0.25), corner: 3)
      let stops = colors.count == 1 ? [colors[0], colors[0]] : colors
      NSGradient(colors: stops.map { NSColor(cgColor: $0.cgColor) ?? .clear })?.draw(in: path, angle: -45)
      NSColor.black.withAlphaComponent(0.25).setStroke()
      path.lineWidth = 0.5
      path.stroke()
      return true
    }
  }
}

// MARK: - Controls

/// One segment of the split button: its own fill, one step stronger under the pointer and while pressed, and a 0.97
/// press scale (feedback, `firmFast`). The split clips its segments, so the ink focus ring is drawn inside the segment
/// (#687).
@MainActor
final class LittleArktSegmentButton: NSButton {
  /// The split button's radius; the segment's focus ring follows it.
  static let cornerRadius = ControlStyle.normal.corner
  static let labelFont = NSFont.systemFont(ofSize: ControlStyle.normal.fontSize, weight: .semibold)
  var textColor: NSColor = .labelColor { didSet { applyTitleColor() } }
  /// Shown while the segment has keyboard focus, on its edge; the bar sets its tone.
  private(set) lazy var keyboardFocusRing = KeyboardFocusRingView.attach(inside: self, radius: Self.cornerRadius)
  private(set) var restFill: RGBA?
  private(set) var hoverFill: RGBA?
  private(set) var pressedFill: RGBA?
  private var hovering = false { didSet { refreshFill() } }
  private var tracking: NSTrackingArea?

  override class var cellClass: AnyClass? {
    get { LittleArktSegmentCell.self }
    set { super.cellClass = newValue }
  }

  /// The swatch, the gap and the label, without the padding at both ends.
  var contentWidth: CGFloat {
    let label = ceil(attributedTitle.size().width)
    return image.map { $0.size.width + LittleArktSegmentCell.gap + label } ?? label
  }

  override init(frame: NSRect) {
    super.init(frame: frame)
    isBordered = false
    bezelStyle = .shadowlessSquare
    wantsLayer = true
    setButtonType(.momentaryChange)
    focusRingType = .none
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var title: String { didSet { applyTitleColor() } }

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

  override var mouseDownCanMoveWindow: Bool { false }
  /// The window's one action works on the first click, also while another window is key.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  /// The glyph takes the text tone even without a title: the chooser segment is its chevron alone (#734).
  private func applyTitleColor() {
    contentTintColor = textColor
    guard !title.isEmpty else { return }
    attributedTitle = NSAttributedString(string: title, attributes: [
      .font: font ?? Self.labelFont, .foregroundColor: textColor,
    ])
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                              owner: self)
    addTrackingArea(area)
    tracking = area
  }

  override func mouseEntered(with event: NSEvent) { hovering = true }
  override func mouseExited(with event: NSEvent) { hovering = false }

  override func mouseDown(with event: NSEvent) {
    press(true)
    super.mouseDown(with: event)                 // tracks until mouse up and sends the action
    press(false)
  }

  /// The pressed fill and a 0.97 scale about the center (AppKit keeps the layer's anchor at its corner), on a
  /// `firmFast` spring from wherever the last press left it.
  private func press(_ down: Bool) {
    guard let layer else { return }
    layer.backgroundColor = (down ? pressedFill : (hovering ? hoverFill : restFill))?.cgColor
    let target = centeredScale(down && !ArchiveMotion.reduceMotion() ? ControlStyle.pressScale : 1)
    let current = layer.presentation()?.transform ?? layer.transform
    let p = SpringPreset.firmFast.parameters
    let spring = CASpringAnimation(keyPath: "transform")
    spring.mass = p.mass
    spring.stiffness = p.stiffness
    spring.damping = p.damping
    spring.fromValue = NSValue(caTransform3D: current)
    spring.toValue = NSValue(caTransform3D: target)
    spring.duration = max(p.settlingDuration(), spring.settlingDuration)
    layer.transform = target
    layer.add(spring, forKey: "press")
  }

  private func centeredScale(_ scale: CGFloat) -> CATransform3D {
    let t = CATransform3DMakeTranslation(bounds.width * (1 - scale) / 2, bounds.height * (1 - scale) / 2, 0)
    return CATransform3DScale(t, scale, scale, 1)
  }

  private func refreshFill() {
    layer?.backgroundColor = (hovering ? hoverFill : restFill)?.cgColor
  }

  func setFills(rest: RGBA, hovered: RGBA, pressed: RGBA) {
    restFill = rest
    hoverFill = hovered
    pressedFill = pressed
    refreshFill()
  }
}

/// Puts a swatch at the button's padding and the label right after it: AppKit draws the image at the segment's edge,
/// under the focus ring (#687), and centers the label in what is left.
@MainActor
final class LittleArktSegmentCell: NSButtonCell {
  static let gap: CGFloat = 6

  override func imageRect(forBounds rect: NSRect) -> NSRect {
    guard !title.isEmpty, let size = image?.size else { return super.imageRect(forBounds: rect) }
    let x = isRightToLeft ? rect.maxX - ControlStyle.normal.padding - size.width : rect.minX + ControlStyle.normal.padding
    return NSRect(x: x, y: rect.midY - size.height / 2, width: size.width, height: size.height)
  }

  override func titleRect(forBounds rect: NSRect) -> NSRect {
    var title = super.titleRect(forBounds: rect)
    guard !self.title.isEmpty, image != nil else { return title }
    let swatch = imageRect(forBounds: rect)
    title.size.width = ceil(attributedTitle.size().width)
    title.origin.x = isRightToLeft ? swatch.minX - Self.gap - title.width : swatch.maxX + Self.gap
    return title
  }

  private var isRightToLeft: Bool { controlView?.userInterfaceLayoutDirection == .rightToLeft }
}

/// The bar's icon button (Copy Link).
@MainActor
final class LittleArktIconButton: ShellIconButton {
  init(symbol: String, label: String) {
    super.init(frame: .zero)
    size = .normal
    hoverScope = .activeInActiveApp
    setNameAndToolTip(label)
    symbolName = symbol
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

extension RGBA {
  /// The token as an `NSColor`, for text and symbol tints.
  var littleArktColor: NSColor { NSColor(cgColor: cgColor) ?? .labelColor }
}
