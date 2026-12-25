import AppKit

/// The field editor of the find field. It remembers the modifiers of the last key it saw, because the `insertNewline:`
/// that Return and Shift-Return both become does not say whether Shift was down.
@MainActor
final class FindBarEditor: NSTextView {
  private(set) var lastModifiers: NSEvent.ModifierFlags = []

  override func keyDown(with event: NSEvent) {
    lastModifiers = event.modifierFlags
    super.keyDown(with: event)
  }
}

@MainActor
final class FindBarFieldCell: NSTextFieldCell {
  private let editor: FindBarEditor = {
    let editor = FindBarEditor(frame: .zero)
    editor.isFieldEditor = true
    return editor
  }()

  override func fieldEditor(for controlView: NSView) -> NSTextView? { editor }
}

/// The bare text field of the find bar: no bezel, no background, no focus ring (the pill is the field), one line that
/// scrolls inside its frame, never wraps and never grows the bar.
@MainActor
final class FindBarField: NSTextField {
  override class var cellClass: AnyClass? {
    get { FindBarFieldCell.self }
    set {}
  }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    isBordered = false
    isBezeled = false
    drawsBackground = false
    focusRingType = .none
    font = ShellType.body.font
    usesSingleLineMode = true
    cell?.isScrollable = true
    cell?.wraps = false
    cell?.lineBreakMode = .byClipping
    wantsLayer = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var mouseDownCanMoveWindow: Bool { false }
}

/// An icon button of a 36 bar (find and zoom).
@MainActor
final class FindBarButton: ShellIconButton {
  init(symbol: String, label: String, identifier: String) {
    super.init(frame: .zero)
    size = FindBarLayout.button
    ringGap = ControlStyle.barRingGap
    symbolName = symbol
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setNameAndToolTip(label)
    setAccessibilityIdentifierWithCell(identifier)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override func accessibilityPerformPress() -> Bool {
    guard isEnabled else { return false }
    performClick(nil)
    return true
  }
}
