import Darwin
import Foundation

/// Splits a stretch of work into phases: time, and the instructions of the whole process. Work that changes threads, as
/// the database does, counts too, and so does everything else that runs at the same time: measure with one test in a
/// process.
public struct PhaseMeter {
  public struct Phase: Sendable {
    public var label: String
    public var seconds: Double
    /// 0 where the machine does not count them (a virtual one).
    public var instructions: UInt64
    /// The part of the instructions that ran on performance cores, 0 to 1. The others take about three times as long.
    public var onFastCores: Double
    /// Of these, the ones of the measuring thread; nil without a counter for it.
    public var ownInstructions: UInt64?
  }

  public private(set) var phases: [Phase] = []
  private let ownCounter: (() -> UInt64)?
  private var last: Moment

  /// `ownCounter`: the instructions the calling thread has run, for work that stays on one thread. It tells the work of
  /// that thread from what others do meanwhile.
  public init(ownCounter: (() -> UInt64)? = nil) {
    self.ownCounter = ownCounter
    last = Self.now(ownCounter)
  }

  /// The work since the last call was `label`.
  public mutating func end(_ label: String) {
    let now = Self.now(ownCounter)
    let instructions = now.all - last.all
    phases.append(Phase(label: label, seconds: Double(now.time - last.time) / 1e9, instructions: instructions,
                        onFastCores: instructions == 0 ? 0 : Double(now.fast - last.fast) / Double(instructions),
                        ownInstructions: ownCounter == nil ? nil : now.own - last.own))
    last = Self.now(ownCounter)
  }

  /// Keeps the calling thread busy, so what follows starts on a fast core.
  public static func spin(seconds: Double = 0.05) {
    let end = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + UInt64(seconds * 1e9)
    while clock_gettime_nsec_np(CLOCK_UPTIME_RAW) < end {}
  }

  /// One line for each phase and one for `upTo` and all before it, as `<name>.phase label=... ms=...`.
  public func summary(_ name: String, upTo last: String) -> String {
    let count = (phases.firstIndex { $0.label == last } ?? phases.count - 1) + 1
    let sum = phases.prefix(count)
    let instructions = sum.reduce(0) { $0 + $1.instructions }
    let fast = sum.reduce(0) { $0 + Double($1.instructions) * $1.onFastCores }
    let total = Phase(label: "total-to-\(last)", seconds: sum.reduce(0) { $0 + $1.seconds }, instructions: instructions,
                      onFastCores: instructions == 0 ? 0 : fast / Double(instructions),
                      ownInstructions: ownCounter == nil ? nil : sum.reduce(0) { $0 + ($1.ownInstructions ?? 0) })
    return (phases + [total]).map {
      let own = $0.ownInstructions.map { String(format: " own=%.1f", Double($0) / 1e6) } ?? ""
      return String(format: "%@.phase label=%@ ms=%.2f million-instructions=%.1f%@ fast-cores=%.0f%% asserted=no",
                    name, $0.label, $0.seconds * 1000, Double($0.instructions) / 1e6, own, $0.onFastCores * 100)
    }.joined(separator: "\n")
  }

  private struct Moment {
    var time: UInt64
    var all: UInt64
    var fast: UInt64
    var own: UInt64
  }

  private static func now(_ ownCounter: (() -> UInt64)?) -> Moment {
    var usage = rusage_info_v6()
    let result = withUnsafeMutablePointer(to: &usage) {
      $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0) }
    }
    let time = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    return Moment(time: time, all: result == 0 ? usage.ri_instructions : 0,
                  fast: result == 0 ? usage.ri_pinstructions : 0, own: ownCounter?() ?? 0)
  }
}
