import Foundation

/// The page a launch opens when there is nothing else to show (#809). Not a setting.
public enum DefaultHomepage {
  // A constant literal that always parses.
  public static let url = URL(string: "https://arkt.dev")!
}

extension ShellWindowSet {
  /// What the open launch window shows besides its session: the links that started the app (#1040), else the homepage.
  public func openLaunchPages(links: [URL], homepage: URL?) {
    if !links.isEmpty { openFromOtherApp(links) }
    if let homepage { openLaunchHomepage(homepage) }
  }

  /// Opens `url` as one ordinary Today tab in the launch window, when the launch has nothing else to show: no saved
  /// session, no window the engine queued (a link from another app, an extension's window), no pinned, Favorite or
  /// Today tab, and no first run over the window (its end opens the homepage itself). Called once the launch window is
  /// open; every later call does nothing. True when it opened.
  @discardableResult
  public func openLaunchHomepage(_ url: URL) -> Bool {
    guard let window = homepageWindow else { return false }
    homepageWindow = nil
    guard controllers.count == 1, !hasLinkWindow, !window.isClosed, !window.isPrivateWindow,
          !window.isShowingOnboarding, window.currentNode == nil,
          !hasTabs(profile: window.sidebarController.profile) else { return false }
    window.openInNewTab(url)
    return true
  }

  private func hasTabs(profile: String) -> Bool {
    let spaces = sidebar.spaceOrder.flatMap { sidebar.children(of: .pinned($0)) + sidebar.children(of: .today($0)) }
    return (spaces + sidebar.children(of: .favorites(profile: profile))).contains { sidebar.firstTab(at: $0) != nil }
  }
}
