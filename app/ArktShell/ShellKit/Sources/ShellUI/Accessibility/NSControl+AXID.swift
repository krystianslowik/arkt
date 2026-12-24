import AppKit

extension NSControl {
  /// Sets `identifier` on the control and on its cell. AppKit hands accessibility clients the cell of a control
  /// (a button's parent lists its `NSButtonCell`), and the cell does not report an identifier set only on the control.
  func setAccessibilityIdentifierWithCell(_ identifier: String) {
    setAccessibilityIdentifier(identifier)
    cell?.setAccessibilityIdentifier(identifier)
  }

  /// Sets the label on the control and on its cell: the cell does not report one set only on the control either.
  func setAccessibilityLabelWithCell(_ label: String?) {
    setAccessibilityLabel(label)
    cell?.setAccessibilityLabel(label)
  }

  /// Sets the value on the control and on its cell, for the same reason.
  func setAccessibilityValueWithCell(_ value: Any?) {
    setAccessibilityValue(value)
    cell?.setAccessibilityValue(value)
  }

  /// Sets the help on the control and on its cell. Help set only on the control reaches the cell while the cell has
  /// none of its own.
  func setAccessibilityHelpWithCell(_ help: String?) {
    setAccessibilityHelp(help)
    cell?.setAccessibilityHelp(help)
  }

  /// Names a control that shows only a symbol (#1114): `name` is its tooltip and what VoiceOver says. AppKit offers
  /// the tooltip as help too, so the help is emptied; else VoiceOver would say the same words twice.
  func setNameAndToolTip(_ name: String?) {
    toolTip = name
    setAccessibilityLabelWithCell(name)
    setAccessibilityHelpWithCell("")
  }
}

extension NSControl {
  /// What a container that overrides `accessibilityChildren()` lists for this button or text field: its cell, or
  /// nothing while the cell is not an element. AppKit passes such a list on as it is, and the control's view in it is
  /// an element of unknown role without a press, around the cell that has both (#799).
  var listedAccessibilityElements: [Any] {
    guard let cell else { return [self] }
    return cell.isAccessibilityElement() ? [cell] : []
  }
}

extension NSView {
  /// Takes a view out of what VoiceOver reaches, for a text or an image that something else already says. A control is
  /// offered through its cell, so `setAccessibilityElement(false)` on the control alone leaves its text readable
  /// (#1094). Make sure the text is said elsewhere, on the element's cell too when that element is a control.
  func hideFromAccessibility() {
    setAccessibilityElement(false)
    (self as? NSControl)?.cell?.setAccessibilityElement(false)
  }
}
