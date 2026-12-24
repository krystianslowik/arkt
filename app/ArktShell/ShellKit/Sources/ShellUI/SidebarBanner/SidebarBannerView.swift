import AppKit
import Motion

/// The sidebar banner (design/sidebar-banner, direction B): one 34 pt row shaped like a tab row, above the bottom bar.
/// An update shows its glyph, "Update" and a small Restart pill; an announcement shows its title on one truncated line
/// and a chevron, and a click opens the popover. Hovering shows an 18 pt close button over the row's top leading
/// corner. A failed save (#1069) looks like an announcement with a warning glyph and without the close button.
///
/// The view's frame is the row's outset by the close button's overhang at the top and leading edges, so the button
/// stays inside the view; only the row (and the close button while shown) take clicks. Nothing here takes focus on its
/// own; with Full Keyboard Access, Tab reaches the close button, Restart and an announcement's row, and the close
/// button shows while it has keyboard focus.
@MainActor
public final class SidebarBannerView: NSView {
  /// The glyphs (SF Symbols): an update's arrow, an announcement's spark, a failed save's warning, the chevron.
  static let updateSymbol = "arrow.down.circle"
  static let announcementSymbol = "sparkle"
  static let saveFailureSymbol = "exclamationmark.triangle"
  static let chevronSymbol = "chevron.right"

  public private(set) var notice: SidebarNotice?
  /// The close button (or VoiceOver's press on it).
  var onDismiss: (@MainActor () -> Void)?
  /// Restart.
  var onAction: (@MainActor () -> Void)?
  /// A click on an announcement row: the popover.
  var onOpen: (@MainActor () -> Void)?
  var flavor: ThemeFlavor = .light { didSet { if flavor != oldValue { restyle() } } }
  /// Reduce Motion for the close button's fade (the container passes the model's).
  var reduceMotion: @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

  /// Where the glyphs come from (tests pass their own cache to count what is drawn).
  var symbols = SymbolImageCache.shared { didSet { closeButton.symbols = symbols } }

  let row = SidebarBannerRowView(frame: .zero)
  let glyph = SidebarBannerIconView(frame: .zero)
  let label = makeLabel()
  /// The same text in the dark flavor, drawn ahead on top of `label`: a flip swaps the two labels' opacity instead of
  /// laying out and drawing the text (#1038; `URLBarView` does the same).
  let darkLabel = makeLabel()
  private var labels: [NSTextField] { [label, darkLabel] }

  private static func makeLabel() -> NSTextField {
    let label = NSTextField(labelWithString: "")
    label.lineBreakMode = .byTruncatingTail
    label.usesSingleLineMode = true
    label.cell?.isScrollable = false
    label.cell?.truncatesLastVisibleLine = true
    label.maximumNumberOfLines = 1
    label.setAccessibilityElement(false)
    label.cell?.setAccessibilityElement(false)       // AppKit exposes the cell, not the field
    return label
  }
  let restartButton = ArchivePillButton(style: .primary, title: "Restart", metrics: .sidebarBanner)
  let chevron = SidebarBannerIconView(frame: .zero)
  let closeButton = SidebarBannerCloseButton(frame: .zero)
  /// Whether the pointer is over the banner (the close button shows).
  private(set) var isHovered = false
  private(set) var rowLayout: SidebarBannerLayout?
  private var tracking: NSTrackingArea?

  public override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layer?.masksToBounds = false
    isHidden = true
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityIdentifier(AXID.SidebarBanner.root)
    restartButton.setAccessibilityLabel("Restart to update")
    restartButton.setAccessibilityIdentifierWithCell(AXID.SidebarBanner.restart)
    restartButton.target = self
    restartButton.action = #selector(restartPressed(_:))
    closeButton.setAccessibilityLabel("Dismiss notice")
    closeButton.setAccessibilityIdentifierWithCell(AXID.SidebarBanner.dismiss)
    closeButton.target = self
    closeButton.action = #selector(dismissPressed(_:))
    closeButton.onFocusChange = { [weak self] in self?.refreshCloseButton() }
    row.onPress = { [weak self] in self?.rowPressed() }
    row.pill = restartButton
    for view in [glyph, label, darkLabel, restartButton, chevron] as [NSView] { row.addSubview(view) }
    addSubview(row)
    addSubview(closeButton)
    restyle()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  public override var isFlipped: Bool { true }
  public override var mouseDownCanMoveWindow: Bool { false }
  public override var acceptsFirstResponder: Bool { false }

