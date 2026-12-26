import AppKit
import Carbon.HIToolbox

/// Who gets a command's key first while a page has the keyboard (#441, BH-200).
public enum ShortcutPriority: String, CaseIterable, Sendable {
  case arkt
  /// The page first; the command runs when the page did not use the key.
  case website
  /// The first press is the page's, a second one within `ShortcutRouter.secondPress` is Arkt's.
  case pressTwice

  var title: String {
    switch self {
    case .arkt: "Arkt first"
    case .website: "Website first"
    case .pressTwice: "Press twice for Arkt"
    }
  }

  /// Why a command shows no choice.
  static let fixedReason = "Always Arkt first, so no page can take it."
  /// Why Website first is off for a key without Command.
  static let websiteReason = "Needs a shortcut with Command."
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

extension ShortcutCatalog {
  /// Runs a key without Command that the user let the page have first and the page did not use. The engine itself
  /// gives an unused one with Command back to the menu.
  static func runUnused(_ event: NSEvent, in menu: NSMenu?) -> Bool {
    guard !event.modifierFlags.contains(.command), let chosen = chosenPriority(for: event, in: menu),
          chosen.priority != .arkt else { return false }
    return menu?.performKeyEquivalent(with: event) ?? false
  }

  /// The toast for a page that used `event`, a command the user made no choice for (BH-195); once per command until
  /// Arkt quits, because a page such as an editor uses the same few all day.
  static func pageUsedToast(for event: NSEvent, in menu: NSMenu?) -> (toast: Toast, command: ShortcutActionID)? {
    guard let model = menu.flatMap(boundModel(of:)),
          let id = command(for: event, among: model.catalog.lazy.map(\.id), of: model),
          model.priorities[id] == nil, model.priority(for: id) == .website, model.noteUsedByPage(id),
          let key = keyText(for: id, in: menu) else { return nil }
    return (Toast(text: "This page used \(key.hyphenated)", glyph: "keyboard", actionTitle: "Edit the shortcut",
                  isPolite: true), id)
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
