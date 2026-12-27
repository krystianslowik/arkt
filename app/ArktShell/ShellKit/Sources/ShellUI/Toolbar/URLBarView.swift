import AppKit
import EngineAPI

/// The URL bar: the active tab's address. One class serves the sidebar (host only, under the traffic lights, in a
/// rounded pill) and the Toolbar (full URL as plain centered text, no fill, border or radius, as Arc 1.168 draws it). A press opens the command bar prefilled with the URL (the owner
/// wires `onPress` to Cmd-L, KB-002; a click presses on mouse up inside); right-click or Ctrl-click offers
/// Show / Hide Toolbar (BH-031, GS-042). A site glyph before the text opens the page info panel instead (#582). Frames
/// are set by the owner; the label and glyph are laid out here. Text changes only when the URL does.
@MainActor
public final class URLBarView: NSView {
  public enum Style: Sendable {
    /// `AddressText.host`: the sidebar URL bar.
    case host
    /// `AddressText.full`: the Toolbar.
    case full
  }

  /// Whether the bar shows the host only or the full URL (#80: the Toolbar switches live).
  public var style: Style {
    didSet {
      guard style != oldValue else { return }
      refreshText()
    }
  }
  /// The sidebar bar draws a rounded pill and natural-aligned text; the Toolbar bar is centered plain text.
  private let showsPill: Bool
  /// The active tab's URL; nil while no tab is shown.
  public var url: URL? {
    didSet { if url != oldValue { refreshText() } }
  }
  /// What the bar shows for `url` (also the accessibility value).
  public private(set) var displayedText = ""
  /// Picks the context menu's title.
  public var isToolbarVisible = false
  /// Click, or VoiceOver press.
  public var onPress: (@MainActor () -> Void)?
  /// The context menu's Show / Hide Toolbar item.
  public var onToggleToolbar: (@MainActor () -> Void)?
  /// The context menu's Boost This Site item (#645); nil, and no item, where no Boost runs.
  /// VoiceOver has it as an action of the bar.
  var onBoost: (@MainActor () -> Void)? {
    didSet { if (onBoost == nil) != (oldValue == nil) { refreshCustomActions() } }
  }
  /// The page's site glyph at the text's leading edge (#582): a lock, a warning or a file, as the page info panel's
  /// connection line shows it. Nil hides it: no page, a page of the browser itself (the pill stays inert), or an engine
  /// without page info.
  public var siteSymbol: String? {
    didSet {
      guard siteSymbol != oldValue else { return }
      siteGlyph.image = siteSymbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
      siteGlyph.isHidden = siteGlyph.image == nil
      siteGlyph.contentTintColor = ShellTokens.secondaryText.resolve(flavor).nsColor()
      refreshAccessibilityValue()
      refreshCustomActions()
      needsLayout = true
    }
  }
  /// The page's security state in a word or two ("Not secure"), read by VoiceOver before the address while the glyph
  /// shows; set it with `siteSymbol`.
  public var siteDescription: String? {
    didSet { if siteDescription != oldValue { refreshAccessibilityValue() } }
  }
  /// A click on the site glyph, or VoiceOver's Show Site Controls: the page info panel.
  public var onPressSiteGlyph: (@MainActor () -> Void)?
  /// What the page uses now (#117): its sign after the address, in the Toolbar right after the text. VoiceOver reads it
  /// after the address.
  public var mediaUse: TabMediaUse = [] {
    didSet {
      guard mediaUse != oldValue else { return }
      mediaSign.use = mediaUse
      refreshToolTip()
      refreshAccessibilityValue()
      needsLayout = true
    }
  }
  let mediaSign = MediaUseSign()
  static let mediaSignGap: CGFloat = 8
  public var flavor: ThemeFlavor = .light {
    didSet { if flavor != oldValue { applyColors() } }
  }