  /// The banner's frame for a row at `rowFrame` (both in the superview).
  static func frame(forRow rowFrame: NSRect) -> NSRect {
    let overhang = SidebarBannerMetrics.closeOverhang
    return NSRect(x: rowFrame.minX - overhang, y: rowFrame.minY - overhang,
                  width: rowFrame.width + overhang, height: rowFrame.height + overhang)
  }

  /// Shows `notice`'s content (no motion; the container animates the banner itself).
  func setNotice(_ notice: SidebarNotice?) {
    guard notice != self.notice else { return }
    self.notice = notice
    guard let notice else { return }
    for (label, flavor) in [(label, ThemeFlavor.light), (darkLabel, .dark)] {
      label.stringValue = notice.rowLabel
      label.toolTip = notice.isUpdate ? nil : notice.title
      label.font = .systemFont(ofSize: notice.wrapsTitle ? SidebarBannerMetrics.wrappedLabelFontSize
                                 : SidebarBannerMetrics.labelFontSize,
                               weight: notice.isUpdate ? .semibold : .regular)
      label.usesSingleLineMode = !notice.wrapsTitle
      label.lineBreakMode = notice.wrapsTitle ? .byWordWrapping : .byTruncatingTail
      label.maximumNumberOfLines = notice.wrapsTitle ? 2 : 1
      label.textColor = ShellTokens.primaryText.resolve(flavor).nsColor()
    }
    restartButton.title = notice.actionTitle ?? "Restart"
    restartButton.isHidden = !notice.isUpdate
    chevron.isHidden = notice.isUpdate
    setAccessibilityLabel(notice.title)
    row.isAnnouncement = !notice.isUpdate
    row.setAccessibilityLabel(notice.isUpdate ? nil : notice.title)
    closeButton.isHidden = !notice.canDismiss
    refreshCloseButton()
    // A notice swapped in place can hide the focused Restart or turn the focused row into one that takes no focus.
    resignFocusInside { $0.isHiddenOrHasHiddenAncestor || !$0.acceptsFirstResponder }
    prepareImages()
    restyle()
    needsLayout = true
  }

  // MARK: Drawing

  /// A light/dark Space switch calls this inside one of its frames (#1038): layer colors and contents only. The glyphs
  /// of both flavors are drawn when the notice is set.
  private func restyle() {
    row.layer?.backgroundColor = ShellTokens.sidebarItemBackground.resolve(flavor).cgColor
    label.alphaValue = flavor == .dark ? 0 : 1
    darkLabel.alphaValue = flavor == .dark ? 1 : 0
    glyph.image = glyphImage(flavor)
    chevron.image = chevronImage(flavor)
    closeButton.flavor = flavor
    restartButton.flavor = flavor
    row.flavor = flavor
  }

  private func glyphImage(_ flavor: ThemeFlavor) -> NSImage {
    let name = switch notice?.kind {
    case .update, nil: Self.updateSymbol
    case .announcement: Self.announcementSymbol
    case .saveFailure: Self.saveFailureSymbol
    }
    return symbols.symbol(name, box: SidebarBannerMetrics.glyphSize, color: ShellTokens.primaryText.resolve(flavor),
                          scale: shellBackingScale)
  }

  private func chevronImage(_ flavor: ThemeFlavor) -> NSImage {
    symbols.symbol(Self.chevronSymbol, box: SidebarBannerMetrics.chevronHeight, weight: .semibold,
                   color: ShellTokens.sidebarForeground.resolve(flavor), scale: shellBackingScale)
  }

  /// Draws the glyphs of both flavors into the cache, so the first flip in a window draws none.
  private func prepareImages() {
    for flavor in [ThemeFlavor.light, .dark] {
      _ = glyphImage(flavor)
      _ = chevronImage(flavor)
      _ = closeButton.glyphImage(flavor)
    }
  }

