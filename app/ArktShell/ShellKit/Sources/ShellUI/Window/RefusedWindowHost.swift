import AppKit
import EngineAPI

/// The answer to an engine that asks for a window which must not open (#610): the engine needs a host while it builds
/// one, so it gets this, whose window is never shown, and `ShellWindowSet` closes the engine's window right after.
@MainActor
final class RefusedWindowHost: EngineWindowHosting {
  let window: NSWindow
  let cardView = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
  var forward: EngineCommandForwarding?
  var onCloseRequested: (@MainActor () -> Void)?
  /// What its page loads until then is written nowhere.
  let isPrivate = true

  init() {
    window = NSWindow(contentRect: cardView.frame, styleMask: [.borderless], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.isExcludedFromWindowsMenu = true
    window.contentView = cardView
  }

  /// None, so that the engine runs nothing on it either.
  func claim(_ command: EngineCommand) -> CommandClaim? { CommandClaim(isEnabled: false) }
  func perform(_ command: EngineCommand, disposition: EngineDisposition) -> Bool { true }
}
