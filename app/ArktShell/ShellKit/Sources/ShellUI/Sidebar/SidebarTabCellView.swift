import AppKit
import Carbon.HIToolbox
import EngineAPI
import Motion

/// Favicon (16 pt at x 10), title (14 pt medium at x 34), the audio button of a page that plays or is muted (#364)
/// and the hover close (X) button at the trailing edge (GS-043). Frames set in `layout()`; no constraints.
@MainActor
public final class SidebarTabCellView: NSTableCellView, NSTextFieldDelegate {
  public static let reuseIdentifier = NSUserInterfaceItemIdentifier("SidebarTabCellView")

  public let faviconView = NSImageView()
  public let titleField = NSTextField(labelWithString: "")
  /// Shown while the row is hovered and the row has a close action; it is hidden (so neither hit-tested nor in the
  /// accessibility tree) otherwise. Reading it makes it: most rows of a new window are never hovered (#838), so code
  /// that only wants a button that is there uses `madeCloseButton`.
  public var closeButton: HoverCloseButton { madeCloseButton ?? makeCloseButton() }
  private var madeCloseButton: HoverCloseButton?
  /// The page's sound (#364): shown while it plays or is muted, left of the X's slot so the hover X never moves it.
  /// A click mutes or unmutes. Reading it makes it, as the X.
  public var audioButton: HoverCloseButton { madeAudioButton ?? makeAudioButton() }
  private var madeAudioButton: HoverCloseButton?
  /// Where a click on the X or the audio button goes; set by the outline controller.
  private weak var buttonTarget: AnyObject?
  private var closeSelector: Selector?
  private var audioSelector: Selector?
  public private(set) var audio: TabAudio = .silent
  /// The page's camera, microphone and screen sign (#117), at the row's end or left of the buttons that show. Made
  /// for the first page that uses one.
  private(set) var mediaSign: MediaUseSign?

  /// What the X does for this row; nil (folders) never shows it.
  public private(set) var closeAction: RowCloseAction?
  /// Whether the X is shown or fading in (the row is hovered and there is a close action).
  public private(set) var isCloseButtonShown = false
  private var flavor: ThemeFlavor = .light

  public override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    identifier = Self.reuseIdentifier
    faviconView.imageScaling = .scaleProportionallyUpOrDown
    faviconView.autoresizingMask = []
    titleField.font = .systemFont(ofSize: SidebarMetrics.titleFontSize, weight: .medium)
    titleField.lineBreakMode = .byTruncatingTail
    titleField.maximumNumberOfLines = 1
    titleField.cell?.truncatesLastVisibleLine = true
    titleField.autoresizingMask = []
    addSubview(faviconView)
    addSubview(titleField)
    // The row's proxy lists this cell as its one child (#269); the title and the X sit under it.
    setAccessibilityElement(true)
    setAccessibilityRole(.cell)
    imageView = faviconView
    textField = titleField
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  // MARK: Buttons

  func setButtonActions(target: AnyObject, close: Selector, audio: Selector) {
    buttonTarget = target
    closeSelector = close
    audioSelector = audio
    madeCloseButton?.target = target
    madeCloseButton?.action = close
    madeAudioButton?.target = target
    madeAudioButton?.action = audio
  }

  private func makeCloseButton() -> HoverCloseButton {
    let button = HoverCloseButton()
    madeCloseButton = button
    button.setAccessibilityIdentifierWithCell(AXID.Sidebar.rowClose)
    button.target = buttonTarget
    button.action = closeSelector
    styleCloseButton()
    labelCloseButton()
    button.frame = closeButtonFrame
    addSubview(button, positioned: .above, relativeTo: madeAudioButton ?? titleField)
    return button
  }

  private func makeAudioButton() -> HoverCloseButton {
    let button = HoverCloseButton()
    madeAudioButton = button
    button.setAccessibilityIdentifierWithCell(AXID.Sidebar.rowAudio)
    button.fadeDuration = SidebarMetrics.audioButtonFadeDuration
    button.target = buttonTarget
    button.action = audioSelector
    styleAudioButton()
    button.frame = audioButtonFrame
    addSubview(button, positioned: .above, relativeTo: titleField)      // before the X, for VoiceOver's order
    return button
  }

  private func styleCloseButton() {
    madeCloseButton?.iconFlavor = flavor
  }

