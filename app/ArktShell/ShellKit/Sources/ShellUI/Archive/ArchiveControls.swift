import AppKit
import Motion

// MARK: - Motion

/// The Archive window's two small motions (design section 10), both transform or opacity only.
@MainActor
enum ArchiveMotion {
  /// The strong ease-out of the design system.
  static let easeOut = MotionCurve.strongEaseOut.timingFunction
  /// Press feedback on a text button.
  static let pressDuration: CFTimeInterval = 0.16
  /// The chip strip fades in and out in 150 ms; layout never animates.
  static let fadeDuration: CFTimeInterval = FadeDuration.standard
  /// Test seam and Reduce Motion: AppKit's setting unless overridden.
  static var reduceMotion: @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

  static func animate(_ layer: CALayer, _ keyPath: String, to value: Any, duration: CFTimeInterval) {
    let from = layer.presentation()?.value(forKeyPath: keyPath) ?? layer.value(forKeyPath: keyPath)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.setValue(value, forKeyPath: keyPath)
    CATransaction.commit()
    let animation = CABasicAnimation(keyPath: keyPath)
    animation.fromValue = from
    animation.toValue = value
    animation.duration = duration
    animation.timingFunction = easeOut
    layer.add(animation, forKey: keyPath)
  }

  static func set(_ body: () -> Void) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    body()
    CATransaction.commit()
  }
}

extension NSView {
  /// Light or dark, from the view's effective appearance (the Archive window follows the system).
  var archiveFlavor: ThemeFlavor { ThemeFlavor(appearance: effectiveAppearance) }
}

// MARK: - Text button

/// The one text button (#1196, design/look-2027/README.md), in every window, sheet, bar and row: a soft rectangle whose
/// size, padding, corner and state colors come from `ControlStyle`. A real `NSButton`, so Space, VoiceOver's press and
/// the key view loop work; the cell draws nothing, layers draw the button and `KeyboardFocusRingView` its focus ring
/// (#642). Colors follow the effective appearance, so a host sets `appearance` to choose the flavor (a toast takes its
/// Space theme's), or `flavor`.
@MainActor
class ArchivePillButton: NSButton {
  /// `primary`: the main button, one on a surface, graphite or ivory. `neutral`: every other. `destructive`: red text
  /// on the neutral fill. `plate`: a neutral button on a Space color, which needs a surface of its own. `quiet`: no
  /// fill until the pointer comes.
  enum Style { case primary, neutral, destructive, plate, quiet, quietDestructive }

  typealias Metrics = ControlStyle.Size

  var style: Style { didSet { if style != oldValue { restyle() } } }
  let metrics: Metrics
  /// A key drawn after the title at half strength (the Peek toast's Reopen, #346); nil: none.
  var shortcut: String? { didSet { restyle(); invalidateIntrinsicContentSize() } }
  /// A 1 pt edge in a host's own color (a toast's); nil: the Increase Contrast edge when that is on.
  var edge: RGBA? { didSet { restyle() } }
  private let body: CALayer
  private let label = ControlLabelLayer()
  /// The colors of the last `restyle()`.
  private var drawnFill: RGBA?
  private var drawnTitle: RGBA?
  private(set) var hovering = false
  private(set) var pressing = false
  private var tracking: NSTrackingArea?
  /// The ring's distance: less in a 36 bar.
  var ringGap = ControlStyle.ringGap
  /// `ShellTokens.focusRing` around the button while it has keyboard focus (#642).
  private(set) lazy var keyboardFocusRing = KeyboardFocusRingView.attach(outside: self, radius: metrics.corner,
                                                                         gap: ringGap)
  private var hasKeyboardFocus = false
  /// Only the host's own content shows (a recorder's key caps); the ring follows a key cap's corner.
  var isBare = false {
    didSet {
      guard isBare != oldValue else { return }
      ArchiveMotion.set { body.isHidden = isBare }
      keyboardFocusRing.cornerRadius = (isBare ? ControlStyle.smallCorner : metrics.corner) + ringGap
        + ControlStyle.ringWidth
    }
  }
  /// The host's flavor, for a host that recolors before its appearance changes (the sidebar banner, #275); nil follows
  /// the appearance.
  var flavor: ThemeFlavor? {
    didSet {
      guard flavor != oldValue else { return }
      if drawnFill != displayedFill || drawnTitle != displayedTitleColor { restyle() }
      if hasKeyboardFocus { keyboardFocusRing.flavor = flavor }
    }
  }