  public override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    if notice != nil { prepareImages() }
    restyle()
  }

  public override func layout() {
    super.layout()
    let overhang = SidebarBannerMetrics.closeOverhang
    row.frame = NSRect(x: overhang, y: overhang, width: max(0, bounds.width - overhang),
                       height: SidebarBannerMetrics.rowHeight)
    let isUpdate = notice?.isUpdate ?? true
    let wraps = notice?.wrapsTitle ?? false
    let labelWidth = label.attributedStringValue.size().width
    let layout = SidebarBannerLayout(rowWidth: row.bounds.width, isUpdate: isUpdate, labelWidth: labelWidth,
                                     pillWidth: restartButton.intrinsicContentSize.width,
                                     minLabelWidth: wraps ? SidebarBannerMetrics.wrappedLabelMinWidth : 0)
    rowLayout = layout
    glyph.frame = layout.glyph
    let labelHeight = wraps ? wrappedHeight(width: layout.label.width) : ceil(label.intrinsicContentSize.height)
    for label in labels {
      label.frame = NSRect(x: layout.label.minX, y: ((layout.label.height - labelHeight) / 2).rounded(),
                           width: layout.label.width, height: labelHeight)
      label.isHidden = layout.label.width <= 0
    }
    restartButton.frame = layout.pill
    chevron.frame = layout.chevron ?? .zero
    let size = SidebarBannerMetrics.closeSize
    closeButton.frame = NSRect(x: 0, y: 0, width: size, height: size)
  }

  /// The height of the wrapped title at `width`, for as many lines as it needs.
  func wrappedHeight(width: CGFloat) -> CGFloat {
    ceil(label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 10_000)).height ?? 0)
  }

  // MARK: Hit testing and hover

  public override func hitTest(_ point: NSPoint) -> NSView? {
    guard !isHidden, notice != nil, alphaValue > 0 else { return nil }
    let local = convert(point, from: superview)
    if closeButton.isShown, closeButton.frame.contains(local) { return closeButton }
    guard row.frame.contains(local) else { return nil }
    // The close button overlaps the row's corner but takes clicks only while shown.
    return row.hitTest(convert(local, to: row.superview)) ?? row
  }

  public override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                              owner: self)
    addTrackingArea(area)
    tracking = area
  }

  public override func mouseEntered(with event: NSEvent) { setHovered(true) }
  public override func mouseExited(with event: NSEvent) { setHovered(false) }

  /// Shows or hides the close button; it fades in 0.12 s (at once with Reduce Motion).
  func setHovered(_ hovered: Bool) {
    guard hovered != isHovered else { return }
    isHovered = hovered
    refreshCloseButton()
  }

  /// The close button shows while the pointer is over the banner or the button has keyboard focus.
  private func refreshCloseButton() {
    let shown = (isHovered || closeButton.hasKeyboardFocus) && notice?.canDismiss != false
    guard shown != closeButton.isShown else { return }
    closeButton.setShown(shown, animated: window != nil && !reduceMotion())
  }

  // MARK: Motion

  /// Bumped by every entrance and exit; an exit hides the view only while it is the latest.
  private var motionGeneration = 0

  /// The row rises `step.offset` points and fades in.
  func animateIn(_ step: SidebarBannerMotion.Step) {
    motionGeneration &+= 1
    isHidden = false
    guard let layer else { return }
    layer.removeAllAnimations()
    alphaValue = 1
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = 0
    fade.toValue = 1
    fade.duration = step.duration
    fade.timingFunction = step.curve.timingFunction
    layer.add(fade, forKey: "bannerFade")
    if step.offset != 0 {
      // Below its place on screen: down is +y in a flipped superlayer.
      let down: CGFloat = layer.superlayer?.contentsAreFlipped() == true ? 1 : -1
      let rise = CABasicAnimation(keyPath: "transform.translation.y")
      rise.fromValue = step.offset * down
      rise.toValue = 0
      rise.duration = step.duration
      rise.timingFunction = step.curve.timingFunction
      layer.add(rise, forKey: "bannerRise")
    }
  }

  /// Fades out, then hides; `completion` runs when the view is hidden (not when a newer entrance took over).
  func animateOut(_ step: SidebarBannerMotion.Step, completion: @escaping @MainActor () -> Void) {
    motionGeneration &+= 1
    let generation = motionGeneration
    resignFocusInside()                              // no focus ring on a fading banner (Dismiss from the keyboard)
    setHovered(false)
    guard let layer, window != nil else {
      finishOut(generation, completion)
      return
    }
    let from = layer.presentation()?.opacity ?? Float(alphaValue)
    layer.removeAllAnimations()
    alphaValue = 0
    CATransaction.begin()
    CATransaction.setCompletionBlock { [weak self] in
      MainActor.assumeIsolated { self?.finishOut(generation, completion) }
    }
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = from
    fade.toValue = 0
    fade.duration = step.duration
    fade.timingFunction = step.curve.timingFunction
    layer.add(fade, forKey: "bannerFade")
    CATransaction.commit()
  }

  /// Hides at once (no window, or a reset). Keyboard focus inside the banner goes back to the window.
  func hideNow() {
    motionGeneration &+= 1
    resignFocusInside()                              // AppKit does it too when the view hides; not left to that
    setHovered(false)
    layer?.removeAllAnimations()
    alphaValue = 1
    isHidden = true
    notice = nil
  }

  /// Gives keyboard focus back to the window when it is on a view inside the banner that `matches`.
  private func resignFocusInside(where matches: (NSView) -> Bool = { _ in true }) {
    guard let window, let responder = window.firstResponder as? NSView, responder.isDescendant(of: self),
          matches(responder) else { return }
    window.makeFirstResponder(nil)
  }

  private func finishOut(_ generation: Int, _ completion: @MainActor () -> Void) {
    guard generation == motionGeneration else { return }
    hideNow()
    completion()
  }

  // MARK: Actions

  @objc private func restartPressed(_ sender: Any?) { onAction?() }
  @objc private func dismissPressed(_ sender: Any?) { onDismiss?() }

  private func rowPressed() {
    guard notice?.isUpdate == false else { return }
    onOpen?()
  }
}

