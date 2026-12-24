import AppKit
import Testing
@testable import ShellUI

/// Cmd-Q asks only while "Warn before quitting" is on, and does not quit until the injected reply (#487, BH-177).
@MainActor
struct QuitWarningGateTests {
  @Test func warningOffProceedsWithoutAsking() {
    let gate = QuitWarningGate()
    #expect(gate.begin(warns: false) == .proceed)
    #expect(!gate.isAsking)
    #expect(gate.reply(confirmed: true) == .wait, "a reply with no ask does not quit")
    #expect(!gate.isAsking)
  }

  @Test func warningOnAsksAndDoesNotProceedUntilConfirmed() {
    let gate = QuitWarningGate()
    #expect(gate.begin(warns: true) == .ask(.quit))
    #expect(gate.isAsking)
    #expect(gate.begin(warns: true) == .wait, "a second quit waits on the same ask")
    #expect(gate.isAsking)

    #expect(gate.reply(confirmed: false) == .stop)
    #expect(!gate.isAsking)
    #expect(gate.begin(warns: true) == .ask(.quit), "declining leaves the next quit asking again")

    #expect(gate.reply(confirmed: true) == .proceed)
    #expect(!gate.isAsking)
    #expect(gate.begin(warns: false) == .proceed)
  }

  // MARK: - The Engine build's Quit item (#560)

  /// Records what `requestQuit` did: the asks it showed (each with its reply handler) and the terminate calls.
  private final class QuitProbe {
    var replies: [@MainActor (Bool) -> Void] = []
    var questions: [QuitWarningGate.Question] = []
    var saves: [@MainActor (Bool) -> Void] = []
    var terminated = 0
  }

  private func request(_ gate: QuitWarningGate, warns: Bool, hasUnsaved: Bool = false, _ probe: QuitProbe) {
    gate.requestQuit(warns: warns, hasUnsaved: hasUnsaved, save: { probe.saves.append($0) }, ask: { question, reply in
      probe.questions.append(question)
      probe.replies.append(reply)
    }, terminate: { probe.terminated += 1 })
  }

  @Test func requestWithTheWarningOffTerminatesAtOnceWithoutAsking() {
    let gate = QuitWarningGate(), probe = QuitProbe()
    request(gate, warns: false, probe)
    #expect(probe.terminated == 1, "inside the same call, as the Quit item did before")
    #expect(probe.replies.isEmpty)
  }

  @Test func requestWithTheWarningOnAsksOnceAndCancelKeepsTheAppRunning() throws {
    let gate = QuitWarningGate(), probe = QuitProbe()
    request(gate, warns: true, probe)
    request(gate, warns: true, probe)
    #expect(probe.replies.count == 1, "a second Cmd-Q while the ask is up shows no second ask")
    #expect(probe.terminated == 0)

    let cancel = try #require(probe.replies.first)
    cancel(false)
    #expect(probe.terminated == 0, "Cancel does not terminate")
    #expect(!gate.isAsking)

    request(gate, warns: true, probe)
    #expect(probe.replies.count == 2, "the next Cmd-Q asks again")
    probe.replies[1](true)
    #expect(probe.terminated == 1, "Quit terminates once")
    probe.replies[1](true)
    #expect(probe.terminated == 1, "a repeated answer does not terminate again")
  }

  // MARK: - Changes that cannot be saved (#1069)

  @Test(arguments: [false, true]) func unsavedChangesThatSaveNowAskNothingNew(warns: Bool) {
    let gate = QuitWarningGate(), probe = QuitProbe()
    request(gate, warns: warns, hasUnsaved: true, probe)
    #expect(probe.saves.count == 1)
    #expect(probe.terminated == 0, "the save comes first")
    probe.saves[0](false)
    #expect(probe.questions == (warns ? [.quit] : []))
    #expect(probe.terminated == (warns ? 0 : 1))
  }

  /// One question, whether or not "Warn before quitting" is on; Cancel keeps the app running, and the next quit saves
  /// and asks again. Quit Anyway always quits.
  @Test(arguments: [false, true]) func changesThatCannotBeSavedAskOnceAndNeverTrap(warns: Bool) {
    let gate = QuitWarningGate(), probe = QuitProbe()
    request(gate, warns: warns, hasUnsaved: true, probe)
    request(gate, warns: warns, hasUnsaved: true, probe)
    #expect(probe.saves.count == 1, "a second Cmd-Q during the save waits")
    probe.saves[0](true)
    request(gate, warns: warns, hasUnsaved: true, probe)
    #expect(probe.questions == [.unsavedChanges])
    probe.replies[0](false)
    #expect(probe.terminated == 0)

    request(gate, warns: warns, hasUnsaved: true, probe)
    #expect(probe.saves.count == 2)
    probe.saves[1](true)
    #expect(probe.questions == [.unsavedChanges, .unsavedChanges])
    probe.replies[1](true)
    #expect(probe.terminated == 1)
  }

  /// A logout that starts during the save quits without a question; the next quit asks again.
  @Test(arguments: [false, true]) func aLogoutDuringTheSaveSkipsTheQuestion(warns: Bool) {
    let center = NotificationCenter()
    let gate = QuitWarningGate(powerOff: center)
    #expect(gate.begin(warns: warns, hasUnsaved: true) == .save)
    center.post(name: NSWorkspace.willPowerOffNotification, object: nil)
    #expect(gate.saved(isUnsaved: true, warns: warns) == .proceed)
    #expect(!gate.isAsking)

    #expect(gate.begin(warns: warns, hasUnsaved: true) == .save)
    #expect(gate.saved(isUnsaved: true, warns: warns) == .ask(.unsavedChanges))
    center.post(name: NSWorkspace.willPowerOffNotification, object: nil)
    #expect(gate.show(.unsavedChanges), "a question about to open does not open")
  }

  @Test func theUnsavedQuestionReadsAsDecidedAndReturnCancels() {
    let content = QuitWarningGate.Question.unsavedChanges.content
    #expect(content.title == "Your latest changes aren't saved. Quit anyway?")
    #expect(content.primaryTitle == "Quit Anyway")
    #expect(content.defaultButton == .cancel)
    #expect(content.escapeAnswersCancel)
  }

  /// macOS gives its quit event a reason at logout, restart and shutdown; the Dock's has none.
  @Test func aLogoutIsToldApartFromTheUsersQuit() {
    func event(_ id: Int) -> NSAppleEventDescriptor {
      NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(id),
                             targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
                             transactionID: AETransactionID(kAnyTransactionID))
    }
    let quit = event(Int(kAEQuitApplication))
    #expect(!SystemQuit.isSystemQuit(nil), "Cmd-Q")
    #expect(!SystemQuit.isSystemQuit(quit), "the Dock")
    let reason = NSAppleEventDescriptor(enumCode: OSType(kAEReallyLogOut))
    quit.setAttribute(reason, forKeyword: AEKeyword(kAEQuitReason))
    #expect(SystemQuit.isSystemQuit(quit))
    let other = event(Int(kAEOpenApplication))
    other.setAttribute(reason, forKeyword: AEKeyword(kAEQuitReason))
    #expect(!SystemQuit.isSystemQuit(other))
  }
}
