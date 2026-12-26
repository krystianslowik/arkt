import AppKit

/// The content of a window over a page whose controls one reaches with F6 or Tab: the infobar strip, the message cards.
/// It is the first responder while the keyboard is in the window; the controls themselves never are.
@MainActor
class MessageKeyView: NSView {
  /// The keys while F6 or Tab has put the keyboard in the window (#478); nil otherwise, and then the view takes none.
  var keyHandler: (@MainActor (NSEvent) -> Bool)?

  override var acceptsFirstResponder: Bool { keyHandler != nil }

  /// The control the keyboard is on while the strip holds it (#941): what accessibility reports as focused while the
  /// stack is the first responder, so VoiceOver speaks the control ("OK, button"), not the stack. Reported as the
  /// element its row lists (#1006), as AppKit does for a focused button.
  weak var focusedControl: NSButton?

  override var accessibilityFocusedUIElement: Any? {
    focusedControl?.listedAccessibilityElements.first ?? super.accessibilityFocusedUIElement
  }

  override func keyDown(with event: NSEvent) {
    if keyHandler?(event) != true { super.keyDown(with: event) }
  }
}

enum KeyCode {
  static let tab: UInt16 = 48
  static let returnKey: UInt16 = 36
  static let enter: UInt16 = 76
  static let space: UInt16 = 49
  static let escape: UInt16 = 53
  static let f6: UInt16 = 97
  static let left: UInt16 = 123
  static let right: UInt16 = 124
  static let down: UInt16 = 125
  static let up: UInt16 = 126
}
