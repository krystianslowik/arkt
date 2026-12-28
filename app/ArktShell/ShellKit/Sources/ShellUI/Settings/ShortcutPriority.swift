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
  /// The same for New Little Arkt Window while its key works in every app (#354).
  static let systemWideReason = "Works in every app, so no page gets it."
  /// Why Website first is off for a key without Command.
  static let websiteReason = "Needs a shortcut with Command."
}

/// Decides for one window who gets a key press: the page, or the main menu before it.
struct ShortcutRouter {
  enum Turn {
    case page, menu
    /// The command ran already, or the key is held: neither may see it.
    case nobody

    /// True when the press is done: the menu ran it, or it was a second press too many. False leaves it to the page.
    /// Not the router's own: a command can wait in a run loop (Quit), and then the window asks its router again.
    @MainActor
    func takes(_ event: NSEvent, in menu: NSMenu?) -> Bool {
      switch self {
      case .page: false
      case .menu: menu?.performKeyEquivalent(with: event) == true
      case .nobody: true
      }
    }
  }

  /// How long after the first press a second one counts, in seconds.
  static let secondPress: TimeInterval = 1

  private var firstPress: (id: ShortcutActionID, time: TimeInterval)?
  /// The turn of the last press of a "press twice" command: its repeats follow it.
  private var held: (id: ShortcutActionID, turn: Turn)?

  /// Without a choice of the user: the reserved keys and the recorded ones go to the menu. Times are the events' own,
  /// so a busy main thread does not turn two presses into one. "Press twice" starts only while a page has the
  /// keyboard: there is nobody else to leave the first press to. One that started there goes on wherever it is.
  @MainActor
  mutating func turn(for event: NSEvent, in menu: NSMenu?, reserved: ReservedKeys,
                     pageHasKeyboard: @MainActor () -> Bool = { true }) -> Turn {
    guard let (id, priority) = ShortcutCatalog.chosenPriority(for: event, in: menu) else {
      firstPress = nil
      return reserved.matches(event) || ShortcutCatalog.reserves(event, in: menu) ? .menu : .page
    }
    guard priority == .pressTwice else {
      firstPress = nil
      return priority == .arkt ? .menu : .page
    }
    let model = menu.flatMap(ShortcutCatalog.boundModel(of:))
    let isOnPage = pageHasKeyboard()
    if event.isARepeat {                    // a held key is one press
      guard held?.id == id else { return isOnPage ? .page : .menu }
      return isOnPage && held?.turn == .page ? .page : .nobody
    }
    guard isOnPage || isWaiting(for: id, at: event.timestamp, in: model) else {
      firstPress = nil
      held = nil
      return .menu
    }
    let turn = pressTwice(id, at: event.timestamp, in: model)
    held = (id, turn)
    return turn
  }

  /// Whether a first press left to a page still waits for its second one.
  @MainActor
  private func isWaiting(for id: ShortcutActionID, at time: TimeInterval, in model: ShortcutEditorModel?) -> Bool {
    guard let first = firstPress, first.id == id, model?.presses.isWaiting(id, since: first.time) != false else {
      return false
    }
    return (0...Self.secondPress).contains(time - first.time)
  }

  @MainActor
  private mutating func pressTwice(_ id: ShortcutActionID, at time: TimeInterval,
                                   in model: ShortcutEditorModel?) -> Turn {
    if let first = firstPress, first.id == id, model?.presses.isWaiting(id, since: first.time) != false {
      let wait = time - first.time
      if wait == 0 { return .page }         // the same event, offered again
      if wait > 0, wait <= Self.secondPress {
        firstPress = nil
        return model?.presses.second(of: id, at: time, after: first.time) == false ? .nobody : .menu
      }
    }
    firstPress = (id, time)
    model?.presses.noteFirst(of: id, at: time)
    return .page
  }
}

/// What became of the presses of the "press twice" commands, for all windows: a page answers when it likes, before the
/// second press or after it, and the command must run once either way.
struct ShortcutPresses {
  private var ran: [ShortcutActionID: TimeInterval] = [:]
  private var taken: [ShortcutActionID: TimeInterval] = [:]
  private var waiting: [ShortcutActionID: TimeInterval] = [:]
  /// The commands whose last press, or sequence of two, began in a page.
  private var fromPage: Set<ShortcutActionID> = []

