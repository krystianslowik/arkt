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
    view.onResetSite = { [weak self] site in self?.askToResetSite(site) }
    if let onNextTurn = siteChangesOnNextTurn { view.onNextTurn = onNextTurn }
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

  /// What Reset Site asks, in the words of the site panel's question (#651, #1252).
  /// TODO(#1252): take the panel's own text once it is in main; it also names Auto Picture in Picture.
  /// A very long name loses its start: the end says whose site it is ("bank.example.long.evil.example").
  static func resetSiteContent(name: String) -> DialogContent {
    let limit = 80
    let scheme = name.range(of: "://").map { String(name[..<$0.upperBound]) } ?? ""
    let shown = name.count > limit ? "\(scheme)\u{2026}\(name.dropFirst(scheme.count).suffix(limit))" : name
    return DialogContent(title: "Reset settings for \(shown)?",
                         paragraphs: [.init("Permissions go back to their defaults. Cookies and site data stay.",
                                            secondary: true)],
                         primaryTitle: "Reset Site", cancelTitle: "Cancel", defaultButton: .none, isDestructive: true,
                         width: resetSettingsWidth)
  }

  /// Reset Site...: asks on the Settings window. Focus starts on Cancel, and Return resets nothing.
  func askToResetSite(_ site: SiteSettingsModel.Site) {
    guard resetSheet == nil, let window, let view = siteSettingsView else { return }
    let sheet = DialogSheet(content: Self.resetSiteContent(name: site.name))
    sheet.view.primaryButton.setAccessibilityIdentifierWithCell(AXID.Settings.resetSiteConfirm)
    sheet.onAnswer = { [weak self, weak view] answer in
      self?.resetSheet = nil
      if answer == .primary { view?.reset(site) }
    }
    resetSheet = sheet
    sheet.begin(on: window)
  }
}
