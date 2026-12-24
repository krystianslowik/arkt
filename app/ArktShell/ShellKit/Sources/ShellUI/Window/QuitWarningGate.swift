import AppKit

/// Whether Cmd-Q should ask before quitting: "Warn before quitting" (#487, BH-177), or changes that cannot be saved
/// (#1069). One quit asks one question at most. The save and the reply are injected: production saves and presents the
/// alert, tests pass the answers in. No clock.
@MainActor
public final class QuitWarningGate {
  public enum Question: Equatable, Sendable {
    /// "Warn before quitting" is on.
    case quit
    /// The latest changes could not be saved.
    case unsavedChanges
  }

  public enum Decision: Equatable, Sendable {
    /// Quit the way the app does when the warning is off.
    case proceed
    /// Try to save first, then pass the result to `saved(isUnsaved:warns:)`.
    case save
    /// Show the question. Do not terminate, and do not prepare the session, until the reply.
    case ask(Question)
    /// A save or a question is already under way. Keep waiting.
    case wait
    /// The user declined. Do not terminate.
    case stop
  }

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
      MainActor.assumeIsolated {
        self?.isPoweringOff = true
        self?.alert?.close(answering: .primary)
      }
    }
  }

  /// Shows the alert for `question`; true for Quit. Run it from a run-loop callout, never from inside a main-actor job.
  /// A logout or shutdown never waits for it: the alert closes with Quit, or does not open.
  public func show(_ question: Question) -> Bool { show(DialogAlert(content: question.content)) }

  func show(_ alert: DialogAlert) -> Bool {
    guard !isPoweringOff else { return true }
    self.alert = alert
    defer { self.alert = nil }
    return alert.runModal() == .primary
  }

  /// `warns` is the setting; `hasUnsaved`: a change is not on disk yet. A second call while the first is undecided
  /// waits for the same reply.
  public func begin(warns: Bool, hasUnsaved: Bool = false) -> Decision {
    if isAsking { return .wait }
    guard warns || hasUnsaved else { return .proceed }
    isAsking = true
    return hasUnsaved ? .save : .ask(.quit)
  }

  /// The save ended. `isUnsaved`: it failed. That question takes the place of the "Warn before quitting" one.
  public func saved(isUnsaved: Bool, warns: Bool) -> Decision {
    guard isAsking else { return .wait }
    if isUnsaved, !isPoweringOff { return .ask(.unsavedChanges) }
    if warns, !isPoweringOff { return .ask(.quit) }
    isAsking = false
    return .proceed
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
  /// back, and only Quit terminates. A Cmd-Q meanwhile shows nothing new.
  public func requestQuit(warns: Bool, hasUnsaved: Bool = false,
                          save: (@escaping @MainActor (Bool) -> Void) -> Void = { $0(false) },
                          ask: @escaping @MainActor (Question, @escaping @MainActor (Bool) -> Void) -> Void,
                          terminate: @escaping @MainActor () -> Void) {
    func act(on decision: Decision) {
      switch decision {
      case .proceed:
        terminate()
      case .ask(let question):
        ask(question) { [weak self] confirmed in
          if self?.reply(confirmed: confirmed) == .proceed { terminate() }
        }
      case .save, .wait, .stop:
        break
      }
    }
    let decision = begin(warns: warns, hasUnsaved: hasUnsaved)
    guard decision == .save else { return act(on: decision) }
    save { [weak self] isUnsaved in
      if let self { act(on: self.saved(isUnsaved: isUnsaved, warns: warns)) }
    }
  }
}

// MARK: - The alert

@MainActor
extension QuitWarningGate.Question {
  var content: DialogContent {
    switch self {
    case .quit: .quitWarning
    case .unsavedChanges: .quitUnsaved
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
