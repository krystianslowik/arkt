import AppKit

extension NSApplication {
  /// Makes Arkt the active app for something the user asked Arkt to do while another app may be active: a row of the
  /// Dock menu, or a quit that cannot go on without an answer. Never for something that appears by itself.
  ///
  /// `activate()` is only a request, which macOS refuses while another app is active: the window would then open
  /// behind that app. This older call is the one that activates regardless.
  public func comeForward() { activate(ignoringOtherApps: true) }
}
