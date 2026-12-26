import EngineAPI
import Foundation
import Testing
@testable import ShellUI

/// A main window's close in one value (#883), without a window: the phases, what each one carries, and the pairs that
/// change nothing.
@MainActor
struct WindowLifecycleStateTests {
  private let node = UUID()
  private let note = ClosedPrivateWindow(presentation: .incognito, pages: [URL(string: "https://example.com/")!],
                                         shownIndex: 0, frame: .zero)

  private func lifecycle(_ events: WindowLifecycle.Event...) -> WindowLifecycle {
    var life = WindowLifecycle()
    for event in events { life.send(event) }
    return life
  }

  @Test func aRequestedCloseStampsOnceAndClosesTheWindow() {
    var life = lifecycle(.closeRequested(note: nil))
    #expect(life.send(.pageClosedWithWindow(note: nil)) == .stampShownTabs)
    #expect(life.send(.pageClosedWithWindow(note: nil)) == nil)
    #expect(life.send(.engineWindowClosed(.userClose)) == .closeWindow)
    life.send(.windowClosed)
    #expect(life.log == ["open -> closeRequested", "closeRequested -> engineClosing", "engineClosing -> closed"])
  }

  @Test func aCancelledCloseIsOverAndAFreshOneStampsAgain() {
    var life = lifecycle(.closeRequested(note: note), .closeCancelled)
    #expect(life.phase == .open)
    #expect(life.closingPrivateWindow == nil)
    life.send(.closeRequested(note: nil))
    #expect(life.send(.pageClosedWithWindow(note: nil)) == .stampShownTabs)
  }

  /// The engine's own close stamps nothing: the shell did not ask.
  @Test func aCloseOfTheEnginesOwnStampsNothing() {
    var life = lifecycle()
    #expect(life.send(.pageClosedWithWindow(note: nil)) == nil)
    #expect(life.phase == .engineClosing)
    #expect(life.send(.engineWindowClosed(.userClose)) == .closeWindow)
  }

  @Test func anEmptiedWindowStaysOpenOnlyForTheLastTabReason() {
    for reason in [WindowCloseReason.userClose, .extension, .appQuit] {
      var life = lifecycle(.lastPageLeft)
      #expect(life.send(.engineWindowClosed(reason)) == .closeWindow)
    }
    var life = lifecycle(.lastPageLeft)
    #expect(life.send(.engineWindowClosed(.lastTabClosed)) == nil)
    #expect(life.phase == .open)
    #expect(!life.keepsWindowWithoutEngine, "the next engine window starts afresh")

    var opened = lifecycle(.lastPageLeft, .pageOpened)
    #expect(opened.send(.engineWindowClosed(.lastTabClosed)) == .closeWindow)
    var requested = lifecycle(.lastPageLeft, .closeRequested(note: nil))
    #expect(requested.send(.engineWindowClosed(.lastTabClosed)) == .closeWindow, "the user asked for this one")
    #expect(lifecycle(.lastPageLeft, .closeRequested(note: nil), .closeCancelled).keepsWindowWithoutEngine)
  }

  @Test func theRowThatWentWithAnEmptiedWindowIsShownAgain() {
    var life = lifecycle(.lastPageLeft, .pageClosedWithWindow(note: nil), .currentRowLeft(node))
    #expect(life.send(.engineWindowClosed(.lastTabClosed)) == .showAgain(node))
    #expect(life.phase == .open)
    var kept = lifecycle(.pageClosedWithWindow(note: nil), .currentRowLeft(node), .lastPageLeft)
    #expect(kept.send(.engineWindowClosed(.lastTabClosed)) == nil, "only a window that was emptied before")
  }

  /// A private window's pages are noted once, before the first one closes, and last until the window has closed.
  @Test func thePrivatePagesAreNotedOnce() {
    var later = note
    later.pages = []
    var life = lifecycle(.closeRequested(note: note), .pageClosedWithWindow(note: later))
    #expect(life.closingPrivateWindow == note)
    life.send(.engineWindowClosed(.userClose))
    #expect(life.closingPrivateWindow == note)
    life.send(.windowClosed)
    #expect(life.closingPrivateWindow == nil)
    let byEngine = lifecycle(.pageClosedWithWindow(note: note), .pageClosedWithWindow(note: later))
    #expect(byEngine.closingPrivateWindow == note)
  }

  /// A Stay after a page already went with the window: the note is not kept for the next close.
  @Test func aCancelDuringTheEnginesCloseDropsTheNote() {
    let life = lifecycle(.pageClosedWithWindow(note: note), .closeCancelled)
    #expect(life.phase == .open)
    #expect(life.closingPrivateWindow == nil)
  }

  @Test func aCloseRequestEndsTheReactivationExpectation() {
    var life = lifecycle(.reactivationExpected)
    #expect(life.expectsEngineReactivation)
    life.send(.closeRequested(note: nil))
    #expect(!life.expectsEngineReactivation)
    life.send(.reactivationExpected)
    #expect(life.expectsEngineReactivation, "a page that leaves during the close has a successor of its own")
  }

  @Test func anEarlierGraceDoesNotEndALaterExpectation() {
    var life = lifecycle(.reactivationExpected, .reactivationExpected)
    life.send(.reactivationEnded(generation: 1))
    #expect(life.expectsEngineReactivation)
    life.send(.reactivationEnded(generation: 2))
    #expect(!life.expectsEngineReactivation)
  }

  @Test func aClosedWindowStaysClosed() {
    var life = lifecycle(.windowClosed, .closeRequested(note: note), .closeCancelled, .pageClosedWithWindow(note: note),
                         .lastPageLeft, .pageOpened, .reactivationExpected)
    #expect(life.phase == .closed)
    #expect(life.closingPrivateWindow == nil)
    #expect(!life.expectsEngineReactivation)
    #expect(life.send(.engineWindowClosed(.userClose)) == nil, "closed once")
    #expect(life.phase == .closed)
  }

  @Test func aCancelOrARowWithoutACloseChangesNothing() {
    let life = lifecycle(.lastPageLeft, .closeCancelled, .currentRowLeft(node))
    #expect(life.phase == .open)
    #expect(life.keepsWindowWithoutEngine)
    #expect(life.log.isEmpty)
  }
}
