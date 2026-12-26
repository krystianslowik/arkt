import Foundation

/// What a page, or the window itself, holds the screen or the pointer for (#613, #626): Chromium's exclusive access.
/// A window has one at a time; a page in full screen that also hides the pointer is `.page`, as one Esc ends both.
public struct ExclusiveAccess: Equatable, Sendable {
  public enum Kind: Equatable, Sendable {
    /// The window is in full screen, by the user or an extension, and no page asked for more.
    case window
    /// An element of a page fills the screen; one Esc leaves.
    case page
    /// The same, and the page takes the Esc key too: only holding Esc leaves.
    case pageTakingEscape
    /// A page hides the pointer; one Esc shows it.
    case pointer
  }

  public var kind: Kind
  /// The tab whose page asked; nil for `.window`.
  public var tab: TabID?
  /// The site that asked, as the engine gives its host; nil for `.window` and for a page without one (a local file).
  public var host: String?

  public init(_ kind: Kind, tab: TabID? = nil, host: String? = nil) {
    self.kind = kind
    self.tab = tab
    self.host = host
  }
}

/// The engine's part in full screen (`EngineClient.fullScreen`). Changes arrive as
/// `EngineWindowEvent.exclusiveAccessChanged`. The engine itself leaves full screen when Esc is held for 1.5 s in a
/// page, and ends a page's full screen or hidden pointer on one Esc.
@MainActor
public protocol EngineFullScreen: AnyObject {
  /// Leaves the window's full screen, and a page's with it. Nothing happens when the window is not in full screen.
  /// Returns at once and leaves in a later turn: the shell calls it from a key monitor, before the page has that key.
  /// When the window has not started to leave 0.5 s later, the shell leaves by AppKit, so a late exit must then do
  /// nothing. Nothing else may follow it with `NSWindow.toggleFullScreen(_:)`: that could enter full screen again.
  func exitFullScreen(in window: EngineWindowID)
}

extension EngineClient {
  public var fullScreen: (any EngineFullScreen)? { nil }
}
