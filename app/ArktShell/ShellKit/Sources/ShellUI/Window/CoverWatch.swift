import AppKit

extension NSWindow {
  /// A window of Arkt's (the notification's object) that took clicks takes none from now on, though it does not close:
  /// it hides for the next time or is only ordered out.
  static let clicksEnd = Notification.Name("NSWindow.clicksEnd")

  /// Call it before the window ignores the mouse.
  func tellClicksEnd() { NotificationCenter.default.post(name: Self.clicksEnd, object: self) }
}

/// Tells a panel that asks something when whatever lay over it goes away: the second click of a double click in that
/// would land on an answer. Menus and sheets do not say where they were, so every one that ends counts.
@MainActor
final class CoverWatch {
  private var observers: [any NSObjectProtocol] = []

  /// `place` is what may be covered, on the screen; nil for nothing.
  init(over panel: NSWindow, place: @escaping @MainActor () -> NSRect?, onUncover: @escaping @MainActor () -> Void) {
    let center = NotificationCenter.default
    for name in [NSWindow.willCloseNotification, NSWindow.clicksEnd] {
      observers.append(center.addObserver(forName: name, object: nil, queue: nil) { [weak panel] note in
        guard let window = note.object as? NSWindow else { return }
        MainActor.assumeIsolated {
          // A window that takes no clicks (a tooltip, a drag image) had none to pass on.
          guard window !== panel, !window.ignoresMouseEvents, let place = place(), window.frame.intersects(place)
          else { return }
          onUncover()
        }
      })
    }
    for name in [NSMenu.didEndTrackingNotification, NSWindow.didEndSheetNotification] {
      observers.append(center.addObserver(forName: name, object: nil, queue: nil) { _ in
        MainActor.assumeIsolated { onUncover() }
      })
    }
  }

  isolated deinit { observers.forEach(NotificationCenter.default.removeObserver) }
}
