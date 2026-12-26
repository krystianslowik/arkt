import AppKit
import EngineAPI

/// Settings > Sites (#133, #629; `design/site-settings`): the list of sites with permissions of their own. The view
/// knows nothing of its place; this file puts it into its pane. The pane shows only while the engine can change a site
/// that is not open in a tab (`EngineSiteSettings.changesSitesWithoutTab`).
extension SettingsWindowController {
  func sitesBlocks() -> [SettingsBlockView] {
    guard let engine = services.siteSettings else { return [] }
    let view = SiteSettingsView(engine: engine)
    view.onChange = { [weak self, weak view] change in
      guard let self, view?.enclosingPane === self.paneContainer.subviews.first else { return }
      // As in the Shortcuts search, typing never moves the window's edge.
      switch change {
      case .rowsOpenedOrClosed: self.fitWindowToPane()
      case .rowsFiltered: self.layoutPane()
      }
      self.updateKeyViewLoop()
    }
    view.onResetAll = { [weak self] in self?.askToResetSites() }
    view.onEscape = { [weak self] in self?.cancelOperation(nil) }
    view.announce = { [weak self] in self?.announce($0) }
    siteSettingsView = view
    return [view]
  }

  /// Settings > Sites with only the sites that match `host`; does nothing while the pane is not offered.
  public func show(sitesMatching host: String) {
    guard panes.contains(.sites) else { return }
    show(pane: .sites)
    siteSettingsView?.setSearch(host)
  }

  static func resetSitesContent(count: Int) -> DialogContent {
    DialogContent(title: "Reset permissions for all sites?",
                  paragraphs: [.init(SiteSettingsModel.resetAllText(count: count))],
                  primaryTitle: "Reset All", cancelTitle: "Cancel", defaultButton: .none, isDestructive: true,
                  primaryHelp: "Puts the permissions of every site back to your general settings",
                  width: resetSettingsWidth)
  }

  /// Reset All...: asks on the Settings window. Focus starts on Cancel, and Return resets nothing.
  func askToResetSites() {
    guard resetSheet == nil, let window, let view = siteSettingsView else { return }
    let count = view.model.resettableCount
    guard count > 0 else { return view.refresh() }           // reset elsewhere since the list was drawn
    let sheet = DialogSheet(content: Self.resetSitesContent(count: count))
    sheet.view.primaryButton.setAccessibilityIdentifierWithCell(AXID.Settings.resetSitesConfirm)
    sheet.onAnswer = { [weak self, weak view] answer in
      self?.resetSheet = nil
      if answer == .primary { view?.resetAll() }
    }
    resetSheet = sheet
    sheet.begin(on: window)
  }
}
