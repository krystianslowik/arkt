import AppKit
import XCTest

/// `suspendUntil` lets work queued on the main queue run while an async test waits; `waitUntil` cannot (#873).
@MainActor
final class StateWaitTests: XCTestCase {
  func testSuspendUntilRunsWorkQueuedOnTheMainQueue() async {
    var block = false, task = false, completion = false
    DispatchQueue.main.async { block = true }
    await suspendUntil("the queued block") { block }
    Task { @MainActor in task = true }
    await suspendUntil("the queued task") { task }
    NSAnimationContext.runAnimationGroup({ $0.duration = 0 },
                                         completionHandler: { MainActor.assumeIsolated { completion = true } })
    await suspendUntil("the animation's completion") { completion }
  }

  func testSuspendUntilFailsWhenTheStateNeverComes() async {
    var checks = 0
    let options = XCTExpectedFailure.Options()
    options.issueMatcher = { $0.compactDescription.contains("the missing state did not happen in 3 main-actor turns") }
    XCTExpectFailure("the wait gives up", options: options)
    await suspendUntil("the missing state", maxTurns: 3) { checks += 1; return false }
    XCTAssertEqual(checks, 4, "a check before each turn and one after the last")
  }
}
