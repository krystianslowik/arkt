import CoreTestSupport
import SidebarModel
import Testing

struct FlushRaceTests {
  /// The real sleep, cancelled before it starts, while it starts and once it runs (#1121). The closure is written
  /// here, so there is one copy of it: a crash in this test is not the one of a default argument.
  @Test func theRealSleepCanBeCancelledAtAnyPoint() async {
    for round in 0..<400 {
      let outcome = await FlushRace.run(
        timeout: .seconds(60), sleep: { try await Task.sleep(for: $0) },
        attempt: Task {
          for _ in 0..<(round % 40) { await Task.yield() }
          return true
        })
      #expect(outcome)
    }
  }

  @Test func finishesWithAttemptOutcomeBeforeTimeout() async {
    let sleeper = ManualSleeper()
    let outcome = await FlushRace.run(
      timeout: .seconds(1), sleep: sleeper.sleep, attempt: Task { true })
    #expect(outcome == true)
  }

  @Test func finishesFalseWhenTimeoutWinsAndIgnoresSecondFinish() async {
    let sleeper = ManualSleeper()
    let gate = UncancellableSleeper()
    let race = Task {
      await FlushRace.run(
        timeout: .seconds(1), sleep: sleeper.sleep,
        attempt: Task {
          await gate.park()
          return true
        })
    }
    while sleeper.parkedCount == 0 { await Task.yield() }
    sleeper.resume(.seconds(1))
    #expect(await race.value == false)
    gate.resumeAll()
  }
}
