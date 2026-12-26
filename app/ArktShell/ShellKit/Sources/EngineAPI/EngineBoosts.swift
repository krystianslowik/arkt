import CoreGraphics

// Boosts (#645): the user's changes to one site, as the engine gets them. `EngineClient.boosts` is nil by default: an
// engine that cannot apply a Boost offers none, and the shell then shows no way to make one.
//
// What a Boost may reach is the engine's to keep, whatever the shell asks for. Style and script of a Boost
// - run on pages of exactly its own site, in the main frame, and never in another site's frame inside it;
// - never run on a page of the browser itself, an extension's page, the Chrome Web Store, a local file or a page of an
//   off-the-record profile, only on http and https: `site(of:)` is nil elsewhere, and a site the engine refuses is
//   left out of the set;
// - run in a world of their own (Chromium: an isolated world made for Boosts): the page's scripts cannot see the
//   script, and it cannot see theirs. It has no extension API, no browser API and no permission the page does not have;
//   the script does not run where the page's own scripts do not: JavaScript is off for the site, or the page is
//   sandboxed without scripts. Styles still apply there;
// - never run in a window `exclude(_:)` named, nor in a tab or a window opened from one, whatever its profile.
//
// What picking may report is the engine's to keep too; the shell cannot check it:
// - only the user's own pointer counts, taken by the browser before the page gets it. A page's synthetic events and its
//   scripts start, steer and end nothing;
// - the picker's code runs in a world of its own, and the browser process takes the selector, the name and the frame it
//   sends for what a hostile page could have made: names, ids and classes are escaped in the selector;
// - an event belongs to the page picking began on. One that comes after that page left is dropped.

/// What one Boost does to its site's pages.
public struct BoostContent: Equatable, Hashable, Sendable {
  /// The site, by the name `EngineBoosts.site(of:)` gave it.
  public var site: String
  /// The shell's rules for the page color, the font and what is hidden: a sheet at user level. Each of them is
  /// `!important`, which wins there over everything the page says.
  public var generatedCSS: String
  /// What the user wrote: a sheet of its own at author level, before the page's sheets, where Chromium puts it. A rule
  /// without `!important` wins over a less specific one of the page and loses to one that is as specific. At user level
  /// it would lose to every rule of the page.
  public var css: String
  /// Runs once in each page of the site, at document start; empty: none. An error in it stays in its own world.
  public var script: String
  /// The schemes of the pages `script` runs on, "https" or "http": where the user let it run. A script let run on https
  /// never runs on http, where the network can change the page it reads.
  public var scriptSchemes: Set<String>

  public init(site: String, generatedCSS: String = "", css: String = "", script: String = "",
              scriptSchemes: Set<String> = []) {
    self.site = site
    self.generatedCSS = generatedCSS
    self.css = css
    self.script = script
    self.scriptSchemes = scriptSchemes
  }
}

/// An element of a page the user can hide.
public struct BoostElement: Equatable, Sendable {
  /// A CSS selector that finds it again after a reload, and as little else as the engine can manage.
  public var selector: String
  /// What the user would call it: its accessible name or its role ("Newsletter banner"), never empty.
  public var name: String
  /// Its box in the tab's content view, in points from the top left; it may reach out of the view.
  public var frame: CGRect

  public init(selector: String, name: String, frame: CGRect) {
    self.selector = selector
    self.name = name
    self.frame = frame
  }
}

/// What happens while the user picks an element.
public enum BoostPickingEvent: Equatable, Sendable {
  /// The pointer is on another element, or the one it is on moved (the page scrolled); nil: on none.
  case hovered(BoostElement?)
  /// The user clicked an element. The page does not get the click. Picking goes on.
  case picked(BoostElement)
  /// The engine ended picking: the page left, its process ended, or the tab closed. Not after `stopPicking(in:)`, and
  /// not for a load that leaves the page.
  case ended
}

@MainActor
public protocol EngineBoosts: AnyObject {
  /// Whether `BoostContent.script` runs; false: the shell offers no script.
  var runsScripts: Bool { get }
  /// The site of the tab's current page: its exact host as the engine names it, with a port that is not the scheme's
  /// own. Nil where no Boost runs, and for an unknown or closed tab. Pages on http and on https have the same site.
  /// It is the page on screen: while another one loads, still the old one's. `.pageReplaced` tells when it is not.
  func site(of tab: TabID) -> String?
  /// The scheme of that page, "https" or "http"; nil where `site(of:)` is.
  func scheme(of tab: TabID) -> String?
  /// No Boost runs in this window as long as it is open: no style, no script, and `site(of:)` is nil for its tabs. For
  /// the shell's private windows, which may be on a normal profile. The shell calls it as soon as it knows the window,
  /// before it makes a tab there. A window the engine makes for an opener in such a window, or off the record, is
  /// excluded by the engine from the start, before its first page loads. A smoke case of the engine build too:
  /// `window.open` from a private window to a site with a stored Boost shows neither its style nor its script.
  func exclude(_ window: EngineWindowID)
  /// The Boosts in effect from now on, in place of all earlier ones; at most one for a site. Styles reach open pages at
  /// once. A script reaches a page when it loads next, and what one did to an open page stays until then.
  /// Returns at once, also while a page hangs: turning a Boost off must not wait for it.
  func setBoosts(_ boosts: [BoostContent])
  /// Lets the user pick elements of the tab's page with the pointer; `onEvent` hears each step until `stopPicking(in:)`
  /// or `.ended`. False when the tab has no site; nothing starts then. Picking that is on already goes on with the new
  /// `onEvent`.
  func startPicking(in tab: TabID, onEvent: @escaping @MainActor (BoostPickingEvent) -> Void) -> Bool
  /// The pointer is the page's again. Nothing happens for a tab without picking.
  func stopPicking(in tab: TabID)
}

extension EngineClient {
  public var boosts: (any EngineBoosts)? { nil }
}