  /// The menu ran the command for the press at `time`.
  mutating func noteRun(of id: ShortcutActionID, at time: TimeInterval) { ran[id] = time }

  /// The press at `time` was left to a page.
  mutating func noteFirst(of id: ShortcutActionID, at time: TimeInterval) {
    waiting[id] = time
    fromPage.insert(id)
  }

  func isWaiting(_ id: ShortcutActionID, since time: TimeInterval) -> Bool { waiting[id] == time }

  /// A press where no page has the keyboard, on a way that does not pass a window's router (the command bar). True
  /// when it must not run the command.
  mutating func isSpentElsewhere(_ id: ShortcutActionID, at time: TimeInterval, isRepeat: Bool) -> Bool {
    if isRepeat { return fromPage.contains(id) }
    guard let first = waiting[id] else {
      if taken[id] != time { fromPage.remove(id) }          // else the router passed this second press on
      return false
    }
    if time == first { return false }                       // the page gives the first press back
    if time > first, time - first <= ShortcutRouter.secondPress { return !second(of: id, at: time, after: first) }
    waiting[id] = nil
    fromPage.remove(id)
    return false
  }

  /// Whether the second press runs the command: not when the page left the first one and it ran already.
  mutating func second(of id: ShortcutActionID, at time: TimeInterval, after first: TimeInterval) -> Bool {
    waiting[id] = nil
    if let ran = ran[id], ran >= first { return false }
    taken[id] = time
    return true
  }

  /// A first press the page gives back after the second one ran the command.
  func isLate(_ id: ShortcutActionID, at time: TimeInterval) -> Bool { taken[id].map { time < $0 } ?? false }
}

/// A window that can tell whether a page has its keyboard.
@MainActor
protocol PageKeyboardWindow: NSWindow {
  var pageHasKeyboard: @MainActor () -> Bool { get }
}

/// What a key down is compared by.
struct ShortcutPress: Sendable {
  /// What it types without modifiers.
  let typed: [String]
  let keyCode: Int
  let modifiers: NSEvent.ModifierFlags
  let time: TimeInterval
  let isRepeat: Bool

  /// Nil for any other event.
  init?(_ event: NSEvent) {
    guard event.type == .keyDown else { return nil }
    typed = [event.characters(byApplyingModifiers: []), event.charactersIgnoringModifiers].compactMap { $0 }
    keyCode = Int(event.keyCode)
    modifiers = event.modifierFlags
    time = event.timestamp
    isRepeat = event.isARepeat
  }
}

/// Arkt's main menu. The engine gives it a key with Command that a page left, however late, so the "press twice"
/// commands are counted here.
public final class ShortcutMenu: NSMenu {
  public override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard let press = ShortcutPress(event) else { return super.performKeyEquivalent(with: event) }
    // AppKit declares this for any thread and calls it on the main one.
    let window = event.window
    let chosen = MainActor.assumeIsolated { () -> (id: ShortcutActionID, isDone: Bool)? in
      guard let menu = NSApp?.mainMenu, let model = ShortcutCatalog.boundModel(of: menu),
            let (id, priority) = ShortcutCatalog.chosenPriority(for: press, in: menu), priority == .pressTwice else {
        return nil
      }
      let isOnPage = (window as? any PageKeyboardWindow)?.pageHasKeyboard() == true
      let isSpent = isOnPage
        ? press.isRepeat : model.presses.isSpentElsewhere(id, at: press.time, isRepeat: press.isRepeat)
      return (id, isSpent || model.presses.isLate(id, at: press.time))
    }
    if chosen?.isDone == true { return true }
    guard super.performKeyEquivalent(with: event) else { return false }
    if let chosen {
      MainActor.assumeIsolated {
        NSApp?.mainMenu.flatMap(ShortcutCatalog.boundModel(of:))?.presses.noteRun(of: chosen.id, at: press.time)
      }
    }
    return true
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
          let id = ShortcutPress(event).flatMap({ command(for: $0, among: model.catalog.lazy.map(\.id), of: model) }),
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
