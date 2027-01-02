import AppKit

/// What the window server shows in front, for tests in which Arkt comes forward over another app.
@MainActor
enum ScreenFront {
  /// The ordinary windows on screen, front to back.
  static func windows() -> [(owner: pid_t, number: Int)] {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
    return (list as? [[String: Any]] ?? []).filter { $0[kCGWindowLayer as String] as? Int == 0 }.compactMap {
      guard let owner = $0[kCGWindowOwnerPID as String] as? pid_t,
            let number = $0[kCGWindowNumber as String] as? Int else { return nil }
      return (owner, number)
    }
  }

  /// Another app has the front: macOS says so, and its window, if it has one, is above all others.
  ///
  /// `NSApp.hide` returns before that. An app counts as hidden and not active at once, while its windows are still in
  /// front; what comes forward then can end up behind the other app's window, which macOS raises a moment later.
  static func isAnotherApp() -> Bool {
    guard let app = NSWorkspace.shared.frontmostApplication, app != .current, app.isActive,
          !NSRunningApplication.current.isActive else { return false }
    let owners = windows().map(\.owner)
    return owners.first == app.processIdentifier || !owners.contains(app.processIdentifier)
  }
}