  private func labelCloseButton() {
    madeCloseButton?.setNameAndToolTip(closeAction?.tooltip)
  }

  private func styleAudioButton() {
    guard let button = madeAudioButton else { return }
    button.iconFlavor = flavor
    if let symbol = audio.symbolName { button.symbolName = symbol }
    button.toolTip = audio.tooltip
    button.setAccessibilityLabelWithCell(audio.toggleTitle)
  }

  private var closeButtonFrame: NSRect {
    let box = SidebarMetrics.closeButtonSize
    return NSRect(x: bounds.width - SidebarMetrics.closeButtonTrailing - box, y: ((bounds.height - box) / 2).rounded(),
                  width: box, height: box)
  }

  private var audioButtonFrame: NSRect {
    let box = SidebarMetrics.audioButtonSize
    return NSRect(x: closeButtonFrame.minX - SidebarMetrics.audioButtonGap - box,
                  y: ((bounds.height - box) / 2).rounded(), width: box, height: box)
  }

  /// Opacity of a row's favicon and title while its close is held (week-3 Decision 11). [I]
  public static let closingAlpha: CGFloat = 0.45

  /// True while the row's page close waits on a leave-site prompt; the row is dimmed, without an animation (the
  /// state follows Cmd-W or a click, and the prompt itself is the feedback).
  public private(set) var isClosing = false

  public func configure(title: String, image: NSImage, flavor: ThemeFlavor, closeAction: RowCloseAction? = nil,
                        isClosing: Bool = false, audio: TabAudio = .silent, mediaUse: TabMediaUse = []) {
    if isClosing != self.isClosing {
      self.isClosing = isClosing
      let alpha: CGFloat = isClosing ? Self.closingAlpha : 1
      titleField.alphaValue = alpha
      faviconView.alphaValue = alpha
    }
    titleField.stringValue = title
    titleField.textColor = ShellTokens.primaryText.resolve(flavor).nsColor()
    faviconView.image = image
    if flavor != self.flavor {
      self.flavor = flavor
      styleCloseButton()
    }
    applyAudio(audio, animated: false)
    setMediaUse(mediaUse)
    self.closeAction = closeAction
    labelCloseButton()
    if closeAction == nil { setCloseButtonShown(false, animated: false) }
    needsLayout = true
  }

  /// Shows or hides the X (only when there is a close action), fading with the row's hover state. Only the button's
  /// opacity and hidden flag and the title's width change: two frames set directly, nothing else is laid out.
  public func setCloseButtonShown(_ shown: Bool, animated: Bool) {
    let shown = shown && closeAction != nil && renameField == nil
    guard shown != isCloseButtonShown || !animated else { return }   // unanimated calls always settle the state
    isCloseButtonShown = shown
    layoutTitle()
    (shown ? closeButton : madeCloseButton)?.setShown(shown, animated: animated)
  }

  /// A live change of the page's sound (#364): the button fades in or out when the sound starts or stops (a few
  /// times an hour, not on every hover); the glyph swaps at once on a click, which is the feedback. `configure` and
  /// reuse set the state without a fade, so a recycled or reloaded cell never animates another row's state.
  public func setAudio(_ audio: TabAudio, animated: Bool) {
    applyAudio(audio, animated: animated)
  }

  private func applyAudio(_ audio: TabAudio, animated: Bool) {
    let changed = audio != self.audio
    guard changed || !animated else { return }
    let wasShown = self.audio != .silent
    self.audio = audio
    styleAudioButton()
    let shown = audio != .silent
    if shown != wasShown || !animated {                     // unanimated calls always settle the state
      (shown ? audioButton : madeAudioButton)?.setShown(shown, animated: animated && changed && window != nil)
      layoutTitle()
    }
  }

  /// The sign is there at once and gone at once: it says what is so now.
  func setMediaUse(_ use: TabMediaUse) {
    if mediaSign == nil {
      guard !use.isEmpty else { return }
      let sign = MediaUseSign()
      mediaSign = sign
      addSubview(sign)
    }
    mediaSign?.flavor = flavor
    mediaSign?.use = use
    layoutTitle()
  }

  public override func prepareForReuse() {
    super.prepareForReuse()
    setCloseButtonShown(false, animated: false)
    applyAudio(.silent, animated: false)
    setMediaUse([])
    if isRenaming { endRename(commit: true) }
  }

