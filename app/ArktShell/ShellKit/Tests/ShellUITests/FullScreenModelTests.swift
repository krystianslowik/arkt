import EngineAPI
import Foundation
import Testing
@testable import ShellUI

/// Full screen's hints and Esc (#613, #626, design/full-screen/README.md) on a clock of plain numbers.
struct FullScreenModelTests {
  private typealias Model = FullScreenModel
  private static let video = ExclusiveAccess(.page, tab: TabID(), host: "films.example")

  private func inFullScreen(hintGone: Bool = true) -> Model {
    var model = Model()
    model.windowEntered(at: 0)
    if hintGone { _ = model.advance(to: 4) }
    return model
  }

  private func press(_ model: inout Model, at now: TimeInterval, isRepeat: Bool = false, isTaken: Bool = false,
                     inPage: Bool = true) -> Bool {
    model.escapePressed(isRepeat: isRepeat, isTaken: isTaken, leavesWhenHeld: !inPage, at: now)
  }

  /// `#expect` cannot take a mutating call on the model itself with CI's Swift 6.3.
  private func advance(_ model: inout Model, to now: TimeInterval) -> Bool { model.advance(to: now) }

  // MARK: Hints

  @Test func enteringShowsTheHintForFourSeconds() {
    var model = inFullScreen(hintGone: false)
    #expect(model.hint == .window && model.deadline == 4)
    #expect(!advance(&model, to: 3.9) && model.hint == .window)
    #expect(!advance(&model, to: 4) && model.hint == nil && model.deadline == nil)
  }

  @Test func leavingEndsTheHintAtOnce() {
    var model = inFullScreen(hintGone: false)
    model.windowLeft()
    #expect(model.hint == nil && model.deadline == nil)
  }

  @Test func aPageThatTakesTheScreenGetsItsOwnHintAlsoWhenTheWindowFollows() {
    var model = Model()
    model.accessChanged(Self.video, at: 0)
    model.windowEntered(at: 1)
    #expect(model.hint == .page(host: "films.example", takesEscape: false) && model.deadline == 5)
    model.accessChanged(nil, at: 2)
    #expect(model.hint == nil)
  }

  /// The engine reports the window's access again when a page's ends inside it; the hint does not come again.
  @Test func aPagesFullScreenInsideTheWindowsLeavesNoWindowHint() {
    var model = inFullScreen()
    model.accessChanged(Self.video, at: 5)
    #expect(model.hint == .page(host: "films.example", takesEscape: false))
    model.accessChanged(ExclusiveAccess(.window), at: 6)
    #expect(model.hint == nil && model.isFullScreen)
  }

  @Test func theEnginesWindowAccessDoesNotRestartOrEndTheHint() {
    var model = inFullScreen(hintGone: false)
    model.accessChanged(ExclusiveAccess(.window), at: 2)
    #expect(model.hint == .window && model.deadline == 4)
  }

  @Test func aHiddenPointerShowsAndEndsWithoutFullScreen() {
    var model = Model()
    model.accessChanged(ExclusiveAccess(.pointer, tab: TabID(), host: "games.example"), at: 0)
    #expect(model.hint == .pointer(host: "games.example") && !model.isFullScreen)
    model.accessChanged(nil, at: 1)
    #expect(model.hint == nil)
  }

  @Test func theMenuBarTakesTheHintAway() {
    var model = inFullScreen(hintGone: false)
    model.menuBarShown()
    #expect(model.hint == nil && model.deadline == nil)
  }

  // MARK: Esc

  @Test func onePressStays() {
    var model = inFullScreen()
    #expect(!press(&model, at: 10))
    model.escapeReleased(at: 10.1)
    #expect(!advance(&model, to: 20) && model.hint == nil && model.deadline == nil)
  }

  @Test(arguments: [(0.4, true), (0.41, false)])
  func twoPressesLeaveWithinTheTime(_ gap: TimeInterval, leaves: Bool) {
    var model = inFullScreen()
    #expect(!press(&model, at: 0))
    model.escapeReleased(at: 0.05)
    #expect(press(&model, at: gap) == leaves)
  }

  @Test func aRepeatOfAHeldKeyIsNoSecondPress() {
    var model = inFullScreen()
    #expect(!press(&model, at: 10))
    #expect(!press(&model, at: 10.3, isRepeat: true))
  }

