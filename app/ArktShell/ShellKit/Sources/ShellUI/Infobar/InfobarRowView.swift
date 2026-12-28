import AppKit
import EngineAPI

/// Sizes of the infobar row (docs/design/alerts-sheets-toasts.md section 5). The row height is the engine's: it reserves
/// `ArktInfobarRowHeight` (facade header) per infobar at the top of the tab's container while the shell draws the row,
/// and `InfobarMetricsTests` holds the two equal.
enum InfobarMetrics {
  static let rowHeight: CGFloat = 40
  static let inset: CGFloat = 12
  static let iconSize: CGFloat = 20
  static let gap: CGFloat = 8
  static let closeSize = ControlStyle.small.height
  static let messageFontSize: CGFloat = 13
  /// A row that appears fades in over 0.14 s; none fades out. Reduce Motion: instant.
  static let fadeDuration: CFTimeInterval = 0.14
}

/// Where an infobar shows: today's strip, or the card and the status line that take its place once the engine reserves
/// no height for it (#1197).
enum InfobarLook {
  case strip, card, statusLine

  var iconSize: CGFloat { self == .statusLine ? MessageMetrics.statusIcon : InfobarMetrics.iconSize }
  var buttons: ControlStyle.Size { self == .strip ? .small : .normal }
  var closeButton: ControlStyle.Size { self == .statusLine ? .normal : .small }
  var ringGap: CGFloat { self == .statusLine ? ControlStyle.barRingGap : ControlStyle.ringGap }
}

/// What a control of a row does. It names the control when the row is made again.
enum InfobarControl: Equatable {
  /// The engine's.
  case action(InfobarAction)
  /// Opens the page info of the infobar's tab (#931).
  case siteControls
}

/// The message of an infobar: one line, the end cut off with an ellipsis (whole in a card), inline links in the quiet
/// link color. A link
/// click reports the substitution index the engine expects back.
@MainActor
final class InfobarMessageView: NSTextView, NSTextViewDelegate {
  var onLink: ((Int) -> Void)?
  private(set) var plainText = ""
  /// Nil: the font's own (the strip).
  var lineHeight: CGFloat?
  private var current: Infobar?

  /// The text system is kept here: the text view does not own its storage.
  private let storage = NSTextStorage()

  init() {
    let layout = NSLayoutManager()
    let container = NSTextContainer(size: NSSize(width: 1000, height: 1000))
    storage.addLayoutManager(layout)
    layout.addTextContainer(container)
    super.init(frame: .zero, textContainer: container)
    isEditable = false
    isSelectable = true
    drawsBackground = false
    isRichText = true                    // the colors and links are attributes of the text
    textContainerInset = .zero
    textContainer?.lineFragmentPadding = 0
    textContainer?.maximumNumberOfLines = 1
    textContainer?.lineBreakMode = .byTruncatingTail
    textContainer?.widthTracksTextView = true
    textContainer?.heightTracksTextView = false
    isVerticallyResizable = false
    isHorizontallyResizable = false
    delegate = self
    setAccessibilityElement(false)       // the row speaks the message; its link and buttons are its children
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var mouseDownCanMoveWindow: Bool { false }
  /// A click on the message (a link, or a text selection) must not make the strip key: the page keeps its focus.
  override var needsPanelToBecomeKey: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  /// Shows the whole text over as many lines as it needs.
  func wrap() {
    textContainer?.maximumNumberOfLines = 0
    textContainer?.lineBreakMode = .byWordWrapping
  }

  /// The height of the text in `width`.
  func height(width: CGFloat) -> CGFloat {
    guard let textContainer, let layoutManager else { return 0 }
    setFrameSize(NSSize(width: width, height: frame.height))
    layoutManager.ensureLayout(for: textContainer)
    return ceil(layoutManager.usedRect(for: textContainer).height)
  }

  /// The width of the text on one line.
  var naturalWidth: CGFloat { ceil(storage.size().width) + 1 }

  func show(_ infobar: Infobar) {
    current = infobar
    plainText = infobar.message
    toolTip = infobar.message
    let flavor = archiveFlavor
    linkTextAttributes = [
      .foregroundColor: ShellTokens.secondaryText.resolve(flavor).nsColor(),
      .cursor: NSCursor.pointingHand,
    ]
    let lines = NSMutableParagraphStyle()
    lines.minimumLineHeight = lineHeight ?? 0
    lines.maximumLineHeight = lineHeight ?? 0
    lines.lineBreakMode = textContainer?.lineBreakMode ?? .byTruncatingTail
    let text = NSMutableAttributedString(string: infobar.message, attributes: [
      .paragraphStyle: lines,
      .font: NSFont.systemFont(ofSize: InfobarMetrics.messageFontSize),
      .foregroundColor: ShellTokens.primaryText.resolve(flavor).nsColor(),
    ])
    let length = (infobar.message as NSString).length
    for link in infobar.messageLinks where link.range.lowerBound >= 0 && link.range.upperBound <= length {
      text.addAttribute(.link, value: NSNumber(value: link.index),
                        range: NSRange(location: link.range.lowerBound, length: link.range.count))
    }
    textStorage?.setAttributedString(text)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    if let current { show(current) }
  }

  func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
    guard let index = (link as? NSNumber)?.intValue else { return false }
    onLink?(index)
    return true
  }
}