  // MARK: Rename (BH-026, design 4.1)

  /// The inline rename field: a native rounded text field over the title's bounds, 13 pt, the whole title selected,
  /// the system focus ring (`NSColor.keyboardFocusIndicatorColor`, so the accent color) and the system selection
  /// color. No brand color and no animation: the field is simply there.
  public private(set) var renameField: NSTextField?
  /// Called once when the field closes: the typed name on Return or focus loss, nil on Escape.
  private var onRenameEnd: (@MainActor (String?) -> Void)?
  private var renameCancelled = false
  public var isRenaming: Bool { renameField != nil }

  /// The rename field's font size (design 4.1) and height (the native rounded field at that size).
  static let renameFontSize: CGFloat = 13
  static let renameFieldHeight = ControlStyle.small.height

  /// Opens the field over the title with the title selected. False when the cell has no window or the field could
  /// not take focus (nothing changes then).
  @discardableResult
  public func beginRename(flavor: ThemeFlavor, accessibilityLabel: String = "Tab name",
                          onEnd: @escaping @MainActor (String?) -> Void) -> Bool {
    guard !isRenaming, let window else { return false }
    let field = SidebarRenameField(string: titleField.stringValue)
    field.font = .systemFont(ofSize: Self.renameFontSize)
    field.isBezeled = false
    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .default
    field.usesSingleLineMode = true
    field.cell?.isScrollable = true
    field.cell?.wraps = false
    field.lineBreakMode = .byClipping
    field.appearance = NSAppearance(named: flavor == .dark ? .darkAqua : .aqua)
    field.delegate = self
    field.setAccessibilityLabelWithCell(accessibilityLabel)
    renameField = field
    onRenameEnd = onEnd
    renameCancelled = false
    titleField.isHidden = true
    setCloseButtonShown(false, animated: false)
    addSubview(field)
    layoutRenameField()
    guard window.makeFirstResponder(field) else {
      endRename(commit: false)
      return false
    }
    field.currentEditor()?.selectAll(nil)
    NSAccessibility.post(element: field, notification: .focusedUIElementChanged)
    return true
  }