  @Test func anotherKeyBetweenTwoPressesBreaksThePair() {
    var model = inFullScreen()
    _ = press(&model, at: 10)
    model.forgetKeys()
    #expect(!press(&model, at: 10.2))
  }

  @Test func holdingShowsKeepHoldingAndLeavesAfterOneAndAHalfSeconds() {
    var model = inFullScreen()
    _ = press(&model, at: 10, inPage: false)
    #expect(model.deadline == 10.5)
    #expect(!advance(&model, to: 10.5) && model.hint == .keepHolding && model.deadline == 11.5)
    #expect(advance(&model, to: 11.5) && model.hint == nil && model.deadline == nil)
  }

  /// In a page the engine's own timer leaves: a second one at the same time would leave twice. Only when it did not a
  /// second later does the shell.
  @Test func holdingInAPageLeavesTheLeavingToTheEngineFirst() {
    var model = inFullScreen()
    _ = press(&model, at: 10)
    _ = model.advance(to: 10.5)
    #expect(!advance(&model, to: 11.5) && model.hint == .keepHolding)
    #expect(advance(&model, to: 12.5) && model.hint == nil)
  }

  @Test func lettingGoEarlyKeepsTheHintForASecond() {
    var model = inFullScreen()
    _ = press(&model, at: 10, inPage: false)
    _ = model.advance(to: 10.5)
    model.escapeReleased(at: 11)
    #expect(model.hint == .keepHolding && model.deadline == 12)
    #expect(!advance(&model, to: 12) && model.hint == nil)
  }

  /// An Esc that closed a Peek, the find bar or a dialog ends only that, held or not.
  @Test func aTakenPressNeitherCountsNorHolds() {
    var model = inFullScreen()
    #expect(!press(&model, at: 10, isTaken: true, inPage: false))
    #expect(model.deadline == nil)
    #expect(!press(&model, at: 10.2, inPage: false), "the first that counts")
    #expect(press(&model, at: 10.4, inPage: false))
  }

  @Test func theEscThatEndsAVideoIsNotTheFirstOfTwo() {
    var model = inFullScreen()
    model.accessChanged(Self.video, at: 5)
    #expect(!press(&model, at: 10))
    model.accessChanged(ExclusiveAccess(.window), at: 10.05)
    #expect(!press(&model, at: 10.2) && model.isFullScreen)
  }

  /// A page's own full screen is the engine's to end, on a tap and on a hold, also while the page takes the Esc key.
  @Test(arguments: [ExclusiveAccess.Kind.page, .pageTakingEscape, .pointer])
  func theShellNeverLeavesOnAnEscThatIsThePages(_ kind: ExclusiveAccess.Kind) {
    var model = inFullScreen()
    model.accessChanged(ExclusiveAccess(kind, tab: TabID(), host: "films.example"), at: 5)
    #expect(!press(&model, at: 10, inPage: false) && !press(&model, at: 10.2, inPage: false))
    #expect(!advance(&model, to: 20), "held")
    // The same key, still down after the page's full screen ended, is no new press.
    model.accessChanged(ExclusiveAccess(.window), at: 20)
    #expect(!press(&model, at: 20.1, isRepeat: true, inPage: false) && !advance(&model, to: 30))
  }

  @Test func escOutsideFullScreenDoesNothing() {
    var model = Model()
    #expect(!press(&model, at: 0) && !press(&model, at: 0.1) && model.deadline == nil)
  }

  // MARK: Words

  @Test func theWordsAreTheDesigns() {
    func spoken(_ hint: Model.Hint) -> String { FullScreenHintText(hint).spoken }
    #expect(spoken(.window) == "Hold Escape or press it twice to leave full screen")
    #expect(spoken(.keepHolding) == "Keep holding Escape to leave full screen")
    #expect(spoken(.page(host: "films.example", takesEscape: false))
            == "films.example is full screen. Press Escape to leave")
    #expect(spoken(.page(host: nil, takesEscape: true)) == "This page is full screen. Hold Escape to leave")
    #expect(spoken(.pointer(host: "games.example"))
            == "games.example is hiding your pointer. Press Escape to show it")
  }

  @Test func aLongHostIsCutAtItsStart() {
    let cut = FullScreenHintText.fit("a.very.long.name.films.example", in: 14) { CGFloat($0.count) }
    #expect(cut == "\u{2026}films.example")
    #expect(FullScreenHintText.fit("films.example", in: 14) { CGFloat($0.count) } == "films.example")
  }
}
