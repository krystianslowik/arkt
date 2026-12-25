import AppKit
import EngineAPI
import QuartzCore

/// The content of the Clear browsing data sheet (design/clear-browsing-data/README.md). Frames are set directly, top
/// down; `layoutContent` returns the height, which changes when a line wraps.
@MainActor
final class ClearBrowsingDataView: NSView {
  static let inset: CGFloat = 20
  static let rowGap: CGFloat = 14
  static let kindGap: CGFloat = 10
  static let checkboxGap: CGFloat = 10
  static let summaryGap: CGFloat = 12
  static let keepGap: CGFloat = 16
  static let keepRadius: CGFloat = 9
  static let actionsGap: CGFloat = 18
  static let dimmed: CGFloat = 0.5
  static let summaryFade: CFTimeInterval = 0.12

  /// A kind's checkbox with its title and cost beside it. A click anywhere on the three toggles it.
  @MainActor
  final class KindRow {
    let kind: ClearableData
    let checkbox: ImportCheckbox
    let title = TokenLabel(labelWithString: "")
    let cost = TokenLabel(wrappingLabelWithString: "")

    init(_ kind: ClearableData, style: ImportViewStyle) {
      self.kind = kind
      checkbox = ImportCheckbox(style: style)
    }
  }

  let titleLabel = TokenLabel(labelWithString: ClearBrowsingDataState.title)
  let rangeLabel = TokenLabel(labelWithString: "Time range")
  let rangePopUp = SettingsPopUpButton(items: ClearingRange.allCases.map(\.title),
                                       selected: ClearingRange.lastHour.title)
  /// "Profile: <name>"; nil while the app has only one profile and says nothing about it.
  let profileLabel: TokenLabel?
  let rows: [KindRow]
  let summaryLabel = TokenLabel(wrappingLabelWithString: "")
  private let keepField = CALayer()
  private let keepGlyph = NSImageView()
  let keepLabel = TokenLabel(wrappingLabelWithString: ClearBrowsingDataState.keepNote)
  let spinner: ImportGlyphView
  let progressLabel = TokenLabel(wrappingLabelWithString: ClearBrowsingDataState.clearingText)
  let cancelButton = ArchivePillButton(style: .neutral, title: "Cancel", metrics: .normal)
  let clearButton = ArchivePillButton(style: .destructive, title: "Clear Data", metrics: .normal)

  private(set) var state: ClearBrowsingDataState
  private var style: ImportViewStyle
  private let forcedReduceMotion: Bool?

  init(state: ClearBrowsingDataState, profileName: String?, reduceMotion: Bool?) {
    self.state = state
    forcedReduceMotion = reduceMotion
    let style = ImportViewStyle.sheet(flavor: .light, reduceMotion: reduceMotion)
    self.style = style
    profileLabel = profileName.map { TokenLabel(labelWithString: "Profile: \($0)") }
    rows = ClearableData.allCases.map { KindRow($0, style: style) }
    spinner = ImportGlyphView(style: style)
    super.init(frame: NSRect(x: 0, y: 0, width: ClearBrowsingDataSheet.width, height: 400))
    wantsLayer = true
    build()
    restyle()
    show(state, animated: false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }

  private func build() {
    keepField.cornerRadius = Self.keepRadius
    keepField.cornerCurve = .continuous
    layer?.addSublayer(keepField)
    titleLabel.font = ShellType.dialogTitle.font
    rangeLabel.font = ShellType.body.font
    for label in [profileLabel, summaryLabel, keepLabel, progressLabel] { label?.font = ShellType.caption.font }
    profileLabel?.lineBreakMode = .byTruncatingTail
    summaryLabel.wantsLayer = true
    keepGlyph.image = NSImage(systemSymbolName: "square.on.square", accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: 12, weight: .regular))
    for view in [titleLabel, rangeLabel, rangePopUp, profileLabel, summaryLabel, keepGlyph, keepLabel, spinner,
                 progressLabel, cancelButton, clearButton] as [NSView?] {
      if let view { addSubview(view) }
    }
    for row in rows {
      row.title.font = ShellType.body.font
      row.cost.font = ShellType.caption.font
      row.title.stringValue = row.kind.title
      for label in [row.title, row.cost] {
        label.passesMouseThrough = true
        label.hideFromAccessibility()       // the checkbox says both
        addSubview(label)
      }
      row.checkbox.setAccessibilityIdentifier(AXID.ClearBrowsingData.kind(row.kind.rawValue))
      addSubview(row.checkbox)
    }
    for label in subviews.compactMap({ $0 as? TokenLabel }) { label.isSelectable = false }
    rangeLabel.hideFromAccessibility()      // the pop-up says it
    keepGlyph.hideFromAccessibility()
    rangePopUp.setAccessibilityLabelWithCell(rangeLabel.stringValue)
    rangePopUp.setAccessibilityIdentifierWithCell(AXID.ClearBrowsingData.range)
    summaryLabel.setAccessibilityIdentifierWithCell(AXID.ClearBrowsingData.summary)
    progressLabel.setAccessibilityIdentifierWithCell(AXID.ClearBrowsingData.progress)
    cancelButton.setAccessibilityIdentifierWithCell(AXID.ClearBrowsingData.cancel)
    clearButton.setAccessibilityIdentifierWithCell(AXID.ClearBrowsingData.clear)
    clearButton.setAccessibilityHelpWithCell(ClearBrowsingDataState.clearHelp)
    clearButton.hasDestructiveAction = true
    let loop = keyViews
    for (index, view) in loop.enumerated() { view.nextKeyView = loop[(index + 1) % loop.count] }
  }

