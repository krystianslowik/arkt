import Foundation
import simd
import Testing
@testable import ShellUI

/// The native ribbon against the approved prototype (`design/logo-motion/prototype.html`). The expected points were
/// read from the prototype's own `pose` at the same times.
struct RibbonTests {
  static let ribbon = Ribbon()
  static let motion = LogoMotion(ribbon: ribbon)

  struct Sample: Sendable, CustomTestStringConvertible {
    let name: String
    let row: Int
    let shape: RibbonShape
    let inner, outer: SIMD3<Double>
    let settle: Double
    var testDescription: String { "\(name), row \(row)" }
  }

  static let interrupted = LogoMotion.pressState(at: 0.03, from: SIMD4(0.3, 0.2, -0.1, 0.02))
  static let samples = [
    Sample(name: "close 0.1", row: 180, shape: motion.close(at: 0.1), inner: SIMD3(167.8315, 118.2759, 23.8328),
           outer: SIMD3(100.7758, 201.6519, 24.351), settle: 0.9135),
    Sample(name: "close 0", row: 240, shape: motion.close(at: 0), inner: SIMD3(233.9683, 47.8354, 73.441),
           outer: SIMD3(306.5668, 88.4801, 112.0094), settle: 0.1754),
    Sample(name: "close 0", row: 288, shape: motion.close(at: 0), inner: SIMD3(87.1593, 110.6673, 275.7203),
           outer: SIMD3(166.6072, 152.6801, 329.712), settle: 0.1754),
    Sample(name: "close 0.1", row: 288, shape: motion.close(at: 0.1), inner: SIMD3(104.1283, 140.9881, 288.1508),
           outer: SIMD3(190.2971, 179.3196, 333.9523), settle: 0.2469),
    Sample(name: "close 0.2", row: 240, shape: motion.close(at: 0.2), inner: SIMD3(212.5025, 75.2052, 73.3749),
           outer: SIMD3(300.8462, 87.7979, 79.9042), settle: 1),
    Sample(name: "close 0.2", row: 288, shape: motion.close(at: 0.2), inner: SIMD3(237.5914, 329.7535, 216.198),
           outer: SIMD3(336.3661, 319.2297, 249.7382), settle: 0.8647),
    Sample(name: "press 0.05", row: 288, shape: motion.press(LogoMotion.pressState(at: 0.05)),
           inner: SIMD3(284.1478, 352.0152, 131.1632), outer: SIMD3(387.6376, 353.1213, 114.407), settle: 0.4676),
    Sample(name: "press 0.12", row: 288, shape: motion.press(LogoMotion.pressState(at: 0.12)),
           inner: SIMD3(292.4194, 331.3831, 163.3062), outer: SIMD3(395.7482, 332.0398, 145.5615), settle: 0),
    Sample(name: "press 0.3", row: 288, shape: motion.press(LogoMotion.pressState(at: 0.3)),
           inner: SIMD3(274.4566, 357.7461, 99.3683), outer: SIMD3(378.8158, 357.0768, 109.4116), settle: 0.4788),
    Sample(name: "press again 0.03", row: 288, shape: motion.press(interrupted),
           inner: SIMD3(283.3301, 342.1078, 149.1705), outer: SIMD3(388.046, 337.0498, 148.1016), settle: 0.0654),
  ]

  @Test(arguments: samples) func thePoseIsThePrototypes(sample: Sample) {
    let ribbon = Self.ribbon, pose = ribbon.pose(sample.shape)
    #expect(simd_distance(ribbon.point(sample.row, 0, in: pose), sample.inner) < 0.01)
    #expect(simd_distance(ribbon.point(sample.row, Ribbon.columns, in: pose), sample.outer) < 0.01)
    #expect(abs(sample.shape.settle(ribbon.along[sample.row], pose[sample.row].fold) - sample.settle) < 0.001)
  }

  @Test func theRibbonHasThePrototypesRows() {
    #expect(Self.ribbon.rowCount == 289)
    #expect(abs(Self.ribbon.length - 1408.6226) < 0.001)
    #expect(Self.ribbon.patchStart == [0, 73, 121, 151, 159, 193, 241])
    #expect(Self.ribbon.creaseStart == [1: 65, 2: 113, 5: 185, 6: 233])
    #expect(abs(Self.ribbon.freeWidths[180] - 88.58926) < 0.001)
  }

  /// Both motions end on the mark's own outlines, whatever happened before.
  @Test func bothMotionsEndOnTheMark() {
    let ribbon = Self.ribbon, pressed = LogoMotion.pressState(at: LogoMotion.Press.end, from: SIMD4(0.5, 0.5, 0.3, 0.1))
    for shape in [Self.motion.close(at: LogoMotion.Close.end), Self.motion.press(pressed)] {
      let pose = ribbon.pose(shape)
      let farthest = (0..<ribbon.rowCount).flatMap { row in
        (0...Ribbon.columns).map { simd_distance(ribbon.point(row, $0, in: pose), ribbon.rest[row][$0]) }
      }.max() ?? 1
      #expect(farthest < 0.001)
    }
  }

  @Test func aNewPressStartsFromTheShapeItInterrupts() {
    for time in stride(from: 0.0, to: 0.6, by: 0.05) {
      let before = LogoMotion.pressState(at: time)
      #expect(simd_length(LogoMotion.pressState(at: 0, from: before) - before) < 1e-9)
    }
  }

  /// The values here are the approved ones: each number of the design's two tables is in the source.
  @Test func theValuesAreTheDesigns() throws {
    var root = URL(fileURLWithPath: #filePath)
    for _ in 0..<6 { root.deleteLastPathComponent() }
    let design = try String(contentsOf: root.appendingPathComponent("design/logo-motion/README.md"), encoding: .utf8)
    let source = try String(contentsOf: root.appendingPathComponent(
      "app/ArktShell/ShellKit/Sources/ShellUI/LogoMotion/LogoMotion.swift"), encoding: .utf8)
    func numbers(_ text: some StringProtocol) -> [Double] {
      String(text).matches(of: /-?\d*\.?\d+/).compactMap { Double(String($0.output)) }
    }
    for (table, names) in [("CLOSE", "enum Close {"), ("PRESS", "enum Press {")] {
      let values = try #require(design.split(separator: "const \(table)=").last?.split(separator: "```").first)
      let code = try #require(source.split(separator: names).last?.split(separator: "\n  }\n").first)
      let wanted = values.split(separator: "\n").flatMap { numbers($0.split(separator: "//").first ?? "") }
      let had = Set(numbers(code))
      #expect(wanted.count > 15)
      #expect(wanted.filter { !had.contains($0) }.isEmpty, "\(table)")
    }
  }
}
