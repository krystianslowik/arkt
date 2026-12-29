import AppKit
import EngineAPI

/// The engine half of the previews of pinned sites and Favorites (#650, design/previews/README.md).
extension ShellWindowController {
  func wireSitePreview() {
    let preview = sidebarController.sitePreview
    preview.subject = { [weak self] node in self?.previewSubject(node) }
    preview.read = { [weak self] subject in
      guard let engine = self?.engine, let script = subject.site.script else { return nil }
      return await engine.readPage(of: subject.tab, script: script, onHost: subject.site.host)
    }
    preview.picture = { [weak self] subject in
      // Twice the picture's 320 by 200 points. A hidden tab's is its last drawn frame.
      let request = PageImageRequest(maxPixelSize: PixelSize(width: 640, height: 800), maxBytes: nil)
      guard let page = await self?.engine.pageImage(of: subject.tab, request), !Task.isCancelled else { return nil }
      return await LittleArktSnapshot.decode(page)
    }
    preview.isOnScreen = { [weak self] subject in
      guard let self else { return false }
      return self.currentTab == subject.tab || self.visibleNodes.contains { self.engineTab(of: $0) == subject.tab }
    }
    preview.onOpen = { [weak self] node, url in
      guard let self else { return }
      self.activate(node: node)
      guard let tab = self.engineTab(of: node) else { return }
      if let url, self.engine.snapshot(of: tab)?.url != url { self.engine.navigate(tab, to: url) }
      self.engine.focusPage(of: tab)
    }
    // Cmd-S, the edge drag or a toast: the card does not stay beside a sidebar that went.
    let previous = rootView.onSidebarVisibilityChange
    rootView.onSidebarVisibilityChange = { [weak preview] visible in
      previous?(visible)
      preview?.hide(animated: false)
    }
    // A hover-revealed sidebar stays out while the card points into it, as for Edit Pin (#363).
    preview.onChange = { [weak self] shown in self?.rootView.sidebarOverlay.isHeldOpen = shown }
  }

  /// A pinned tab or Favorite whose open page is a supported site, unless its kind is switched off. Never in a private
  /// window. The page's own address counts, not the saved one: a pin that went elsewhere has no preview.
  func previewSubject(_ node: NodeID) -> SitePreviewController.Subject? {
    // Edit Pin and the theme creator stand in the same place and hold the hidden sidebar out themselves.
    guard sidebarController.editPin == nil, sidebarController.themeCreator == nil else { return nil }
    guard !isPrivateWindow, onboarding == nil, case .tab? = sidebar.node(node), let tab = engineTab(of: node) else {
      return nil
    }
    switch sidebar.section(containing: node) {
    case .favorites?, .pinned?: break
    default: return nil
    }
    guard let page = engine.snapshot(of: tab)?.url, let site = SitePreviewSite.site(of: page, in: previewSites),
          showsSitePreviews(site.kind) else { return nil }
    return .init(site: site, tab: tab)
  }

  /// A kind switched off in Settings takes its card with it.
  public func sitePreviewSettingsDidChange() {
    sidebarController.sitePreview.recheck()
  }

  /// View > Show Preview, Opt-Cmd-P: the preview of the row or tile with the keyboard focus.
  @objc public func showSitePreview(_ sender: Any?) {
    guard let node = sidebarController.keyboardFocusedNode else { return }
    sidebarController.sitePreview.showWithKeyboard(node)
  }

  func validateSitePreviewMenuItem(_ item: NSMenuItem) -> Bool? {
    guard item.action == #selector(showSitePreview(_:)) else { return nil }
    return sidebarController.keyboardFocusedNode.flatMap { previewSubject($0) } != nil
  }
}
