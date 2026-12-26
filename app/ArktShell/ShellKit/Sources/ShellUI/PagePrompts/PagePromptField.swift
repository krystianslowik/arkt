import AppKit

/// A field of a page prompt: a recessed box of 32 around a user name or a password, with the focus ring around it. It
/// tells what was typed and is never asked for it: a saved password shows as dots that are not its text.
@MainActor
final class PagePromptField: NSView, NSTextFieldDelegate {
  enum Kind { case userName, password }

  static let height = ControlStyle.large.height
  private static let corner = ControlStyle.fieldCorner(height: height)
  private static let inset: CGFloat = 10

  let field: NSTextField
  var onEdit: (@MainActor (String) -> Void)?
  /// Shows the dots of a saved password. They stand where a placeholder does, so the first key replaces all of them and
  /// there is no text to read back.
  var showsSavedDots = false { didSet { if showsSavedDots != oldValue { showPlaceholder() } } }
  private lazy var ring = KeyboardFocusRingView.attach(outside: self, radius: Self.corner)
  private let placeholder: String

  init(_ kind: Kind, label: String, placeholder: String = "") {
    let focus = FocusRelay()
    switch kind {
    case .userName:
      let plain = PromptTextField(string: "")
      plain.relay = focus
      field = plain
    case .password:
      let secure = PromptPasswordField(string: "")
      secure.relay = focus
      field = secure
    }
    self.placeholder = placeholder
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = Self.corner
    layer?.cornerCurve = .continuous
    field.isBordered = false
    field.isBezeled = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.font = ShellType.body.font
    field.lineBreakMode = .byTruncatingTail
    field.cell?.usesSingleLineMode = true
    field.cell?.isScrollable = true
    field.delegate = self
    field.setAccessibilityLabelWithCell(label)
    field.setAccessibilityIdentifierWithCell(kind == .password ? AXID.PagePrompt.password : AXID.PagePrompt.userName)
    focus.onFocus = { [weak self] in self?.ring.setFocused(true) }
    addSubview(field)
    IncreasedContrast.observe(self, selector: #selector(displayOptionsChanged(_:)))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }
  override var wantsUpdateLayer: Bool { true }

  override func updateLayer() {
    guard let layer else { return }
    layer.backgroundColor = ArchiveTokens.listField.resolve(archiveFlavor).cgColor
    IncreasedContrast.setEdge(on: layer, increased: ControlStyle.increaseContrast(), flavor: archiveFlavor)
    field.textColor = ShellTokens.primaryText.resolve(archiveFlavor).nsColor()
    showPlaceholder()
  }

  @objc private func displayOptionsChanged(_ note: Notification) { needsDisplay = true }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }

  private func showPlaceholder() {
    let text = showsSavedDots ? SignInForm.savedDots : placeholder
    let color = showsSavedDots ? ShellTokens.primaryText : ShellTokens.secondaryText
    field.placeholderAttributedString = NSAttributedString(string: text, attributes: [
      .font: ShellType.body.font, .foregroundColor: color.resolve(archiveFlavor).nsColor(),
    ])
    // VoiceOver says that one is there, not how many dots stand for it.
    let spoken = showsSavedDots ? "Saved password" : placeholder
    field.setAccessibilityPlaceholderValue(spoken)
    field.cell?.setAccessibilityPlaceholderValue(spoken)
  }

  override func layout() {
    super.layout()
    let height = ceil(field.intrinsicContentSize.height)
    field.frame = NSRect(x: Self.inset, y: ((bounds.height - height) / 2).rounded(),
                         width: max(0, bounds.width - 2 * Self.inset), height: height)
  }

  /// The whole box is the field.
  override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(field) }

  /// Shows `text` without telling that it was edited.
  func show(_ text: String) {
    if field.stringValue != text { field.stringValue = text }
  }

  /// Empties the field and its editor.
  func clear() {
    field.abortEditing()
    field.stringValue = ""
    showsSavedDots = false
  }

  func controlTextDidChange(_ notification: Notification) { onEdit?(field.stringValue) }
  func controlTextDidEndEditing(_ notification: Notification) { ring.setFocused(false) }

  /// Deleting takes the saved password away, though the field has no text that would change.
  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    let deletes = [#selector(NSResponder.deleteBackward(_:)), #selector(NSResponder.deleteForward(_:)),
                   #selector(NSResponder.deleteWordBackward(_:)), #selector(NSResponder.deleteToBeginningOfLine(_:))]
    guard showsSavedDots, deletes.contains(selector) else { return false }
    onEdit?("")
    return true
  }
}

/// A text field hands the keyboard to its editor at once, so it says when it got it.
@MainActor
private final class FocusRelay {
  var onFocus: (@MainActor () -> Void)?
}

@MainActor
private final class PromptTextField: NSTextField {
  var relay: FocusRelay?

  override func becomeFirstResponder() -> Bool {
    let became = super.becomeFirstResponder()
    if became { relay?.onFocus?() }
    return became
  }
}

@MainActor
private final class PromptPasswordField: NSSecureTextField {
  var relay: FocusRelay?

  override class var cellClass: AnyClass? {
    get { PromptPasswordCell.self }
    set {}
  }

  override func becomeFirstResponder() -> Bool {
    let became = super.becomeFirstResponder()
    if became { relay?.onFocus?() }
    return became
  }
}

/// VoiceOver hears whether something is typed, never how long it is.
@MainActor
private final class PromptPasswordCell: NSSecureTextFieldCell {
  override func accessibilityValue() -> Any? { stringValue.isEmpty ? "" : "Filled in" }
  override func accessibilityNumberOfCharacters() -> Int { 0 }
}