/// A square glyph of the banner, scaled to fit. A layer shows it, so the other flavor's is one layer property, not
/// `NSImageView`'s layout and display pass (#1038).
@MainActor
final class SidebarBannerIconView: NSView {
  private let glyph = CALayer()
  var image: NSImage? {
    didSet {
      guard image !== oldValue else { return }
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      glyph.contents = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
      CATransaction.commit()
    }
  }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layer?.addSublayer(glyph)
    setAccessibilityElement(false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    let side = min(bounds.width, bounds.height)
    glyph.frame = CGRect(x: ((bounds.width - side) / 2).rounded(.down), y: ((bounds.height - side) / 2).rounded(.up),
                         width: side, height: side)          // on whole points, where `NSImageView` drew it
    CATransaction.commit()
  }
}

/// The banner's row: the tab-row fill, and for an announcement a button (click or VoiceOver press opens the popover).
/// Clicks on its label and glyph land here; the Restart pill keeps its own.
@MainActor
final class SidebarBannerRowView: NSView {
  var onPress: (@MainActor () -> Void)?
  weak var pill: NSView?
  var isAnnouncement = false {
    didSet {
      setAccessibilityElement(isAnnouncement)
      setAccessibilityRole(isAnnouncement ? .button : nil)
      setAccessibilityIdentifier(isAnnouncement ? AXID.SidebarBanner.open : nil)
    }
  }
  /// The banner's flavor, for the focus ring.
  var flavor: ThemeFlavor = .light { didSet { if hasKeyboardFocus { keyboardFocusRing.flavor = flavor } } }
  private var hasKeyboardFocus = false
  /// `ShellTokens.focusRing` around the row while it has keyboard focus.
  private(set) lazy var keyboardFocusRing = KeyboardFocusRingView.attach(outside: self,
                                                                         radius: SidebarBannerMetrics.cornerRadius)

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layer?.cornerRadius = SidebarBannerMetrics.cornerRadius
    layer?.cornerCurve = .continuous
    setAccessibilityElement(false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }

  // An announcement's row is a button: Tab reaches it with Full Keyboard Access, like every button in macOS, and
  // Space or Return opens the popover. A click never gives it focus: the window asks on mouse down, and it says no.
  override var acceptsFirstResponder: Bool {
    Self.acceptsFocus(isAnnouncement: isAnnouncement, during: NSApp.currentEvent?.type)
  }

  /// Focus only for an announcement, and never while a mouse down is being handled.
  static func acceptsFocus(isAnnouncement: Bool, during event: NSEvent.EventType?) -> Bool {
    guard isAnnouncement else { return false }
    switch event {
    case .leftMouseDown?, .rightMouseDown?, .otherMouseDown?: return false
    default: return true
    }
  }
  override var canBecomeKeyView: Bool {
    isAnnouncement && !isHiddenOrHasHiddenAncestor && NSApp.isFullKeyboardAccessEnabled
  }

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