  init(style: Style, title: String, metrics: Metrics = ControlStyle.normal) {
    self.style = style
    self.metrics = metrics
    body = style == .plate ? ShadowPathLayer() : CALayer()
    super.init(frame: .zero)
    let cell = ArchivePillCell()
    cell.owner = self
    self.cell = cell
    self.title = title
    isBordered = false
    bezelStyle = .regularSquare
    setButtonType(.momentaryChange)
    focusRingType = .none
    wantsLayer = true
    layer?.masksToBounds = false
    ControlStyle.round(body, corner: metrics.corner)
    body.addSublayer(label)
    layer?.addSublayer(body)
    restyle()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var title: String { didSet { restyle(); invalidateIntrinsicContentSize() } }
  /// The opacity while enabled: 0 for a button that shows only under the pointer. `alphaValue` would not last, the
  /// style sets the layer's opacity.
  var enabledOpacity: Float = 1 { didSet { if enabledOpacity != oldValue { restyle() } } }
  /// The opacity while disabled; Settings dims the whole row control itself and sets 1.
  var disabledOpacity = ControlStyle.offOpacity { didSet { restyle() } }
  override var isEnabled: Bool { didSet { restyle() } }
  override var mouseDownCanMoveWindow: Bool { false }
  override var wantsUpdateLayer: Bool { true }

  override func becomeFirstResponder() -> Bool {
    let became = super.becomeFirstResponder()
    if became { setKeyboardFocus(true) }
    return became
  }

  override func resignFirstResponder() -> Bool {
    let resigned = super.resignFirstResponder()
    if resigned { setKeyboardFocus(false) }
    return resigned
  }

  private func setKeyboardFocus(_ focused: Bool) {
    hasKeyboardFocus = focused
    keyboardFocusRing.flavor = flavor
    keyboardFocusRing.setFocused(focused)
  }

  override func updateLayer() { restyle() }

  private var isQuiet: Bool { style == .quiet || style == .quietDestructive }
  /// The title is a value, such as a recorded shortcut, not an action: it has the pickers' regular weight.
  var showsValue: Bool { false }
  var titleFont: NSFont {
    .systemFont(ofSize: metrics.fontSize, weight: showsValue ? .regular : isQuiet ? .medium : .semibold)
  }

  private var displayedTitle: NSAttributedString {
    let color = displayedTitleColor.nsColor()
    let text = NSMutableAttributedString(string: title, attributes: [.font: titleFont, .foregroundColor: color])
    if let shortcut {
      text.append(NSAttributedString(string: " " + shortcut, attributes: [
        .font: NSFont.systemFont(ofSize: metrics.fontSize, weight: .medium),
        .foregroundColor: color.withAlphaComponent(0.5),
      ]))
    }
    return text
  }

  /// The drawn title, the key included (tests).
  var displayedTitleText: String { displayedTitle.string }

  /// The title color the label layer holds now, not the one the appearance would give (tests).
  var drawnTitleColor: NSColor? {
    guard let text = label.text, text.length > 0 else { return nil }
    return text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
  }

  override var intrinsicContentSize: NSSize {
    let width = ceil(displayedTitle.size().width) + 2 * metrics.padding
    return NSSize(width: max(width, isQuiet ? 0 : metrics.minWidth), height: metrics.height)
  }

  /// The blank cell knows nothing of the padding.
  override func sizeToFit() { setFrameSize(intrinsicContentSize) }

  private var drawnFlavor: ThemeFlavor { flavor ?? archiveFlavor }

  /// The fill drawn now, for tests; clear for a quiet button at rest.
  var displayedFill: RGBA {
    let flavor = drawnFlavor
    let fill = ControlStyle.fill(style, hovering: hovering, pressing: pressing, enabled: isEnabled)?.resolve(flavor)
      ?? .black(0)
    guard style == .plate, isEnabled, let over = overPlate else { return fill }
    return BrandTokens.composite(over, over: fill)
  }

  /// The step over a plate.
  private var overPlate: RGBA? {
    ControlStyle.plateOverlay(hovering: hovering, pressing: pressing)?.resolve(drawnFlavor)
  }

  var displayedTitleColor: RGBA {
    ControlStyle.text(style, hovering: hovering, pressing: pressing, enabled: isEnabled).resolve(drawnFlavor)
  }

  private func restyle(fading: Bool = false) {
    let fill = displayedFill
    drawnFill = fill
    drawnTitle = displayedTitleColor
    let edge = edge ?? (fill.alpha > 0 && ControlStyle.increaseContrast()
      ? AlertTokens.increasedContrastEdge.resolve(drawnFlavor) : nil)
    if fading, window != nil {
      ArchiveMotion.animate(body, "backgroundColor", to: fill.cgColor, duration: ControlStyle.hoverDuration)
    } else {
      body.removeAnimation(forKey: "backgroundColor")
    }
    ArchiveMotion.set {
      body.backgroundColor = fill.cgColor
      body.borderColor = edge?.cgColor
      body.borderWidth = edge == nil ? 0 : 1
      if style == .plate {
        body.shadowColor = CGColor(gray: 0, alpha: 1)
        body.shadowOpacity = 0.16
        body.shadowRadius = 1
        body.shadowOffset = CGSize(width: 0, height: layer?.contentsAreFlipped() == true ? 1 : -1)
      }
      layer?.opacity = isEnabled ? enabledOpacity : disabledOpacity
      drawLabel()
    }
  }

  private func drawLabel() {
    let scale = shellBackingScale
    label.show(displayedTitle, in: bounds.size, x: nil, inset: min(ControlStyle.gap, metrics.padding / 2),
               baseline: ControlStyle.baseline(height: bounds.height, capHeight: titleFont.capHeight, scale: scale),
               scale: scale)
  }

  override func layout() {
    super.layout()
    ArchiveMotion.set {
      body.bounds = bounds
      body.position = CGPoint(x: bounds.midX, y: bounds.midY)
      drawLabel()
    }
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    restyle()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    restyle()
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    guard tracking == nil else { return }       // `.inVisibleRect` follows the frame; added once
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                              owner: self)
    addTrackingArea(area)
    tracking = area
  }

