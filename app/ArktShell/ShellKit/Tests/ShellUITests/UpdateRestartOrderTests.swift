import AppKit
import Testing
@testable import ShellUI

/// The order of a restart (#126) through the real gate, quit runner and update center, wired as `AppComposition` and
/// `ChromiumShell` do.
@MainActor
struct UpdateRestartOrderTests {
  @MainActor private final class World {
    let bench = UpdateBench()
    let gate = QuitWarningGate(powerOff: NotificationCenter())
    var isMenuOpen = false
    /// False: Chromium asks something itself, and the quit does not begin.
    var quitBegins = true
    var turns: [@MainActor () -> Void] = []
    var log: [String] = []
    private(set) var runner: QuitRunner!

    init() {
      runner = QuitRunner(quit: { [unowned self] in isMenuOpen ? .nested : .unavailable }, terminate: { [unowned self] in
        log.append("quit")
        if quitBegins { bench.center.quitBegan() }
      }, modal: .init(isUp: { false }, end: {}, closeMenu: {}), now: { .now }, later: { [unowned self] in turns.append($0) })
      runner.onSystemQuit = { [unowned self] in bench.center.quitCancelled() }
      gate.isQuitWaiting = { [unowned self] in runner.isWaiting }
      bench.driver.deliver(UpdateOffer(version: "0.3"))
      bench.driver.onInstall = { [unowned self] in
        log.append("install")
        bench.quitRequests.last?()
      }
      bench.center.quit = { [unowned self] done in
        gate.quitToRestart({ self.runner.run($0, done: $1) }, takeBack: { self.log.append("take back") }, done: done)
      }
    }

    func restart() { bench.center.perform(.update(version: "0.3")) }

    func end() async {
      await bench.center.finishQuit()
      bench.endWait.forEach { $0.resume() }
      bench.endWait = []
    }
  }

  private let world = World()

  @Test func arktQuitsFirstAndThenTheInstallerHears() async {
    world.restart()
    #expect(world.log == ["quit", "take back"])
    await world.end()
    #expect(world.log == ["quit", "take back", "install"])
  }

  @Test(arguments: [true, false]) func anOrdinaryQuitAfterStayOrAQuestionOfChromiumIsNoRestart(quitBegins: Bool) async {
    world.quitBegins = quitBegins
    world.restart()
    if quitBegins { world.bench.center.quitCancelled() }
    world.quitBegins = true
    world.runner.run(.user)
    await world.end()
    #expect(world.log == ["quit", "take back", "quit"])
  }

  @Test func behindAMenuTheRestartWaits() async {
    world.isMenuOpen = true
    world.restart()
    #expect(world.log.isEmpty)
    world.isMenuOpen = false
    world.turns.removeFirst()()
    await world.end()
    #expect(world.log == ["quit", "take back", "install"])
  }

  /// The Mac logs out before the menu closes, and its quit takes the place of the restart's. What the save prepared
  /// stays until that quit has begun.
  @Test func aLogoutInPlaceOfAWaitingRestartIsNoRestart() async {
    world.isMenuOpen = true
    world.restart()
    world.runner.run(.system)
    #expect(world.log.isEmpty)
    world.isMenuOpen = false
    world.turns.forEach { $0() }
    await world.end()
    #expect(world.log == ["quit", "take back"])
  }
}
