import CoreTestSupport
import Foundation
import SidebarModel
import Testing

/// `BlockingFlush` is called on the main thread at a SIGTERM quit start (#298); these tests block the main actor too.
@MainActor
struct BlockingFlushTests {
  @Test(arguments: [true, false])
  func returnsTheOperationsResult(_ result: Bool) {
    #expect(BlockingFlush.run(timeout: .seconds(60)) { result } == result)
  }

  @Test func returnsNilAtTheTimeoutWhileTheOperationHangs() {
    let gate = UncancellableSleeper()
    let start = ContinuousClock.now
    let outcome = BlockingFlush.run(timeout: .milliseconds(100)) {
      await gate.park()
      return true
    }
    #expect(outcome == nil)
    #expect(ContinuousClock.now - start < .seconds(2))
    gate.resumeAll()
  }

  @Test func theOperationNeverNeedsTheBlockedMainActor() {
    let outcome = BlockingFlush.run(timeout: .seconds(60)) {
      // Off the main actor: a main-actor hop here would wait for the timeout and return nil.
      pthread_main_np() == 0
    }
    #expect(outcome == true)
  }

  @Test func withoutATimeoutWaitsForAnOperationThatOutlastsAnyDeadlineAndReturnsItsResult() {
    let outcome = BlockingFlush.run(timeout: nil) {
      // Many suspensions: the operation needs the global executor repeatedly, so no fixed deadline could cover it.
      for _ in 0..<1000 { await Task.yield() }
      return true
    }
    #expect(outcome == true)
  }

  // MARK: Several at once

  @Test func answersInTheOrderOfTheCallsAndTrueForNothingToWrite() {
    let calls: [Task<Bool, Never>?] = [Task.detached { false }, nil, Task.detached { true }]
    #expect(BlockingFlush.wait(for: calls, atMost: .seconds(60)) == [false, true, true])
    #expect(BlockingFlush.wait(for: [], atMost: .zero) == [])
  }

  @Test func aCallThatHangsCountsAsNotLanded() {
    let gate = UncancellableSleeper()
    let hangs = Task.detached { () -> Bool in
      await gate.park()
      return true
    }
    #expect(BlockingFlush.wait(for: [hangs, nil], atMost: .milliseconds(100)) == [false, true])
    gate.resumeAll()
  }
}