  override func mouseEntered(with event: NSEvent) { setHovering(true) }
  override func mouseExited(with event: NSEvent) { setHovering(false) }

  /// A button that hides under the pointer gets no exit.
  override func viewDidHide() {
    super.viewDidHide()
    setHovering(false)
  }

  func setHovering(_ now: Bool) {
    guard now != hovering else { return }
    hovering = now
    restyle(fading: true)
  }

  /// Follows the cell's highlight while the pointer is down: the pressed fill at once, and a small scale (Reduce Motion
  /// keeps the fill only).
  fileprivate func setPressed(_ pressed: Bool) {
    guard isEnabled || !pressed, pressed != pressing else { return }
    pressing = pressed
    restyle()
    let scale = pressed && !ArchiveMotion.reduceMotion() ? ControlStyle.pressScale : 1
    guard body.transform.m11 != scale else { return }
    ArchiveMotion.animate(body, "transform", to: NSValue(caTransform3D: CATransform3DMakeScale(scale, scale, 1)),
                          duration: ArchiveMotion.pressDuration)
  }

  override func keyDown(with event: NSEvent) {
    if event.charactersIgnoringModifiers == " " {
      performClick(nil)
      return
    }
    super.keyDown(with: event)
  }
}

/// Draws nothing and reports highlight changes to its button.
@MainActor
final class ArchivePillCell: NSButtonCell {
  weak var owner: ArchivePillButton?

  override var isHighlighted: Bool {
    didSet { owner?.setPressed(isHighlighted) }
  }

  /// AppKit's own tracking and `NSButton.highlight(_:)` go past the property.
  override func highlight(_ flag: Bool, withFrame cellFrame: NSRect, in controlView: NSView) {
    super.highlight(flag, withFrame: cellFrame, in: controlView)
    owner?.setPressed(flag)
  }

  override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {}
}

// MARK: - Quiet button

/// A quiet text button (Clear Archive..., Clear Filters, Site Settings): no fill until the pointer comes. Its text
/// starts `textInset` inside its frame, so a host that lines the text up with other text moves the frame out by that.
@MainActor
final class ArchiveLinkButton: ArchivePillButton {
  enum Style { case secondary, destructive }

