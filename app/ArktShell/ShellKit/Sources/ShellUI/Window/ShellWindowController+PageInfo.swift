import AppKit
import EngineAPI

// The page info panel (#582): the address pill's site glyph opens it for the current tab. Only for an engine with page
// info (`EngineClient.siteSettings`); without one the pills show no glyph and nothing opens.
extension ShellWindowController {
  func makePageInfoPanel() -> PageInfoPanelController {
    let panel = PageInfoPanelController { [weak self] in self?.engine.siteSettings }
    panel.onReturnFocus = { [weak self] in self?.returnFocusToPage() }
    panel.isReadOnly = { [weak self] in self?.isPrivateWindow ?? false }          // until #557
    return panel
  }

  /// The site glyph of both address bars follows the current tab's page info, and an open panel follows the page.
  /// While a Peek shows its own address, or for a page of the browser itself, the pills stay inert.
  func refreshPageInfo() {
    let info = peek.addressOverride == nil ? currentTab.flatMap { engine.siteSettings?.pageInfo(of: $0) } : nil
    let pill = PageInfoModel.pill(for: info)
    for bar in [urlBar, rootView.card.toolbar.urlBar] {
      bar.siteDescription = pill?.description
      bar.siteSymbol = pill?.symbol
    }
    refreshAddressMediaUse()                                        // #117
    refreshPaneSiteGlyphs()                                         // #698: inert while a Peek shows, as these are
    pageInfo.pageDidChange(currentTab: info == nil ? nil : currentTab)
    refreshBoosts()                                                 // #645: the same page, the same Peek
  }

  /// The glyph of `bar` was pressed: the panel for the current tab opens below it, or closes.
  func toggleSiteControls(from bar: URLBarView) {
    guard let tab = currentTab, bar.siteSymbol != nil else { return }
    splitState.pageInfoCard = nil                                   // not from a pane Toolbar (#698)
    pageInfo.toggle(for: tab, anchoredTo: bar)
  }

  /// An infobar of `tab` asked for its page info (#931): the panel opens from the address bar that shows the tab, or
  /// closes. Without such a bar (the sidebar and the Toolbar hidden, a Peek) the engine's settings for the site open.
  func showSiteControls(of tab: TabID) {
    if let index = splitState.panes.firstIndex(where: { engineTab(of: $0) == tab }), splitState.split != nil,
       peek.addressOverride == nil {
      if toolbarSetting.isVisible, rootView.split.paneCards.indices.contains(index) {
        return toggleSiteControls(fromPane: index, bar: rootView.split.paneCards[index].toolbar.urlBar)
      }
      _ = focusPaneForToolbar(index)
    }
    let bar = toolbarSetting.isVisible && splitState.split == nil ? rootView.card.toolbar.urlBar
      : isSidebarVisible ? urlBar : nil
    guard peek.addressOverride == nil, tab == currentTab, let bar, bar.siteSymbol != nil else {
      engine.openSiteSettings(of: tab)
      return
    }
    toggleSiteControls(from: bar)
  }
}

extension EngineClient {
  /// Opens the engine's settings for the site of `tab`, where a window has no page info panel for it.
  func openSiteSettings(of tab: TabID) {
    guard let settings = siteSettings, let info = settings.pageInfo(of: tab), info.hasSiteSettings else { return }
    settings.openSiteSettings(forOrigin: info.origin, from: tab)
  }
}
