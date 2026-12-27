import AppKit

// Developer Tools docked in the window (#996, design/docked-tools). The tools are the engine's: it draws them, their
// divider and their menu, and remembers the side and the size. The shell only gives them a place: their view fills the
// page's card behind the page, and the page goes to the rectangle the tools leave free. `EngineClient.dockedTools` is
// nil by default, so an engine without them keeps the tools in a window of their own. ChromiumEngine offers none until
// its half of #996 is built.

/// Where docked tools stand. The shell needs it for the widths it keeps, not to place anything.
public enum DockedToolsSide: Equatable, Sendable {
  case right, left, bottom
  /// The tools are in their own window, but a part of them is in the card: the bar of device mode. Without device mode
  /// that part is there too, wholly behind the page.
  case deviceBarOnly

  /// The tools stand beside the page and need width.
  public var isBeside: Bool { self == .right || self == .left }
}

/// Where the page goes in tools of a given size. The origin is the top left, as in the engine.
public struct DockedToolsLayout: Equatable, Sendable {
  public var page: CGRect
  /// The tools want all the room; the page stays loaded but is not shown.
  public var hidesPage: Bool

  public init(page: CGRect, hidesPage: Bool = false) {
    self.page = page
    self.hidesPage = hidesPage
  }
}

/// The docked tools of one tab.
@MainActor
public protocol DockedTools: AnyObject {
  /// Draws the tools and their divider, and leaves the page's rectangle free. The same view while the tools stay
  /// docked, also when they change sides.
  var view: NSView { get }
  var side: DockedToolsSide { get }
  /// The page's rectangle when `view` is `size` large: the last one the tools measured, cut to `size`. They measure
  /// again when their view changes its size, and announce it (`dockedToolsChanged`); before their first one the page
  /// has all of `size`.
  func layout(in size: CGSize) -> DockedToolsLayout
  /// Gives the tools the keyboard.
  func focus()
}

/// Docked tools (contract rule 39). A change is announced with `EngineEvent.dockedToolsChanged`.
///
/// Keys: while the tools have the keyboard, `ShellWindow` keeps only Quit, Close Tab, Close Window, New Tab, New Window
/// and New Incognito Window, and Control-Tab, which always opens the tab switcher; every other key goes to the tools.
/// Extensions' shortcuts come before the tools, as they come before a page. The engine gives a key they do not use,
/// with or without Command, to the main menu, and an unused F6 to `EngineWindowHosting.handleUnhandledKeyDown`. So a
/// command that is in no menu, Command-E for the pinned extensions, does not work from the tools.
@MainActor
public protocol EngineDockedTools: AnyObject {
  /// The tab's docked tools; nil without any and for an unknown or closed tab. Tools that move to their own window
  /// leave a view here all the same, for the bar of device mode: check `side` before taking an answer for docked tools.
  /// Nil for undocked tools only where docking is, or was when they opened, refused.
  func dockedTools(of tab: TabID) -> (any DockedTools)?
  /// Whether the tab's page is being inspected, by docked tools or by tools in a window of their own. Such a tab is
  /// never archived behind the user's back: its tools, with their console, would go with it.
  func hasOpenTools(_ tab: TabID) -> Bool
  /// Whether the tab's tools may dock. The shell refuses it for a tab in a Peek or in Little Arkt, whose cards have no
  /// room for them, and allows it again once the tab is on a window's own card. Refused, docked tools move to their own
  /// window and new ones open there, and a try to dock leaves them there. Tools that opened while it was refused may
  /// stay in their window until they are opened again. Every tab starts allowed.
  func setDockingAllowed(_ allowed: Bool, in tab: TabID)
}

extension EngineClient {
  public var dockedTools: (any EngineDockedTools)? { nil }
}
