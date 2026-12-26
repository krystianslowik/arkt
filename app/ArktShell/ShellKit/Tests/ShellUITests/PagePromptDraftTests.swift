import EngineAPI
import Foundation
import Testing
@testable import ShellUI

/// What the user filled in and chose in a page prompt, and the answer it makes (#122).
struct PagePromptDraftTests {
  private let site = PromptSite.origin(URL(string: "https://mail.example")!)

  private func prompt(_ request: PagePrompt.Request, id: PagePromptID = PagePromptID()) -> PagePrompt {
    PagePrompt(id: id, tab: TabID(), site: site, request: request)
  }

  private func certificates(_ ids: String...) -> PagePrompt.Request {
    .certificate(ids.map { ClientCertificate(id: $0, name: $0, issuer: "", expires: nil) })
  }

  @Test func nothingIsChosenAtFirstAndNothingCanBeConfirmed() {
    let account = AccountPrompt(service: nil, accounts: [SignInAccount(id: "a", name: "A", email: "")],
                                disclosure: nil, startedByUser: true)
    let device = DevicePrompt(kind: .usb, devices: [PromptDevice(id: "d", name: "D")], state: .finished)
    for request in [certificates("c"), .account(account), .device(device), .lowDisk(bytes: 1)] {
      #expect(PagePromptDraft(prompt(request)).confirmation == nil, "\(request)")
    }
  }

  @Test func everyConfirmationFitsItsPrompt() {
    let account = AccountPrompt(service: nil, accounts: [SignInAccount(id: "row", name: "A", email: "")],
                                disclosure: nil, startedByUser: true)
    let requests: [PagePrompt.Request] = [
      .signIn(SignInPrompt(isSecure: true, userName: "robin", hasSavedPassword: true)), certificates("row"),
      .openApp(OpenAppPrompt(appName: "Notes", scheme: "notes", mayRemember: false)),
      .unresponsive(UnresponsivePrompt()), .account(account),
      .savePassword(SavePasswordPrompt(isUpdate: true, userName: "robin")),
      .device(DevicePrompt(kind: .hid, devices: [PromptDevice(id: "row", name: "D")], state: .searching)),
    ]
    for request in requests {
      var draft = PagePromptDraft(prompt(request))
      draft.choose("row")
      #expect(draft.confirmation?.fits(request) == true, "\(request)")
    }
  }

  @Test func onlyARowOfTheListCanBeChosen() {
    var draft = PagePromptDraft(prompt(certificates("a", "b")))
    draft.choose("c")
    #expect(draft.chosen == nil)
    draft.choose("b")
    #expect(draft.confirmation == .certificate("b"))
  }

  @Test func aChosenRowStaysWhileItIsThere() {
    let id = PagePromptID()
    var draft = PagePromptDraft(prompt(certificates("a", "b"), id: id))
    draft.choose("b")
    draft.update(prompt(certificates("c", "b"), id: id))
    #expect(draft.chosen == "b")
    draft.update(prompt(certificates("c"), id: id))
    #expect(draft.chosen == nil && draft.confirmation == nil)
  }

  @Test func theChoiceComesBackWithTheCardWhileItIsThere() {
    let id = PagePromptID()
    var old = PagePromptDraft(prompt(certificates("a", "b"), id: id))
    old.choose("b")
    #expect(PagePromptDraft(prompt(certificates("a", "b"), id: id), after: old).chosen == "b")
    #expect(PagePromptDraft(prompt(certificates("a"), id: id), after: old).chosen == nil)
  }

  @Test func aNameToSaveComesBackOnlyWhenTheUserChangedItAndTheCheckboxStartsOff() {
    let id = PagePromptID()
    func save(_ name: String) -> PagePrompt {
      prompt(.savePassword(SavePasswordPrompt(isUpdate: false, userName: name)), id: id)
    }
    var old = PagePromptDraft(save("robin"))
    #expect(PagePromptDraft(save("moss"), after: old).savedUserName == "moss", "the engine's newer name")
    old.setUserName("wren")
    #expect(PagePromptDraft(save("robin"), after: old).confirmation == .savePassword(userName: "wren"))
    let link = prompt(.openApp(OpenAppPrompt(appName: "Notes", scheme: "notes", mayRemember: true)), id: id)
    var app = PagePromptDraft(link)
    app.remembers = true
    #expect(PagePromptDraft(link, after: app).confirmation == .openApp(remember: false))
  }

