import Foundation
import simd

/// The Arkt mark as one ribbon of 289 rows by 27 points (`design/logo-motion/prototype.html`, `buildRibbon` and
/// `pose`). Lengths are in units of the mark's 456 grid, y down, z toward the viewer. At rest it has exactly the mark's
/// outlines; a motion only says how far each place along it is folded, and lands on the mark by itself.
struct Ribbon: Sendable {
  /// The mark's surfaces, in the order of the texture's slices. The raw value is the group's id in the artwork.
  enum Surface: String, CaseIterable, Sendable { case loop, rear, `return`, bar, fold, stem }

  static let columns = 26

  /// The resting outlines, row by row from the inner edge to the outer one.
  private(set) var rest: [[SIMD3<Double>]] = []
  private(set) var surfaces: [Surface] = []
  /// The first row of each patch, and of the short step in depth before it.
  private(set) var patchStart: [Int] = []
  private(set) var creaseStart: [Int: Int] = [:]
  let centers: [SIMD3<Double>]
  /// Each row's own axes: along the ribbon, across it, and out of its face.
  let frames: [simd_double3x3]
  /// Where each row is along the ribbon, and how long the ribbon is.
  let along: [Double]
  let length: Double
  /// From a row to the next one: the way and the turn, in the row's axes.
  private let ways: [SIMD3<Double>]
  private let turns: [SIMD3<Double>]
  /// The same turning, spread along the ribbon: an open fold rolls instead of creasing.
  let softTurns: [SIMD3<Double>]
  /// The resting points in their row's axes.
  let local: [[SIMD3<Double>]]
  let widths: [Double]
  /// A row's width while it is off its resting outline: calmer than the resting one, and the ribbon's own on the stem.
  let freeWidths: [Double]

  var rowCount: Int { rest.count }

  init() {
    var rows: [[SIMD3<Double>]] = [], names: [Surface] = [], starts: [Int] = [], creases: [Int: Int] = [:]
    var depth: Double?
    for (index, patch) in RibbonOutline.patches.enumerated() {
      if let depth, abs(depth - patch.depth.0) > 6, let last = rows.last, let name = names.last {
        creases[index] = rows.count
        for step in 1..<9 {
          names.append(Double(step) < 4.5 ? name : patch.surface)
          rows.append(last.map { SIMD3($0.x, $0.y, Blend.mix(depth, patch.depth.0, Double(step) / 9)) })
        }
      }
      starts.append(rows.count)
      let filled = patch.rowsOfPoints(columns: Self.columns)
      rows += index == 0 ? filled : Array(filled.dropFirst())
      names += [Surface](repeating: patch.surface, count: filled.count - (index == 0 ? 0 : 1))
      depth = patch.depth.1
    }
    let count = rows.count, last = Self.columns
    let centers = rows.map { ($0[0] + $0[last]) * 0.5 }
    var tangents = centers.indices.map { normalized(centers[min(count - 1, $0 + 1)] - centers[max(0, $0 - 1)]) }
    for _ in 0..<6 {
      let old = tangents
      tangents = old.indices.map { normalized(old[$0] * 2 + old[max(0, $0 - 1)] + old[min(count - 1, $0 + 1)]) }
    }
    let frames = rows.indices.map { row in
      let across = normalized(rows[row][last] - rows[row][0])
      let forward = normalized(tangents[row] - across * dot(tangents[row], across))
      return simd_double3x3(forward, across, cross(forward, across))
    }
    var along = [0.0]
    for row in 1..<count { along.append(along[row - 1] + max(0.6, simd_length(centers[row] - centers[row - 1]))) }
    let ways = (0..<count - 1).map { frames[$0].transpose * (centers[$0 + 1] - centers[$0]) }
    let turns = (0..<count - 1).map { rotationVector(frames[$0].transpose * frames[$0 + 1]) }

    let middles = turns.indices.map { (along[$0] + along[$0 + 1]) / 2 }, softness = 66.0
    softTurns = turns.indices.map { row in
      let step = along[row + 1] - along[row]
      var sum = SIMD3<Double>.zero
      for other in turns.indices {
        let x: Double = (middles[row] - middles[other]) / softness
        guard abs(x) <= 3 else { continue }
        let weight: Double = exp(-x * x / 2) / (softness * 2.5066) * step
        sum += turns[other] * weight
      }
      return sum
    }
    let widths = rows.map { simd_length($0[last] - $0[0]) }
    let stem = along[starts[6]] - 1
    freeWidths = along.indices.map { row in
      var sum = 0.0, weights = 0.0
      for other in along.indices {
        let x: Double = (along[row] - along[other]) / 60
        let step: Double = other > 0 ? along[other] - along[other - 1] : 1
        let weight: Double = exp(-x * x / 2) * step
        sum += weight * widths[other]
        weights += weight
      }
      return Blend.mix(Blend.mix(84, sum / weights, 0.7), widths[row], Blend.smooth(stem - 70, stem + 70, along[row]))
    }
    rest = rows
    surfaces = names
    patchStart = starts
    creaseStart = creases
    self.centers = centers
    self.frames = frames
    self.along = along
    length = along[count - 1]
    self.ways = ways
    self.turns = turns
    local = rows.indices.map { row in rows[row].map { frames[row].transpose * ($0 - centers[row]) } }
    self.widths = widths
  }

