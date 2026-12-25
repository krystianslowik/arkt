import Foundation

/// When the page loading line shows and hides, as a pure state machine over a clock the caller supplies
/// (design/page-loading/README.md, "Behavior"): nothing in it reads the time or sleeps, so a test steps it with numbers.
///
/// - The line shows once a load has run for `showDelay`, so a fast load never flashes it.
/// - Once shown it stays at least `minimumShown`, then fades for `fadeOut`.
/// - A load that starts before the line is gone keeps it, or brings it back, with no new delay.
struct PageLoadingModel: Equatable, Sendable {
  static let showDelay: TimeInterval = 0.15
  static let minimumShown: TimeInterval = 0.4
  static let fadeOut: TimeInterval = 0.2

  enum Phase: Equatable, Sendable {
    case hidden
    /// The page loads; the line shows at `until`.
    case waiting(until: TimeInterval)
    case shown(since: TimeInterval)
    /// The load ended before the line had its minimum time.
    case finishing(since: TimeInterval)
    /// The line fades and is gone at `until`.
    case fading(until: TimeInterval)
  }

  private(set) var phase: Phase = .hidden

  /// The line is up and not on its way out.
  var isShown: Bool {
    switch phase {
    case .shown, .finishing: true
    case .hidden, .waiting, .fading: false
    }
  }

  /// The time `advance(to:)` next changes something; nil when nothing is pending.
  var deadline: TimeInterval? {
    switch phase {
    case .waiting(let until), .fading(let until): until
    case .finishing(let since): since + Self.minimumShown
    case .hidden, .shown: nil
    }
  }

  /// The page is loading, since `start`.
  mutating func loading(since start: TimeInterval, at now: TimeInterval) {
    switch phase {
    case .hidden:
      phase = .waiting(until: start + Self.showDelay)
      advance(to: now)
    case .finishing(let since): phase = .shown(since: since)
    case .fading: phase = .shown(since: now)
    case .waiting, .shown: break
    }
  }

  /// The page is not loading.
  mutating func finished(at now: TimeInterval) {
    switch phase {
    case .waiting: phase = .hidden
    case .shown(let since):
      phase = .finishing(since: since)
      advance(to: now)
    case .hidden, .finishing, .fading: break
    }
  }

  /// Applies the deadline if it is at or before `now`.
  mutating func advance(to now: TimeInterval) {
    guard let deadline, now >= deadline else { return }
    switch phase {
    case .waiting: phase = .shown(since: now)
    case .finishing: phase = .fading(until: now + Self.fadeOut)
    case .fading: phase = .hidden
    case .hidden, .shown: break
    }
  }
}
