import AppKit
import Motion

/// The Edit Pin popover's measures (design/edit-pin): 320 pt wide, padding 16, fields 28 high.
enum EditPinMetrics {
  static let width: CGFloat = 320
  static let padding = PopoverMetrics.formPadding
  static let titleHeight = PopoverMetrics.titleHeight
  static let titleGap: CGFloat = 12
  /// Between a field and the next label.
  static let labelGap: CGFloat = 10
  static let labelHeight: CGFloat = 16
  /// Between a label and its field.
  static let labelToField: CGFloat = 4
  static let fieldHeight = ControlStyle.normal.height
  static let fieldRadius = ControlStyle.fieldCorner(height: fieldHeight)
  static let fieldInset: CGFloat = 9
  static let errorGap: CGFloat = 5
  static let errorHeight: CGFloat = 14
  static let glyphSize: CGFloat = 12
  static let actionsGap: CGFloat = 16
  static let buttonHeight = ControlStyle.normal.height

  /// The popover's height, with or without the invalid address line.
  static func height(showingError: Bool) -> CGFloat {
    let fields = titleGap + 2 * (labelHeight + labelToField + fieldHeight) + labelGap
    let error = showingError ? errorGap + errorHeight : 0
    return padding + titleHeight + fields + error + actionsGap + buttonHeight + padding
  }
}

/// Motion of the invalid address line; the popover's own is `PopoverMotion`.
enum EditPinMotion {
  static let errorDuration: CFTimeInterval = FadeDuration.standard
  static let errorFadeKey = "editPin.errorFade"

  /// How long the popover takes to grow by the invalid address line: 0.15 s, or nil (at once) with Reduce Motion,
  /// where only the line's fade remains.
  static func errorResizeDuration(reducesMotion: Bool) -> CFTimeInterval? {
    reducesMotion ? nil : errorDuration
  }
}

/// One of the popover's fields: a recessed rounded field (`ArchiveTokens.listField`, radius 8) holding a plain text
/// field that scrolls a long value on one line. A 1 pt `destructiveText` ring marks an invalid address.
@MainActor
final class EditPinFieldView: NSView {
  let field = EditPinTextField(string: "")
  private(set) lazy var focusRing = KeyboardFocusRingView.attach(outside: self, radius: EditPinMetrics.fieldRadius)
  var showsError = false { didSet { if showsError != oldValue { needsDisplay = true } } }

  init(label: String, identifier: String) {
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = EditPinMetrics.fieldRadius
    layer?.cornerCurve = .continuous
    field.isBordered = false
    field.isBezeled = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.font = ShellType.body.font
    field.lineBreakMode = .byClipping
    field.cell?.isScrollable = true
    field.cell?.wraps = false
    field.cell?.usesSingleLineMode = true
    field.setAccessibilityLabelWithCell(label)
    field.setAccessibilityIdentifierWithCell(identifier)
    field.onFocusChange = { [weak self] focused in self?.focusRing.setFocused(focused) }
    addSubview(field)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }
  override var wantsUpdateLayer: Bool { true }

  override func updateLayer() {
    let flavor = archiveFlavor
    layer?.backgroundColor = ArchiveTokens.listField.resolve(flavor).cgColor
    layer?.borderWidth = showsError ? 1 : 0
    layer?.borderColor = ArchiveTokens.destructiveText.resolve(flavor).cgColor
    field.textColor = ShellTokens.primaryText.resolve(flavor).nsColor()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }

  override func layout() {
    super.layout()
    let height = ceil(field.intrinsicContentSize.height)
    let inset = EditPinMetrics.fieldInset
    field.frame = NSRect(x: inset, y: ((bounds.height - height) / 2).rounded(),
                         width: max(0, bounds.width - 2 * inset), height: height)
  }
}

/// A text field that reports when it takes and loses the keyboard, for its container's focus ring. The field
/// editor holds the keyboard while it edits, so the ring follows the editing session.
@MainActor
final class EditPinTextField: NSTextField {
  var onFocusChange: (@MainActor (Bool) -> Void)?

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

/// The Edit Pin popover (#363, design/edit-pin, direction B): a 320 pt panel with its tail at the
/// row or tile, holding the title, the Name and Pinned URL fields, the invalid address line, and the actions:
/// Use Current Page (a quiet link, leading), Cancel and Save (the one primary, Return).
///
/// AppKit and Core Animation, frames set directly. `EditPinController` owns the state and the keyboard; this view
/// lays it out.
@MainActor
final class EditPinView: NSView {
  let titleLabel = NSTextField(labelWithString: "")
  let nameLabel = NSTextField(labelWithString: "Name")
  let nameBox = EditPinFieldView(label: "Name", identifier: AXID.EditPin.name)
  let urlLabel = NSTextField(labelWithString: "Pinned URL")
  let urlBox = EditPinFieldView(label: "Pinned URL", identifier: AXID.EditPin.url)
  /// The invalid address line: the warning glyph and the reason.
  let errorLine = NSView()
  let errorGlyph = NSImageView()
  let errorLabel = NSTextField(labelWithString: EditPinForm.invalidAddressMessage)
  let useCurrentPageButton = ArchiveLinkButton(style: .secondary, title: "Use Current Page", fontSize: 13)
  let cancelButton = ArchivePillButton(style: .neutral, title: "Cancel", metrics: .normal)
  let saveButton = ArchivePillButton(style: .primary, title: "Save", metrics: .normal)
  /// The node the popover edits.
  let nodeID: NodeID

  var nameField: NSTextField { nameBox.field }
  var urlField: NSTextField { urlBox.field }
  var urlFieldShowsError: Bool { urlBox.showsError }