  /// Return commits, Escape cancels; both resign the field, so `controlTextDidEndEditing` is the single exit.
  /// A pasted newline arrives as `insertNewline` too in a single-line field, so it commits as well.
  public func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    guard control === renameField else { return false }
    switch selector {
    case #selector(NSResponder.cancelOperation(_:)):
      renameCancelled = true
    case #selector(NSResponder.insertNewline(_:)):
      break
    default:
      return false
    }
    if window?.makeFirstResponder(nil) != true { endRename(commit: !renameCancelled) }
    return true
  }

  /// Return, Escape, a click elsewhere, the cell leaving its window: every way out ends here.
  public func controlTextDidEndEditing(_ notification: Notification) {
    guard (notification.object as? NSTextField) === renameField else { return }
    endRename(commit: !renameCancelled)
  }

  /// Closes the field (commit: hands the typed text on; else nil) and shows the title again.
  public func endRename(commit: Bool) {
    guard let field = renameField else { return }
    let typed = field.stringValue
    renameField = nil
    field.delegate = nil
    field.abortEditing()
    field.removeFromSuperview()
    titleField.isHidden = false
    let end = onRenameEnd
    onRenameEnd = nil
    end?(commit ? typed : nil)
  }

  /// The field takes the title's horizontal bounds and the native field height, centered on the row.
  private func layoutRenameField() {
    guard let field = renameField else { return }
    // The text stays where the title was; the plate reaches past it.
    let height = ceil(titleField.intrinsicContentSize.height)
    let end = bounds.width - SidebarMetrics.titleTrailing - SidebarRenameField.outset
    field.frame = NSRect(x: SidebarMetrics.titleLeading, y: ((bounds.height - height) / 2).rounded(),
                         width: max(0, end - SidebarMetrics.titleLeading), height: height)
  }

  /// The proxy of the row this cell is in (#269): the proxy lists the cell as its child. Outside a sidebar outline,
  /// the usual ancestor.
  public override func accessibilityParent() -> Any? {
    var ancestor = superview
    while let view = ancestor, !(view is SidebarOutlineView) { ancestor = view.superview }
    if let outline = ancestor as? SidebarOutlineView, let proxy = outline.axProxyRow(hosting: self) { return proxy }
    return super.accessibilityParent()
  }

  public override func layout() {
    super.layout()
    let size = SidebarMetrics.faviconSize
    faviconView.frame = NSRect(x: SidebarMetrics.faviconLeading, y: ((bounds.height - size) / 2).rounded(),
                               width: size, height: size)
    madeCloseButton?.frame = closeButtonFrame
    madeAudioButton?.frame = audioButtonFrame
    layoutTitle()
    layoutRenameField()
  }

  /// The title ends before the audio button while there is one, else before the X while it is shown, else at the
  /// usual trailing inset. The sign of a page that uses a camera or a microphone (#117) ends where the audio button's
  /// glyph does, in every row and under the pointer too: the X has its place after it.
  private func layoutTitle() {
    let titleHeight = ceil(titleField.intrinsicContentSize.height)
    let titleX = SidebarMetrics.titleLeading
    let closeStart = bounds.width - SidebarMetrics.closeButtonTrailing - SidebarMetrics.closeButtonSize
    var end = if audio != .silent {
      closeStart - SidebarMetrics.audioButtonGap - SidebarMetrics.audioButtonSize - SidebarMetrics.closeButtonTitleGap
    } else if isCloseButtonShown {
      closeStart - SidebarMetrics.closeButtonTitleGap
    } else {
      bounds.width - SidebarMetrics.titleTrailing
    }
    if let mediaSign, !mediaSign.use.isEmpty {
      if audio == .silent {
        end = closeStart - SidebarMetrics.audioButtonGap - (SidebarMetrics.audioButtonSize - MediaUseSign.glyphSize) / 2
      }
      end = mediaSign.place(inRowFrom: titleX, maxX: end, midY: bounds.midY)
    }
    titleField.frame = NSRect(x: titleX, y: ((bounds.height - titleHeight) / 2).rounded(),
                              width: max(0, end - titleX), height: titleHeight)
  }
}

/// The hairline between pinned tabs and Today, with the Clear control at its trailing end (#413,
/// design/clear-today-tabs): drawn while the pointer is over the sidebar, when the line ends 8 pt before it.
@MainActor
public final class SidebarDividerView: NSView {
  public static let reuseIdentifier = NSUserInterfaceItemIdentifier("SidebarDividerView")
  /// Gap from the line's end to the Clear control.
  static let clearGap: CGFloat = 8
  /// The control's trailing edge sits this far past the line's inset.
  static let clearOutset: CGFloat = 2

  let line = CALayer()
  var reducesMotion: @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
  /// "Clear": always in the accessibility tree, drawn only while `setClearShown(true, ...)`.
  public let clearButton = TodayClearButton()
  /// The control was pressed.
  var onClear: (@MainActor () -> Void)?
  /// The control took or lost the keyboard focus.
  var onFocusChange: (@MainActor () -> Void)? {
    get { clearButton.onFocusChange }
    set { clearButton.onFocusChange = newValue }
  }
  /// Tab or Shift-Tab (false: back to the rows) or Esc (true: back to the page) on the focused control.
  var onKeyboardLeave: (@MainActor (_ escape: Bool) -> Void)? {
    get { clearButton.onKeyboardLeave }
    set { clearButton.onKeyboardLeave = newValue }
  }
  private(set) var isClearShown = false

  public var flavor: ThemeFlavor = .light {
    didSet {
      clearButton.flavor = flavor
      needsDisplay = true
    }
  }

  /// False with no Today rows: the control takes no press and VoiceOver reads it as dimmed.
  var isClearEnabled: Bool {
    get { clearButton.isEnabled }
    set { clearButton.isEnabled = newValue }
  }

