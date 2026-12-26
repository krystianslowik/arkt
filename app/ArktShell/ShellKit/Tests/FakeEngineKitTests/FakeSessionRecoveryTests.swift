import Foundation
import Testing
@testable import FakeEngineKit

/// When FakeEngine says the previous run crashed (#580). Each `FakeSessionRecovery` is one run of the app.
@MainActor
struct FakeSessionRecoveryTests {
  private func withMarker(_ body: (URL) -> Void) {
    let marker = FileManager.default.temporaryDirectory.appendingPathComponent("session-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: marker) }
    body(marker)
  }

  @Test func onlyARunThatDidNotEndCountsAsACrash() {
    withMarker { marker in
      let first = FakeSessionRecovery(marker: marker)
      #expect(!first.lastSessionCrashed)
      first.endSession()
      #expect(!FakeSessionRecovery(marker: marker).lastSessionCrashed)   // this run does not end
      #expect(FakeSessionRecovery(marker: marker).lastSessionCrashed)
    }
  }

  @Test func anUnansweredCrashIsReportedAgainAfterACleanQuit() {
    withMarker { marker in
      _ = FakeSessionRecovery(marker: marker)
      let unanswered = FakeSessionRecovery(marker: marker)
      unanswered.endSession()
      let answered = FakeSessionRecovery(marker: marker)
      #expect(answered.lastSessionCrashed)
      answered.dismissLastSession()
      #expect(!answered.lastSessionCrashed)
      answered.endSession()
      #expect(!FakeSessionRecovery(marker: marker).lastSessionCrashed)
    }
  }
}
