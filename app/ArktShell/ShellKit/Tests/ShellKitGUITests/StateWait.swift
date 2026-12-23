import Foundation
import XCTest

/// Turns the main run loop until `condition` holds, for at most `timeout` seconds, and fails naming `state` when it
/// never does. Waits on the state a test asserts, not on a timer or a proxy flag (#190): each turn returns as soon as
/// the run loop handled a source (for example a block queued with `DispatchQueue.main.async`), so a fast machine does
/// not wait and a slow one waits as long as it needs, up to the deadline.
///
/// Trap (#873): do not use it in an `async` test or an `async` tearDown to wait for work queued on the main queue: a
/// `DispatchQueue.main.async` block, a `Task { @MainActor in }` or an `NSAnimationContext` completion. The async method
/// is itself a job on the main queue, so the turns taken here cannot start the next job, and the wait times out. Make
/// the method synchronous, or use `suspendUntil`. Work driven by a display link or another run loop source is fine.
@MainActor
func waitUntil(_ state: String, timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line,
               _ condition: () -> Bool) {
  let deadline = Date().addingTimeInterval(timeout)
  while !condition() {
    guard Date() < deadline else {
      XCTFail("timed out after \(timeout) s waiting for \(state)", file: file, line: line)
      return
    }
    RunLoop.main.run(mode: .default, before: deadline)
  }
}

/// `waitUntil` for async code: suspends between checks, so work queued on the main queue runs, and fails naming `state`
/// when `condition` still does not hold after `maxTurns` turns of the main actor. No clock: a busy machine cannot
/// shorten it. For the same reason it does not wait for work that takes real time, such as an animation with a
/// duration; step that by hand or set its duration to 0.
@MainActor
func suspendUntil(_ state: String, maxTurns: Int = 10_000, file: StaticString = #filePath, line: UInt = #line,
                  _ condition: () -> Bool) async {
  for _ in 0..<maxTurns {
    if condition() { return }
    await Task.yield()
  }
  if !condition() { XCTFail("\(state) did not happen in \(maxTurns) main-actor turns", file: file, line: line) }
}
