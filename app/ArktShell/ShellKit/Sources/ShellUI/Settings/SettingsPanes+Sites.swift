import AppKit
import EngineAPI

/// Settings > Sites (#133, #629; `design/site-settings`, direction A, which is a proposal): what a site may do when it
/// has no setting of its own, then the list of sites that have one. The two know nothing of their place; this file puts
/// them into the pane. Each shows only while the engine offers it, and the pane only with at least one of them.
extension SettingsWindowController {
  static func offersSites(_ services: SettingsServices) -> Bool {
    services.siteSettings?.changesSitesWithoutTab == true || offersDefaultPermissions(services)
  }

  func sitesBlocks() -> [SettingsBlockView] { defaultPermissionBlocks() + siteListBlocks() }

  private func siteListBlocks() -> [SettingsBlockView] {
    guard services.siteSettings?.changesSitesWithoutTab == true else { return [] }
    let picker = profileRow(.sites).map { [SettingsSectionView(title: nil, body: SettingsGroupView([$0]))] } ?? []
    guard let engine = shownSiteSettings else {
      siteSettingsView = nil
      return picker + (unopenedProfileNote().map { [SiteSettingsNoteView($0)] } ?? [])
    }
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
    return picker + [view]
  }

  /// Settings > Sites with only the sites that match `host`; does nothing while the pane is not offered.
  public func show(sitesMatching host: String) {
    guard panes.contains(.sites) else { return }
    show(pane: .sites)
    siteSettingsView?.setSearch(host)
  }

  /// What Reset Site asks, in the words of the site panel's question (#651). A very long name keeps its domain
  /// (`SiteText`), its scheme and its port.
  static func resetSiteContent(for site: SiteSettingsModel.Site) -> DialogContent {
    let name = SiteText(hostOrAddress: site.name).fitted(keepsScheme: true) {
      $0.count <= PageInfoMetrics.questionHostLimit
    }
    let text = PageInfoModel.resetText(hasAutoPictureInPicture: site.autoPictureInPicture != nil)
    return DialogContent(title: "Reset settings for \(name)?",
                         paragraphs: [.init(text, secondary: true)],
                         primaryTitle: "Reset Site", cancelTitle: "Cancel", defaultButton: .none, isDestructive: true,
                         width: resetSettingsWidth)
  }

  /// Reset Site...: asks on the Settings window. Focus starts on Cancel, and Return resets nothing.
  func askToResetSite(_ site: SiteSettingsModel.Site) {
    guard resetSheet == nil, let window, let view = siteSettingsView else { return }
    let sheet = DialogSheet(content: Self.resetSiteContent(for: site))
    sheet.view.primaryButton.setAccessibilityIdentifierWithCell(AXID.Settings.resetSiteConfirm)
    sheet.onAnswer = { [weak self, weak view] answer in
      self?.resetSheet = nil
      if answer == .primary { view?.reset(site) }
    }
    resetSheet = sheet
    sheet.begin(on: window)
  }
}
