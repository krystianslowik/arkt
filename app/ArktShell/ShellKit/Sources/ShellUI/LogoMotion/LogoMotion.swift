import Foundation

/// The final values and the shape of Close and Press at any time (`design/logo-motion/README.md`, "Final values"). Do
/// not tune them here: the maintainer approved them as they are. Times in seconds, angles in radians.
struct LogoMotion: Sendable {
  /// A cubic Bezier with the four numbers of `CAMediaTimingFunction`.
  struct Curve: Sendable {
    let x1, y1, x2, y2: Double

    func callAsFunction(_ x: Double) -> Double {
      guard x > 0 else { return 0 }
      guard x < 1 else { return 1 }
      var u = x, low = 0.0, high = 1.0
      for _ in 0..<24 {
        let error = Self.value(x1, x2, u) - x
        if abs(error) < 1e-7 { break }
        if error > 0 { high = u } else { low = u }
        let slope = 3 * x1 * (1 - u) * (1 - 3 * u) + 3 * x2 * u * (2 - 3 * u) + 3 * u * u
        let next = u - error / (slope == 0 ? 1 : slope)
        u = next > low && next < high ? next : (low + high) / 2
      }
      return Self.value(y1, y2, u)
    }

    private static func value(_ a: Double, _ b: Double, _ u: Double) -> Double {
      3 * a * u * (1 - u) * (1 - u) + 3 * b * u * u * (1 - u) + u * u * u
    }
  }

  enum Close {
    static let end = 0.5, show = 0.07, rest = 0.10
    /// The fold over the top, and the one at the left tip, which closes a little ahead.
    static let top = Track(from: 0.67, at: 0.03, length: 0.37, curve: Curve(x1: 0.48, y1: 0, x2: 0.20, y2: 1))
    static let tip = Track(from: 0.90, at: 0.02, length: 0.34, curve: Curve(x1: 0.40, y1: 0, x2: 0.25, y2: 1))
    /// The stem first lifts a touch; one corner leads; the far end curls while it is open.
    static let give = (at: -0.04, length: 0.20, amount: 0.05)
    static let twist = -0.45, lip = -1.1
    static let follow = (hertz: 3.4, damping: 0.55, amount: 0.9), foot = (hertz: 3.0, damping: 0.42, amount: 0.20)
    /// When the mark's own shade returns, and earlier at the fold itself.
    static let cover = (0.3, 1.0), edge = (0.12, 0.4)
  }

  enum Press {
    static let end = 0.6
    /// The bend where the stem leaves the page, then the foot, which trails and flicks.
    static let root = Lift(at: 0, up: 0.12, down: 0.27, amount: 0.50)
    static let tip = Lift(at: 0.045, up: 0.13, down: 0.27, amount: 0.52)
    static let lead = (at: 0.0, length: 0.40, amount: 0.28), side = (at: 0.02, length: 0.40, amount: 0.08)
    static let rest = (at: 0.26, length: 0.24, amount: 0.028)
    /// How long a lift that a new press interrupts takes to fade.
    static let handover = 0.2
  }

  /// How far a fold is closed.
  struct Track: Sendable {
    let from, at, length: Double
    let curve: Curve
    func callAsFunction(_ time: Double) -> Double { Blend.mix(from, 1, curve((time - at) / length)) }
  }

  /// Up and down in one bow. The speed has no jump, and the way down ends softly.
  struct Lift: Sendable {
    let at, up, down, amount: Double
    func callAsFunction(_ time: Double) -> Double {
      let x = time - at
      guard x > 0, x < up + down else { return 0 }
      if x < up { return amount * (1 - pow(1 - x / up, 2.4)) }
      let u = (x - up) / down
      return amount * (1 - u * u * u * (10 - 15 * u + 6 * u * u))
    }
  }

  /// A track minus a spring that follows it: what trails, swings past and settles. Worked out once.
  struct Trail: Sendable {
    static let rate = 480.0
    private let samples: [Double]
    private let quiet: (from: Double, to: Double)

    init(_ track: (Double) -> Double, hertz: Double, damping: Double, end: Double, rest: Double) {
      let pull = 2 * Double.pi * hertz
      var position = track(0), speed = 0.0, samples: [Double] = []
      for step in 0...Int((end * Self.rate).rounded(.up)) + 2 {
        let gap = track(Double(step) / Self.rate) - position
        samples.append(gap)
        speed += (pull * pull * gap - 2 * damping * pull * speed) / Self.rate
        position += speed / Self.rate
      }
      self.samples = samples
      quiet = (end - rest - 0.16, end - rest)
    }

