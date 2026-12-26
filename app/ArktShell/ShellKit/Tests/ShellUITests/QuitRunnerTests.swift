import Foundation
import Testing
@testable import ShellUI

/// A quit behind a modal panel or an open menu (#975): the system's ends the panel, the user's is dropped, and neither
/// runs late. The panel, the clock and the next turn are the test's.
@MainActor
struct QuitRunnerTests {
  @MainActor private final class World {
    var modals = 0
    var menusClosed = 0
    /// Whether ending a modal works.
    var panelsClose = true
    var attempts: [QuitRunner.Attempt] = []
    var now = ContinuousClock.now
    var turns: [@MainActor () -> Void] = []
    var quits = 0, terminates = 0
    var outcomes: [QuitRunner.Outcome] = []

    func turn() { if !turns.isEmpty { turns.removeFirst()() } }
  }

  private let world = World()
  private let runner: QuitRunner

  init() {
    let world = world
    runner = QuitRunner(quit: {
      world.quits += 1
      return world.attempts.isEmpty ? .begun : world.attempts.removeFirst()
    }, terminate: { world.terminates += 1 }, modal: .init(isUp: { world.modals > 0 }, end: {
      if world.panelsClose { world.modals -= 1 }
    }, closeMenu: { world.menusClosed += 1 }), now: { world.now }, later: { world.turns.append($0) })
  }

  private func run(_ reason: QuitReason) { runner.run(reason) { [world] in world.outcomes.append($0) } }

  @Test(arguments: [QuitReason.user, .system]) func withNothingInTheWayItQuitsAtOnce(reason: QuitReason) {
    run(reason)
    #expect(world.outcomes == [.begun] && world.quits == 1 && world.turns.isEmpty)
  }

  @Test func theSystemEndsEveryPanelAndThenQuits() {
    world.modals = 2
    run(.system)
    #expect(world.quits == 0, "not inside the panel's loop")
    world.turn()
    world.turn()
    #expect(world.outcomes == [.begun] && world.quits == 1 && world.turns.isEmpty)
  }

  @Test func theUsersQuitIsDroppedBehindAPanelAndNeverRunsLater() {
    world.modals = 1
    run(.user)
    #expect(world.outcomes == [.dropped] && world.turns.isEmpty)
    world.modals = 0
    #expect(world.quits == 0 && world.terminates == 0)
  }

  /// The Mac slept, or the panel would not close: the logout is over by now.
  @Test func aQuitThatWaitedTooLongIsDropped() {
    world.modals = 1
    world.panelsClose = false
    run(.system)
    world.turn()
    #expect(world.outcomes.isEmpty)
    world.now += QuitRunner.limit
    world.modals = 0
    world.turn()
    #expect(world.outcomes == [.dropped] && world.quits == 0 && world.turns.isEmpty)
  }

  @Test func behindAMenuItTriesAgain() {
    world.attempts = [.nested, .nested, .begun]
    #expect(!runner.isWaiting)
    run(.user)
    #expect(runner.isWaiting)
    world.turn()
    world.turn()
    #expect(!runner.isWaiting)
    #expect(world.outcomes == [.begun] && world.quits == 3 && world.menusClosed == 0)
  }

  @Test func theSystemClosesAnOpenMenu() {
    world.attempts = [.nested, .begun]
    run(.system)
    #expect(world.menusClosed == 1 && world.outcomes.isEmpty)
    world.turn()
    #expect(world.outcomes == [.begun] && world.menusClosed == 1)
  }

  @Test func theSystemTakesTheUsersPlaceAndASecondQuitWaitsWithTheFirst() {
    world.attempts = [.nested, .nested, .begun]
    run(.user)
    run(.system)
    run(.system)
    run(.user)
    #expect(world.quits == 2)
    world.turn()                       // the user's: no longer waiting
    #expect(world.quits == 2)
    world.turn()
    #expect(world.outcomes == [.begun, .begun, .begun, .begun] && world.quits == 3 && world.turns.isEmpty)
  }

  /// The gate's quit after a logout waits when the quit event comes: the event must be answered too.
  @Test func everyWaitingQuitHearsThatTimeRanOut() {
    world.modals = 1
    world.panelsClose = false
    run(.system)
    run(.system)
    world.now += QuitRunner.limit
    world.turn()
    #expect(world.outcomes == [.dropped, .dropped] && world.quits == 0 && world.turns.isEmpty)
  }

  @Test(arguments: [QuitReason.user, .system]) func anEngineWithoutAQuitOfItsOwnTerminates(reason: QuitReason) {
    world.attempts = [.unavailable]
    run(reason)
    #expect(world.outcomes == [.terminated] && world.terminates == 1)
  }
}
