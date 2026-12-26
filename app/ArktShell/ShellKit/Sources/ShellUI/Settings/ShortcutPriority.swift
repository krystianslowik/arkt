import AppKit
import Carbon.HIToolbox

/// Who gets a command's key first while a page has the keyboard (#441, BH-200).
public enum ShortcutPriority: String, CaseIterable, Sendable {
  case arkt
  /// The page first; the command runs when the page did not use the key.
  case website
  /// The first press is the page's, a second one within `ShortcutRouter.secondPress` is Arkt's.
  case pressTwice

  /// Quit stays Arkt's, so no page can keep the user from quitting by keyboard.
  @MainActor static func canChange(_ id: ShortcutActionID) -> Bool { id != ShortcutCommands.quit }
}

/// Decides for one window whether a key press goes to the main menu before the page.
struct ShortcutRouter {
  /// How long after the first press a second one counts, in seconds.
  static let secondPress: TimeInterval = 1

  private var firstPress: (id: ShortcutActionID, time: TimeInterval)?

  /// Without a choice of the user: the reserved keys and the recorded ones. Times are the events' own, so a busy main
  /// thread does not turn two presses into one.
  @MainActor
  mutating func menuComesFirst(for event: NSEvent, in menu: NSMenu?, reserved: ReservedKeys) -> Bool {
    guard let (id, priority) = ShortcutCatalog.chosenPriority(for: event, in: menu) else {
      firstPress = nil
      return reserved.matches(event) || ShortcutCatalog.reserves(event, in: menu)
    }
    guard priority == .pressTwice else {
      firstPress = nil
      return priority == .arkt
    }
    if event.isARepeat { return false }   // a held key is one press
    if let first = firstPress, first.id == id {
      let wait = event.timestamp - first.time
      if wait == 0 { return false }       // the same event, offered again
      if wait > 0, wait <= Self.secondPress {
        firstPress = nil
        return true
      }
    }
    firstPress = (id, event.timestamp)
    return false
  }
}

extension ReservedKeys {
  /// Whether a command with `binding` has a reserved key.
  func contains(_ binding: ShortcutBinding) -> Bool {
    let binding = binding.canonical
    if let code = Self.keyCodes[binding.key] {
      return matches(keyCode: UInt16(code), character: nil, modifiers: binding.modifiers)
    }
    return matches(keyCode: .max, character: binding.key, modifiers: binding.modifiers)
  }

  /// The keys of the table that type no character.
  private static let keyCodes: [String: Int] = [
    "\t": kVK_Tab, String(UnicodeScalar(UInt32(NSF12FunctionKey))!): kVK_F12,
    String(UnicodeScalar(UInt32(NSRightArrowFunctionKey))!): kVK_RightArrow,
    String(UnicodeScalar(UInt32(NSLeftArrowFunctionKey))!): kVK_LeftArrow,
  ]
}