  /// Escape from a control that is not a field (the buttons).
  var onCancel: (() -> Void)?

  var tail = PopoverTail(edge: .leading, offset: PopoverMetrics.tailInset) { didSet { needsLayout = true } }
  private lazy var surface = PopoverSurface(in: layer, castsShadow: true)

  init(nodeID: NodeID, title: String) {
    self.nodeID = nodeID
    super.init(frame: NSRect(x: 0, y: 0, width: EditPinMetrics.width,
                             height: EditPinMetrics.height(showingError: false)))
    wantsLayer = true
    layer?.masksToBounds = false
    titleLabel.stringValue = title
    titleLabel.font = ShellType.dialogTitle.font
    titleLabel.lineBreakMode = .byTruncatingTail
    for label in [nameLabel, urlLabel] {
      label.font = ShellType.caption.font
      label.hideFromAccessibility()          // the fields carry the same names
    }
    errorLabel.font = ShellType.footnote.font
    errorLabel.lineBreakMode = .byTruncatingTail
    errorGlyph.image = NSImage(systemSymbolName: "exclamationmark.circle", accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
    errorGlyph.hideFromAccessibility()
    errorLine.addSubview(errorGlyph)
    errorLine.addSubview(errorLabel)
    errorLine.wantsLayer = true
    errorLine.isHidden = true
    useCurrentPageButton.setAccessibilityHelpWithCell("Sets the pinned URL to this tab's address")
    useCurrentPageButton.setAccessibilityIdentifierWithCell(AXID.EditPin.useCurrentPage)
    cancelButton.setAccessibilityLabelWithCell("Cancel")
    cancelButton.setAccessibilityIdentifierWithCell(AXID.EditPin.cancel)
    saveButton.setAccessibilityLabelWithCell("Save")
    saveButton.setAccessibilityIdentifierWithCell(AXID.EditPin.save)
    saveButton.keyEquivalent = "\r"
    for subview: NSView in [titleLabel, nameLabel, nameBox, urlLabel, urlBox, errorLine, useCurrentPageButton,
                            cancelButton, saveButton] {
      addSubview(subview)
    }
    nameField.nextKeyView = urlField
    urlField.nextKeyView = useCurrentPageButton
    useCurrentPageButton.nextKeyView = cancelButton
    cancelButton.nextKeyView = saveButton
    saveButton.nextKeyView = nameField
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilitySubrole(.dialog)
    setAccessibilityLabel(title)
    setAccessibilityIdentifier(AXID.EditPin.popover)
    restyle()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }
  override func cancelOperation(_ sender: Any?) { onCancel?() }
  /// Clicks on the surface stay in the popover; the window behind never sees them.
  override func mouseDown(with event: NSEvent) {}

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    restyle()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    needsLayout = true
  }

  /// Shows or hides the invalid address line and the field's ring; the line is the field's help while it shows.
  func setErrorShown(_ shown: Bool) {
    urlBox.showsError = shown
    errorLine.isHidden = !shown
    urlField.setAccessibilityHelpWithCell(shown ? EditPinForm.invalidAddressMessage : nil)
    needsLayout = true
  }

  // MARK: Layout

  override func layout() {
    super.layout()
    let m = EditPinMetrics.self
    let inner = bounds.width - 2 * m.padding, labelX = PopoverMetrics.labelInset
    var y = m.padding
    titleLabel.frame = NSRect(x: labelX, y: y, width: bounds.width - 2 * labelX, height: m.titleHeight)
    y += m.titleHeight
    for (label, box) in [(nameLabel, nameBox), (urlLabel, urlBox)] {
      y += label === nameLabel ? m.titleGap : m.labelGap
      label.frame = NSRect(x: labelX, y: y, width: bounds.width - 2 * labelX, height: m.labelHeight)
      y += m.labelHeight + m.labelToField
      box.frame = NSRect(x: m.padding, y: y, width: inner, height: m.fieldHeight)
      y += m.fieldHeight
    }
    if !errorLine.isHidden {
      y += m.errorGap
      errorLine.frame = NSRect(x: m.padding, y: y, width: inner, height: m.errorHeight)
      errorGlyph.frame = NSRect(x: 0, y: (m.errorHeight - m.glyphSize) / 2, width: m.glyphSize, height: m.glyphSize)
      let textX = m.glyphSize + 5
      errorLabel.frame = NSRect(x: textX, y: 0, width: inner - textX, height: m.errorHeight)
      y += m.errorHeight
    }
    y += m.actionsGap
    let line = NSRect(x: m.padding, y: y, width: inner, height: m.buttonHeight)
    ButtonGroup(cancel: cancelButton, action: saveButton).placeRow(in: line, at: .trailing)
    // Its text stands at the margin, not its edge.
    ButtonGroup(extra: [useCurrentPageButton])
      .placeRow(in: line.insetBy(dx: -useCurrentPageButton.textInset, dy: 0), at: .leading)
    surface.update(size: bounds.size, tail: tail, flavor: archiveFlavor, scale: window?.backingScaleFactor ?? 2)
  }

  private func restyle() {
    let flavor = archiveFlavor
    titleLabel.textColor = ShellTokens.primaryText.resolve(flavor).nsColor()
    for label in [nameLabel, urlLabel] { label.textColor = ShellTokens.secondaryText.resolve(flavor).nsColor() }
    let destructive = ArchiveTokens.destructiveText.resolve(flavor).nsColor()
    errorLabel.textColor = destructive
    errorGlyph.contentTintColor = destructive
    needsLayout = true
  }
}
