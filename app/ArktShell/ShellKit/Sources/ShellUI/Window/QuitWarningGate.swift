import AppKit

/// The one question before Arkt quits (#928, design/quitting): changes that cannot be saved (#1069), downloads that
/// would stop, or "Warn before quitting" (#487, BH-177); the first that applies, and only that one. The save and the
/// reply are injected: production saves and presents the alert, tests pass the answers in. No clock.
@MainActor
public final class QuitWarningGate {
  /// The numbers are those of the moment the question opened; its text does not follow the downloads.
  public enum Question: Equatable, Sendable {
    /// The latest changes could not be saved. `downloads` would stop too.
    case unsavedChanges(downloads: Int)
    case downloads(Int)
    /// "Warn before quitting" is on.
    case quit(windowIsOpen: Bool)
  }

  /// What a quit is decided by. The closures are read when a question is due, after the save.
  public struct Facts {
    public var warns: Bool
    /// A change is not on disk yet.
    public var hasUnsaved: Bool
    /// The Mac logs out, restarts or shuts down: nothing is asked.
    public var isSystem: Bool
    /// The downloads the quit would stop; 0 where the engine asks about them itself.
    public var downloads: @MainActor () -> Int
    public var windowIsOpen: @MainActor () -> Bool

    public init(warns: Bool = false, hasUnsaved: Bool = false, isSystem: Bool = false,
                downloads: @escaping @MainActor () -> Int = { 0 },
                windowIsOpen: @escaping @MainActor () -> Bool = { true }) {
      self.warns = warns
      self.hasUnsaved = hasUnsaved
      self.isSystem = isSystem
      self.downloads = downloads
      self.windowIsOpen = windowIsOpen
    }
  }

  public enum Decision: Equatable, Sendable {
    /// Quit the way the app does with nothing to ask.
    case proceed
    /// Try to save first, then pass the result to `saved(isUnsaved:_:)`.
    case save
    /// Show the question. Do not terminate, and do not prepare the session, until the reply.
    case ask(Question)
    /// A save or a question is already under way. Keep waiting.
    case wait
    /// The user declined, or the restart question is open. Do not terminate.
    case stop
  }

  /// The update banner's restart question: the same one question, although it is a sheet (`SidebarBannerCenter`).
  public weak var restart: (any RestartQuestion)?
  /// Takes away the question about the last Incognito window (#557): a quit asks its own, or nothing.
  public var withdrawCloseQuestion: @MainActor () -> Void = {}
  /// Arkt comes to the front before it asks, so a quit from the Dock never waits behind another app. Tests replace it.
  var activate: @MainActor () -> Void = { NSApp.activate() }
  /// A quit that was answered still waits for an open menu to close (`QuitRunner.isWaiting`): nothing is asked again.
  public var isQuitWaiting: @MainActor () -> Bool = { false }
  /// Whether every quit comes to this gate, also one from the Dock or the system (`AppDelegate`). Then AppKit lets
  /// them through while the alert is up, and `begin` brings it forward or answers it. Off in the Engine build: there
  /// such a quit goes to Chromium, which would quit over the open question.
  public var hearsEveryQuit = false
  /// The quit running now was answered already (`quitToRestart`).
  private var isAnswered = false

  /// A quit is being decided: the save runs or the question shows.
  public private(set) var isAsking = false {
    didSet { if isAsking != oldValue { watchPowerOff(isAsking) } }
  }
  /// A logout or shutdown started while this quit was being decided (#1069): it quits without a question.
  private var isPoweringOff = false
  private var alert: DialogAlert?
  private var powerOffObserver: (any NSObjectProtocol)?
  private let powerOffCenter: NotificationCenter

  public convenience init() { self.init(powerOff: NSWorkspace.shared.notificationCenter) }

  /// Tests pass their own center for `NSWorkspace.willPowerOffNotification`.
  init(powerOff center: NotificationCenter) { powerOffCenter = center }

  isolated deinit { watchPowerOff(false) }

