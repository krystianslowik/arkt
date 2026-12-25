import AppKit
import EngineAPI

// MARK: - Links from other apps in Little Arkt (#353, BH-129, BH-133, BH-134)

/// The window of an engine request for a link that already has a Little Arkt window. The engine needs a host for the
/// window it is building, so this one takes it and is closed right after; it is in no list and never on screen.
@MainActor
final class DuplicateLinkWindow {
  /// Chromium brings the window of a new `Browser` forward itself (`ArktBrowserWindow::Show`); this one stays hidden.
  private final class HiddenWindow: NSWindow {
    override func makeKeyAndOrderFront(_ sender: Any?) {}
    override func orderFront(_ sender: Any?) {}
    override func orderFrontRegardless() {}
    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
      if place == .out { super.order(place, relativeTo: otherWin) }
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
  }

  let link: URL
  let engineHost: LittleArktEngineHost

  init(link: URL, size: CGSize) {
    self.link = link
    let window = HiddenWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.isExcludedFromWindowsMenu = true
    let card = NSView(frame: CGRect(origin: .zero, size: size))
    window.contentView = card
    engineHost = LittleArktEngineHost(window: window, cardView: card)
  }
}

extension ShellWindowSet {
  /// Whether a link from another app opens in Little Arkt: the setting is on, it is a web link and no first run or
  /// Welcome covers a window (the link then waits under it as a Today tab, #1040).
  public func opensInLittleArkt(link: URL) -> Bool {
    LittleArktRouting.isWebLink(link) && opensLinksInLittleArkt() && !controllers.contains(where: \.isShowingOnboarding)
  }

  /// A link from another app: its window comes forward with the nudge when it has one, else it gets a new one.
  func openLinkInLittleArkt(_ link: URL) {
    if let open = littleArkt(of: link) {
      bringForwardWithNudge(open)
    } else {
      openLittleArkt(url: link).link = link
    }
  }

  private func littleArkt(of link: URL) -> LittleArktWindowController? { littleArkts.last { $0.isWindow(of: link) } }

  /// `tab`, a page the engine put into another link's window, moves into a window of its own. When its address has one
  /// already, that one comes forward and the page closes. A page that does not belong in Little Arkt (the setting is
  /// off, a file) becomes a Today tab of the main window.
  func giveOwnWindow(to tab: TabID) {
    guard let page = engine.snapshot(of: tab), !page.isClosing else { return }
    guard let url = page.url, opensInLittleArkt(link: url) else { return moveToMainWindow(tab, page: page) }
    if let open = littleArkt(of: url), open.shownTab != tab {
      engine.closeTab(tab, mode: .skipUnloadHandlers)
      bringForwardWithNudge(open)
      return
    }
    openLittleArkt(moving: tab, dialog: releaseDialog(of: tab, page: page)).link = url
  }

  /// A window of its own when the sidebar refuses the row, so that the page is never left unseen behind another.
  private func moveToMainWindow(_ tab: TabID, page: TabSnapshot) {
    let dialog = releaseDialog(of: tab, page: page)
    let main = primaryRegular ?? openWindow(opensFirstTab: false)       // never a blank or incognito window
    if !main.receiveMovedTab(tab, in: nil, dialog: dialog) { openLittleArkt(moving: tab, dialog: dialog) }
  }

  private func releaseDialog(of tab: TabID, page: TabSnapshot) -> JavaScriptDialog? {
    littleArkts.first { $0.engineWindow == page.window }?.javaScriptDialogs.release(tab)
  }

  /// The engine announced the window of a link that has one: that one comes forward and the engine's closes. Its page
  /// moves to a new Little Arkt window when the first one closed meanwhile, and so does any other link in it.
  func closeDuplicate(_ duplicate: DuplicateLinkWindow, window: EngineWindowID) {
    let tabs = engine.tabIDs.filter { engine.snapshot(of: $0)?.window == window }
    for tab in tabs.dropFirst() { giveOwnWindow(to: tab) }
    if let open = littleArkt(of: duplicate.link) {
      bringForwardWithNudge(open)
    } else if let page = tabs.first {
      openLittleArkt(moving: page, dialog: nil).link = duplicate.link
    } else {
      openLinkInLittleArkt(duplicate.link)
    }
    engine.closeWindow(window)
  }

  // MARK: Launch

  /// The launch window. When a link started Arkt and opens in Little Arkt, the main window is restored behind the other
  /// windows, so the link's window is the first thing on screen. `links` started the app (FakeEngine); the Chromium
  /// engine's own link has its Little Arkt window by now.
  @discardableResult
  public func openLaunchWindow(links: [URL]) -> ShellWindowController {
    let startedByLink = hasLinkWindow || links.contains { opensInLittleArkt(link: $0) }
    let window = openWindow(opensFirstTab: true, kind: .regular, behind: startedByLink)
    for little in littleArkts { little.refreshTopBar() }             // Open in now has a window and a Space to name
    return window
  }

  /// A Little Arkt window opened for a link from another app.
  public var hasLinkWindow: Bool { littleArkts.contains { $0.link != nil } }
}