  /// A bar's font, fixed for its life: the sidebar pill keeps `SidebarMetrics.urlBarFontSize`, the Toolbar text has
  /// its own token (#623).
  static func font(showsPill: Bool) -> NSFont {
    showsPill ? .systemFont(ofSize: SidebarMetrics.urlBarFontSize, weight: .medium) : ShellType.toolbarURL.font
  }
  /// One line of a bar's font, measured once per kind of bar instead of on each layout pass.
  static func labelHeight(showsPill: Bool) -> CGFloat { showsPill ? sidebarLabelHeight : toolbarLabelHeight }
  private static let sidebarLabelHeight = lineHeight(of: font(showsPill: true))
  private static let toolbarLabelHeight = lineHeight(of: font(showsPill: false))
  private static func lineHeight(of font: NSFont) -> CGFloat {
    let probe = NSTextField(labelWithString: "")
    probe.font = font
    return ceil(probe.intrinsicContentSize.height)
  }

  let label = NSTextField(labelWithString: "")
  /// The sidebar pill's text drawn ahead in the other flavor (#275): a flavor flip swaps the two labels' opacity
  /// instead of laying out and drawing the text inside a Space switch's frame. Nil in the Toolbar.
  private var darkLabel: NSTextField?
  private var labels: [NSTextField] { [label] + (darkLabel.map { [$0] } ?? []) }
  let siteGlyph = NSImageView()
  static let siteGlyphSize: CGFloat = 14
  static let siteGlyphGap: CGFloat = 6
  /// What the Toolbar's centered label needs beside its text more than a natural-aligned one, or it cuts the text.
  private var centeredInset: CGFloat { showsPill ? 0 : 4 }
  /// Which part a left mouse down landed on; cleared on its mouse up.
  private enum Press { case bar, siteGlyph }
  private var press: Press?
  private var isHovered = false {
    didSet { if isHovered != oldValue { needsDisplay = true } }
  }
  /// The page info popover is open: the whole pill keeps the first step.
  var isOpen = false {
    didSet { if isOpen != oldValue { needsDisplay = true } }
  }
  private var hoverArea: NSTrackingArea?
  private var site = SiteText(plain: "")
  /// Increase Contrast (#640): the sidebar pill draws the 1 pt edge. Tests replace it.
  var increaseContrast: @MainActor () -> Bool = { IncreasedContrast.systemSetting }