  var textInset: CGFloat { metrics.padding }

  /// `fontSize` 12: the small button; 13: the normal one.
  init(style: Style, title: String, fontSize: CGFloat = 12) {
    super.init(style: style == .destructive ? .quietDestructive : .quiet, title: title,
               metrics: fontSize > ControlStyle.small.fontSize ? ControlStyle.normal : ControlStyle.small)
    nameAfterTitle()
  }

  override var title: String { didSet { nameAfterTitle() } }

  /// Not on every restyle: a hover would take back a longer name the owner gave ("Remove Notes", #1114).
  private func nameAfterTitle() {
    setAccessibilityLabelWithCell(title.replacingOccurrences(of: "...", with: ""))
  }
}

// MARK: - Filter button

/// The filter button at the trailing edge of the title bar; while any filter is on it stays lit.
@MainActor
final class ArchiveFilterButton: ShellIconButton {
  var isActive: Bool {
    get { isLit }
    set { isLit = newValue }
  }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    size = ControlStyle.large
    symbolName = "line.3.horizontal.decrease"
    restyle()
  }
}

// MARK: - Search field

/// The search field, drawn like the sidebar's address field rather than a stock bezel: 32 high, its corner by its
/// height, `controlFill0`, a 14 pt magnifier at 10 leading, 13 pt text, and the system focus ring around it.
@MainActor
final class ArchiveSearchField: NSSearchField {
  /// The placeholder text.
  var placeholder = "Search Archive" { didSet { restyle() } }
  /// The x: a button of ours in place of the system's, so it lights up under the pointer and while pressed like every
  /// other close button. Shown while there is text. Esc does the same from the keyboard, so Tab passes it.
  let clearButton = ShellIconButton(symbol: "xmark", label: "Clear Search", size: ArchiveSearchFieldCell.clear)

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    let cell = ArchiveSearchFieldCell(textCell: "")
    cell.cancelButtonCell = nil
    cell.isEditable = true
    cell.isScrollable = true
    cell.usesSingleLineMode = true
    cell.wraps = false
    cell.sendsWholeSearchString = false
    cell.sendsSearchStringImmediately = true
    self.cell = cell
    isBezeled = false
    isBordered = false
    drawsBackground = false
    focusRingType = .default
    font = ShellType.body.font
    clearButton.refusesFirstResponder = true
    clearButton.target = self
    clearButton.action = #selector(clearPressed(_:))
    clearButton.isHidden = true
    clearButton.frame = ArchiveSearchFieldCell.clearRect(in: bounds)
    addSubview(clearButton)
    for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
      NotificationCenter.default.addObserver(self, selector: #selector(undoneOrRedone(_:)), name: name, object: nil)
    }
    restyle()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var mouseDownCanMoveWindow: Bool { false }

  override var stringValue: String { didSet { showClearButtonWithText() } }
  override var isEnabled: Bool { didSet { clearButton.isEnabled = isEnabled } }

  override func textDidChange(_ notification: Notification) {
    super.textDidChange(notification)
    showClearButtonWithText()
  }

  /// AppKit changes the text on Undo and Redo without `textDidChange`. Every undo manager reports here: only the one
  /// of this field's editor counts.
  @objc private func undoneOrRedone(_ notification: Notification) {
    guard let manager = currentEditor()?.undoManager, manager === notification.object as? UndoManager else { return }
    showClearButtonWithText()
  }

  private func showClearButtonWithText() { clearButton.isHidden = stringValue.isEmpty }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    clearButton.frame = ArchiveSearchFieldCell.clearRect(in: bounds)
  }

  /// Empties the field as typing would: the delegate hears of it, Undo brings the text back, and the field has focus.
  @objc private func clearPressed(_ sender: Any?) {
    if currentEditor() == nil { window?.makeFirstResponder(self) }
    guard let editor = currentEditor() as? NSTextView else { return }
    // Its own step: Undo brings the text back instead of taking the typing with it.
    editor.breakUndoCoalescing()
    editor.insertText("", replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
  }

  func restyle() {
    let flavor = archiveFlavor
    let scale = window?.backingScaleFactor ?? 2
    textColor = ShellTokens.primaryText.resolve(flavor).nsColor()
    placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [
      .font: ShellType.body.font, .foregroundColor: ShellTokens.secondaryText.resolve(flavor).nsColor(),
    ])
    guard let cell = cell as? ArchiveSearchFieldCell else { return }
    cell.fill = ShellTokens.controlFill0.resolve(flavor)
    cell.edge = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
      ? ArchiveTokens.increasedContrastEdge.resolve(flavor) : nil
    cell.searchButtonCell?.image = SymbolImageCache.shared.symbol(
      "magnifyingglass", box: 14, color: ShellTokens.controlIcon.resolve(flavor), scale: scale)
    cell.searchButtonCell?.alternateImage = nil
    clearButton.restyle()
    needsDisplay = true
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    restyle()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    restyle()
  }
}

