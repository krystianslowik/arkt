import Foundation
import simd

/// The ribbon's resting outlines: seven patches in its own order, from its start behind the stem to the foot. They are
/// the outlines of `design/brand/vector/arkt-mark.svg`, and where a part is hidden there, the prototype's guess.
enum RibbonOutline {
  struct Patch {
    let surface: Ribbon.Surface
    let rows: Int
    /// The two long edges, then the first and the last row, each from the inner edge to the outer one.
    let inner, outer, first, last: String
    /// How far in front the patch starts and ends.
    let depth: (Double, Double)
  }

  private static let leftFold = "M120.29 229.069C87.67 244.648 62.311 278.894 61.382 313.304"
  private static let tipFold = "M158.549 118.144C138.428 134.063 116.808 153.201 101.041 166.982"
    + "C91.9 175.657 87.617 181.405 86.857 188.845"
  private static let topFold = "M207 87C212 84.8 221 84.421 231.023 83.595L295.88 83.638"
  private static let rearEdge = "M225 132L194.084 166.08C180.5 181.474 156.037 204.981 137.753 226.71"

  static var patches: [Patch] {
    [
      Patch(surface: .loop, rows: 64,
            inner: "M279 250L273.43 267.171C262.208 315.97 230.899 339.846 197.444 340.227C150.755 340.168 137.691"
              + " 295.23 164.749 268.241C172 252 150 222 120.29 229.069",
            outer: "M340 286C331 306 312 330 281.294 354.723C249.639 382.072 211.181 392.928 171.186 392.564C112.181"
              + " 391.849 63.573 361.194 61.382 313.304",
            first: "M279 250L340 286",
            last: leftFold,
            depth: (0, 2)),
      Patch(surface: .bar, rows: 40,
            inner: "M120.29 229.069C143.357 217.011 166.116 212.844 193.068 212.39L271 212.334L322 212.3",
            outer: "M61.382 313.304C66.017 278.026 103.605 267.708 155.952 268.346L273.852 268.147L322 268.1",
            first: leftFold,
            last: "M322 212.3L322 268.1",
            depth: (30, 30)),
      Patch(surface: .rear, rows: 30,
            inner: "M322 212.3C312 180 285 150 225 132",
            outer: "M322 268.1C270 262 190 242 137.753 226.71",
            first: "M322 212.3L322 268.1",
            last: rearEdge,
            depth: (14, 16)),
      Patch(surface: .rear, rows: 8,
            inner: "M225 132L224.5 131.6",
            outer: "M137.753 226.71C156.037 204.981 180.5 181.474 195.486 165.894",
            first: rearEdge,
            last: "M224.5 131.6L195.486 165.894",
            depth: (16, 20)),
      Patch(surface: .return, rows: 26,
            inner: "M224.5 131.6C205 122 180 121 158.549 118.144",
            outer: "M195.486 165.894C179.956 186.311 160.908 210.503 114.629 205.118C96.194 206.141 86.4 198.715 86.857"
              + " 188.845",
            first: "M224.5 131.6L195.486 165.894",
            last: tipFold,
            depth: (20, 24)),
      Patch(surface: .fold, rows: 40,
            inner: "M158.549 118.144C170.882 108.387 182.650 99.839 192.163 94.473C198.065 90.589 203.666 88.460"
              + " 208.282 87.367L207 87",
            outer: "M86.857 188.845C89.689 178.933 98.992 175.297 117.049 175.253L282 175.234C318 175 322 112 295.88"
              + " 83.638",
            first: tipFold,
            last: topFold,
            depth: (48, 50)),
      Patch(surface: .stem, rows: 48,
            inner: "M207 87C235.55 87 264.638 119 268.051 181.926L281.767 362.69",
            outer: "M295.88 83.638C333.278 84.189 355.537 110.689 361.877 152.877L386.54 358.847",
            first: topFold,
            last: "M281.767 362.69C284.712 378.511 294.433 388.35 310.233 389.387L361.797 389.38C377.738 388.553 388.71"
            + " 376.805 386.54 358.847",
            depth: (76, 76)),
    ]
  }
}

extension RibbonOutline.Patch {
  /// The patch filled from its four edges (a Coons patch).
  func rowsOfPoints(columns: Int) -> [[SIMD3<Double>]] {
    let left = Self.points(inner, count: rows), right = Self.points(outer, count: rows)
    let top = Self.points(first, count: columns), bottom = Self.points(last, count: columns)
    return (0...rows).map { row in
      let u = Double(row) / Double(rows)
      return (0...columns).map { column in
        let v = Double(column) / Double(columns)
        let edges = left[row] * (1 - v) + right[row] * v + top[column] * (1 - u) + bottom[column] * u
        let start = left[0] * ((1 - u) * (1 - v)) + right[0] * ((1 - u) * v)
        let end = left[rows] * (u * (1 - v)) + right[rows] * (u * v)
        let point = edges - start - end
        return SIMD3(point.x, point.y, Blend.mix(depth.0, depth.1, u))
      }
    }
  }

  /// `count` equal steps along a path of `M`, `L` and `C` commands with absolute points.
  static func points(_ path: String, count: Int) -> [SIMD2<Double>] {
    var line: [SIMD2<Double>] = []
    let scanner = Scanner(string: path)
    scanner.charactersToBeSkipped = CharacterSet(charactersIn: " ,")
    var command: Character = "M"
    func point() -> SIMD2<Double>? {
      guard let x = scanner.scanDouble(), let y = scanner.scanDouble() else { return nil }
      return SIMD2(x, y)
    }
    while !scanner.isAtEnd {
      if let next = scanner.scanCharacters(from: CharacterSet(charactersIn: "MLC"))?.first { command = next }
      guard let next = point() else { break }
      if command == "C", let start = line.last, let second = point(), let end = point() {
        for step in 1...30 {
          let t = Double(step) / 30, r = 1 - t
          let near = start * (r * r * r) + next * (3 * r * r * t), far = second * (3 * r * t * t) + end * (t * t * t)
          line.append(near + far)
        }
      } else {
        line.append(next)
      }
    }
    var lengths = [0.0]
    for index in 1..<line.count { lengths.append(lengths[index - 1] + simd_length(line[index] - line[index - 1])) }
    var segment = 1
    return (0...count).map { step in
      let target = lengths[line.count - 1] * Double(step) / Double(count)
      while segment < line.count - 1, lengths[segment] < target { segment += 1 }
      let size = lengths[segment] - lengths[segment - 1]
      let t = (target - lengths[segment - 1]) / (size == 0 ? 1 : size)
      return line[segment - 1] + (line[segment] - line[segment - 1]) * t
    }
  }
}