  /// Tab's order.
  var keyViews: [NSView] { [rangePopUp] + rows.map(\.checkbox) + [cancelButton, clearButton] }

  // MARK: State

  func show(_ state: ClearBrowsingDataState, animated: Bool) {
    self.state = state
    let busy = state.isClearing
    rangePopUp.show(state.range.title)
    rangePopUp.isEnabled = !busy
    for row in rows {
      let cost = state.cost(row.kind)
      row.cost.stringValue = cost.text
      row.checkbox.set(isOn: state.selection.contains(row.kind), isEnabled: !busy, animated: animated)
      row.checkbox.setAccessibilityLabel("\(row.kind.title), \(cost.text)")
    }
    let summary = state.summary.text
    if summaryLabel.stringValue != summary {
      if animated, !style.reduceMotion { summaryLabel.layer?.add(Self.crossfade(), forKey: kCATransition) }
      summaryLabel.stringValue = summary
    }
    cancelButton.isEnabled = state.canClose
    clearButton.isEnabled = state.canClear
    for (button, title) in [(cancelButton, state.cancelTitle), (clearButton, state.clearTitle)] {
      button.title = title
      button.setAccessibilityLabelWithCell(title)
    }
    progressLabel.stringValue = state.progress
    progressLabel.isHidden = !busy
    spinner.isHidden = !busy || style.reduceMotion
    spinner.set(busy ? .working : .checkbox(isOn: false, isEnabled: false), animated: false)
    applyColors()
    _ = layoutContent(width: bounds.width)
  }

  private static func crossfade() -> CATransition {
    let fade = CATransition()
    fade.type = .fade
    fade.duration = summaryFade
    return fade
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    restyle()
  }

  /// The appearance or an accessibility setting changed.
  func restyle() {
    style = ImportViewStyle.sheet(for: self, reduceMotion: forcedReduceMotion)
    spinner.apply(style: style)
    spinner.isHidden = !state.isClearing || style.reduceMotion
    for row in rows { row.checkbox.apply(style: style) }
    applyColors()
  }

  private func applyColors() {
    let palette = style.palette
    let warning = AlertTokens.destructiveText.resolve(style.flavor).nsColor()
    for label in [titleLabel, rangeLabel] + rows.map(\.title) { label.textColor = palette.text }
    for label in [profileLabel, keepLabel, progressLabel] { label?.textColor = palette.secondary }
    for row in rows { row.cost.textColor = state.cost(row.kind).isWarning ? warning : palette.secondary }
    summaryLabel.textColor = state.summary.isWarning ? warning : palette.text
    keepGlyph.contentTintColor = palette.secondary
    let alpha = state.isClearing ? Self.dimmed : 1
    for view in [rangeLabel, rangePopUp, profileLabel, summaryLabel] as [NSView?] { view?.alphaValue = alpha }
    for row in rows {
      for view in [row.checkbox, row.title, row.cost] as [NSView] { view.alphaValue = alpha }
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    keepField.backgroundColor = palette.field.cgColor
    CATransaction.commit()
  }

  // MARK: Layout

  /// Lays the content out for `width` and returns the height it needs.
  func layoutContent(width: CGFloat) -> CGFloat {
    let side = Self.inset, room = width - 2 * side
    let mirrored = userInterfaceLayoutDirection == .rightToLeft
    func put(_ view: NSView, _ frame: NSRect) {
      view.frame = mirrored ? NSRect(x: width - frame.maxX, y: frame.minY, width: frame.width, height: frame.height)
        : frame
    }
    /// Places `label` with its text (not its cell's padding) at `x`; returns the bottom.
    func place(_ label: TokenLabel, x: CGFloat, y: CGFloat, width: CGFloat) -> CGFloat {
      let inset = DialogSheetView.labelTextInset
      let size = label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width + 2 * inset, height: 1_000)) ?? .zero
      label.alignment = mirrored ? .right : .left
      put(label, NSRect(x: x - inset, y: y, width: width + 2 * inset, height: ceil(size.height)))
      return y + ceil(size.height)
    }
    func textWidth(_ label: TokenLabel) -> CGFloat {
      ceil(label.cell?.cellSize.width ?? 0) - 2 * DialogSheetView.labelTextInset
    }
    var y = place(titleLabel, x: side, y: side, width: room) + Self.rowGap