  override func keyDown(with event: NSEvent) {
    switch event.charactersIgnoringModifiers {
    case " ", "\r", "\u{3}": onPress?()
    default: super.keyDown(with: event)
    }
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard let hit = super.hitTest(point) else { return nil }
    if let pill, !pill.isHidden, hit === pill || hit.isDescendant(of: pill) { return hit }
    return self
  }

  override func mouseDown(with event: NSEvent) {}

  override func mouseUp(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    if bounds.contains(point) { onPress?() }
  }

  override func accessibilityPerformPress() -> Bool {
    guard isAnnouncement else { return false }
    onPress?()
    return true
  }
}

/// The 18 pt close button over the row's top leading corner: the brand surface with the overlay shadow, an X in
/// `secondaryText`. Invisible and not hit-tested until the banner is hovered or the button has keyboard focus (Tab with
/// Full Keyboard Access), yet always in the accessibility tree, so VoiceOver can dismiss without a pointer.
@MainActor
final class SidebarBannerCloseButton: NSButton {
  /// A full fade's length (the rows' X).
  static let fadeDuration = SidebarMetrics.closeButtonFadeDuration
  /// A hidden button takes it when it shows (#1038).
  var flavor: ThemeFlavor = .light {
    didSet {
      if isShown { restyle() }
      if hasKeyboardFocus { keyboardFocusRing.flavor = flavor }
    }
  }
  private(set) var isShown = false
  var symbols = SymbolImageCache.shared
  /// Keyboard focus came or went (the banner shows the button while it has it).
  var onFocusChange: (@MainActor () -> Void)?
  private(set) var hasKeyboardFocus = false
  /// `ShellTokens.focusRing` around the disc while it has keyboard focus.
  private(set) lazy var keyboardFocusRing = KeyboardFocusRingView.attach(outside: self,
                                                                         radius: SidebarBannerMetrics.closeSize / 2)

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    isBordered = false
    bezelStyle = .regularSquare
    imagePosition = .imageOnly
    imageScaling = .scaleNone
    focusRingType = .none
    wantsLayer = true
    layer?.masksToBounds = false
    layer?.cornerRadius = SidebarBannerMetrics.closeSize / 2
    alphaValue = 0
    restyle()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var mouseDownCanMoveWindow: Bool { false }
  override var wantsUpdateLayer: Bool { true }
  override func updateLayer() { restyle() }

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
    onFocusChange?()
  }

  private func restyle() {
    guard let layer else { return }
    let shadow = ShellTokens.overlayShadow
    layer.backgroundColor = BrandTokens.surfaceBrand.resolve(flavor).cgColor
    layer.borderColor = ShellTokens.overlayEdge.resolve(flavor).cgColor
    layer.borderWidth = 0.5
    layer.shadowColor = shadow.contactColor.resolve(flavor).cgColor
    layer.shadowOpacity = 1
    layer.shadowRadius = shadow.contactRadius
    layer.shadowOffset = CGSize(width: 0, height: layer.contentsAreFlipped() ? shadow.contactOffsetY
                                                                             : -shadow.contactOffsetY)
    image = glyphImage(flavor)
  }

  func glyphImage(_ flavor: ThemeFlavor) -> NSImage {
    symbols.symbol("xmark", box: 8, weight: .bold, color: ShellTokens.secondaryText.resolve(flavor),
                   scale: shellBackingScale)
  }

  override func layout() {
    super.layout()
    layer?.shadowPath = CGPath(ellipseIn: bounds, transform: nil)
  }

  func setShown(_ shown: Bool, animated: Bool) {
    isShown = shown
    guard let layer else { return }
    if shown { restyle() }
    let target: Float = shown ? 1 : 0
    let from = layer.presentation()?.opacity ?? Float(alphaValue)
    layer.removeAnimation(forKey: "opacity")
    alphaValue = CGFloat(target)
    guard animated else { return }
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = from
    fade.toValue = target
    fade.duration = Self.fadeDuration * Double(abs(target - from))
    fade.timingFunction = MotionCurve.strongEaseOut.timingFunction
    layer.add(fade, forKey: "opacity")
  }
}
