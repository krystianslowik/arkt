import AppKit

// The Extensions pane's own views (#600): the 20 pt icon, the button that covers a row, and an open extension's
// block.

/// An extension's 20 pt icon (section 4, leading glyph): its image clipped to radius 5, or the puzzle piece on a
/// neutral tile when it has none. Decorative: the row's name says what it is.
@MainActor
final class SettingsExtensionIcon: NSView {
  private let image: NSImage?

  init(image: NSImage?) {
    self.image = image
    super.init(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
    setAccessibilityElement(false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override func draw(_ dirtyRect: NSRect) {
    let clip = NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5)
    if let image {
      NSGraphicsContext.saveGraphicsState()
      clip.addClip()
      image.draw(in: bounds)
      NSGraphicsContext.restoreGraphicsState()
      return
    }
    let flavor = archiveFlavor
    ShellTokens.sidebarItemHovered.resolve(flavor).nsColor().setFill()
    clip.fill()
    let glyph = SymbolImageCache.shared.symbol("puzzlepiece.extension", box: 12, weight: .medium,
                                               color: ShellTokens.sidebarForeground.resolve(flavor),
                                               scale: window?.backingScaleFactor ?? 2)
    glyph.draw(in: NSRect(x: 4, y: 4, width: 12, height: 12))
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }
}

/// A clear button over a whole settings row (`SettingsRowView.setRowButton`): a click on the row presses it, the key
/// view loop and VoiceOver reach it, and it draws `ShellTokens.focusRing` around the row while focused (#642). The row
/// draws its own hover.
@MainActor
final class SettingsRowButton: NSButton {
  private(set) lazy var keyboardFocusRing = KeyboardFocusRingView.attach(outside: self,
                                                                         radius: SettingsMetrics.rowRadius)

  init(label: String) {
    super.init(frame: .zero)
    cell = SettingsBlankCell()
    title = ""
    isBordered = false
    setButtonType(.momentaryChange)
    focusRingType = .none
    setAccessibilityLabelWithCell(label)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var mouseDownCanMoveWindow: Bool { false }

  override func keyDown(with event: NSEvent) {
    if event.charactersIgnoringModifiers == " " {
      performClick(nil)
      return
    }
    super.keyDown(with: event)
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

/// An open extension (#970, design/extension-details): its row and its details in one block, radius 9,
/// `sidebarItemBackground`, with no gap and no fill of their own.
@MainActor
final class SettingsOpenExtensionView: SettingsBlockView {
  private let row: SettingsRowView
  private let details: SettingsExtensionDetailsView

  init(row: SettingsRowView, details: SettingsExtensionDetailsView) {
    self.row = row
    self.details = details
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = SettingsMetrics.rowRadius
    layer?.cornerCurve = .continuous
    addSubview(row)
    addSubview(details)
    restyle()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override func fittingHeight(width: CGFloat) -> CGFloat {
    row.fittingHeight(width: width) + details.fittingHeight(width: width)
  }

  override func layout() {
    super.layout()
    let rowHeight = row.fittingHeight(width: bounds.width)
    row.frame = NSRect(x: 0, y: 0, width: bounds.width, height: rowHeight)
    details.frame = NSRect(x: 0, y: rowHeight, width: bounds.width, height: details.fittingHeight(width: bounds.width))
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    restyle()
  }

  private func restyle() {
    layer?.backgroundColor = ShellTokens.sidebarItemBackground.resolve(archiveFlavor).cgColor
  }
}

/// What an open extension's block says under its row, aligned with the row's name: the description (at most 540 wide),
/// a second line, then Options... (a small neutral pill) and Keyboard Shortcuts... (a quiet link), with Remove... (a
/// quiet red link) at the trailing edge. Each only when it applies; Remove... alone sits on the second line.
@MainActor
final class SettingsExtensionDetailsView: SettingsBlockView {
  private let summary: NSTextField?
  private let second: NSTextField?
  private let actions: [NSView]
  private let remove: NSView?

  private static let top: CGFloat = 4
  private static let bottom: CGFloat = 12
  private static let trailing: CGFloat = 12
  /// AppKit draws a label's and a link's text this far inside its frame.
  private static let textInset: CGFloat = 2
  private static let secondLineAbove: CGFloat = 4
  private static let actionsAbove: CGFloat = 12
  private static let actionGap: CGFloat = 14
  private static let summaryMaxWidth: CGFloat = 540
  /// The row's name: leading padding, the 20 pt icon, 12 to the text.
  private static let textX: CGFloat = SettingsMetrics.rowPaddingLeading + 20 + 12

  init(description: String, secondLine: String?, actions: [NSView], remove: NSView?) {
    let text = description.trimmingCharacters(in: .whitespacesAndNewlines)
    summary = text.isEmpty ? nil : settingsLabel(text, size: 13)
    second = secondLine.map { settingsLabel($0, size: 12) }
    self.actions = actions
    self.remove = remove
    super.init(frame: .zero)
    if let summary { addSubview(summary) }
    if let second { addSubview(second) }
    actions.forEach(addSubview)
    if let remove { addSubview(remove) }
    restyle()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  /// Nothing to say (an organization's extension without description or site access): the block is the row alone.
  var isEmpty: Bool { subviews.isEmpty }

  /// Remove... has no actions line of its own: it shares the second line.
  private var removeOnSecondLine: Bool { remove != nil && actions.isEmpty && second != nil }

  override func fittingHeight(width: CGFloat) -> CGFloat { arrange(width: width, apply: false) }

  override func layout() {
    super.layout()
    _ = arrange(width: bounds.width, apply: true)
  }

  /// Lays the block out from the top and returns its height; only `apply` sets frames.
  private func arrange(width: CGFloat, apply: Bool) -> CGFloat {
    func place(_ view: NSView, _ frame: NSRect) { if apply { view.frame = frame } }
    let textWidth = max(40, width - Self.textX - Self.trailing)
    var y = Self.top
    if let summary {
      let summaryWidth = min(Self.summaryMaxWidth, textWidth)
      let height = settingsTextHeight(summary, width: summaryWidth)
      place(summary, NSRect(x: Self.textX, y: y, width: summaryWidth, height: height))
      y += height
    }
    if let second {
      if summary != nil { y += Self.secondLineAbove }
      let removeSize = removeOnSecondLine ? remove?.intrinsicContentSize : nil
      let secondWidth = textWidth - (removeSize.map { $0.width + Self.actionGap } ?? 0)
      let height = settingsTextHeight(second, width: secondWidth)
      let line = max(height, removeSize?.height ?? 0)
      place(second, NSRect(x: Self.textX, y: y + ((line - height) / 2).rounded(), width: secondWidth, height: height))
      if let remove, let removeSize { placeRemove(remove, removeSize, y: y, line: line, width: width, place) }
      y += line
    }
    let shown = actions + (removeOnSecondLine ? [] : [remove].compactMap { $0 })
    if !shown.isEmpty {
      if summary != nil || second != nil { y += Self.actionsAbove }
      let line = shown.map { $0.intrinsicContentSize.height }.max() ?? 0
      var x = Self.textX + Self.textInset
      for view in actions {
        let size = view.intrinsicContentSize
        place(view, NSRect(x: x, y: y + ((line - size.height) / 2).rounded(), width: size.width, height: size.height))
        x += size.width + Self.actionGap
      }
      if let remove, !removeOnSecondLine {
        placeRemove(remove, remove.intrinsicContentSize, y: y, line: line, width: width, place)
      }
      y += line
    }
    return isEmpty ? 0 : y + Self.bottom
  }

  private func placeRemove(_ view: NSView, _ size: NSSize, y: CGFloat, line: CGFloat, width: CGFloat,
                           _ place: (NSView, NSRect) -> Void) {
    let x = width - Self.trailing + Self.textInset - size.width
    place(view, NSRect(x: x, y: y + ((line - size.height) / 2).rounded(), width: size.width, height: size.height))
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    restyle()
  }

  /// The description's 1.45 line height is 3 pt between its 16 pt lines.
  private func restyle() {
    let flavor = archiveFlavor
    second?.textColor = ShellTokens.secondaryText.resolve(flavor).nsColor()
    guard let summary, let font = summary.font else { return }
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineSpacing = 3
    paragraph.lineBreakMode = .byWordWrapping
    summary.attributedStringValue = NSAttributedString(string: summary.stringValue, attributes: [
      .font: font, .paragraphStyle: paragraph,
      .foregroundColor: ShellTokens.primaryText.resolve(flavor).nsColor(),
    ])
  }
}