    func callAsFunction(_ time: Double) -> Double {
      let index = min(Double(samples.count - 2), max(0, time * Self.rate)), whole = Int(index)
      let value = Blend.mix(samples[whole], samples[whole + 1], index - Double(whole))
      return value * (1 - Blend.smooth(quiet.from, quiet.to, time))
    }
  }

  /// The four numbers of a lift: the root, the foot, the leading corner and the swing sideways.
  typealias PressState = SIMD4<Double>

  private let length: Double
  /// Where the stem's fold starts and which way it turns.
  private let fold: Double
  private let foldSign: Double
  /// Before the first, Close leaves the ribbon folded; around the second, the tip hands over to the top.
  private let closedUntil, handover: Double
  private let trail = Trail(Close.top.callAsFunction, hertz: Close.follow.hertz, damping: Close.follow.damping,
                            end: Close.end, rest: Close.rest)
  private let footTrail = Trail(Close.top.callAsFunction, hertz: Close.foot.hertz, damping: Close.foot.damping,
                                end: Close.end, rest: Close.rest)

  init(ribbon: Ribbon) {
    length = ribbon.length
    let start = ribbon.along[ribbon.creaseStart[6] ?? 0] + 12
    fold = start
    let row = ribbon.along.firstIndex { $0 >= start } ?? 0
    foldSign = ribbon.softTurns[row].y < 0 ? -1 : 1
    closedUntil = ribbon.along[ribbon.patchStart[4]] + 30
    handover = ribbon.along[ribbon.patchStart[5]] + 60
  }

  func close(at time: Double) -> RibbonShape {
    let tip = Close.tip(time), top = Close.top(time), open = 1 - Close.top.from
    let share = (top - Close.top.from) / open, middle = 16 * pow(share * (1 - share), 2)
    let lift = pow(sin(.pi * Blend.clamped((time - Close.give.at) / Close.give.length)), 2) * Close.give.amount
    let bend = -foldSign * (trail(time) * Close.follow.amount / open + lift), lip = Close.lip * (1 - share)
    let foot = footTrail(time) * Close.foot.amount / open, twist = Close.twist * middle
    let edge = Blend.smooth(Close.edge.0, Close.edge.1, share)
    let fold = fold, length = length, closedUntil = closedUntil, handover = handover
    return RibbonShape(
      fold: { $0 < closedUntil ? 1 : Blend.mix(tip, top, Blend.smooth(handover - 40, handover + 40, $0)) },
      bend: { bend * hump(fold, fold + 300, $0) + lip * hump(length - 190, length + 30, $0) },
      sway: { foot * hump(fold + 10, fold + 230, $0) },
      twist: { twist * hump(fold - 20, fold + 300, $0) },
      settle: { place, folded in
        let atFold = Blend.smooth(fold - 45, fold - 15, place) * (1 - Blend.smooth(fold + 25, fold + 70, place))
        return max(Blend.smooth(0.55, 1, folded), edge * atFold)
      },
      cover: Blend.smooth(Close.cover.0, Close.cover.1, share))
  }

  /// The lift at a time. `from` is the lift at the moment of a new press: it fades while the new one starts, so
  /// nothing jumps.
  static func pressState(at time: Double, from: PressState = .zero) -> PressState {
    let lead = Blend.clamped((time - Press.lead.at) / Press.lead.length)
    let side = Blend.clamped((time - Press.side.at) / Press.side.length)
    let rest = Blend.clamped((time - Press.rest.at) / Press.rest.length)
    let ahead = 6.75 * lead * pow(1 - lead, 2) * cos(.pi * Blend.smooth(0.1, 0.75, lead))
    let swing = pow(sin(.pi * lead), 2) * sin(2 * .pi * side)
    let settle = pow(sin(.pi * rest), 2) * cos(.pi * rest * 0.9)
    let state = PressState(Press.root(time), Press.tip(time), Press.lead.amount * ahead,
                           Press.side.amount * swing - Press.rest.amount * settle)
    return state + from * (1 - Blend.smooth(0, Press.handover, time))
  }

  func press(_ state: PressState) -> RibbonShape {
    let lifted = min(1, (state.x + state.y) * 1.3), length = length
    return RibbonShape(
      bend: { state.x * hump(length - 200, length - 60, $0) + state.y * hump(length - 120, length + 10, $0) },
      sway: { state.w * hump(length - 250, length - 40, $0) },
      twist: { state.z * hump(length - 190, length + 10, $0) },
      settle: { place, _ in 1 - lifted * Blend.smooth(length - 190, length - 105, place) },
      perspective: 1.0 / 900)
  }
}

/// A soft bump between two places, with an area of 1.
private func hump(_ from: Double, _ to: Double, _ x: Double) -> Double {
  guard x > from, x < to else { return 0 }
  return pow(sin(.pi * (x - from) / (to - from)), 2) * 2 / (to - from)
}
