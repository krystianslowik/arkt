import EngineAPI

extension SignInPrompt {
  /// The engine only found out later what is saved; who asks, and for what, is the same.
  func differsOnlyInWhatIsSaved(from old: SignInPrompt) -> Bool {
    var old = old
    (old.userName, old.hasSavedPassword) = (userName, hasSavedPassword)
    return old == self
  }
}

/// What stands in the fields of a sign-in sheet (#122, design/page-prompts). The password lives here only while the
/// sheet is up: `clearPassword()` drops it when the sheet closes or moves to another window, and printing the form
/// shows neither field.
struct SignInForm: Equatable, PrivatelyDescribed {
  /// Stands for the saved password, whatever its length. The password itself stays in the engine, so there is nothing
  /// to reveal.
  static let savedDots = String(repeating: "\u{2022}", count: 12)

  private(set) var userName: String
  private(set) var password: SignInCredentials.Password

  init(_ prompt: SignInPrompt) {
    userName = prompt.userName
    password = prompt.hasSavedPassword ? .saved : .typed("")
  }

  /// The saved password stands in the field: the first key replaces all of it.
  var showsSavedPassword: Bool { password == .saved }

  /// The saved password belongs to its user name, so another name empties the field.
  mutating func setUserName(_ name: String) {
    guard name != userName else { return }
    userName = name
    if showsSavedPassword { clearPassword() }
  }

  mutating func setPassword(_ text: String) { password = .typed(text) }

  mutating func clearPassword() { password = .typed("") }

  var answer: PagePromptAnswer { .signIn(SignInCredentials(userName: userName, password: password)) }

  var safeDescription: String { "sign-in form" }
}
