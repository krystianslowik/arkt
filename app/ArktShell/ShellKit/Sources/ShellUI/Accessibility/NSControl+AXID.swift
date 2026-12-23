import AppKit

extension NSControl {
  /// Sets `identifier` on the control and on its cell. AppKit hands accessibility clients the cell of a control
  /// (a button's parent lists its `NSButtonCell`), and the cell does not report an identifier set only on the control.
  func setAccessibilityIdentifierWithCell(_ identifier: String) {
    setAccessibilityIdentifier(identifier)
    cell?.setAccessibilityIdentifier(identifier)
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