/// The close button at the row's trailing end.
@MainActor
final class InfobarCloseButton: ShellIconButton {
  init(label: String) {
    super.init(frame: .zero)
    symbolName = "xmark"
    hoverScope = .activeAlways
    setNameAndToolTip(label)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

/// One infobar as a 40 pt row on the brand surface: icon, one line of message, a quiet link, the engine's buttons as
/// small neutral buttons, and a close button. Clicks report an `InfobarAction`; the owner sends it to the engine and
/// the row goes when the engine's next list says so (a delegate may keep its infobar).
@MainActor
class InfobarRowView: NSView {
  private(set) var infobar: Infobar
  let look: InfobarLook
  var onAction: ((InfobarAction) -> Void)?
  /// The Captured Surface Control button was pressed (#931).
  var onSiteControls: (() -> Void)?

  let iconView = NSImageView()
  let message = InfobarMessageView()
  private(set) var linkButton: ArchiveLinkButton?
  private(set) var surfaceControlButton: ArchivePillButton?
  private(set) var okButton: ArchivePillButton?
  private(set) var cancelButton: ArchivePillButton?
  private(set) var closeButton: InfobarCloseButton?
  private(set) var hasIcon = false

  init(infobar: Infobar, look: InfobarLook = .strip) {
    self.infobar = infobar
    self.look = look
    super.init(frame: NSRect(x: 0, y: 0, width: 400, height: InfobarMetrics.rowHeight))
    wantsLayer = true
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityIdentifier(AXID.Infobar.root)
    iconView.imageScaling = .scaleProportionallyDown
    iconView.hideFromAccessibility()
    addSubview(iconView)
    message.onLink = { [weak self] index in self?.onAction?(.messageLink(index)) }
    if look != .strip { message.lineHeight = MessageMetrics.textLineHeight }
    if look == .card { message.wrap() }
    addSubview(message)
    build()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }

  /// Shows `infobar`'s values: the same row and the same buttons stay when only a title, a tooltip or an enabled state
  /// changed, so a refresh under the keyboard keeps the control VoiceOver's cursor sits on. The buttons are made again
  /// only when the set of controls changes.
  func update(_ infobar: Infobar) {
    guard infobar != self.infobar else { return }
    let old = self.infobar
    self.infobar = infobar
    let sameControls = (old.linkTitle == nil) == (infobar.linkTitle == nil)
      && (old.ok == nil) == (infobar.ok == nil) && (old.cancel == nil) == (infobar.cancel == nil)
      && (old.closeLabel == nil) == (infobar.closeLabel == nil)
      && (old.surfaceControl == nil) == (infobar.surfaceControl == nil)
    if sameControls {
      showValues()
      if let title = infobar.linkTitle { configureLink(title) }
      if let surfaceControlButton, let button = infobar.surfaceControl { configure(surfaceControlButton, with: button) }
      if let okButton, let ok = infobar.ok { configure(okButton, with: ok) }
      if let cancelButton, let cancel = infobar.cancel { configure(cancelButton, with: cancel) }
      if let closeButton, let label = infobar.closeLabel {
        closeButton.setNameAndToolTip(label)
      }
    } else {
      for view in [linkButton, surfaceControlButton, okButton, cancelButton, closeButton] as [NSView?] {
        view?.removeFromSuperview()
      }
      linkButton = nil; surfaceControlButton = nil; okButton = nil; cancelButton = nil; closeButton = nil
      build()
    }
    needsLayout = true
  }

  private func build() {
    showValues()
    if let title = infobar.linkTitle {
      let link = ArchiveLinkButton(style: .secondary, title: title, fontSize: look.buttons.fontSize)
      link.ringGap = look.ringGap
      link.target = self
      link.action = #selector(linkPressed(_:))
      link.setAccessibilityIdentifierWithCell(AXID.Infobar.link)
      addSubview(link)
      linkButton = link
      configureLink(title)
    }
    surfaceControlButton = makeButton(infobar.surfaceControl, id: AXID.Infobar.surfaceControl,
                                      action: #selector(surfaceControlPressed(_:)))
    okButton = makeButton(infobar.ok, id: AXID.Infobar.ok, action: #selector(okPressed(_:)))
    cancelButton = makeButton(infobar.cancel, id: AXID.Infobar.cancel, action: #selector(cancelPressed(_:)))
    if let label = infobar.closeLabel {
      let close = InfobarCloseButton(label: label)
      close.size = look.closeButton
      close.ringGap = look.ringGap
      close.target = self
      close.action = #selector(closePressed(_:))
      close.setAccessibilityIdentifierWithCell(AXID.Infobar.close)
      addSubview(close)
      closeButton = close
    }
    listControls()
  }

  /// VoiceOver reads the message (the row's label), then the link, the buttons and the close button, in that order; the
  /// icon is decoration.
  private func listControls() {
    let controls = buttonGroup.row + [closeButton].compactMap { $0 }
    setAccessibilityChildren(controls.flatMap(\.listedAccessibilityElements))
  }

  /// The message, the label and the icon.
  private func showValues() {
    message.show(infobar)
    setAccessibilityLabel(infobar.message)
    if let data = infobar.iconPNG, let image = NSImage(data: data) {
      image.size = NSSize(width: look.iconSize, height: look.iconSize)
      iconView.image = image
      iconView.contentTintColor = nil
      hasIcon = true
    } else if let symbol = Self.symbol(for: infobar.kind),
              let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 14, weight: .regular)) {
      iconView.image = image
      iconView.contentTintColor = ShellTokens.secondaryText.resolve(archiveFlavor).nsColor()
      hasIcon = true
    } else {
      iconView.image = nil
      hasIcon = false
    }
    iconView.isHidden = !hasIcon
  }

  private func makeButton(_ button: InfobarButton?, id: String, action: Selector) -> ArchivePillButton? {
    guard let button else { return nil }
    let pill = ArchivePillButton(style: .neutral, title: button.title, metrics: look.buttons)
    pill.ringGap = look.ringGap
    pill.target = self
    pill.action = action
    pill.setAccessibilityIdentifierWithCell(id)
    configure(pill, with: button)
    addSubview(pill)
    return pill
  }

  private func configure(_ pill: ArchivePillButton, with button: InfobarButton) {
    pill.title = button.title
    pill.isEnabled = button.isEnabled
    pill.toolTip = button.tooltip
    pill.setAccessibilityLabelWithCell(button.title)
    pill.setAccessibilityHelpWithCell(button.tooltip)
  }

  private func configureLink(_ title: String) {
    guard let linkButton else { return }
    // Setting the title resets the accessibility label to the title; the engine's label, when there is one, follows.
    linkButton.title = title
    if let label = infobar.linkAccessibilityLabel { linkButton.setAccessibilityLabelWithCell(label) }
  }

  var buttonGroup: ButtonGroup {
    ButtonGroup(extra: [linkButton, surfaceControlButton], cancel: cancelButton, action: okButton)
  }

  /// Hides the Captured Surface Control button where `width` has no room for it beside the answers. The page info it
  /// opens is in the address bar too.
  func fitButtons(in width: CGFloat) {
    guard let surfaceControlButton else { return }
    let wasHidden = surfaceControlButton.isHidden
    surfaceControlButton.isHidden = false
    surfaceControlButton.isHidden = buttonGroup.rowWidth > width
    if surfaceControlButton.isHidden != wasHidden { listControls() }
  }

  /// The controls the keyboard reaches (#478), in reading order: the link, the Captured Surface Control button, Cancel,
  /// OK, the close button. Disabled ones are skipped.
  var keyboardControls: [NSButton] {
    (buttonGroup.row + [closeButton].compactMap { $0 }).filter(\.isEnabled)
  }

  /// Where F6 starts: OK, though Cancel stands before it. Cancel is not always the way out: in the tab sharing bar it
  /// is "Share this tab instead" and OK is "Stop", and the engine does not say which bar this is. A link the engine
  /// puts before the buttons still comes first.
  var keyboardStart: Int {
    let order = [infobar.linkBeforeButtons ? linkButton : nil, okButton, cancelButton, linkButton,
                 surfaceControlButton] as [NSButton?]
    let controls = keyboardControls
    return order.lazy.compactMap { button in controls.firstIndex { $0 === button } }.first ?? 0
  }

  /// What the control at `index` of `keyboardControls` does. It names the control across a refresh, where its place can
  /// change and the button can be made again.
  func keyboardControl(at index: Int) -> InfobarControl? {
    let controls = keyboardControls
    guard controls.indices.contains(index) else { return nil }
    return namedControls.first { $0.button === controls[index] }?.name
  }

  /// The place of the control `name`; where F6 starts when the row has none.
  func keyboardIndex(of name: InfobarControl?) -> Int {
    guard let button = namedControls.first(where: { $0.name == name })?.button else { return keyboardStart }
    return keyboardControls.firstIndex { $0 === button } ?? keyboardStart
  }

  private var namedControls: [(button: NSButton?, name: InfobarControl)] {
    [(linkButton, .action(.link)), (surfaceControlButton, .siteControls), (okButton, .action(.ok)),
     (cancelButton, .action(.cancel)), (closeButton, .action(.close))]
  }

  /// Draws the keyboard focus ring on `control` (one of `keyboardControls`) and on no other control of the row; nil
  /// clears it.
  func showKeyboardFocus(on control: NSButton?) {
    for case let button? in namedControls.map(\.button) {
      Self.ring(of: button)?.setFocused(button === control)
    }
  }

  static func ring(of button: NSButton) -> KeyboardFocusRingView? {
    switch button {
    case let pill as ArchivePillButton: pill.keyboardFocusRing
    case let link as ArchiveLinkButton: link.keyboardFocusRing
    case let close as InfobarCloseButton: close.keyboardFocusRing
    default: nil
    }
  }

  /// The glyph for an infobar whose engine sent no icon.
  static func symbol(for kind: InfobarKind) -> String? {
    switch kind {
    case .debugger: "ladybug"
    case .automation: "gearshape"
    case .reload: "arrow.clockwise"
    case .other: nil
    }
  }

  @objc private func surfaceControlPressed(_ sender: Any?) { onSiteControls?() }
  @objc private func okPressed(_ sender: Any?) { onAction?(.ok) }
  @objc private func cancelPressed(_ sender: Any?) { onAction?(.cancel) }
  @objc private func linkPressed(_ sender: Any?) { onAction?(.link) }
  @objc private func closePressed(_ sender: Any?) { onAction?(.close) }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    if infobar.iconPNG == nil, hasIcon { iconView.contentTintColor = ShellTokens.secondaryText.resolve(archiveFlavor).nsColor() }
  }

  // Frames are set directly (the row sits on the page card's hot path). Laid out left to right and mirrored for a
  // right-to-left interface: icon, message, then link, Cancel, OK and the close button at the far end.
  // The card and the status line lay themselves out for the panel.
  override func layout() {
    super.layout()
    guard look == .strip else { return }
    let width = bounds.width
    let inset = InfobarMetrics.inset
    let gap = InfobarMetrics.gap
    let mirrored = userInterfaceLayoutDirection == .rightToLeft
    func place(_ view: NSView, x: CGFloat, size: NSSize) {
      let originX = mirrored ? width - x - size.width : x
      view.frame = NSRect(x: originX, y: ((InfobarMetrics.rowHeight - size.height) / 2).rounded(),
                          width: size.width, height: size.height)
    }
    var leading = inset
    if hasIcon {
      place(iconView, x: leading, size: NSSize(width: InfobarMetrics.iconSize, height: InfobarMetrics.iconSize))
      leading += InfobarMetrics.iconSize + gap
    }
    // The trailing group from the far end inward.
    var trailing = inset
    var trailingViews: [(NSView, NSSize)] = []
    if let closeButton { trailingViews.append((closeButton, NSSize(width: InfobarMetrics.closeSize, height: InfobarMetrics.closeSize))) }
    for (view, size) in trailingViews {
      place(view, x: width - trailing - size.width, size: size)
      trailing += size.width + gap
    }
    fitButtons(in: width - trailing - leading - gap - MessageMetrics.statusMinText)
    let group = buttonGroup
    if !group.row.isEmpty {
      let far = mirrored ? trailing : 0
      group.placeRow(in: NSRect(x: far, y: 0, width: width - trailing, height: InfobarMetrics.rowHeight), at: .trailing)
      trailing += group.rowWidth + gap
    }
    let messageWidth = max(0, width - trailing - leading)
    let lineHeight = ceil(NSFont.systemFont(ofSize: InfobarMetrics.messageFontSize).boundingRectForFont.height)
    place(message, x: leading, size: NSSize(width: messageWidth, height: lineHeight))
  }

  // MARK: Entrance

  /// A row added to a list that is already up fades in (opacity only, so the page, which moved once, does not wait for
  /// it); Reduce Motion shows it at once.
  func fadeIn(reduceMotion: Bool) {
    guard !reduceMotion, let layer else { return }
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = 0
    fade.toValue = 1
    fade.duration = InfobarMetrics.fadeDuration
    fade.timingFunction = ArchiveMotion.easeOut
    layer.add(fade, forKey: "infobarFade")
  }
}
