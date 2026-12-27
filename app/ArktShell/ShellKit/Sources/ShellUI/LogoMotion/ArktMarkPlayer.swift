import Foundation

/// What the mark shows at any moment, without a clock of its own: the view advances it by the time between two frames
/// (`design/about/README.md`, "Motion").
struct ArktMarkPlayer {
  enum Phase: Equatable {
    case still
    /// Close was asked for and the ribbon is still being made. The mark's place is empty.
    case waiting(Double)
    case closing(Double)
    /// `from` is the lift that this press interrupted.
    case pressing(Double, from: LogoMotion.PressState)
    /// The two fades: Reduce Motion's, and the first also when the ribbon comes too late for Close.
    case fadingIn(Double)
    case dimming(Double)
  }

  /// Whether there is a ribbon to move.
  enum Ribbon { case ready, preparing, unavailable }

  /// About how long Close may wait for the ribbon, counted in frames: longer on a busy Mac. After that the still
  /// mark fades in: a late start looks like a mistake.
  static let patience = 0.25
  static let fadeIn = 0.25, dim = 0.35, dimDepth = 0.22

  private(set) var phase = Phase.still
  /// A click while the mark is not ready for it: Press plays once, afterwards.
  private(set) var pressWaits = false

  var isPlaying: Bool { phase != .still }

  mutating func close(ribbon: Ribbon, reduced: Bool) {
    pressWaits = false
    if reduced { phase = .fadingIn(0) } else {
      switch ribbon {
      case .ready: phase = .closing(0)
      case .preparing: phase = .waiting(0)
      case .unavailable: phase = .still
      }
    }
  }

  mutating func press(ribbon: Ribbon, reduced: Bool) {
    switch phase {
    case .waiting, .closing, .fadingIn: pressWaits = true
    // From the same strength on the way down, so the mark does not jump.
    case .dimming(let time): phase = .dimming(min(time, Self.dim - time))
    case .pressing(let time, let from) where !reduced:
      phase = .pressing(0, from: LogoMotion.pressState(at: time, from: from))
    case .pressing, .still:
      if reduced { phase = .dimming(0) } else {
        switch ribbon {
        case .ready: phase = .pressing(0, from: .zero)
        case .preparing: pressWaits = true
        case .unavailable: break
        }
      }
    }
  }

  mutating func stop() {
    phase = .still
    pressWaits = false
  }

  mutating func advance(by step: Double, ribbon: Ribbon, reduced: Bool) {
    switch phase {
    case .still: break
    case .waiting(let time):
      let time = time + step
      if reduced || (ribbon == .preparing && time >= Self.patience) { phase = .fadingIn(0) } else {
        switch ribbon {
        case .ready: phase = .closing(0)
        case .preparing: phase = .waiting(time)
        case .unavailable: phase = .still
        }
      }
    // Reduce Motion turned on in the middle ends the movement at once.
    case .closing(let time):
      phase = reduced || time + step >= LogoMotion.Close.end ? .still : .closing(time + step)
    case .pressing(let time, let from):
      phase = reduced || time + step >= LogoMotion.Press.end ? .still : .pressing(time + step, from: from)
    case .fadingIn(let time): phase = time + step >= Self.fadeIn ? .still : .fadingIn(time + step)
    case .dimming(let time): phase = time + step >= Self.dim ? .still : .dimming(time + step)
    }
    guard phase == .still, pressWaits, reduced || ribbon != .preparing else { return }
    pressWaits = false
    press(ribbon: ribbon, reduced: reduced)
  }

  /// How much of the still mark and of the ribbon shows. At the end of a motion the mark fades in over the ribbon, and
  /// then the ribbon goes: the edges cannot twitch.
  var opacity: (mark: Double, ribbon: Double) {
    func landing(_ time: Double, _ end: Double) -> (mark: Double, ribbon: Double) {
      (Blend.smooth(end - 0.1, end - 0.045, time), 1 - Blend.smooth(end - 0.045, end, time))
    }
    switch phase {
    case .still: return (1, 0)
    case .waiting: return (0, 0)
    case .closing(let time):
      let last = landing(time, LogoMotion.Close.end)
      return (last.mark, last.ribbon * Blend.smooth(0, LogoMotion.Close.show, time))
    case .pressing(let time, _): return landing(time, LogoMotion.Press.end)
    case .fadingIn(let time): return (Blend.smooth(0, Self.fadeIn, time), 0)
    case .dimming(let time): return (1 - Self.dimDepth * sin(.pi * Blend.clamped(time / Self.dim)), 0)
    }
  }

  /// The ribbon's shape, when it shows.
  func shape(_ motion: LogoMotion) -> RibbonShape? {
    switch phase {
    case .closing(let time): motion.close(at: time)
    case .pressing(let time, let from): motion.press(LogoMotion.pressState(at: time, from: from))
    case .still, .waiting, .fadingIn, .dimming: nil
    }
  }
}