  public init(style: Style) {
    self.style = style
    self.showsPill = style == .host
    super.init(frame: .zero)
    wantsLayer = true
    layerContentsRedrawPolicy = .onSetNeedsDisplay
    layer?.cornerCurve = .continuous
    if showsPill { darkLabel = NSTextField(labelWithString: "") }
    for label in labels {
      label.font = Self.font(showsPill: showsPill)
      label.lineBreakMode = .byTruncatingHead      // `fitShownText` shortens it by the rule before this can
      label.baseWritingDirection = .leftToRight
      label.alignment = showsPill ? .natural : .center
      label.maximumNumberOfLines = 1
      label.cell?.usesSingleLineMode = true
      label.autoresizingMask = []
      label.hideFromAccessibility()             // the bar's value says the address
      addSubview(label)
    }
    if let darkLabel {
      label.textColor = ShellTokens.secondaryText.resolve(.light).nsColor()
      darkLabel.textColor = ShellTokens.secondaryText.resolve(.dark).nsColor()
    }
    siteGlyph.imageScaling = .scaleProportionallyUpOrDown
    siteGlyph.symbolConfiguration = .init(pointSize: 11, weight: .medium)
    siteGlyph.isHidden = true
    siteGlyph.hideFromAccessibility()
    addSubview(siteGlyph)
    addSubview(mediaSign)
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityLabel("Address")
    setAccessibilityHelp("Opens the command bar with this address")
    setAccessibilityValue("")
    applyColors()
    if showsPill { IncreasedContrast.observe(self, selector: #selector(displayOptionsChanged(_:))) }
  }

  @objc private func displayOptionsChanged(_ note: Notification) { needsDisplay = true }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  public override var isFlipped: Bool { true }
  public override var wantsUpdateLayer: Bool { true }
  public override var mouseDownCanMoveWindow: Bool { false }

  /// Shortens the text to `width` by the shell's rule for site names (`SiteText`).
  private func fitShownText(width: CGFloat) {
    guard width > centeredInset else { return }
    let shown = site.fitted(width: width - centeredInset, font: Self.font(showsPill: showsPill))
    for label in labels where label.stringValue != shown { label.stringValue = shown }
  }

  private func refreshText() {
    let text = style == .host ? AddressText.host(url) : AddressText.full(url)
    guard text != displayedText else { return }
    displayedText = text
    site = url?.isFileURL == true && style == .host ? SiteText(plain: text) : SiteText(hostOrAddress: text)
    for label in labels { label.stringValue = text }
    needsLayout = true                                 // the text is shortened there; the Toolbar's glyph sits before it
    refreshToolTip()
    refreshAccessibilityValue()
  }

  /// The whole address, and below it all that the page uses: the sign may have room for less.
  private func refreshToolTip() {
    toolTip = [AddressText.full(url), mediaUse.tooltip].compactMap { $0 }.joined(separator: "\n")
  }

  /// "Not secure, example.com" while the site glyph shows, "example.com, camera in use" while the page uses it; the
  /// address alone otherwise.
  private func refreshAccessibilityValue() {
    let value = [siteGlyph.isHidden ? nil : siteDescription, displayedText, mediaUse.spoken]
      .compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: ", ")
    guard (accessibilityValue() as? String) != value else { return }
    setAccessibilityValue(value)
    NSAccessibility.post(element: self, notification: .valueChanged)
  }

  private func applyColors() {
    let color = ShellTokens.secondaryText.resolve(flavor).nsColor()
    if let darkLabel {
      label.alphaValue = flavor == .dark ? 0 : 1
      darkLabel.alphaValue = flavor == .dark ? 1 : 0
    } else {
      label.textColor = color
    }
    if !siteGlyph.isHidden { siteGlyph.contentTintColor = color }
    mediaSign.flavor = flavor
    applyPill()
  }

  public override func updateLayer() { applyPill() }

  /// Layer properties only, so a flavor flip needs no display pass.
  private func applyPill() {
    guard let layer, showsPill else { return }   // the Toolbar's URL is plain text
    ControlStyle.round(layer, corner: SidebarMetrics.urlBarCornerRadius)
    let token = isOpen ? ShellTokens.controlFill1
      : isHovered ? ShellTokens.sidebarItemHovered : ShellTokens.sidebarItemBackground
    layer.backgroundColor = token.resolve(flavor).cgColor
    IncreasedContrast.setEdge(on: layer, increased: increaseContrast(), flavor: flavor)
  }

  public override func layout() {
    super.layout()
    let inset = showsPill ? SidebarMetrics.urlBarTextInset : 0
    let height = Self.labelHeight(showsPill: showsPill)
    let y = ((bounds.height - height) / 2).rounded()
    let detail = signDetail(room: bounds.width - 2 * inset)
    let sign = detail.map { MediaUseSign.width(of: mediaUse, $0) + Self.mediaSignGap } ?? 0
    let available = max(0, bounds.width - 2 * inset - sign)
    guard !siteGlyph.isHidden || detail != nil else {
      fitShownText(width: available)
      for label in labels { label.frame = NSRect(x: inset, y: y, width: available, height: height) }
      return
    }
    let glyph = Self.siteGlyphSize
    let lead = siteGlyph.isHidden ? 0 : glyph + Self.siteGlyphGap
    fitShownText(width: available - lead)
    // The pill keeps the glyph at its leading inset; the centered Toolbar text carries it just before the text.
    let textWidth = min(ceil(label.attributedStringValue.size().width) + 4 + centeredInset, max(0, available - lead))
    let start = showsPill ? inset : max(inset, ((bounds.width - lead - textWidth - sign) / 2).rounded())
    siteGlyph.frame = NSRect(x: start, y: ((bounds.height - glyph) / 2).rounded(), width: glyph, height: glyph)
    let labelX = start + lead
    for label in labels {
      label.frame = NSRect(x: labelX, y: y, width: showsPill ? max(0, bounds.width - inset - sign - labelX) : textWidth,
                           height: height)
    }
    if let detail {
      mediaSign.place(maxX: showsPill ? bounds.width - inset : labelX + textWidth + sign, midY: bounds.midY, detail)
    } else if !mediaUse.isEmpty {
      mediaSign.place(maxX: siteGlyph.frame.maxX + Self.siteGlyphGap / 2, midY: siteGlyph.frame.minY, .dot)
    }
  }

  /// The domain is never cut to make room for the sign: glyphs go first, then the start of a long host. Nil: no sign,
  /// or no room for even the dot, which then sits on the site glyph's corner. Without a glyph the dot stays beside.
  private func signDetail(room: CGFloat) -> MediaUseSign.Detail? {
    guard !mediaUse.isEmpty else { return nil }
    let name = site.nameWidths(font: Self.font(showsPill: showsPill))
    let lead = (siteGlyph.isHidden ? 0 : Self.siteGlyphSize + Self.siteGlyphGap) + centeredInset
    return MediaUseSign.detail(of: mediaUse, room: room - lead, space: Self.mediaSignGap, whole: name.whole,
                               least: name.least) ?? (siteGlyph.isHidden ? .dot : nil)
  }

  /// Where a click opens the page info panel: the glyph and the bar's height around it, up to the text.
  var siteGlyphHitRect: NSRect {
    guard !siteGlyph.isHidden else { return .zero }
    let minX = max(0, siteGlyph.frame.minX - Self.siteGlyphGap)
    return NSRect(x: minX, y: 0, width: siteGlyph.frame.maxX + Self.siteGlyphGap / 2 - minX, height: bounds.height)
  }

  // MARK: Events

  /// The label never takes the click. `point` is in the superview's coordinates.
  public override func hitTest(_ point: NSPoint) -> NSView? {
    !isHidden && frame.contains(point) ? self : nil
  }

  /// Presses on mouse up, like a button: releasing outside the bar cancels.
  public override func mouseDown(with event: NSEvent) {
    if event.modifierFlags.contains(.control) {
      NSMenu.popUpContextMenu(contextMenu(), with: event, for: self)
      return
    }
    press = siteGlyphHitRect.contains(convert(event.locationInWindow, from: nil)) ? .siteGlyph : .bar
  }

  public override func mouseUp(with event: NSEvent) {
    guard let press else { return }
    self.press = nil
    let point = convert(event.locationInWindow, from: nil)
    switch press {
    case .siteGlyph: if siteGlyphHitRect.contains(point) { onPressSiteGlyph?() }
    case .bar: if bounds.contains(point) { onPress?() }
    }
  }

  public override func menu(for event: NSEvent) -> NSMenu? { contextMenu() }

  /// Boost This Site where it can be, and Show / Hide Toolbar, titled for the current state. Built fresh for each
  /// request.
  public func contextMenu() -> NSMenu {
    applyPendingSidebarAppearance()
    let menu = NSMenu()
    let item = NSMenuItem(title: ToolbarSetting.menuTitle(isVisible: isToolbarVisible),
                          action: #selector(toggleToolbarFromMenu(_:)), keyEquivalent: "")
    item.target = self
    if onBoost != nil {
      let boost = NSMenuItem(title: "Boost This Site", action: #selector(boostFromMenu(_:)), keyEquivalent: "")
      boost.target = self
      menu.addItem(boost)
      menu.addItem(.separator())
    }
    menu.addItem(item)
    return menu
  }

  private func refreshCustomActions() {
    var actions: [NSAccessibilityCustomAction] = []
    if !siteGlyph.isHidden {
      actions.append(NSAccessibilityCustomAction(name: "Show Site Controls") { [weak self] in
        MainActor.assumeIsolated { self?.onPressSiteGlyph?() }
        return true
      })
    }
    if onBoost != nil {
      actions.append(NSAccessibilityCustomAction(name: "Boost This Site") { [weak self] in
        MainActor.assumeIsolated { self?.onBoost?() }
        return true
      })
    }
    setAccessibilityCustomActions(actions.isEmpty ? nil : actions)
  }

  @objc private func toggleToolbarFromMenu(_ sender: Any?) { onToggleToolbar?() }
  @objc private func boostFromMenu(_ sender: Any?) { onBoost?() }

  public override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let hoverArea { removeTrackingArea(hoverArea) }
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                              owner: self, userInfo: nil)
    addTrackingArea(area)
    hoverArea = area
  }

  public override func mouseEntered(with event: NSEvent) { isHovered = true }
  public override func mouseExited(with event: NSEvent) { isHovered = false }

  // MARK: Accessibility

  public override func accessibilityPerformPress() -> Bool {
    onPress?()
    return true
  }

  public override func accessibilityPerformShowMenu() -> Bool {
    contextMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.maxY), in: self)
    return true
  }
}