  private func watchPowerOff(_ isOn: Bool) {
    if let powerOffObserver { powerOffCenter.removeObserver(powerOffObserver) }
    powerOffObserver = nil
    guard isOn else { return }
    isPoweringOff = false
    powerOffObserver = powerOffCenter.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil,
                                                  queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.answerForTheSystem() }
    }
  }

  private func answerForTheSystem() {
    isPoweringOff = true
    alert?.close(answering: .primary)
  }

  /// Shows the alert for `question`; true for Quit. Run it from a run-loop callout, never from inside a main-actor job.
  /// A logout or shutdown never waits for it: the alert closes with Quit, or does not open.
  public func show(_ question: Question) -> Bool { show(DialogAlert(content: question.content)) }

  func show(_ alert: DialogAlert) -> Bool {
    guard !isPoweringOff else { return true }
    self.alert = alert
    defer { self.alert = nil }
    activate()
    alert.panel.preventsApplicationTerminationWhenModal = !hearsEveryQuit
    return alert.runModal() == .primary
  }

  /// A second call while the first is undecided waits for the same reply and brings the question to the front. The
  /// system's answers it instead: its quit event may come before `willPowerOffNotification`.
  public func begin(_ facts: Facts) -> Decision {
    withdrawCloseQuestion()
    if isAsking {
      if facts.isSystem { answerForTheSystem() } else { bringForward() }
      return .wait
    }
    if facts.isSystem {
      restart?.withdraw()
      return .proceed
    }
    if isQuitWaiting() { return .wait }
    if isAnswered { return .proceed }
    if restart?.bringForward() == true { return .stop }
    if facts.hasUnsaved {
      isAsking = true
      return .save
    }
    guard let question = Self.question(facts, isUnsaved: false) else { return .proceed }
    isAsking = true
    return .ask(question)
  }

  /// The save ended. `isUnsaved`: it failed.
  public func saved(isUnsaved: Bool, _ facts: Facts) -> Decision {
    guard isAsking else { return .wait }
    if !isPoweringOff, let question = Self.question(facts, isUnsaved: isUnsaved) { return .ask(question) }
    isAsking = false
    return .proceed
  }

  private static func question(_ facts: Facts, isUnsaved: Bool) -> Question? {
    let downloads = facts.downloads()
    if isUnsaved { return .unsavedChanges(downloads: downloads) }
    if downloads > 0 { return .downloads(downloads) }
    return facts.warns ? .quit(windowIsOpen: facts.windowIsOpen()) : nil
  }

  private func bringForward() {
    guard let alert else { return }
    activate()
    alert.panel.makeKeyAndOrderFront(nil)
  }

  /// The quit of a restart the user has confirmed: whatever `quit` starts inside this call asks nothing more. Once it
  /// began or was given up, `takeBack` runs, as after every quit, and `done` hears which.
  public func quitToRestart(_ quit: (QuitReason, @escaping @MainActor (QuitRunner.Outcome) -> Void) -> Void,
                            takeBack: @escaping @MainActor () -> Void,
                            done: @escaping @MainActor (QuitRunner.Outcome) -> Void) {
    isAnswered = true
    defer { isAnswered = false }
    quit(.user) { outcome in
      takeBack()
      done(outcome)
    }
  }

  /// The alert's answer. A reply that arrives when nothing is asking does not quit.
  public func reply(confirmed: Bool) -> Decision {
    guard isAsking else { return .wait }
    isAsking = false
    return confirmed ? .proceed : .stop
  }

  /// The Engine build's Quit item (#560). There Chromium's `AppController` answers `terminate:` and nothing after it
  /// can cancel, so the item asks before it terminates: with nothing to ask or save, `terminate` runs inside this
  /// call; else `save` passes back whether changes are still unsaved, `ask` shows the alert and passes the answer
  /// back, and only Quit terminates. A Cmd-Q meanwhile shows nothing new. `terminate` hears `.system` when a logout
  /// answered in the user's place: then nothing else may be asked either (#975).
  public func requestQuit(_ facts: Facts,
                          save: (@escaping @MainActor (Bool) -> Void) -> Void = { $0(false) },
                          ask: @escaping @MainActor (Question, @escaping @MainActor (Bool) -> Void) -> Void,
                          terminate: @escaping @MainActor (QuitReason) -> Void) {
    // Only for a quit that was asked about or saved: the flag keeps its value until the next one.
    func decided() { terminate(isPoweringOff ? .system : .user) }
    func act(on decision: Decision) {
      switch decision {
      case .proceed:
        decided()
      case .ask(let question):
        ask(question) { [weak self] confirmed in
          if self?.reply(confirmed: confirmed) == .proceed { decided() }
        }
      case .save, .wait, .stop:
        break
      }
    }
    let decision = begin(facts)
    if decision == .proceed { return terminate(facts.isSystem ? .system : .user) }
    guard decision == .save else { return act(on: decision) }
    save { [weak self] isUnsaved in
      if let self { act(on: self.saved(isUnsaved: isUnsaved, facts)) }
    }
  }
}

/// The question before a restart, as a quit sees it (#928).
@MainActor
public protocol RestartQuestion: AnyObject {
  /// Brings the open question to the front; false when there is none.
  func bringForward() -> Bool
  /// Takes it away without an answer: the Mac logs out. Arkt then does not start again.
  func withdraw()
}

// MARK: - The alert

@MainActor
extension QuitWarningGate.Question {
  var content: DialogContent {
    switch self {
    case .unsavedChanges(let downloads): .quitUnsaved(stoppingDownloads: downloads)
    case .downloads(let count): .quit(stoppingDownloads: count)
    case .quit(let windowIsOpen): windowIsOpen ? .quitWarning : .quitWarningWithoutWindow
    }
  }
}

/// Whether macOS is quitting the app for a logout, restart or shutdown (#1069): its quit event carries a reason, one
/// from the user (Dock, Cmd-Q) does not. Such a quit is never asked about.
public enum SystemQuit {
  @MainActor public static var isCurrent: Bool { isSystemQuit(NSAppleEventManager.shared().currentAppleEvent) }

  static func isSystemQuit(_ event: NSAppleEventDescriptor?) -> Bool {
    guard let event, event.eventClass == kCoreEventClass, event.eventID == kAEQuitApplication else { return false }
    let reason = AEKeyword(kAEQuitReason)
    return event.attributeDescriptor(forKeyword: reason) != nil || event.paramDescriptor(forKeyword: reason) != nil
  }
}