@MainActor
final class ArchiveSearchFieldCell: NSSearchFieldCell {
  var fill = RGBA.black(0.05)
  private static let leading: CGFloat = 10
  private static let glyph: CGFloat = 14
  private static let glyphToText: CGFloat = 7
  /// The x: 24 high like every small icon button, as far from the field's end as from its top.
  static let clear: ControlStyle.Size = {
    var size = ControlStyle.small
    size.icon = glyph
    return size
  }()

  static func clearRect(in rect: NSRect) -> NSRect {
    let side = clear.height, inset = ((rect.height - side) / 2).rounded()
    return NSRect(x: rect.maxX - inset - side, y: rect.minY + inset, width: side, height: side)
  }

  /// Increase Contrast: a 1 pt edge around the field.
  var edge: RGBA?

  override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
    fill.nsColor().setFill()
    let corner = ControlStyle.fieldCorner(height: cellFrame.height)
    ControlStyle.bezier(in: cellFrame, corner: corner).fill()
    if let edge {
      edge.nsColor().setStroke()
      let path = ControlStyle.bezier(in: cellFrame.insetBy(dx: 0.5, dy: 0.5), corner: corner - 0.5)
      path.lineWidth = 1
      path.stroke()
    }
    drawInterior(withFrame: cellFrame, in: controlView)
  }

  override func drawFocusRingMask(withFrame cellFrame: NSRect, in controlView: NSView) {
    ControlStyle.bezier(in: cellFrame, corner: ControlStyle.fieldCorner(height: cellFrame.height)).fill()
  }

  override func focusRingMaskBounds(forFrame cellFrame: NSRect, in controlView: NSView) -> NSRect { cellFrame }

  override func searchButtonRect(forBounds rect: NSRect) -> NSRect {
    NSRect(x: rect.minX + Self.leading, y: rect.minY + ((rect.height - Self.glyph) / 2).rounded(),
           width: Self.glyph, height: Self.glyph)
  }

  /// One text line, vertically centered between the magnifier and the clear button.
  override func searchTextRect(forBounds rect: NSRect) -> NSRect {
    let x = rect.minX + Self.leading + Self.glyph + Self.glyphToText
    let lineHeight = ceil((font ?? ShellType.body.font).boundingRectForFont.height)
    let height = min(rect.height, lineHeight)
    return NSRect(x: x, y: rect.minY + ((rect.height - height) / 2).rounded(),
                  width: max(0, Self.clearRect(in: rect).minX - x), height: height)
  }

  override func drawingRect(forBounds rect: NSRect) -> NSRect { searchTextRect(forBounds: rect) }

  /// VoiceOver reads a field by its cell, which knows nothing of a view inside the field: the x is named here.
  override func accessibilityClearButton() -> Any? {
    guard let button = (controlView as? ArchiveSearchField)?.clearButton, !button.isHidden else { return nil }
    return NSAccessibility.unignoredDescendant(of: button)
  }

  override func accessibilityChildren() -> [Any]? {
    (super.accessibilityChildren() ?? []) + [accessibilityClearButton()].compactMap { $0 }
  }

  /// The field editor sits where the text is drawn, between the magnifier and the clear button.
  override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?,
                     event: NSEvent?) {
    super.edit(withFrame: searchTextRect(forBounds: rect), in: controlView, editor: textObj, delegate: delegate,
               event: event)
  }

  override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?,
                       start selStart: Int, length selLength: Int) {
    super.select(withFrame: searchTextRect(forBounds: rect), in: controlView, editor: textObj, delegate: delegate,
                 start: selStart, length: selLength)
  }
}
