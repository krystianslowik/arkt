import Testing
@testable import ShellUI

/// What the mark shows and when (`design/about/README.md`, "Motion"), stepped by hand.
struct ArktMarkPlayerTests {
  private var player = ArktMarkPlayer()

  private mutating func advance(_ seconds: Double, ribbon: ArktMarkPlayer.Ribbon = .ready, reduced: Bool = false) {
    for _ in 0..<Int((seconds * 100).rounded()) { player.advance(by: 0.01, ribbon: ribbon, reduced: reduced) }
  }

  @Test mutating func closePlaysOnceAndLeavesTheStillMark() {
    #expect(player.opacity == (1, 0))
    player.close(ribbon: .ready, reduced: false)
    #expect(player.opacity == (0, 0))
    advance(0.2)
    #expect(player.opacity == (0, 1))
    advance(0.31)
    #expect(player.phase == .still)
    #expect(player.opacity == (1, 0))
  }

  @Test mutating func aLateRibbonGivesTheFadeAndNotALateClose() {
    player.close(ribbon: .preparing, reduced: false)
    advance(0.2, ribbon: .preparing)
    #expect(player.opacity == (0, 0))
    advance(0.06, ribbon: .preparing)
    guard case .fadingIn = player.phase else { Issue.record("\(player.phase)"); return }
    advance(0.05)
    guard case .fadingIn = player.phase else { Issue.record("ready later: \(player.phase)"); return }
    advance(0.25)
    #expect(player.phase == .still)
  }

  @Test mutating func aRibbonInTimeStartsClose() {
    player.close(ribbon: .preparing, reduced: false)
    advance(0.05, ribbon: .preparing)
    player.advance(by: 0, ribbon: .ready, reduced: false)
    #expect(player.phase == .closing(0))
  }

  @Test mutating func withoutMetalTheMarkIsStillAtOnce() {
    player.close(ribbon: .unavailable, reduced: false)
    #expect(player.phase == .still)
    player.press(ribbon: .unavailable, reduced: false)
    #expect(player.phase == .still)
    player.close(ribbon: .preparing, reduced: false)
    player.advance(by: 0, ribbon: .unavailable, reduced: false)
    #expect(player.opacity == (1, 0))
  }

  @Test(arguments: [false, true]) mutating func clicksDuringCloseGiveOnePressAfterIt(reduced: Bool) {
    player.close(ribbon: .ready, reduced: reduced)
    advance(0.1, reduced: reduced)
    player.press(ribbon: .ready, reduced: reduced)
    player.press(ribbon: .ready, reduced: reduced)
    #expect(player.phase != .pressing(0, from: .zero))
    var presses = 0, wasPressing = false
    for _ in 0..<200 {
      player.advance(by: 0.01, ribbon: .ready, reduced: reduced)
      let pressing = switch player.phase { case .pressing, .dimming: true; default: false }
      if pressing, !wasPressing { presses += 1 }
      wasPressing = pressing
    }
    #expect(presses == 1)
    #expect(player.phase == .still)
  }

  @Test mutating func anotherPressKeepsTheShape() {
    player.press(ribbon: .ready, reduced: false)
    #expect(player.phase == .pressing(0, from: .zero))
    advance(0.15)
    guard case .pressing(let time, _) = player.phase else { Issue.record("\(player.phase)"); return }
    player.press(ribbon: .ready, reduced: false)
    #expect(player.phase == .pressing(0, from: LogoMotion.pressState(at: time)))
  }

  @Test mutating func reduceMotionOnlyFades() {
    player.close(ribbon: .preparing, reduced: true)
    var steps: [Double] = []
    while player.isPlaying, steps.count < 100 {
      #expect(player.opacity.ribbon == 0)
      steps.append(player.opacity.mark)
      player.advance(by: 0.01, ribbon: .preparing, reduced: true)
    }
    #expect(steps == steps.sorted() && steps.count == 25)

    player.press(ribbon: .preparing, reduced: true)
    var darkest = 1.0
    while player.isPlaying {
      #expect(player.opacity.ribbon == 0)
      darkest = min(darkest, player.opacity.mark)
      player.advance(by: 0.01, ribbon: .preparing, reduced: true)
    }
    #expect(abs(darkest - 0.78) < 0.001)
  }

  @Test mutating func anotherDimDoesNotJump() {
    player.press(ribbon: .ready, reduced: true)
    advance(0.25, reduced: true)
    let before = player.opacity.mark
    player.press(ribbon: .ready, reduced: true)
    #expect(abs(player.opacity.mark - before) < 1e-9)
    player.advance(by: 0.01, ribbon: .ready, reduced: true)
    #expect(player.opacity.mark < before)
  }

  @Test mutating func reduceMotionInTheMiddleEndsTheMovement() {
    player.close(ribbon: .ready, reduced: false)
    advance(0.2)
    player.advance(by: 0.01, ribbon: .ready, reduced: true)
    #expect(player.phase == .still)
  }

  @Test mutating func stopForgetsTheWaitingPress() {
    player.close(ribbon: .ready, reduced: false)
    player.press(ribbon: .ready, reduced: false)
    player.stop()
    advance(1)
    #expect(player.opacity == (1, 0))
    #expect(!player.isPlaying)
  }

  /// The end of a motion never shows a hole: the mark is whole before the ribbon goes.
  @Test mutating func theHandoverHasNoHole() {
    for press in [false, true] {
      if press { player.press(ribbon: .ready, reduced: false) } else { player.close(ribbon: .ready, reduced: false) }
      var time = 0.0
      while player.isPlaying {
        if time > 0.08 { #expect(max(player.opacity.mark, player.opacity.ribbon) > 0.999, "\(time)") }
        player.advance(by: 1.0 / 240, ribbon: .ready, reduced: false)
        time += 1.0 / 240
      }
    }
  }
}