  public override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    identifier = Self.reuseIdentifier
    wantsLayer = true
    layer?.addSublayer(line)
    setAccessibilityElement(true)
    setAccessibilityRole(.splitter)
    setAccessibilityIdentifier(AXID.Sidebar.divider)
    clearButton.target = self
    clearButton.action = #selector(clearPressed(_:))
    clearButton.alphaValue = 0
    addSubview(clearButton)
  }

  public override func accessibilityParent() -> Any? {
    superview.flatMap(NSAccessibility.unignoredAncestor(of:))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  @objc private func clearPressed(_ sender: Any?) { onClear?() }

  /// Fades the control in or out (the hover close's 0.12 s ease-out, Reduce Motion too: it is an opacity change) and
  /// moves the line's end with it, at once under Reduce Motion. Never hides the control from the accessibility tree.
  func setClearShown(_ shown: Bool, animated: Bool) {
    guard shown != isClearShown else { return }
    isClearShown = shown
    let target: CGFloat = shown ? 1 : 0
    if animated, window != nil {
      NSAnimationContext.runAnimationGroup { context in
        context.duration = SidebarMetrics.closeButtonFadeDuration
        context.timingFunction = MotionCurve.strongEaseOut.timingFunction
        context.allowsImplicitAnimation = true
        clearButton.animator().alphaValue = target
      }
    } else {
      clearButton.alphaValue = target
    }
    layoutLine(animated: animated && window != nil && !reducesMotion())
  }

  /// The line's frame now (for tests).
  var lineFrame: CGRect { line.frame }

  public override var wantsUpdateLayer: Bool { true }

  public override func updateLayer() {
    line.backgroundColor = ShellTokens.sidebarDivider.resolve(flavor).cgColor
    layoutLine(animated: false)
  }

  private func layoutLine(animated: Bool) {
    CATransaction.begin()
    if animated {
      CATransaction.setAnimationDuration(SidebarMetrics.closeButtonFadeDuration)
      CATransaction.setAnimationTimingFunction(MotionCurve.strongEaseOut.timingFunction)
    } else {
      CATransaction.setDisableActions(true)
    }
    let scale = window?.backingScaleFactor ?? 2
    let end = isClearShown ? clearButton.frame.minX - Self.clearGap : bounds.width - SidebarMetrics.faviconLeading
    line.frame = CGRect(x: SidebarMetrics.faviconLeading, y: (bounds.height / 2).rounded(),
                        width: max(0, end - SidebarMetrics.faviconLeading), height: 1 / scale)
    CATransaction.commit()
  }

  public override func layout() {
    super.layout()
    let size = clearButton.intrinsicContentSize
    clearButton.frame = NSRect(x: bounds.width - SidebarMetrics.faviconLeading + Self.clearOutset - size.width,
                               y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
    needsDisplay = true
    layoutLine(animated: false)
  }
}

/// The field over a row's title while it is renamed: the title's own text place on a plate 4 larger at the sides, the
/// small button's height, with the system's focus ring around the plate.
@MainActor
final class SidebarRenameField: NSTextField {
  static let outset: CGFloat = 4
  private var plate: NSRect {
    bounds.insetBy(dx: -Self.outset, dy: -((SidebarTabCellView.renameFieldHeight - bounds.height) / 2))
  }

  override var focusRingMaskBounds: NSRect { plate }

  override func drawFocusRingMask() {
    ControlStyle.bezier(in: plate, corner: ControlStyle.fieldCorner(height: plate.height)).fill()
  }

  private let fill = CALayer()

  override var wantsUpdateLayer: Bool { false }

  override func layout() {
    super.layout()
    wantsLayer = true
    clipsToBounds = false
    guard let host = superview?.layer, let own = layer else { return }
    ArchiveMotion.set {
      if fill.superlayer !== host { host.insertSublayer(fill, below: own) }
      fill.frame = convert(plate, to: superview)
      ControlStyle.round(fill, corner: ControlStyle.fieldCorner(height: plate.height))
    }
    colorPlate()
  }

  /// The window can turn dark while a name is being edited, without a layout.
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    colorPlate()
  }

  private func colorPlate() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      ArchiveMotion.set { fill.backgroundColor = NSColor.textBackgroundColor.cgColor }
    }
  }

  override func viewWillMove(toSuperview newSuperview: NSView?) {
    super.viewWillMove(toSuperview: newSuperview)
    if newSuperview == nil { fill.removeFromSuperlayer() }
  }
}

/// The Clear control on the divider above Today (#413): "Clear", 12 pt semibold, secondary text on the sidebar item
/// fill (radius 6, padding 1 x 6). Hovered, the fill is the item's hover fill; pressed, the title is primary text.
@MainActor
public final class TodayClearButton: NSButton {
  static let fontSize: CGFloat = 12
  static let paddingX: CGFloat = 6
  static let paddingY: CGFloat = 1
  static let cornerRadius = ShellRadius.small