  @Test func withoutBluetoothNoDeviceCanBeConfirmed() {
    let id = PagePromptID()
    var device = DevicePrompt(kind: .bluetooth, devices: [PromptDevice(id: "d", name: "D")], state: .finished)
    var draft = PagePromptDraft(prompt(.device(device), id: id))
    draft.choose("d")
    device.state = .bluetoothOff
    draft.update(prompt(.device(device), id: id))
    #expect(draft.confirmation == nil)
  }

  @Test func theAnswerIsRememberedOnlyWhereTheEngineAllowsIt() {
    let id = PagePromptID()
    var link = OpenAppPrompt(appName: "Notes", scheme: "notes", mayRemember: true)
    var draft = PagePromptDraft(prompt(.openApp(link), id: id))
    #expect(draft.confirmation == .openApp(remember: false))
    draft.remembers = true
    #expect(draft.confirmation == .openApp(remember: true))
    link.mayRemember = false
    draft.update(prompt(.openApp(link), id: id))
    #expect(draft.confirmation == .openApp(remember: false))
  }

  @Test func aTypedNameComesBackWithTheSavedPasswordOnlyWhenItIsItsOwn() {
    let request = PagePrompt.Request.signIn(SignInPrompt(isSecure: true, userName: "robin", hasSavedPassword: true))
    #expect(PagePromptDraft(prompt(request), typedName: "robin").signIn?.showsSavedPassword == true)
    let other = PagePromptDraft(prompt(request), typedName: "moss")
    #expect(other.signIn?.userName == "moss" && other.signIn?.showsSavedPassword == false)
  }

  @Test func typedFieldsStayWhileTheSignInIsTheSameAndGoWhenItChanges() {
    let id = PagePromptID()
    var signIn = SignInPrompt(isSecure: true, userName: "robin")
    var draft = PagePromptDraft(prompt(.signIn(signIn), id: id))
    draft.setPassword("moss-secret")
    draft.update(prompt(.signIn(signIn), id: id))
    #expect(draft.signIn?.password == .typed("moss-secret"))
    signIn.failedBefore = true
    draft.update(prompt(.signIn(signIn), id: id))
    #expect(draft.signIn?.password == .typed(""))
  }

  @Test func aSavedNameThatArrivesLaterFillsOnlyWhatNobodyTypedIn() {
    let id = PagePromptID()
    let empty = SignInPrompt(isSecure: true)
    let found = SignInPrompt(isSecure: true, userName: "robin", hasSavedPassword: true)
    var untouched = PagePromptDraft(prompt(.signIn(empty), id: id))
    untouched.update(prompt(.signIn(found), id: id))
    #expect(untouched.signIn?.userName == "robin" && untouched.signIn?.showsSavedPassword == true)
    var typed = PagePromptDraft(prompt(.signIn(empty), id: id))
    typed.setUserName("moss")
    typed.setPassword("moss-secret")
    typed.update(prompt(.signIn(found), id: id))
    #expect(typed.signIn?.userName == "moss" && typed.signIn?.password == .typed("moss-secret"))
  }

  @Test func onlyANameTheUserChangedIsKeptForASheetThatComesBack() {
    let named = prompt(.signIn(SignInPrompt(isSecure: true, userName: "robin", hasSavedPassword: true)))
    var draft = PagePromptDraft(named)
    #expect(draft.typedName == nil && PagePromptDraft(prompt(.signIn(SignInPrompt(isSecure: true)))).typedName == nil)
    draft.setUserName("")
    #expect(draft.typedName == "", "deleted on purpose")
    #expect(PagePromptDraft(named, typedName: draft.typedName).signIn?.showsSavedPassword == false)
  }

  @Test func theDraftPrintsNothingTyped() {
    var draft = PagePromptDraft(prompt(.signIn(SignInPrompt(isSecure: true))))
    draft.setUserName("robin-name")
    draft.setPassword("moss-secret")
    var dumped = ""
    dump(draft, to: &dumped)
    for text in ["\(draft)", String(reflecting: draft), dumped] {
      #expect(!text.contains("robin-name") && !text.contains("moss-secret"), "\(text)")
    }
  }

  @Test func onlyAPageThatItselfAsksToSignInIsEmptied() {
    #expect(prompt(.signIn(SignInPrompt(isForPage: true, isSecure: true))).hidesPage)
    #expect(!prompt(.signIn(SignInPrompt(isForPage: false, isSecure: true))).hidesPage)
    #expect(!prompt(certificates("a")).hidesPage && prompt(certificates("a")).dimsPage)
    #expect(!prompt(.unresponsive(UnresponsivePrompt())).dimsPage)
  }
}
