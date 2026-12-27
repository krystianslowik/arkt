import EngineAPI
import Foundation
import Testing
@testable import EngineAPITestSupport

/// Page prompts (#122): which answer belongs to which prompt, what the in-memory engine does with them, and that
/// nothing typed or secret is printed.
@MainActor
struct PagePromptTests {
  private func make() -> (InMemoryEngine, TabID, EventRecorder) {
    let engine = InMemoryEngine()
    let tab = engine.createTab(url: URL(string: "https://fieldguide.example/a?b=c")!)
    return (engine, tab, EventRecorder(engine))
  }

  @Test func theAskerIsThePagesOriginOnly() throws {
    let (engine, tab, _) = make()
    engine.raisePagePrompt(in: tab, .lowDisk(bytes: 1))
    #expect(engine.promptState.open.first?.site == .origin(URL(string: "https://fieldguide.example")!))
  }

  /// The shell has let go of the prompt by then, so one that stayed open would hang its page.
  @Test func anAnswerThatDoesNotFitDismisses() throws {
    let (engine, tab, _) = make()
    let update = PagePrompt.Request.savePassword(SavePasswordPrompt(isUpdate: true, userName: "r"))
    let id = try #require(engine.raisePagePrompt(in: tab, update))
    engine.respond(toPagePrompt: id, .neverSavePassword)
    engine.respond(toPagePrompt: id, .savePassword(userName: "robin"))
    #expect(engine.promptState.open.isEmpty)
    #expect(engine.promptState.answers.map(\.answer) == [.dismiss])
  }

  @Test func theSavedPasswordGoesOnlyWithItsUserName() {
    let saved = PagePrompt.Request.signIn(SignInPrompt(isSecure: true, userName: "robin", hasSavedPassword: true))
    let none = PagePrompt.Request.signIn(SignInPrompt(isSecure: true, userName: "robin"))
    func answer(_ name: String, _ password: SignInCredentials.Password) -> PagePromptAnswer {
      .signIn(SignInCredentials(userName: name, password: password))
    }
    #expect(answer("robin", .saved).fits(saved))
    #expect(!answer("moss", .saved).fits(saved) && !answer("robin", .saved).fits(none))
    #expect(answer("moss", .typed("x")).fits(none))
  }

  @Test func onlyAListedChoiceFits() {
    let device = PagePrompt.Request.device(
      DevicePrompt(kind: .usb, devices: [PromptDevice(id: "1", name: "Printer")], state: .finished))
    #expect(PagePromptAnswer.device("1").fits(device) && !PagePromptAnswer.device("2").fits(device))
    #expect(!PagePromptAnswer.certificate("1").fits(device) && PagePromptAnswer.dismiss.fits(device))
  }

  @Test func searchingAgainChangesThePrompt() throws {
    let (engine, tab, recorder) = make()
    let finished = PagePrompt.Request.device(DevicePrompt(kind: .hid, devices: [], state: .finished))
    let id = try #require(engine.raisePagePrompt(in: tab, finished))
    engine.searchDevicesAgain(id)
    let prompt = try #require(engine.promptState.open.first)
    #expect(prompt.request == .device(DevicePrompt(kind: .hid, devices: [], state: .searching)))
    #expect(recorder.events(for: tab).last == .pagePromptChanged(prompt))
  }

  @Test func anEngineWithoutPromptsRaisesNone() {
    let (engine, tab, recorder) = make()
    engine.promptState.isOffered = false
    #expect(engine.pagePrompts == nil && engine.raisePagePrompt(in: tab, .lowDisk(bytes: 1)) == nil)
    #expect(recorder.events(for: tab).isEmpty)
  }

  @Test func nothingTypedIsPrinted() {
    let answer = PagePromptAnswer.signIn(SignInCredentials(userName: "robin-name", password: .typed("moss-secret")))
    let prompt = PagePrompt(tab: TabID(), site: .unnamed,
                            request: .savePassword(SavePasswordPrompt(isUpdate: false, userName: "robin-name")))
    let credentials = SignInCredentials(userName: "robin-name", password: .typed("moss-secret"))
    let account = SignInAccount(id: "1", name: "robin-name", email: "robin-name@mail.example")
    let device = PromptDevice(id: "robin-name-1", name: "robin-name's phone")
    let alone: [Any] = [
      SignInPrompt(isSecure: true, userName: "robin-name"), account,
      SavePasswordPrompt(isUpdate: true, userName: "robin-name", userNames: ["robin-name"]),
      AccountPrompt(service: nil, accounts: [account], disclosure: "robin-name", startedByUser: true),
      ClientCertificate(id: "1", name: "robin-name", issuer: "CA", expires: nil),
      device, DevicePrompt(kind: .bluetooth, devices: [device], state: .finished),
    ]
    let values: [Any] = alone + [answer, prompt, prompt.request, credentials, credentials.password,
                         EngineEvent.pagePromptRequested(prompt), PagePromptAnswer.savePassword(userName: "robin-name")]
    for value in values {
      var dumped = ""
      dump(value, to: &dumped)
      for text in ["\(value)", String(reflecting: value), dumped] {
        #expect(!text.contains("robin-name") && !text.contains("moss-secret"), "\(text)")
      }
    }
  }
}
