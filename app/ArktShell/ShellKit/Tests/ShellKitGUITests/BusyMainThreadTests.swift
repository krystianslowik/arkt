import AppKit
import XCTest
@testable import ShellUI

/// The pauses of `BusyMainThread` are never part of what a gate measures.
@MainActor
final class BusyMainThreadTests: XCTestCase {
  private func turnTheRunLoop(until done: () -> Bool) async {
    for _ in 0..<50 where !done() {
      let turned = expectation(description: "a main run loop turn")
      RunLoop.main.perform { turned.fulfill() }
      await fulfillment(of: [turned], timeout: 5)
    }
  }

  func testAPauseBeginsAfterTheMeasuredPassEnded() async throws {
    let busy = BusyMainThread()
    // The second probe starts while the thread is already kept busy, as a swipe's does.
    for _ in 0..<2 {
      let probe = MainThreadBusyProbe(capacity: 100)
      probe.start()
      busy.keep()
      let before = busy.pauses
      await turnTheRunLoop { busy.pauses >= before + 3 && probe.spans.count >= 3 }
      probe.stop()
      XCTAssertGreaterThanOrEqual(busy.pauses, before + 3)
      XCTAssertLessThanOrEqual(try XCTUnwrap(probe.spans.last).end, busy.pausedAt, "the pause was measured")
    }
    busy.stop()
    let pauses = busy.pauses
    let probe = MainThreadBusyProbe(capacity: 100)
    probe.start()
    await turnTheRunLoop { probe.spans.count >= 3 }
    probe.stop()
    XCTAssertEqual(busy.pauses, pauses, "it stops")
  }
}
