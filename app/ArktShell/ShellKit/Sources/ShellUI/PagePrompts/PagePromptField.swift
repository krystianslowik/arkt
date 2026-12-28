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
  /// Names to choose from, in a menu at the field's end.
  var names: [String] = [] {
    didSet {
      guard names != oldValue else { return }
      menuButton.isHidden = names.count < 2
      needsLayout = true
    }
  }
  let menuButton = ShellIconButton(symbol: "chevron.up.chevron.down", label: "Saved user names",
                                   size: ControlStyle.small)
  /// Stands for the field where the keyboard goes through buttons (a card): pressing it starts editing.
  let editButton = PagePromptEditButton()
  /// In a card: the keyboard leaves the field for the control one before (-1) or after (1) it, or stays on it (0).
  var onLeave: (@MainActor (Int) -> Void)?

  /// `isFixed`: only shows that there is something, and takes no typing.
  init(_ kind: Kind, label: String, placeholder: String = "", isFixed: Bool = false) {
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
    // Not `isScrollable`, which would cut a long name without a sign; while it is edited the field scrolls anyway.
    field.lineBreakMode = .byTruncatingTail
    field.cell?.usesSingleLineMode = true
    field.delegate = self
    field.isEditable = !isFixed
    field.isSelectable = !isFixed
    field.setAccessibilityLabelWithCell(label)
    field.setAccessibilityIdentifierWithCell(kind == .password ? AXID.PagePrompt.password : AXID.PagePrompt.userName)
    focus.onFocus = { [weak self] in
      self?.ring.setFocused(true)
      self?.scrollAboveFade()
    }
    addSubview(field)
    menuButton.isHidden = true
    menuButton.target = self
    menuButton.action = #selector(showNames(_:))
    addSubview(menuButton)
    editButton.setAccessibilityLabelWithCell("Edit \(label.lowercased())")
    editButton.target = self
    editButton.action = #selector(startEditing(_:))
    editButton.isHidden = true
    addSubview(editButton)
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
    let side = menuButton.size.height
    let end = menuButton.isHidden ? Self.inset : (bounds.height - side) / 2 + side + ControlStyle.iconGap
    let mirrored = userInterfaceLayoutDirection == .rightToLeft
    field.frame = NSRect(x: mirrored ? end : Self.inset, y: ((bounds.height - height) / 2).rounded(),
                         width: max(0, bounds.width - Self.inset - end), height: height)
    let edge = (bounds.height - side) / 2
    menuButton.frame = NSRect(x: mirrored ? edge : bounds.width - edge - side, y: edge, width: side, height: side)
    editButton.frame = bounds
  }

  func showKeyboardFocus(_ focused: Bool) { ring.setFocused(focused) }

  @objc private func startEditing(_ sender: Any?) { window?.makeFirstResponder(field) }

  @objc private func showNames(_ sender: Any?) {
    let menu = NSMenu()
    for name in names {
      let item = NSMenuItem(title: PromptText.clean(name), action: #selector(chooseName(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = name
      item.state = name == field.stringValue ? .on : .off
      menu.addItem(item)
    }
    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.maxY), in: self)
  }

  @objc func chooseName(_ item: NSMenuItem) {
    guard let name = item.representedObject as? String else { return }
    field.abortEditing()
    field.stringValue = name
    onEdit?(name)
  }

  /// The whole box is the field.
  override func mouseDown(with event: NSEvent) { if field.isEditable { window?.makeFirstResponder(field) } }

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
    if let onLeave {
      let steps: [Selector: Int] = [
        #selector(NSResponder.insertTab(_:)): 1, #selector(NSResponder.insertBacktab(_:)): -1,
        #selector(NSResponder.insertNewline(_:)): 0, #selector(NSResponder.cancelOperation(_:)): 0,
      ]
      if let step = steps[selector] {
        onLeave(step)
        return true
      }
    }
    let deletes = [#selector(NSResponder.deleteBackward(_:)), #selector(NSResponder.deleteForward(_:)),
                   #selector(NSResponder.deleteWordBackward(_:)), #selector(NSResponder.deleteToBeginningOfLine(_:))]
    guard showsSavedDots, deletes.contains(selector) else { return false }
    onEdit?("")
    return true
  }
}

/// Draws nothing and takes no clicks: the field under it does both.
@MainActor
final class PagePromptEditButton: NSButton {
  init() {
    super.init(frame: .zero)
    title = ""
    isBordered = false
    bezelStyle = .regularSquare
    isTransparent = true
    focusRingType = .none
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var acceptsFirstResponder: Bool { false }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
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