  /// How far a row has taken its resting outline; late, so a free part keeps the ribbon's even width.
  static func hold(_ fold: Double) -> Double { Blend.smooth(0.62, 1, fold) }

  /// One row of a pose: where it is, its axes, and how far it is folded (1 is the mark).
  struct Row: Sendable {
    var center: SIMD3<Double>
    var axes: simd_double3x3
    var fold: Double
  }

  /// The ribbon in a shape, laid out from its start, which stays where it is.
  func pose(_ shape: RibbonShape) -> [Row] {
    let fold = along.map(shape.fold), bend = along.map(shape.bend), sway = along.map(shape.sway)
    let twist = along.map(shape.twist)
    var rows = [Row(center: centers[0], axes: frames[0], fold: fold[0])]
    rows.reserveCapacity(rowCount)
    for row in 0..<rowCount - 1 {
      let folded = (fold[row] + fold[row + 1]) / 2, step = along[row + 1] - along[row]
      let settled = Blend.smooth(0.5, 1, folded)
      let own = turns[row] * (settled * folded)
      let soft = softTurns[row] * ((1 - settled) * pow(Blend.clamped(folded), 0.55))
      let extra = SIMD3(twist[row] + twist[row + 1], bend[row] + bend[row + 1], sway[row] + sway[row + 1])
      let turn = own + soft + extra * (step / 2), way = ways[row]
      let last = rows[row]
      rows.append(Row(
        center: last.center + last.axes * SIMD3(Blend.mix(step, way.x, settled), way.y * settled, way.z * settled),
        axes: last.axes * rotation(turn), fold: fold[row + 1]))
    }
    return rows
  }

  /// How much of its resting outline a row has: all of it at the foot, whose end is drawn by the outline.
  func outlineShare(_ row: Int, fold: Double) -> Double {
    max(Self.hold(fold), Blend.smooth(length - 75, length - 20, along[row]))
  }

  /// A point of a posed row, before perspective: what the vertex shader works out.
  func point(_ row: Int, _ column: Int, in pose: [Row]) -> SIMD3<Double> {
    let posed = pose[row], share = outlineShare(row, fold: posed.fold), own = local[row][column]
    let across = (Double(column) / Double(Self.columns) - 0.5) * freeWidths[row]
    return posed.center + posed.axes * SIMD3(own.x * share, Blend.mix(across, own.y, share), own.z * share)
  }
}

/// What a motion does to the ribbon at one moment, as functions of the place along it.
struct RibbonShape: Sendable {
  /// 0 is straight, 1 the mark.
  var fold: @Sendable (Double) -> Double = { _ in 1 }
  /// Extra turning for each unit of length, in radians: toward the viewer, sideways, and along the ribbon.
  var bend: @Sendable (Double) -> Double = { _ in 0 }
  var sway: @Sendable (Double) -> Double = { _ in 0 }
  var twist: @Sendable (Double) -> Double = { _ in 0 }
  /// How much of the mark's own shade a place shows, from its place and its fold.
  var settle: @Sendable (Double, Double) -> Double
  /// Whether the shade is the mark's (1) or keeps some of the moving light (0).
  var cover = 1.0
  /// How strongly depth changes size.
  var perspective = 1.0 / 1500
}

// MARK: - Arithmetic

/// The ribbon's and its motions' ways between two values.
enum Blend {
  static func clamped(_ x: Double) -> Double { min(1, max(0, x)) }
  static func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }

  /// 0 below `from`, 1 above `to`, and a curve that is flat at both ends between them.
  static func smooth(_ from: Double, _ to: Double, _ x: Double) -> Double {
    let t = clamped((x - from) / (to - from))
    return t * t * (3 - 2 * t)
  }
}

private func normalized(_ v: SIMD3<Double>) -> SIMD3<Double> {
  let length = simd_length(v)
  return length == 0 ? v : v / length
}

/// The rotation about a vector, by its length in radians.
private func rotation(_ v: SIMD3<Double>) -> simd_double3x3 {
  let angle = simd_length(v)
  return angle < 1e-9 ? matrix_identity_double3x3 : simd_double3x3(simd_quatd(angle: angle, axis: v / angle))
}

private func rotationVector(_ m: simd_double3x3) -> SIMD3<Double> {
  let angle = acos(min(1, max(-1, (m[0][0] + m[1][1] + m[2][2] - 1) / 2)))
  guard angle >= 1e-7 else { return .zero }
  return SIMD3(m[1][2] - m[2][1], m[2][0] - m[0][2], m[0][1] - m[1][0]) * (angle / (2 * sin(angle)))
}
