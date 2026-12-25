import Foundation

extension ShellWindowSet {
  /// Links and files another app opened with Arkt (it can be the default browser; FakeEngine builds, where the
  /// Chromium engine opens them itself). A web link opens in Little Arkt while the setting is on (#353), and no main
  /// window comes forward or opens for it.
  ///
  /// Every other web (`http`, `https`) or file URL becomes a new Today tab in the most recent regular window,
  /// which comes forward, or in a new one when there is none; also when no URL qualifies. Any other scheme is ignored.
  public func openFromOtherApp(_ urls: [URL]) {
    let links = urls.filter { opensInLittleArkt(link: $0) }
    let rest = urls.filter { Self.opensFromOtherApp($0) && !links.contains($0) }
    if links.isEmpty || !rest.isEmpty { openInMainWindow(rest) }
    for link in links { openLinkInLittleArkt(link) }                 // last, so the links' windows are in front
  }

  private func openInMainWindow(_ urls: [URL]) {
    let window = primaryRegular ?? openWindow()
    window.showWindow(nil)
    for url in urls { window.openFromOtherApp(url) }
  }

  static func opensFromOtherApp(_ url: URL) -> Bool {
    ["http", "https"].contains(url.scheme?.lowercased() ?? "") || url.isFileURL
  }
}
