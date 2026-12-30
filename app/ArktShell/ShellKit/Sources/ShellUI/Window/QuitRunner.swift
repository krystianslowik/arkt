import AppKit

/// Who ends the app (#975).
public enum QuitReason: Equatable, Sendable {
  case user
  /// A logout, restart or shutdown: nobody is asked about anything but a page's unsent text.
  case system
}

/// Carries out a quit once Arkt's own questions are answered (#928, #975). The engine cannot quit inside a modal
/// panel or an open menu. The system's quit ends them first and tries again. The user's is dropped behind a panel,
/// which wants an answer, and waits for a menu. Either way a quit that cannot begin within `limit` is given up: one
/// that ran when the panel closed minutes later would surprise the user and lose downloads.
@MainActor
public final class QuitRunner {
  public enum Attempt: Equatable, Sendable {
    /// The engine quits, now or already before. A page may still cancel it.
    case begun
    /// Refused inside a nested run loop; nothing was done.
    case nested
    /// The engine has no quit of its own: `terminate:` is the way out.
    case unavailable
  }

  public enum Outcome: Equatable, Sendable {
    case begun
    /// `terminate:` ran instead. In the Engine build Chromium asks about downloads there itself.
    case terminated
    /// Nothing happens any more.
    case dropped
  }

  /// The modal windows of the app, and its open menu.
  struct Modal {
    var isUp: @MainActor () -> Bool
    var end: @MainActor () -> Void
    var closeMenu: @MainActor () -> Void
  }

  private struct Request {
    let id = UUID()
    let reason: QuitReason
    let deadline: ContinuousClock.Instant
    /// One for each quit that waits: an Apple event without its answer would hold up the Mac.
    var done: [@MainActor (Outcome) -> Void]

    @MainActor func finish(_ outcome: Outcome) { for done in done { done(outcome) } }
  }

  /// How long a quit may wait for a panel or menu to go away.
  static let limit = Duration.seconds(5)

  private let quit: @MainActor () -> Attempt
  private let terminate: @MainActor () -> Void
  private let modal: Modal
  private let now: @MainActor () -> ContinuousClock.Instant
  private let later: @MainActor (@escaping @MainActor () -> Void) -> Void
  private var waiting: Request?
  /// The system quits, perhaps in place of a restart that waits (#126): Arkt must not open again after it.
  public var onSystemQuit: @MainActor () -> Void = {}
  public var isWaiting: Bool { waiting != nil }

  public convenience init(quit: @escaping @MainActor () -> Attempt, terminate: @escaping @MainActor () -> Void) {
    self.init(quit: quit, terminate: terminate, modal: .app(), now: { .now }, later: Self.afterAMoment)
  }

  init(quit: @escaping @MainActor () -> Attempt, terminate: @escaping @MainActor () -> Void, modal: Modal,
       now: @escaping @MainActor () -> ContinuousClock.Instant,
       later: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void) {
    self.quit = quit
    self.terminate = terminate
    self.modal = modal
    self.now = now
    self.later = later
  }

  /// `done` runs once. A quit joins the one that waits already and has its outcome; the system's takes over from the
  /// user's, with a new limit.
  public func run(_ reason: QuitReason, done: @escaping @MainActor (Outcome) -> Void = { _ in }) {
    if reason == .system { onSystemQuit() }
    let earlier = waiting?.done ?? []
    if let waiting, waiting.reason == .system || reason == .user {
      self.waiting?.done.append(done)
      return
    }
    attempt(Request(reason: reason, deadline: now() + Self.limit, done: earlier + [done]))
  }

  private func attempt(_ request: Request) {
    waiting = nil
    if modal.isUp() {
      guard request.reason == .system else { return request.finish(.dropped) }
      modal.end()
      return wait(request)
    }
    switch quit() {
    case .begun:
      request.finish(.begun)
    case .nested:
      if request.reason == .system { modal.closeMenu() }
      wait(request)
    case .unavailable:
      terminate()
      request.finish(.terminated)
    }
  }

  private func wait(_ request: Request) {
    waiting = request
    let id = request.id
    later { [weak self] in
      // Read again: others may have joined.
      guard let self, let request = self.waiting, request.id == id else { return }
      guard self.now() < request.deadline else {
        self.waiting = nil
        return request.finish(.dropped)
      }
      self.attempt(request)
    }
  }

  /// A timer, not the main queue: a panel run from a main-actor job blocks the queue until it closes.
  private static func afterAMoment(_ work: @escaping @MainActor () -> Void) {
    RunLoop.main.add(Timer(timeInterval: 0.05, repeats: false) { _ in MainActor.assumeIsolated { work() } },
                     forMode: .common)
  }
}

extension QuitRunner.Modal {
  @MainActor static func app() -> Self {
    let menu = OpenMenu()
    return Self(isUp: { NSApp.modalWindow != nil }, end: endModal, closeMenu: { menu.close() })
  }

  @MainActor private static func endModal() {
    if let panel = NSApp.modalWindow as? NSSavePanel {
      panel.cancel(nil)          // open panels too
    } else {
      NSApp.stopModal(withCode: .abort)
    }
    // The modal loop looks at the stop only after an event.
    if let wake = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                     windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
      NSApp.postEvent(wake, atStart: true)
    }
  }
}

/// The menu being tracked: a context menu, or the main menu.
@MainActor
private final class OpenMenu: NSObject {
  private weak var menu: NSMenu?

  override init() {
    super.init()
    let center = NotificationCenter.default
    center.addObserver(self, selector: #selector(began), name: NSMenu.didBeginTrackingNotification, object: nil)
    center.addObserver(self, selector: #selector(ended), name: NSMenu.didEndTrackingNotification, object: nil)
  }

  func close() { menu?.cancelTrackingWithoutAnimation() }

  @objc private func began(_ note: Notification) { menu = note.object as? NSMenu }

  @objc private func ended(_ note: Notification) { menu = nil }
}
