import AppKit

/// When what waits for a quiet time is written at once: another app comes to the front, and the Mac goes to sleep. A
/// quit and the restart of an update write everything by themselves.
@MainActor
public final class SaveMoments {
  private let tokens: [(center: NotificationCenter, token: any NSObjectProtocol)]

  /// `onSleep` runs before the Mac sleeps, which waits for it: it may block for a moment.
  public init(
    app: NotificationCenter = .default, workspace: NotificationCenter = NSWorkspace.shared.notificationCenter,
    onBackground: @escaping @MainActor () -> Void, onSleep: @escaping @MainActor () -> Void
  ) {
    func observe(_ center: NotificationCenter, _ name: Notification.Name, _ action: @escaping @MainActor () -> Void)
      -> (NotificationCenter, any NSObjectProtocol)
    {
      (center, center.addObserver(forName: name, object: nil, queue: nil) { _ in
        MainActor.assumeIsolated { action() }          // both are posted on the main thread
      })
    }
    tokens = [
      observe(app, NSApplication.didResignActiveNotification, onBackground),
      observe(workspace, NSWorkspace.willSleepNotification, onSleep),
    ]
  }

  isolated deinit {
    for (center, token) in tokens { center.removeObserver(token) }
  }
}
