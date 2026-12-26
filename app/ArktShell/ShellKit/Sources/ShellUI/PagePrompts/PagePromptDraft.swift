import EngineAPI

/// What the user filled in and chose while a page prompt is up, and the answer it makes. The views show it and tell it
/// what changed; nothing is ever read back from a field.
struct PagePromptDraft: Equatable, PrivatelyDescribed {
  private(set) var prompt: PagePrompt
  /// The fields of a sign-in; nil for anything else.
  private(set) var signIn: SignInForm?
  /// The chosen row. Nothing is chosen at first.
  private(set) var chosen: String?
  var remembers = false
  /// The name a password is saved under.
  var savedUserName = ""

  /// `typedName`: what stood in the user name when its sheet or card went away without an answer.
  init(_ prompt: PagePrompt, typedName: String? = nil) {
    self.prompt = prompt
    start()
    if let typedName { setUserName(typedName) }
  }

  /// `old`: what the user did before the prompt's card or sheet went away without an answer. A password is never in it,
  /// and a checkbox starts off again.
  init(_ prompt: PagePrompt, after old: PagePromptDraft?) {
    self.init(prompt, typedName: old?.typedName)
    if let chosen = old?.chosen { choose(chosen) }
  }

  private mutating func start() {
    signIn = if case .signIn(let request) = prompt.request { SignInForm(request) } else { nil }
    savedUserName = if case .savePassword(let request) = prompt.request { request.userName } else { "" }
  }

  /// The prompt's values changed. What the user did stays where it still fits: a chosen row that is gone is not chosen
  /// any more. A saved user name can arrive after a sign-in sheet is up; it fills only fields nobody typed in.
  mutating func update(_ new: PagePrompt) {
    let old = prompt
    prompt = new
    switch (old.request, new.request) {
    case (.signIn(let before), .signIn(let now)) where before != now:
      if signIn == SignInForm(before) || !now.differsOnlyInWhatIsSaved(from: before) { start() }
    case (.savePassword(let before), .savePassword(let now)) where before.userName != now.userName: start()
    default: break
    }
    if let chosen, !rowIDs.contains(chosen) { self.chosen = nil }
    if !mayRemember { remembers = false }
  }

  private var rowIDs: [String] {
    switch prompt.request {
    case .certificate(let list): list.map(\.id)
    case .account(let account): account.accounts.map(\.id)
    case .device(let device): device.state.canConnect ? device.devices.map(\.id) : []
    case .signIn, .openApp, .unresponsive, .savePassword, .lowDisk: []
    }
  }

  private var mayRemember: Bool { if case .openApp(let link) = prompt.request { link.mayRemember } else { false } }

  mutating func choose(_ row: String) {
    if rowIDs.contains(row) { chosen = row }
  }

  mutating func setUserName(_ name: String) {
    if signIn == nil { savedUserName = name } else { signIn?.setUserName(name) }
  }

  /// The user name if it is the user's; nil while it is the engine's, which may still find another.
  var typedName: String? {
    let (name, engines): (String?, String?) = switch prompt.request {
    case .signIn(let request): (signIn?.userName, request.userName)
    case .savePassword(let request): (savedUserName, request.userName)
    default: (nil, nil)
    }
    return name == engines ? nil : name
  }

  mutating func setPassword(_ text: String) { signIn?.setPassword(text) }

  mutating func clearPassword() { signIn?.clearPassword() }

  /// What the confirming button answers now; nil while it is off, and for a prompt that has none.
  var confirmation: PagePromptAnswer? {
    switch prompt.request {
    case .signIn: signIn?.answer
    case .openApp: .openApp(remember: remembers)
    case .certificate: chosen.map(PagePromptAnswer.certificate)
    case .unresponsive: .reload
    case .account: chosen.map(PagePromptAnswer.account)
    case .savePassword: .savePassword(userName: savedUserName)
    case .device: chosen.map(PagePromptAnswer.device)
    case .lowDisk: nil
    }
  }

  var safeDescription: String { "draft of \(prompt)" }
}
