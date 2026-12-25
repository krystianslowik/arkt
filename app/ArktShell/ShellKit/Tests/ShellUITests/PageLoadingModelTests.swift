import Foundation
import Testing
@testable import ShellUI

/// When the page loading line shows and hides (#649, design/page-loading/README.md, "Behavior"), on a clock of plain
/// numbers.
struct PageLoadingModelTests {
  private typealias Model = PageLoadingModel

  /// A model whose line showed at 0.15 for a load that began at 0.
  private func shown() -> Model {
    var model = Model()
    model.loading(since: 0, at: 0)
    model.advance(to: Model.showDelay)
    return model
  }

  @Test func theDesignsThresholds() {
    #expect(Model.showDelay == 0.15)
    #expect(Model.minimumShown == 0.4)
    #expect(Model.fadeOut == 0.2)
  }

  @Test func aLoadShowsTheLineAfterTheDelay() {
    var model = Model()
    model.loading(since: 0, at: 0)
    #expect(model.phase == .waiting(until: 0.15))
    #expect(model.deadline == 0.15)
    model.advance(to: 0.149)
    #expect(!model.isShown)
    model.advance(to: 0.15)
    #expect(model.phase == .shown(since: 0.15))
    #expect(model.deadline == nil)
  }

  @Test func aFastLoadNeverShowsTheLine() {
    var model = Model()
    model.loading(since: 0, at: 0)
    model.finished(at: 0.149)
    #expect(model.phase == .hidden)
    #expect(model.deadline == nil)
  }

  @Test func aLineThatShowedStaysItsMinimumThenFades() {
    var model = shown()
    model.finished(at: 0.2)
    #expect(model.phase == .finishing(since: 0.15))
    #expect(model.isShown)
    #expect(model.deadline == 0.15 + 0.4)
    model.advance(to: 0.55)
    #expect(model.phase == .fading(until: 0.55 + 0.2))
    #expect(!model.isShown)
    model.advance(to: 0.75)
    #expect(model.phase == .hidden)
  }

  @Test func aLongLoadFadesAtOnce() {
    var model = shown()
    model.finished(at: 3)
    #expect(model.phase == .fading(until: 3.2))
  }

  @Test func aNavigationDuringTheFadeShowsTheLineAgainWithNoDelay() {
    var model = shown()
    model.finished(at: 3)
    model.loading(since: 3.1, at: 3.1)
    #expect(model.phase == .shown(since: 3.1))
  }

  @Test func aNavigationDuringTheMinimumKeepsTheLine() {
    var model = shown()
    model.finished(at: 0.2)
    model.loading(since: 0.3, at: 0.3)
    #expect(model.phase == .shown(since: 0.15))
  }

  /// A tab that has been loading in the background for longer than the delay shows its line as soon as it is on screen.
  @Test func theDelayCountsFromTheStartOfTheLoad() {
    var long = Model()
    long.loading(since: 0, at: 2)
    #expect(long.phase == .shown(since: 2))
    var recent = Model()
    recent.loading(since: 1.9, at: 2)
    #expect(recent.phase == .waiting(until: 1.9 + 0.15))
  }

  @Test func repeatedReportsChangeNothing() {
    var model = shown()
    let before = model
    model.loading(since: 0, at: 1)
    #expect(model == before)
    model.finished(at: 1)
    let fading = model
    model.finished(at: 1.1)
    #expect(model == fading)
  }

  @Test func theTokenIsTheInkToneAndStrongerUnderIncreaseContrast() {
    #expect(ShellTokens.loadingEdge == TokenPair(light: .srgb(hex: 0x202321, alpha: 0.62),
                                                 dark: .srgb(hex: 0xFAF9F5, alpha: 0.72)))
    #expect(ShellTokens.loadingEdgeIncreasedContrast == TokenPair(light: .srgb(hex: 0x202321, alpha: 0.85),
                                                                  dark: .srgb(hex: 0xFAF9F5, alpha: 0.85)))
  }
}