  /// Shown while it has the keyboard focus.
  private(set) lazy var keyboardFocusRing = KeyboardFocusRingView.attach(outside: self, radius: Self.cornerRadius,
                                                                         raisesHost: true)

  var flavor: ThemeFlavor = .light { didSet { refresh() } }
  private(set) var isHovered = false { didSet { if isHovered != oldValue { refresh() } } }
  private var hoverArea: NSTrackingArea?
  /// Tab from a focused sidebar row reaches it (#413); while it has the focus it has the shared ring.
  private(set) var hasKeyboardFocus = false
  var onFocusChange: (@MainActor () -> Void)?
  var onKeyboardLeave: (@MainActor (_ escape: Bool) -> Void)?

  public override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    isBordered = false
    bezelStyle = .regularSquare
    setButtonType(.momentaryChange)
    title = "Clear"
    wantsLayer = true
    ControlStyle.round(layer, corner: Self.cornerRadius)
    autoresizingMask = []
    setAccessibilityLabelWithCell("Clear Today tabs")
    setAccessibilityHelpWithCell("Moves the tabs under Today to the Archive")
    setAccessibilityIdentifierWithCell(AXID.Sidebar.clearToday)
    focusRingType = .none
    refresh()
  }

  /// Reachable with Tab from the sidebar's focused row whatever the system's keyboard navigation setting: the
  /// sidebar runs its own keyboard focus (Ctrl-Space, BH-019).
  public override var acceptsFirstResponder: Bool { isEnabled }
  public override var canBecomeKeyView: Bool { isEnabled }

  public override func becomeFirstResponder() -> Bool {
    let became = super.becomeFirstResponder()
    if became {
      hasKeyboardFocus = true
      keyboardFocusRing.flavor = flavor
      keyboardFocusRing.setFocused(true)
      onFocusChange?()
    }
    return became
  }

  public override func resignFirstResponder() -> Bool {
    let resigned = super.resignFirstResponder()
    if resigned, hasKeyboardFocus {
      hasKeyboardFocus = false
      keyboardFocusRing.setFocused(false)
      onFocusChange?()
    }
    return resigned
  }

  /// Return and Space press it; Tab and Shift-Tab go back to the rows, Esc to the page.
  public override func keyDown(with event: NSEvent) {
    switch Int(event.keyCode) {
    case kVK_Return, kVK_ANSI_KeypadEnter, kVK_Space: performClick(nil)
    case kVK_Tab: onKeyboardLeave?(false)
    case kVK_Escape: onKeyboardLeave?(true)
    default: super.keyDown(with: event)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  /// The divider row's proxy is the parent, as for the tab cells' children.
  public override func accessibilityParent() -> Any? {
    var ancestor = superview
    while let view = ancestor, !(view is SidebarOutlineView) { ancestor = view.superview }
    if let outline = ancestor as? SidebarOutlineView, let divider = superview,
       let proxy = outline.axProxyRow(hosting: divider) {
      return proxy
    }
    return super.accessibilityParent()
  }

  public override var intrinsicContentSize: NSSize {
    let text = attributedTitle.size()
    return NSSize(width: (text.width + 2 * Self.paddingX).rounded(.up),
                  height: (text.height + 2 * Self.paddingY).rounded(.up))
  }

  public override var isHighlighted: Bool {
    didSet { if isHighlighted != oldValue { refresh() } }
  }

  public override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let hoverArea { removeTrackingArea(hoverArea) }
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                              owner: self)
    addTrackingArea(area)
    hoverArea = area
  }

  public override func mouseEntered(with event: NSEvent) { isHovered = true }
  public override func mouseExited(with event: NSEvent) { isHovered = false }

  public override var wantsUpdateLayer: Bool { true }

  public override func updateLayer() {
    let fill = isHovered ? ShellTokens.sidebarItemHovered : ShellTokens.sidebarItemBackground
    layer?.backgroundColor = fill.resolve(flavor).cgColor
  }

  /// The title in its colour for the pressed state, and the fill for the hover state.
  private func refresh() {
    let ink = isHighlighted ? ShellTokens.primaryText : ShellTokens.secondaryText
    attributedTitle = NSAttributedString(string: "Clear", attributes: [
      .font: NSFont.systemFont(ofSize: Self.fontSize, weight: .semibold),
      .foregroundColor: ink.resolve(flavor).nsColor(),
    ])
    needsDisplay = true
  }
}

