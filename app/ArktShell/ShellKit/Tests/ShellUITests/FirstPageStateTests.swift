import Testing
@testable import ShellUI

/// The rows of the first page after setup and what changes them (#1050, design/first-page/README.md), without a window.
struct FirstPageStateTests {
  private typealias Step = FirstPageState.Step

  private func phases(_ state: FirstPageState) -> [FirstPageState.Phase] { state.rows.map(\.phase) }

  /// `#expect` takes no call that changes a value in place.
  private func send(_ event: FirstPageState.Event, to state: inout FirstPageState) -> Bool { state.send(event) }

  @Test func everyCombinationKeepsTheOrder() {
    for bits in 0..<8 {
      let steps = Step.allCases.enumerated().filter { bits & (1 << $0.offset) != 0 }.map(\.element)
      let state = FirstPageState(steps: Set(steps))
      #expect(state.rows.map(\.step) == steps)
      #expect(phases(state).allSatisfy { $0 == .offered })
      #expect(!state.isFinished)
    }
  }

  @Test func dataFoundLateComesOnTopAndOnlyOnce() {
    var state = FirstPageState(steps: [.defaultBrowser, .extensions])
    #expect(send(.dataFound, to: &state))
    #expect(state.rows.map(\.step) == [.importData, .defaultBrowser, .extensions])
    #expect(!send(.dataFound, to: &state))
    #expect(state.rows.count == 3)
  }

  @Test func aPageWithoutRowsStaysAsItIs() {
    var state = FirstPageState(steps: [])
    #expect(!send(.dataFound, to: &state))
    #expect(state.rows.isEmpty)
  }

  @Test func aFinishedImportIsDoneAndStaysDone() {
    var state = FirstPageState(steps: [.importData, .extensions])
    #expect(send(.importFinished, to: &state))
    #expect(phases(state) == [.done, .offered])
    #expect(!send(.importFinished, to: &state))
    #expect(!send(.dataFound, to: &state))
    #expect(phases(state) == [.done, .offered])
  }

  @Test func thePromptWaitsAndTheRealSettingDecides() {
    for isDefault in [true, false] {
      var state = FirstPageState(steps: [.defaultBrowser])
      #expect(send(.promptOpened, to: &state))
      #expect(phases(state) == [.asking])
      #expect(!send(.promptOpened, to: &state), "one prompt at a time")
      #expect(send(.promptClosed(isDefault: isDefault), to: &state))
      #expect(phases(state) == [isDefault ? .done : .offered])
      #expect(!send(.promptClosed(isDefault: !isDefault), to: &state), "no prompt is open")
    }
  }

  /// Arkt becomes active when the prompt closes, before its answer is here.
  @Test func aCheckWhileThePromptIsOpenEndsTheWaitOnlyWithAYes() {
    var state = FirstPageState(steps: [.defaultBrowser])
    state.send(.promptOpened)
    #expect(!send(.defaultChecked(isDefault: false), to: &state))
    #expect(phases(state) == [.asking])
    #expect(send(.defaultChecked(isDefault: true), to: &state))
    #expect(phases(state) == [.done])
  }

  @Test func theDefaultBrowserRowFollowsTheSettingBothWays() {
    var state = FirstPageState(steps: [.defaultBrowser])
    #expect(send(.defaultChecked(isDefault: true), to: &state))
    #expect(state.isFinished)
    #expect(send(.defaultChecked(isDefault: false), to: &state))
    #expect(phases(state) == [.offered])
    #expect(!state.isFinished)
  }

  @Test func eventsWithoutTheirRowDoNothing() {
    var state = FirstPageState(steps: [.extensions])
    for event in [FirstPageState.Event.importFinished, .promptOpened, .promptClosed(isDefault: true),
                  .defaultChecked(isDefault: true)] {
      #expect(!send(event, to: &state))
    }
    #expect(phases(state) == [.offered])
  }

  @Test func finishedMeansEveryRow() {
    var state = FirstPageState(steps: [.importData, .defaultBrowser])
    state.send(.importFinished)
    #expect(!state.isFinished)
    state.send(.defaultChecked(isDefault: true))
    #expect(state.isFinished)
    #expect(!FirstPageState(steps: []).isFinished)
  }
}
