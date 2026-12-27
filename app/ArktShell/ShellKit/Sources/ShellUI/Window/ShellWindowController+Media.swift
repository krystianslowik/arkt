import AppKit
import EngineAPI

// What the pages of this window use and play (#117, BH-183 to BH-189).
extension ShellWindowController {
  /// `.mediaUseChanged` or `.playbackChanged` for a page of this window: a row's, a hidden or open Peek's, or a
  /// private page's.
  func mediaChanged(_ tab: TabID) {
    trackMedia(tab)
    if privateTabs.contains(tab) { refreshPrivatePages() }
    if let node = nodeByTab[tab] {
      sidebarController.setMediaUse(mediaUse(of: tab), for: node)
      refreshPaneToolbar(of: node)
    }
    if tab == currentTab || tab == peek.tabInFront { refreshAddressMediaUse() }
    refreshMediaTray()
  }

  func mediaUse(of tab: TabID?) -> TabMediaUse { tab.flatMap(engine.snapshot(of:))?.mediaUse ?? [] }

  /// The sign of each address bar follows the page whose address it shows: the sidebar's an open Peek's
  /// (`refreshAddress()`), the Peek's own strip the Peek's.
  func refreshAddressMediaUse() {
    let current = mediaUse(of: currentTab)
    let peeked = mediaUse(of: peek.tabInFront)
    urlBar.mediaUse = peek.addressOverride == nil ? current : peeked
    rootView.card.toolbar.urlBar.mediaUse = current
    peek.overlay?.card.toolbar.urlBar.mediaUse = peeked
    refreshMediaTray()                                              // the page or Peek in sight changed
  }

  // MARK: The media tray (BH-184)

  /// Remembers a page that has something to play or uses a device; the tray looks only at these.
  func trackMedia(_ tab: TabID) {
    guard let snapshot = engine.snapshot(of: tab), snapshot.hasMedia, !mediaTray.pages.contains(tab) else { return }
    mediaTray.pages.append(tab)
  }

  /// Gives the tray its rows: this window's pages that nobody sees and that play or record. A private window has none,
  /// its Pages list shows every page, and no other window's tray shows its pages. Cheap while no page has media.
  func refreshMediaTray() {
    let view = sidebarController.view
    guard !isPrivateWindow, !mediaTray.pages.isEmpty || view.mediaTray.isUp else { return }
    mediaTray.pages.removeAll { engine.snapshot(of: $0)?.hasMedia != true }
    let inSight = Set(shownNodes.compactMap(engineTab(of:)) + [currentTab, peek.tabInFront].compactMap { $0 })
    let pages = mediaTray.pages.compactMap { tab -> MediaTray.Page? in
      guard isPageOfThisWindow(tab), let page = engine.snapshot(of: tab) else { return nil }
      return MediaTray.Page(tab: tab, isShown: inSight.contains(tab), use: page.mediaUse, state: page.playback.state)
    }
    view.setMediaTray(mediaTray.rules.update(pages).compactMap(mediaTrayRow(for:)), animated: true)
  }

  private func isPageOfThisWindow(_ tab: TabID) -> Bool {
    nodeByTab[tab] != nil || tab == peek.tabInFront || hiddenPeekSource(of: tab) != nil
  }

  private func hiddenPeekSource(of tab: TabID) -> TabID? { peek.hiddenPeeks.first { $0.value.tab == tab }?.key }

  /// The row says what the tab's own row says; a hidden Peek has no row and goes by its page.
  private func mediaTrayRow(for tab: TabID) -> (row: MediaTrayRowContent, favicon: NSImage)? {
    guard let page = engine.snapshot(of: tab) else { return nil }
    var title = page.title, url = page.url
    let node = nodeByTab[tab]
    if let node, case .tab(_, let nodeURL, let nodeTitle)? = sidebar.node(node) { (title, url) = (nodeTitle, nodeURL) }
    let favicon = node.flatMap { sidebarController.favicons[$0] }
      ?? SidebarGlyphs.letter(for: title, url: url, flavor: sidebarController.view.flavor,
                              size: SidebarMetrics.faviconSize, scale: window?.backingScaleFactor ?? 2)
    return (MediaTrayRowContent(tab: tab, title: MediaTrayRowContent.shownTitle(title, at: url),
                                use: page.mediaUse, playback: page.playback, isMuted: page.isMuted), favicon)
  }

