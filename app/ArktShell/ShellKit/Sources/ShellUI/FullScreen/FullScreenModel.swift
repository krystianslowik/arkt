import EngineAPI
import Foundation

/// Which full screen hint shows and what Esc does in full screen (#613, #626, design/full-screen/README.md), as a pure
/// state machine over a clock the caller supplies: nothing in it reads the time or sleeps.
///
/// In window full screen one Esc is the page's, two within 0.4 s leave, and so does holding it for 1.5 s. An Esc that
/// ends something first (a Peek, the find bar, a page's own full screen) is `isTaken`: it ends only that.
struct FullScreenModel: Equatable {
  static let hintDuration: TimeInterval = 4
  static let doublePress: TimeInterval = 0.4
  static let holdHintDelay: TimeInterval = 0.5
  static let holdToLeave: TimeInterval = 1.5
  /// How long "Keep holding" stays once the key is let go.
  static let releaseLinger: TimeInterval = 1

  enum Hint: Equatable {
    case window
    case keepHolding
    case page(host: String?, takesEscape: Bool)
    case pointer(host: String?)
  }

  private struct Press: Equatable {
    var start: TimeInterval
    /// The shell leaves at the end of the hold; false while a page has the keyboard, where the engine's own timer does
    /// and the shell only steps in when it did not.
    var leavesWhenHeld: Bool
  }

  private(set) var isFullScreen = false
  private(set) var hint: Hint?
  /// The page access that is up; the window's own is not kept, `isFullScreen` says it.
  private(set) var access: ExclusiveAccess?
  private var hintEnds: TimeInterval?
  private var press: Press?
  /// When the first of two presses went down.
  private var firstPress: TimeInterval?

  /// Esc counts as held until its release arrives.
  var isWaitingForRelease: Bool { press != nil }

  /// When `advance(to:)` next changes something; nil when nothing is pending.
  var deadline: TimeInterval? {
    let pressStep = press.map { $0.start + (hint == .keepHolding ? endOfHold($0) : Self.holdHintDelay) }
    return [pressStep, hintEnds].compactMap(\.self).min()
  }

  mutating func windowEntered(at now: TimeInterval) {
    isFullScreen = true
    // A page that took the screen brought the window along: its own hint stays, and names the site.
    show(access.flatMap(Self.hint(for:)) ?? .window, at: now)
  }

  mutating func windowLeft() {
    isFullScreen = false
    forgetKeys()
    if case .pointer = hint { return }
    hide()
  }

  /// The window's own access brings no hint: `windowEntered` showed it, and it must not come again when a page's full
  /// screen ends inside it.
  mutating func accessChanged(_ new: ExclusiveAccess?, at now: TimeInterval) {
    let new = new?.kind == .window ? nil : new
    guard new != access else { return }
    access = new
    forgetKeys()
    if let new, let hint = Self.hint(for: new) {
      show(hint, at: now)
    } else if hint != .window {
      hide()
    }
  }

  /// Esc went down, without modifiers. True: leave full screen now.
  mutating func escapePressed(isRepeat: Bool, isTaken: Bool, leavesWhenHeld: Bool, at now: TimeInterval) -> Bool {
    guard isFullScreen, !isRepeat else { return false }
    let first = firstPress
    forgetKeys()
    guard !isTaken, access == nil else { return false }
    if let first, now - first <= Self.doublePress { return true }
    firstPress = now
    press = Press(start: now, leavesWhenHeld: leavesWhenHeld)
    return false
  }

  mutating func escapeReleased(at now: TimeInterval) {
    press = nil
    if hint == .keepHolding { hintEnds = now + Self.releaseLinger }
  }

  /// Another key, or the keyboard went to another window: what was pressed so far counts for nothing.
  mutating func forgetKeys() {
    press = nil
    firstPress = nil
    if hint == .keepHolding { hide() }
  }

  /// The macOS menu bar slid down over the place of the hint.
  mutating func menuBarShown() {
    if isFullScreen { hide() }
  }

  /// Applies what is due at `now`. True: leave full screen now.
  mutating func advance(to now: TimeInterval) -> Bool {
    if let hintEnds, now >= hintEnds { hide() }
    guard let press, now >= press.start + Self.holdHintDelay else { return false }
    if now >= press.start + endOfHold(press) {
      forgetKeys()
      return true
    }
    if hint != .keepHolding { show(.keepHolding, at: now) }
    return false
  }

  /// The engine leaves by itself in a page. When it did not a second later, the shell does: the way out must not
  /// depend on the engine.
  private func endOfHold(_ press: Press) -> TimeInterval { Self.holdToLeave + (press.leavesWhenHeld ? 0 : 1) }

  private mutating func show(_ new: Hint, at now: TimeInterval) {
    hint = new
    hintEnds = new == .keepHolding ? nil : now + Self.hintDuration
  }

  private mutating func hide() {
    hint = nil
    hintEnds = nil
  }

  private static func hint(for access: ExclusiveAccess) -> Hint? {
    switch access.kind {
    case .window: nil
    case .page: .page(host: access.host, takesEscape: false)
    case .pageTakingEscape: .page(host: access.host, takesEscape: true)
    case .pointer: .pointer(host: access.host)
    }
  }
}

/// A hint's words around its key, and what VoiceOver says.
struct FullScreenHintText: Equatable {
  var symbol: String?
  /// The site, in semibold before `before`; "This page" for a page without a host.
  var site: String?
  var before: String
  var after: String

  init(_ hint: FullScreenModel.Hint) {
    func name(_ host: String?) -> String {
      guard let host, !host.isEmpty else { return "This page" }
      return HostDisplay.text(forHost: host)
    }
    switch hint {
    case .window:
      (before, after) = ("Hold", "or press it twice to leave full screen")
    case .keepHolding:
      (before, after) = ("Keep holding", "to leave full screen")
    case .page(let host, let takesEscape):
      (symbol, site) = ("globe", name(host))
      (before, after) = (" is full screen. \(takesEscape ? "Hold" : "Press")", "to leave")
    case .pointer(let host):
      (symbol, site) = ("cursorarrow", name(host))
      (before, after) = (" is hiding your pointer. Press", "to show it")
    }
  }

  /// The pointer's hint for a window too narrow to name the site as well: shorter at its front, so that it still says
  /// what the key does.
  var short: FullScreenHintText? {
    guard symbol == "cursorarrow" else { return nil }
    var text = self
    (text.site, text.before) = (nil, "Pointer hidden. Press")
    return text
  }

  var spoken: String { "\(site ?? "")\(before) Escape \(after)" }

  /// `site` cut at its start until it is at most `width` wide: the end of a host says whose it is.
  static func fit(_ site: String, in width: CGFloat, measure: (String) -> CGFloat) -> String {
    guard measure(site) > width else { return site }
    var tail = Substring(site)
    while tail.count > 1 {
      tail = tail.dropFirst()
      if measure("\u{2026}" + tail) <= width { break }
    }
    return "\u{2026}" + tail
  }
}
