import AppKit
import Testing
@testable import ShellUI

/// A quit asks one question at most, the first of unsaved changes, downloads and "Warn before quitting" that applies,
/// and does not quit until the injected reply (#487, #1069, #928).
@MainActor
struct QuitWarningGateTests {
  @Test func warningOffProceedsWithoutAsking() {
    let gate = QuitWarningGate()
    #expect(gate.begin(.init(warns: false)) == .proceed)
    #expect(!gate.isAsking)
    #expect(gate.reply(confirmed: true) == .wait, "a reply with no ask does not quit")
    #expect(!gate.isAsking)
  }

  @Test func warningOnAsksAndDoesNotProceedUntilConfirmed() {
    let gate = QuitWarningGate()
    #expect(gate.begin(.init(warns: true)) == .ask(.quit(windowIsOpen: true)))
    #expect(gate.isAsking)
    #expect(gate.begin(.init(warns: true)) == .wait, "a second quit waits on the same ask")
    #expect(gate.isAsking)

    #expect(gate.reply(confirmed: false) == .stop)
    #expect(!gate.isAsking)
    #expect(gate.begin(.init(warns: true)) == .ask(.quit(windowIsOpen: true)),
            "declining leaves the next quit asking again")

    #expect(gate.reply(confirmed: true) == .proceed)
    #expect(!gate.isAsking)
    #expect(gate.begin(.init(warns: false)) == .proceed)
  }

  // MARK: - The Engine build's Quit item (#560)

  /// Records what `requestQuit` did: the asks it showed (each with its reply handler) and the terminate calls.
  private final class QuitProbe {
    var replies: [@MainActor (Bool) -> Void] = []
    var questions: [QuitWarningGate.Question] = []
    var saves: [@MainActor (Bool) -> Void] = []
    var terminated = 0
    var reasons: [QuitReason] = []
  }

  private func request(_ gate: QuitWarningGate, warns: Bool, hasUnsaved: Bool = false, downloads: Int = 0,
                       _ probe: QuitProbe) {
    let facts = QuitWarningGate.Facts(warns: warns, hasUnsaved: hasUnsaved, downloads: { downloads })
    gate.requestQuit(facts, save: { probe.saves.append($0) }, ask: { question, reply in
      probe.questions.append(question)
      probe.replies.append(reply)
    }, terminate: {
      probe.terminated += 1
      probe.reasons.append($0)
    })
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
    #expect(probe.questions == (warns ? [.quit(windowIsOpen: true)] : []))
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
    #expect(probe.questions == [.unsavedChanges(downloads: 0)])
    probe.replies[0](false)
    #expect(probe.terminated == 0)

    request(gate, warns: warns, hasUnsaved: true, probe)
    #expect(probe.saves.count == 2)
    probe.saves[1](true)
    #expect(probe.questions == [.unsavedChanges(downloads: 0), .unsavedChanges(downloads: 0)])
    probe.replies[1](true)
    #expect(probe.terminated == 1)
  }

  /// A logout that starts during the save quits without a question; the next quit asks again.
  @Test(arguments: [false, true]) func aLogoutDuringTheSaveSkipsTheQuestion(warns: Bool) {
    let center = NotificationCenter()
    let gate = QuitWarningGate(powerOff: center)
    #expect(gate.begin(.init(warns: warns, hasUnsaved: true)) == .save)
    center.post(name: NSWorkspace.willPowerOffNotification, object: nil)
    #expect(gate.saved(isUnsaved: true, .init(warns: warns)) == .proceed)
    #expect(!gate.isAsking)

    #expect(gate.begin(.init(warns: warns, hasUnsaved: true)) == .save)
    #expect(gate.saved(isUnsaved: true, .init(warns: warns)) == .ask(.unsavedChanges(downloads: 0)))
  }

  /// #975: a logout that answers for the user says so, and the next quit is the user's again.
  @Test(arguments: [false, true]) func aLogoutWhileDecidingQuitsForTheSystem(duringTheSave: Bool) {
    let center = NotificationCenter()
    let gate = QuitWarningGate(powerOff: center), probe = QuitProbe()
    request(gate, warns: true, hasUnsaved: duringTheSave, probe)
    center.post(name: NSWorkspace.willPowerOffNotification, object: nil)
    if duringTheSave { probe.saves[0](false) } else { probe.replies[0](true) }
    #expect(probe.reasons == [.system])

    request(gate, warns: false, probe)
    request(gate, warns: true, probe)
    probe.replies.last?(true)
    #expect(probe.reasons == [.system, .user, .user])
  }

  // MARK: - One question (#928)

  @Test func theFirstQuestionThatAppliesIsTheOnlyOne() {
    func asked(warns: Bool, isUnsaved: Bool, downloads: Int) -> [QuitWarningGate.Question] {
      let gate = QuitWarningGate(), probe = QuitProbe()
      request(gate, warns: warns, hasUnsaved: isUnsaved, downloads: downloads, probe)
      probe.saves.first?(true)
      probe.replies.first?(true)
      #expect(probe.terminated == 1)
      return probe.questions
    }
    for warns in [false, true] {
      #expect(asked(warns: warns, isUnsaved: true, downloads: 3) == [.unsavedChanges(downloads: 3)])
      #expect(asked(warns: warns, isUnsaved: false, downloads: 3) == [.downloads(3)])
    }
    #expect(asked(warns: true, isUnsaved: false, downloads: 0) == [.quit(windowIsOpen: true)])
    #expect(asked(warns: false, isUnsaved: false, downloads: 0) == [])
  }

  @Test func cancelKeepsTheDownloadsAndTheNextQuitAsksAgain() {
    let gate = QuitWarningGate(), probe = QuitProbe()
    request(gate, warns: false, downloads: 1, probe)
    #expect(probe.terminated == 0)
    probe.replies[0](false)
    #expect(probe.terminated == 0 && !gate.isAsking)
    request(gate, warns: false, downloads: 1, probe)
    #expect(probe.questions == [.downloads(1), .downloads(1)])
  }

  /// The number is that of the moment the question is due: after the save, not when the quit was asked for.
  @Test func downloadsAreCountedOnceAfterTheSave() {
    let gate = QuitWarningGate()
    var count = 2, reads = 0
    let facts = QuitWarningGate.Facts(hasUnsaved: true, downloads: {
      reads += 1
      return count
    })
    #expect(gate.begin(facts) == .save)
    #expect(reads == 0)
    count = 5
    #expect(gate.saved(isUnsaved: false, facts) == .ask(.downloads(5)))
    #expect(gate.begin(facts) == .wait)
    #expect(reads == 1)
  }

  @Test func withNoWindowOpenTheWarningSaysNothingOfOne() {
    let gate = QuitWarningGate()
    let question = QuitWarningGate.Question.quit(windowIsOpen: false)
    #expect(gate.begin(.init(warns: true, windowIsOpen: { false })) == .ask(question))
    #expect(question.content.title == "Quit Arkt?" && question.content.paragraphs.isEmpty)
    #expect(QuitWarningGate.Question.quit(windowIsOpen: true).content.paragraphs == [.init("A window is still open.")])
  }

  @Test func theSystemsQuitIsNeverAskedAbout() {
    let gate = QuitWarningGate(), restart = Restart()
    restart.isOpen = true
    gate.restart = restart
    #expect(gate.begin(.init(warns: true, hasUnsaved: true, isSystem: true, downloads: { 3 })) == .proceed)
    #expect(!gate.isAsking && !restart.isOpen, "the restart question goes too")
  }

  // MARK: The restart question is the same one

  private final class Restart: RestartQuestion {
    var isOpen = false
    private(set) var forwarded = 0
    func bringForward(forQuit: Bool) -> Bool {
      if isOpen, forQuit { forwarded += 1 }
      return isOpen
    }
    func withdraw() { isOpen = false }
  }

  @Test func aQuitWhileTheRestartQuestionIsOpenShowsThatOne() {
    let gate = QuitWarningGate(), probe = QuitProbe(), restart = Restart()
    restart.isOpen = true
    gate.restart = restart
    request(gate, warns: true, hasUnsaved: true, downloads: 3, probe)
    #expect(restart.forwarded == 1 && restart.isOpen)
    #expect(probe.questions.isEmpty && probe.saves.isEmpty && probe.terminated == 0 && !gate.isAsking)
    restart.isOpen = false
    request(gate, warns: true, probe)
    #expect(probe.questions == [.quit(windowIsOpen: true)])
  }

  @Test func theQuitAfterAConfirmedRestartAsksNothingAndTheNextOneAsks() {
    let gate = QuitWarningGate(), probe = QuitProbe()
    gate.quitToRestart({ _, done in
      request(gate, warns: true, hasUnsaved: true, downloads: 3, probe)
      done(.terminated)
    }, takeBack: {}, done: { _ in })
    #expect(probe.questions.isEmpty && probe.saves.isEmpty && probe.terminated == 1)
    request(gate, warns: false, downloads: 3, probe)
    #expect(probe.questions == [.downloads(3)])
  }

  /// The quit was given up behind a panel: what Restart prepared goes, and the updater hears that it is off.
  @Test func aRestartWhoseQuitIsDroppedTakesBackWhatWasPrepared() {
    let gate = QuitWarningGate()
    let runner = QuitRunner(quit: { .begun }, terminate: {},
                            modal: .init(isUp: { true }, end: {}, closeMenu: {}), now: { .now }, later: { _ in })
    var log: [String] = []
    gate.quitToRestart(runner.run, takeBack: { log.append("back") }, done: { log.append("\($0)") })
    #expect(log == ["back", "dropped"])
  }

  /// The quit event of a logout can come before `willPowerOffNotification` (#975).
  @Test(arguments: [false, true]) func theSystemsQuitAnswersAnOpenQuestion(duringTheSave: Bool) {
    let gate = QuitWarningGate(powerOff: NotificationCenter()), probe = QuitProbe()
    request(gate, warns: true, hasUnsaved: duringTheSave, probe)
    #expect(gate.begin(.init(warns: true, isSystem: true)) == .wait)
    if duringTheSave {
      probe.saves[0](true)
      #expect(probe.questions.isEmpty)
    } else {
      probe.replies[0](true)
    }
    #expect(probe.reasons == [.system])
  }

  /// #557: never two questions, and a logout is not held up.
  @Test(arguments: [false, true]) func everyQuitTakesTheIncognitoQuestionAway(isSystem: Bool) {
    let gate = QuitWarningGate()
    var withdrawn = 0
    gate.withdrawCloseQuestion = { withdrawn += 1 }
    #expect(gate.begin(.init(isSystem: isSystem, downloads: { 2 })) == (isSystem ? .proceed : .ask(.downloads(2))))
    #expect(withdrawn == 1)
  }

  @Test func aQuitThatWaitsForAMenuIsNotAskedAboutAgain() {
    let gate = QuitWarningGate(), restart = Restart()
    gate.isQuitWaiting = { true }
    gate.restart = restart
    #expect(gate.begin(.init(warns: true, hasUnsaved: true)) == .wait)
    #expect(!gate.isAsking && restart.forwarded == 0)
    #expect(gate.begin(.init(isSystem: true)) == .proceed)
  }

  @Test func theUnsavedQuestionReadsAsDecidedAndReturnCancels() {
    let content = QuitWarningGate.Question.unsavedChanges(downloads: 0).content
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