  func makeMediaTray() -> MediaTrayState {
    let view = sidebarController.view.mediaTray
    view.onPress = { [weak self] in self?.showMediaPage($0) }
    view.onMute = { [weak self] tab in self?.togglePageMute(tab) }
    view.onPlayPause = { [weak self] in self?.togglePlayback($0) }
    view.menuProvider = { [weak self] in self?.mediaTrayMenu(for: $0) }
    sidebarController.onFaviconDrawn = { [weak self] in self?.refreshMediaTray() }
    return MediaTrayState()
  }

  /// A tray row was pressed: its tab, in whatever Space, or the hidden Peek over its page.
  func showMediaPage(_ tab: TabID) {
    if let node = nodeByTab[tab] {
      activateByKeyboard(node)                                      // and its row scrolls into view
    } else if let source = hiddenPeekSource(of: tab) {
      showPage(ofHiddenPeek: source, in: frontSlot)                 // asked for here: its Space comes now (#101)
    }
  }

  func togglePlayback(_ tab: TabID) {
    guard let page = engine.snapshot(of: tab) else { return }
    engine.media?.setPlaying(tab, page.playback.state != .playing)
  }

  func togglePageMute(_ tab: TabID) {
    guard let page = engine.snapshot(of: tab) else { return }
    engine.setMuted(tab, muted: !page.isMuted)
  }

  private func mediaTrayMenu(for tab: TabID) -> NSMenu? {
    guard let page = engine.snapshot(of: tab) else { return nil }
    let menu = NSMenu()
    func add(_ title: String, _ action: @escaping @MainActor () -> Void) {
      let item = MediaMenuItem(title: title, run: action)
      menu.addItem(item)
    }
    if page.playback.state != .none, engine.media != nil {
      add(MediaCopy.playPause(isPlaying: page.playback.state == .playing)) { [weak self] in self?.togglePlayback(tab) }
    }
    add(page.isMuted ? "Unmute" : "Mute") { [weak self] in self?.togglePageMute(tab) }
    if let window = pictureInPicture(of: tab) {
      menu.addItem(.separator())
      add(MediaCopy.pictureInPicture(isActive: window == .active)) { [weak self] in
        self?.togglePictureInPicture(of: tab)
      }
    }
    return menu
  }

  // MARK: Picture in Picture (BH-183)

  /// Whether the video of `tab` is or can be in its own window; nil: the page has none, or the engine cannot.
  func pictureInPicture(of tab: TabID?) -> TabPlayback.PictureInPicture? {
    guard engine.media != nil, let tab, let state = engine.snapshot(of: tab)?.playback.pictureInPicture,
          state != .unavailable else { return nil }
    return state
  }

  func togglePictureInPicture(of tab: TabID) {
    guard let state = pictureInPicture(of: tab) else { return }
    engine.media?.setPictureInPicture(tab, state != .active)
  }

  /// View > Enter Picture in Picture: the page in front, an open Peek's before its source's.
  @objc public func togglePictureInPicture(_ sender: Any?) {
    if let tab = peek.tabInFront ?? currentTab { togglePictureInPicture(of: tab) }
  }

  /// Hidden while the engine has no such command.
  func validateMediaMenuItem(_ item: NSMenuItem) -> Bool? {
    guard item.action == #selector(togglePictureInPicture(_:)) else { return nil }
    item.isHidden = engine.media == nil
    let state = pictureInPicture(of: peek.tabInFront ?? currentTab)
    item.title = MediaCopy.pictureInPicture(isActive: state == .active)
    return state != nil
  }
}

/// This window's memory for the tray.
@MainActor
final class MediaTrayState {
  var rules = MediaTray()
  /// Pages with something to play or a device in use, in order of appearance.
  var pages: [TabID] = []
}

private extension TabSnapshot {
  var hasMedia: Bool { !mediaUse.isEmpty || playback.state != .none }
}

/// A menu item that runs a closure.
private final class MediaMenuItem: NSMenuItem {
  private let run: @MainActor () -> Void

  init(title: String, run: @escaping @MainActor () -> Void) {
    self.run = run
    super.init(title: title, action: #selector(chosen(_:)), keyEquivalent: "")
    target = self
  }

  @available(*, unavailable)
  required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  @MainActor @objc private func chosen(_ sender: Any?) { run() }
}