/// Images for rows without a favicon yet: a letter tile, plus folder and split symbols. All are bitmaps
/// from `SymbolImageCache`, so displaying them during a Space swipe never re-rasterizes a glyph.
@MainActor
enum SidebarGlyphs {
  /// Fill and ink of the letter tile. Both depend on the flavor only, so the bitmap cache key needs no colors.
  static let letterFill = ShellTokens.letterTileFill
  static let letterInk = ShellTokens.primaryText

  /// `fill`: the tile's, for a surface other than the colored sidebar.
  static func letter(for title: String, url: URL?, flavor: ThemeFlavor, size: CGFloat, scale: CGFloat,
                     fill token: TokenPair = letterFill, cache: SymbolImageCache = .shared) -> NSImage {
    let letter = letterText(title: title, url: url)
    let fill = token.resolve(flavor)
    let ink = letterInk.resolve(flavor)
    let surface = token == letterFill ? "" : "-\(fill.red)-\(fill.alpha)"
    return cache.bitmap(key: "letter-\(letter)-\(flavor)\(surface)", size: size, scale: scale) { rect in
      let path = ControlStyle.bezier(in: rect, corner: rect.height * 0.25)
      fill.nsColor().setFill()
      path.fill()
      let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: rect.height * 0.62, weight: .semibold),
        .foregroundColor: ink.nsColor(),
      ]
      let text = NSAttributedString(string: letter, attributes: attributes)
      let textSize = text.size()
      text.draw(at: NSPoint(x: rect.midX - textSize.width / 2, y: rect.midY - textSize.height / 2))
    }
  }

  /// The tile's letter: the first of the host as the address bar writes it (`HostDisplay`, #732), less a leading
  /// "www.", so a look-alike's tile reads "X" for its `xn--` form; else the title's first; else "?".
  static func letterText(title: String, url: URL?) -> String {
    let source = url.flatMap(HostDisplay.host(of:)).map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? title
    return source.first.map { String($0).uppercased() } ?? "?"
  }

  /// The audio button's glyph at rest (#364): `symbol` in the X's color.
  static func audio(_ symbol: String, flavor: ThemeFlavor, scale: CGFloat,
                    cache: SymbolImageCache = .shared) -> NSImage {
    cache.symbol(symbol, box: ControlStyle.glyphBox(symbol, icon: ControlStyle.small.icon),
                 weight: ControlStyle.glyphWeight(ControlStyle.small),
                 color: ShellTokens.sidebarForeground.resolve(flavor), scale: scale)
  }

  /// The hover close (X) glyph at rest for `flavor` (GS-043).
  static func close(flavor: ThemeFlavor, scale: CGFloat, cache: SymbolImageCache = .shared) -> NSImage {
    audio("xmark", flavor: flavor, scale: scale, cache: cache)
  }

  static func customIcon(_ icon: SpaceIconInfo, flavor: ThemeFlavor, size: CGFloat, scale: CGFloat,
                         cache: SymbolImageCache = .shared) -> NSImage {
    switch icon {
    case .symbol(let name):
      return cache.symbol(name, box: size, color: ShellTokens.primaryText.resolve(flavor), scale: scale)
    case .emoji(let emoji):
      return cache.bitmap(key: "node-emoji-\(emoji)", size: size, scale: scale) { rect in
        let text = NSAttributedString(string: emoji, attributes: [.font: NSFont.systemFont(ofSize: rect.height * 0.8)])
        let measured = text.size()
        text.draw(at: NSPoint(x: rect.midX - measured.width / 2, y: rect.midY - measured.height / 2))
      }
    }
  }

  /// Row symbol in the row's text color for `flavor`.
  static func symbol(_ name: String, flavor: ThemeFlavor, scale: CGFloat,
                     cache: SymbolImageCache = .shared) -> NSImage {
    cache.symbol(name, box: SidebarMetrics.faviconSize, color: ShellTokens.primaryText.resolve(flavor), scale: scale)
  }
}