    let popUp = rangePopUp.intrinsicContentSize
    let lead = textWidth(rangeLabel)
    let labelHeight = rangeLabel.cell?.cellSize.height ?? 0
    _ = place(rangeLabel, x: side, y: y + ((popUp.height - labelHeight) / 2).rounded(), width: lead)
    put(rangePopUp, NSRect(x: side + lead + Self.kindGap, y: y, width: popUp.width, height: popUp.height))
    if let profileLabel {
      let start = side + lead + Self.kindGap + popUp.width + Self.kindGap
      let profile = min(textWidth(profileLabel), max(0, side + room - start))
      let height = profileLabel.cell?.cellSize.height ?? 0
      _ = place(profileLabel, x: side + room - profile, y: y + ((popUp.height - height) / 2).rounded(), width: profile)
    }
    y += popUp.height + Self.rowGap

    let box = ImportCheckbox.side, textX = side + box + Self.checkboxGap
    for (index, row) in rows.enumerated() {
      if index > 0 { y += Self.kindGap }
      put(row.checkbox, NSRect(x: side, y: y, width: box, height: box))
      let titleBottom = place(row.title, x: textX, y: y, width: side + room - textX)
      let bottom = place(row.cost, x: textX, y: titleBottom + 1, width: side + room - textX)
      let area = NSRect(x: side, y: y, width: room, height: bottom - y)
      row.checkbox.clickArea = convert(area, to: row.checkbox)
      y = bottom
    }

    y = place(summaryLabel, x: side, y: y + Self.summaryGap, width: room) + Self.keepGap
    let glyph: CGFloat = 16, pad: CGFloat = 10
    let noteX = side + pad + glyph + 8
    let noteBottom = place(keepLabel, x: noteX, y: y + 9, width: side + room - pad - noteX)
    put(keepGlyph, NSRect(x: side + pad, y: (y + (noteBottom + 9 - y - glyph) / 2).rounded(), width: glyph,
                          height: glyph))
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    keepField.frame = NSRect(x: side, y: y, width: room, height: noteBottom + 9 - y)
    CATransaction.commit()
    y = noteBottom + 9 + Self.actionsGap

    // The long wait's text takes two lines beside the buttons, which may be a little more than their height.
    let buttons = ButtonGroup(cancel: cancelButton, action: clearButton)
    let size = style.glyphSize
    let progressX = style.reduceMotion ? side : side + size + 8
    let progressWidth = side + room - buttons.rowWidth - Self.summaryGap - progressX
    let progressHeight = place(progressLabel, x: progressX, y: 0, width: progressWidth)
    let line = NSRect(x: side, y: y, width: room,
                      height: max(DialogMetrics.buttonHeight, state.isClearing ? progressHeight : 0))
    buttons.placeRow(in: line, at: .trailing)
    put(spinner, NSRect(x: side, y: (line.midY - size / 2).rounded(), width: size, height: size))
    _ = place(progressLabel, x: progressX, y: (line.midY - progressHeight / 2).rounded(), width: progressWidth)
    return line.maxY + side
  }

  /// A kind's title and cost belong to its checkbox.
  override func hitTest(_ point: NSPoint) -> NSView? {
    let hit = rows.first { $0.checkbox.takesClick(at: $0.checkbox.convert(point, from: superview)) }
    return isHidden ? nil : hit?.checkbox ?? super.hitTest(point)
  }
}
