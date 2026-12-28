import AppKit

// The Profiles group's own views (#611, design/profiles): the monogram, the name field, the Spaces of a profile and
// the open block.

/// A profile's 24 pt tile: its first letter in white on the profile's own color, the same in light and dark.
/// Decorative.
@MainActor
final class SettingsProfileMonogram: NSView {
  static let side: CGFloat = 24
  private static let letterSize: CGFloat = 12
  /// By `SettingsProfile.color`. White has at least 5.2:1 on each.
  static let colors: [RGBA] = [0x5F6E50, 0x4A6A98, 0x85607A, 0x5A6B7C, 0x8A6638, 0x8C5A50, 0x3F7272, 0x6A62A0]
    .map { .srgb(hex: $0) }
  var name: String { didSet { if name != oldValue { needsDisplay = true } } }
  private let color: RGBA

  init(name: String, color: Int) {
    self.name = name
    self.color = Self.colors[abs(color) % Self.colors.count]
    super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
    setAccessibilityElement(false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  var letter: String {
    name.trimmingCharacters(in: .whitespacesAndNewlines).first.map { String($0).uppercased() } ?? ""
  }

  override func draw(_ dirtyRect: NSRect) {
    color.nsColor().setFill()
    ControlStyle.bezier(in: bounds, corner: ShellRadius.small).fill()
    let font = NSFont.systemFont(ofSize: Self.letterSize, weight: .bold)
    let text = NSAttributedString(string: letter, attributes: [.font: font, .foregroundColor: NSColor.white])
    let size = text.size()
    text.draw(at: NSPoint(x: ((bounds.width - size.width) / 2).rounded(),
                          y: ((bounds.height - size.height) / 2).rounded()))
  }
}

/// The arrow at the end of a profile's row; the row is the button. Decorative.
@MainActor
final class SettingsRowChevron: NSView {
  private let symbol: String

  init(isOpen: Bool) {
    symbol = isOpen ? "chevron.up" : "chevron.down"
    super.init(frame: .zero)
    setAccessibilityElement(false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var intrinsicContentSize: NSSize { NSSize(width: 14, height: 14) }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func draw(_ dirtyRect: NSRect) {
    let color = ShellTokens.controlIcon.resolve(archiveFlavor)
    SymbolImageCache.shared.symbol(symbol, box: 12, weight: .medium, color: color,
                                   scale: window?.backingScaleFactor ?? 2)
      .draw(in: NSRect(x: 1, y: 1, width: 12, height: 12))
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }
}

// MARK: - Name

/// The field inside `SettingsProfileNameField`. The field editor holds the keyboard while it edits, so the ring follows
/// the editing session.
@MainActor
final class SettingsNameTextField: NSTextField {
  var onFocusChange: (@MainActor (Bool) -> Void)?

  override var mouseDownCanMoveWindow: Bool { false }

  override func becomeFirstResponder() -> Bool {
    let became = super.becomeFirstResponder()
    if became { onFocusChange?(true) }
    return became
  }

  override func textDidEndEditing(_ notification: Notification) {
    super.textDidEndEditing(notification)
    onFocusChange?(false)
  }
}

/// A profile's name as a field: 28 high, 320 wide. Return and leaving report; Escape puts the first text back, or
/// reports when nothing changed.
@MainActor
final class SettingsProfileNameField: NSView, NSTextFieldDelegate {
  static let size = NSSize(width: 320, height: ControlStyle.normal.height)
  let field: SettingsNameTextField
  /// The name before any typing.
  let original: String
  var onChange: (@MainActor (String) -> Void)?
  var onReturn: (@MainActor (String) -> Void)?
  /// The keyboard went elsewhere.
  var onLeave: (@MainActor (String) -> Void)?
  /// Escape with nothing to put back.
  var onEscape: (@MainActor () -> Void)?
  /// The pane replaces this view by a new one with the same text: losing the keyboard then is not leaving.
  var isBeingReplaced = false
  private(set) lazy var keyboardFocusRing = KeyboardFocusRingView.attach(outside: self,
                                                                         radius: ControlStyle.normal.corner)
  private var undoReporter: FieldUndoReporter?

  init(name: String) {
    original = name
    field = SettingsNameTextField(string: name)
    super.init(frame: NSRect(origin: .zero, size: Self.size))
    wantsLayer = true
    layer?.cornerRadius = ControlStyle.normal.corner
    layer?.cornerCurve = .continuous
    layer?.masksToBounds = false
    field.isBordered = false
    field.isBezeled = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.font = ShellType.body.font
    field.lineBreakMode = .byTruncatingTail
    field.cell?.isScrollable = true
    field.cell?.wraps = false
    field.cell?.usesSingleLineMode = true
    field.delegate = self
    field.setAccessibilityLabelWithCell("Name")
    field.toolTip = name
    field.onFocusChange = { [weak self] focused in self?.focusChanged(focused) }
    addSubview(field)
    undoReporter = FieldUndoReporter(field)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  /// The text now, the field editor's while it edits.
  var text: String {
    get { field.currentEditor()?.string ?? field.stringValue }
    set {
      field.stringValue = newValue
      field.currentEditor()?.string = newValue
      onChange?(newValue)
    }
  }

  /// The saved name, which is what was typed without the spaces at its ends: no change to report.
  func setTextQuietly(_ name: String) {
    field.stringValue = name
    field.currentEditor()?.string = name
  }

  var isEditing: Bool { field.currentEditor() != nil }

  override var isFlipped: Bool { true }
  override var wantsUpdateLayer: Bool { true }

  override func updateLayer() {
    let flavor = archiveFlavor
    layer?.backgroundColor = ShellTokens.tabCurrent.resolve(flavor).cgColor
    layer?.borderWidth = 1
    let edge = ControlStyle.increaseContrast() ? ShellTokens.increasedContrastEdge : ShellTokens.controlFill1
    layer?.borderColor = edge.resolve(flavor).cgColor
    field.textColor = ShellTokens.primaryText.resolve(flavor).nsColor()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }

  override func layout() {
    super.layout()
    let height = ceil(field.intrinsicContentSize.height)
    field.frame = NSRect(x: 10, y: ((bounds.height - height) / 2).rounded(), width: max(0, bounds.width - 20),
                         height: height)                           // AppKit draws the text 2 inside
  }

  private func focusChanged(_ focused: Bool) {
    keyboardFocusRing.setFocused(focused)
    if !focused, !isBeingReplaced { onLeave?(field.stringValue) }
  }

  func controlTextDidChange(_ obj: Notification) { onChange?(text) }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    switch selector {
    case #selector(NSResponder.insertNewline(_:)):
      onReturn?(textView.string)
      return true
    case #selector(NSResponder.cancelOperation(_:)):
      if textView.string == original {
        onEscape?()
      } else {
        text = original
        textView.selectAll(nil)
      }
      return true
    default:
      return false
    }
  }
}

// MARK: - Spaces

/// The Spaces of an open profile: swatch and name each, 16 apart, wrapping; "None" without one. Text, not controls.
@MainActor
final class SettingsProfileSpacesView: SettingsBlockView {
  private let chips: [(swatch: NSView, label: NSTextField)]
  private let none: NSTextField?
  private static let swatch: CGFloat = 16, swatchGap: CGFloat = 6, gap: CGFloat = 16, rowGap: CGFloat = 6
  private static let maximumWidth: CGFloat = 240, padding: CGFloat = 6

  init(_ spaces: [SettingsSpaceSummary]) {
    chips = spaces.map {
      let label = settingsLabel($0.title, size: 13, wraps: false)
      label.toolTip = $0.title
      return (SettingsSpaceSwatch(colors: $0.gradient, icon: $0.icon, size: Self.swatch), label)
    }
    none = spaces.isEmpty ? settingsLabel("None", size: 13, wraps: false) : nil
    super.init(frame: .zero)
    for chip in chips { [chip.swatch, chip.label].forEach(addSubview) }
    if let none { addSubview(none) }
    restyle()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override func fittingHeight(width: CGFloat) -> CGFloat { arrange(width: width, apply: false) }

  override func layout() {
    super.layout()
    _ = arrange(width: bounds.width, apply: true)
  }

  private func arrange(width: CGFloat, apply: Bool) -> CGFloat {
    let line = ceil((none ?? chips.first?.label)?.intrinsicContentSize.height ?? Self.swatch)
    if apply { none?.frame = NSRect(x: 0, y: Self.padding, width: width, height: line) }
    var x: CGFloat = 0, y = Self.padding
    for chip in chips {
      // The whole cell: a label's intrinsic width leaves out the cell's text inset, and a short name would be cut.
      let text = chip.label.cell?.cellSize.width ?? chip.label.intrinsicContentSize.width
      let natural = Self.swatch + Self.swatchGap + ceil(text)
      let chipWidth = min(natural, Self.maximumWidth, width)
      if x > 0, x + chipWidth > width { (x, y) = (0, y + line + Self.rowGap) }
      if apply {
        chip.swatch.frame = NSRect(x: x, y: y + ((line - Self.swatch) / 2).rounded(), width: Self.swatch,
                                   height: Self.swatch)
        let textX = x + Self.swatch + Self.swatchGap
        chip.label.frame = NSRect(x: textX, y: y, width: x + chipWidth - textX, height: line)
      }
      x += chipWidth + Self.gap
    }
    return y + line + Self.padding
  }

  private func restyle() {
    let flavor = archiveFlavor
    for chip in chips { chip.label.textColor = ShellTokens.primaryText.resolve(flavor).nsColor() }
    none?.textColor = ShellTokens.secondaryText.resolve(flavor).nsColor()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    restyle()
  }
}

// MARK: - The open block

/// An open profile, or a new one being named: the monogram and the name field on a first line of 44, then a name's
/// problem, the lines with a label of 176, and the last line. One fill, no motion.
@MainActor
final class SettingsProfileBlock: SettingsBlockView {
  /// What stands on the last line.
  enum Footer {
    /// Delete Profile..., with the reason beside it while it is off.
    case delete(ArchiveLinkButton, reason: String?)
    case note(String)
    /// A new profile: what it is for, then the name's problem beside the two buttons.
    case create(note: String, cancel: NSButton, create: NSButton)
  }

  let monogram: SettingsProfileMonogram
  let name: SettingsProfileNameField
  /// Covers the first line, under the field: closes the block.
  private let close: SettingsRowButton?
  private let chevron = SettingsRowChevron(isOpen: true)
  private let lines: [(label: NSTextField, value: NSView)]
  private let footer: Footer
  private let footerText: NSTextField?
  let problem = settingsLabel("", size: 12)

  static let firstLine: CGFloat = 44, line: CGFloat = 36, labelWidth: CGFloat = 176
  private static let side: CGFloat = 8, gap: CGFloat = 12, footerAbove: CGFloat = 2
  /// Where the names of closed rows start.
  private static let textX = SettingsMetrics.rowPaddingLeading + SettingsProfileMonogram.side + 12
  /// AppKit draws a label's text this far inside its frame.
  private static let textInset: CGFloat = 2

  init(monogram: SettingsProfileMonogram, name: SettingsProfileNameField, close: SettingsRowButton?,
       lines: [(label: String, value: NSView)], footer: Footer) {
    self.monogram = monogram
    self.name = name
    self.close = close
    self.lines = lines.map { (settingsLabel($0.label, size: 13, wraps: false), $0.value) }
    self.footer = footer
    footerText = switch footer {
    case .delete(_, let reason): reason.map { settingsLabel($0, size: 12) }
    case .note(let text): settingsLabel(text, size: 12)
    case .create(let note, _, _): settingsLabel(note, size: 12)
    }
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = SettingsMetrics.groupRadius - SettingsMetrics.groupPadding
    layer?.cornerCurve = .continuous
    // Tab's order.
    if let close { [close, chevron].forEach(addSubview) }
    [monogram, name, problem].forEach(addSubview)
    for line in self.lines { [line.label, line.value].forEach(addSubview) }
    switch footer {
    case .delete(let button, _): addSubview(button)
    case .note: break
    case .create(_, let cancel, let create): [cancel, create].forEach(addSubview)
    }
    if let footerText { addSubview(footerText) }
    problem.isHidden = true
    restyle()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  /// Shows why the name cannot be used; the owner lays the pane out again when this answers true.
  func show(_ text: String?) -> Bool {
    guard problem.stringValue != text ?? "" else { return false }
    problem.stringValue = text ?? ""
    problem.isHidden = text == nil
    needsLayout = true
    if case .create = footer { return false }              // it has room beside the buttons
    return true
  }

  override func fittingHeight(width: CGFloat) -> CGFloat { arrange(width: width, apply: false) }

  override func layout() {
    super.layout()
    _ = arrange(width: bounds.width, apply: true)
  }

  private func arrange(width: CGFloat, apply: Bool) -> CGFloat {
    func place(_ view: NSView, x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, in line: CGFloat) {
      if apply { view.frame = NSRect(x: x, y: y + ((line - height) / 2).rounded(), width: width, height: height) }
    }
    func text(_ field: NSTextField, x: CGFloat, y: CGFloat, to end: CGFloat, atLeast line: CGFloat) -> CGFloat {
      let room = max(40, end - x), height = settingsTextHeight(field, width: room), full = max(line, height + 8)
      place(field, x: x, y: y, width: room, height: height, in: full)
      return full
    }
    let edge = Self.textX + Self.textInset, end = width - Self.side
    if apply { close?.frame = NSRect(x: 0, y: 0, width: width, height: Self.firstLine) }
    place(monogram, x: SettingsMetrics.rowPaddingLeading, y: 0, width: SettingsProfileMonogram.side,
          height: SettingsProfileMonogram.side, in: Self.firstLine)
    let field = SettingsProfileNameField.size
    place(name, x: edge, y: 0, width: min(field.width, end - 30 - edge), height: field.height, in: Self.firstLine)
    let arrow = chevron.intrinsicContentSize
    place(chevron, x: end - arrow.width, y: 0, width: arrow.width, height: arrow.height, in: Self.firstLine)
    var y = Self.firstLine
    if case .create(_, let cancel, let create) = footer {
      if let footerText { y += text(footerText, x: Self.textX, y: y, to: end, atLeast: 22) }
      let group = ButtonGroup(cancel: cancel, action: create), height = create.intrinsicContentSize.height
      let full = text(problem, x: Self.textX, y: y, to: end - group.rowWidth - Self.gap, atLeast: height)
      if apply { group.placeRow(in: NSRect(x: edge, y: y, width: end - edge, height: full), at: .trailing) }
      return y + full + Self.side
    }
    if !problem.isHidden { y += text(problem, x: Self.textX, y: y, to: end, atLeast: 22) }
    let valueX = edge + Self.labelWidth + Self.gap
    for line in lines {
      let isBlock = line.value is SettingsBlockView, room = end - valueX
      let size = isBlock ? NSSize(width: room, height: line.value.fitting(width: room))
        : line.value.intrinsicContentSize
      let full = max(Self.line, size.height)
      place(line.value, x: valueX, y: y, width: size.width, height: size.height, in: full)
      let height = ceil(line.label.intrinsicContentSize.height)
      place(line.label, x: Self.textX, y: y, width: Self.labelWidth + Self.gap, height: height, in: full)
      y += full
    }
    y += Self.footerAbove
    var x = Self.textX, lineHeight = Self.line
    if case .delete(let button, _) = footer {
      let size = button.intrinsicContentSize
      x = edge - button.textInset + size.width + Self.gap
      let height = footerText.map { text($0, x: x, y: y, to: end, atLeast: Self.line) } ?? Self.line
      place(button, x: edge - button.textInset, y: y, width: size.width, height: size.height, in: height)
      lineHeight = height
    } else if let footerText {
      lineHeight = text(footerText, x: x, y: y, to: end, atLeast: Self.line)
    }
    return y + lineHeight + Self.side
  }

  private func restyle() {
    let flavor = archiveFlavor
    layer?.backgroundColor = ShellTokens.controlFill0.resolve(flavor).cgColor
    layer?.borderWidth = ControlStyle.increaseContrast() ? 1 : 0
    layer?.borderColor = ShellTokens.increasedContrastEdge.resolve(flavor).cgColor
    problem.textColor = AlertTokens.destructiveText.resolve(flavor).nsColor()
    let secondary = ShellTokens.secondaryText.resolve(flavor).nsColor()
    footerText?.textColor = secondary
    for line in lines { line.label.textColor = secondary }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    restyle()
  }
}

extension NSView {
  fileprivate func fitting(width: CGFloat) -> CGFloat {
    (self as? SettingsBlockView)?.fittingHeight(width: width) ?? intrinsicContentSize.height
  }
}
