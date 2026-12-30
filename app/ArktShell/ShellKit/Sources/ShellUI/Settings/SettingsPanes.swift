import AppKit

/// The panes' rows (docs/design/settings.md, section 2; copy from design/settings/prototype.html). Only rows that
/// work are drawn; what a pane does not have yet is one quiet line under its last group (design/look-2027/README.md,
/// group 5). There is no ad and tracker blocking row (decision 3), and no user-facing "Arc".
extension SettingsWindowController {
  func blocks(for pane: SettingsPane) -> [SettingsBlockView] {
    groups(for: pane) + (comingLaterText(in: pane).map { [SettingsComingLaterView($0)] } ?? [])
  }

  /// Without "profiles" once the engine has them (#611).
  private func comingLaterText(in pane: SettingsPane) -> String? {
    if pane == .spaces, offeredProfiles != nil { return "choosing where links open." }
    return Self.comingLater(in: pane, shown: shownEngineRows, canClearBrowsingData: services.browsingDataTarget != nil,
                            hasUpdates: services.updates != nil)
  }

  /// What `pane` does not have yet. When a feature arrives, its row appears and its words leave the line; nil: no line.
  /// `shown`: the rows the engine offers already.
  static func comingLater(in pane: SettingsPane, shown: Set<EngineRow> = [],
                          canClearBrowsingData: Bool = false, hasUpdates: Bool = false) -> String? {
    switch pane {
    case .general: hasUpdates ? "choosing what opens at launch." : "choosing what opens at launch, and automatic updates."
    case .spaces: "profiles, and choosing where links open."
    case .appearance: shown.contains(.websiteColors) ? "sound effects." : "light or dark websites, and sound effects."
    case .privacy:
      sentence([shown.contains(.thirdPartyCookies) ? nil : "tracking protection",
                shown.contains(.safeBrowsing) ? nil : "Safe Browsing",
                shown.contains(.defaultPermissions) ? nil : "default site permissions",
                canClearBrowsingData ? nil : "clearing browsing data"])
    case .advanced: "Picture in Picture when you leave a video tab, and dragging the window from a page."
    case .shortcuts, .extensions, .sites: nil
    }
  }

  /// "a, b and c."; nil when nothing is left to name.
  private static func sentence(_ parts: [String?]) -> String? {
    let words = parts.compactMap(\.self)
    guard let last = words.last else { return nil }
    guard words.count > 1 else { return last + "." }
    return words.dropLast().joined(separator: ", ") + " and " + last + "."
  }

  private func groups(for pane: SettingsPane) -> [SettingsBlockView] {
    switch pane {
    case .general: generalBlocks()
    case .spaces: spacesBlocks()
    case .appearance: appearanceBlocks()
    case .shortcuts: shortcutsBlocks()
    case .extensions: extensionsBlocks()
    case .privacy: privacyBlocks()
    case .sites: sitesBlocks()
    case .advanced: advancedBlocks()
    }
  }

  // MARK: Helpers

  func section(_ title: String?, _ rows: [SettingsBlockView], note: String? = nil) -> SettingsSectionView {
    SettingsSectionView(title: title, body: SettingsGroupView(rows), note: note)
  }

  func identify(_ view: NSView, _ pane: SettingsPane, _ setting: String) {
    let identifier = AXID.Settings.control(pane.rawValue, setting)
    if let control = view as? NSControl {
      control.setAccessibilityIdentifierWithCell(identifier)
    } else {
      view.setAccessibilityIdentifier(identifier)
    }
  }

  func toggle(_ pane: SettingsPane, _ setting: String, on: Bool,
                      change: (@MainActor (Bool) -> Void)? = nil) -> SettingsSwitch {
    let control = SettingsSwitch(frame: .zero)
    control.state = on ? .on : .off
    control.onChange = change
    identify(control, pane, setting)
    return control
  }

  func popUp(_ pane: SettingsPane, _ setting: String, _ items: [String], _ selected: String)
    -> SettingsPopUpButton {
    let control = SettingsPopUpButton(items: items, selected: selected)
    identify(control, pane, setting)
    return control
  }

  func pill(_ pane: SettingsPane, _ setting: String, _ title: String, primary: Bool = false,
            action: @escaping @MainActor () -> Void) -> ArchivePillButton {
    let button = ArchivePillButton(style: primary ? .primary : .neutral, title: title)
    button.setAccessibilityLabelWithCell(title.replacingOccurrences(of: "...", with: ""))
    let target = SettingsActionTarget(action)
    actionTargets.append(target)                 // targets are weak
    button.target = target
    button.action = #selector(SettingsActionTarget.fire(_:))
    identify(button, pane, setting)
    return button
  }

  func destructive(_ pane: SettingsPane, _ setting: String, _ title: String,
                           action: (@MainActor () -> Void)? = nil) -> ArchivePillButton {
    let button = ArchivePillButton(style: .destructive, title: title)
    if let action {
      let target = SettingsActionTarget(action)
      actionTargets.append(target)               // targets are weak
      button.target = target
      button.action = #selector(SettingsActionTarget.fire(_:))
    }
    identify(button, pane, setting)
    return button
  }

  func row(_ label: String, _ caption: String? = nil, _ controls: [NSView] = []) -> SettingsRowView {
    SettingsRowView(label: label, caption: caption, trailing: controls)
  }

  // MARK: General

  private func generalBlocks() -> [SettingsBlockView] {
    let isDefault = services.isDefaultBrowser()
    let browser = SettingsRowView(label: defaultBrowserLabel(isDefault), caption: defaultBrowserCaption(isDefault),
                                  leading: SettingsAppIcon(), leadingSize: NSSize(width: 32, height: 32),
                                  trailing: [defaultBrowserControl(isDefault)], hoverable: false)
    defaultBrowserRow = browser
    isDefaultBrowserShown = isDefault
    let peek = settings.peekLinks
    let crossSite = toggle(.general, "peekCrossSiteLinks", on: peek.opensCrossSiteLinks) { [weak self] on in
      self?.settings.peekLinks.opensCrossSiteLinks = on
    }
    let shift = toggle(.general, "peekShiftClick", on: peek.opensShiftClickedLinks) { [weak self] on in
      self?.settings.peekLinks.opensShiftClickedLinks = on
    }
    peekCrossSiteSwitch = crossSite
    peekShiftSwitch = shift
    let warnBeforeQuitting = toggle(.general, "warnBeforeQuitting", on: settings.warnsBeforeQuitting) { [weak self] on in
      self?.settings.warnsBeforeQuitting = on
    }
    warnBeforeQuittingSwitch = warnBeforeQuitting
    let blocks = [
      section("Default browser", [browser]),
      updatesSection(),                            // #126
      section("Opening and quitting", [
        row("Warn before quitting", "Asks before Arkt quits.", [warnBeforeQuitting]),
      ]),
      section("Links", [
        row(PeekLinkCopy.crossSite, PeekLinkCopy.crossSiteNote, [crossSite]),
        row(PeekLinkCopy.shiftClick, nil, [shift]),
        littleArktLookupRow(),                     // #354
        littleArktClickRow(),                      // #356
      ]),
      section("Previews", previewRows(), note: Self.previewsNote),           // #650
      section("Downloads", downloadRows(), note: Self.downloadsNote),        // #132
    ]
    return blocks.compactMap(\.self)
  }

  static let previewsNote = "Built from tabs you already have open. Nothing is fetched for a preview."

  /// One switch for each kind of site (#650, BH-030).
  private func previewRows() -> [SettingsBlockView] {
    SitePreviewKind.allCases.map { kind in
      let isOn = settings.showsSitePreviews(kind)
      let control = toggle(.general, "\(kind.rawValue)Previews", on: isOn) { [weak self] on in
        self?.settings.setShowsSitePreviews(on, kind)
      }
      previewSwitches[kind] = control
      return row(kind.title, "Pinned and Favorite \(kind.rawValue) sites", [control])
    }
  }

  private func defaultBrowserLabel(_ isDefault: Bool) -> String {
    isDefault ? "Arkt is your default browser" : "Arkt is not your default browser"
  }

  private func defaultBrowserCaption(_ isDefault: Bool) -> String {
    isDefault ? "Links you open in other apps open in Arkt." : "Links you open in other apps open in another browser."
  }

  /// Make Default (the pane's one primary) or, once Arkt is the default, the neutral Default capsule.
  private func defaultBrowserControl(_ isDefault: Bool) -> NSView {
    if isDefault {
      let seal = SettingsDefaultTag(frame: .zero)
      seal.setAccessibilityIdentifier(AXID.Settings.control("general", "defaultBrowserSeal"))
      return seal
    }
    return pill(.general, "makeDefault", "Make Default", primary: true) { [weak self] in self?.makeDefaultBrowser() }
  }

  private func makeDefaultBrowser() {
    let services = services
    pendingDefaultBrowserChange = Task { [weak self] in
      await services.makeDefaultBrowser()
      self?.refreshDefaultBrowserRow()
    }
  }

  /// Reads the default browser again (the app became active, the window opened): macOS asks in its own prompt.
  func refreshDefaultBrowserRow() {
    guard let row = defaultBrowserRow else { return }
    let isDefault = services.isDefaultBrowser()
    guard isDefault != isDefaultBrowserShown else { return }
    isDefaultBrowserShown = isDefault
    let replacement = SettingsRowView(label: defaultBrowserLabel(isDefault), caption: defaultBrowserCaption(isDefault),
                                      leading: SettingsAppIcon(), leadingSize: NSSize(width: 32, height: 32),
                                      trailing: [defaultBrowserControl(isDefault)], hoverable: false)
    guard let group = row.superview as? SettingsGroupView, let section = group.superview as? SettingsSectionView,
          let pane = paneViews(containing: section) else { return }
    let newSection = SettingsSectionView(title: "Default browser", body: SettingsGroupView([replacement]))
    pane.setBlocks(pane.blocks.map { $0 === section ? newSection : $0 })
    defaultBrowserRow = replacement
    if pane.superview != nil { layoutPane() }
    updateKeyViewLoop()
  }

  private func paneViews(containing section: SettingsSectionView) -> SettingsPaneView? {
    section.superview as? SettingsPaneView
  }

  /// Rows that follow something outside Settings: the default browser and the import's availability.
  func refreshLiveRows() {
    refreshDefaultBrowserRow()
    importButton?.isEnabled = services.canImportBrowserData()
    refreshEnginePreferences()
    refreshClearBrowsingDataRow()
    refreshUpdatesRow()                          // "today" may be yesterday by now
  }

  // MARK: Spaces and Profiles

  private func spacesBlocks() -> [SettingsBlockView] {
    if let profiles = offeredProfiles { return profilesBlocks(profiles) }        // #611
    let spaces = services.spaces()
    let spaceRows: [SettingsBlockView] = spaces.map { space in
      let row = SettingsRowView(label: space.title, caption: space.detail,
                                leading: SettingsSpaceSwatch(colors: space.gradient, icon: space.icon))
      row.setAccessibilityElement(true)
      row.setAccessibilityRole(.group)
      row.setAccessibilityLabel("\(space.title), \(space.detail)")
      row.setAccessibilityIdentifier(AXID.Settings.spaceRow(space.id.uuidString))
      return row
    }
    var blocks: [SettingsBlockView] = []
    if !spaceRows.isEmpty {
      blocks.append(section("Spaces", spaceRows, note: Self.sharedSpacesNote))
    }
    if let rows = services.archiveRows { blocks.append(section("Archive", archiveRows(rows))) }
    return blocks
  }

  /// The pop-ups' titles, shortest first (BH-081; decision on #448: all seven, Never included).
  public static let archiveAfterTitles = ["1 hour", "6 hours", "12 hours", "24 hours", "7 days", "30 days", "Never"]

  /// "Archive Today tabs after" (the Default profile, BH-080, BH-081) and "Archive Little Arkt windows after"
  /// (BH-137). Each choice applies at once. `showsTabs`: the first row; with several profiles each has its own (#611).
  func archiveRows(_ rows: SettingsArchiveRows, showsTabs: Bool = true) -> [SettingsBlockView] {
    let tabs = popUp(.spaces, "archiveTodayAfter", Self.archiveAfterTitles, rows.tabsAfter())
    tabs.onChange = { title in rows.setTabsAfter(title) }
    let littleArkt = popUp(.spaces, "archiveLittleArktAfter", Self.archiveAfterTitles, rows.littleArktAfter())
    littleArkt.onChange = { title in rows.setLittleArktAfter(title) }
    archiveTabsPopUp = tabs
    archiveLittleArktPopUp = littleArkt
    let littleArktRow = row("Archive Little Arkt windows after", nil, [littleArkt])
    guard showsTabs else { return [littleArktRow] }
    return [
      row("Archive Today tabs after", "Tabs you haven\u{2019}t looked at for this long move to the Archive.", [tabs]),
      littleArktRow,
    ]
  }

  // MARK: Appearance

  private func appearanceBlocks() -> [SettingsBlockView] {
    let toolbar = settings.toolbar
    let preview = SettingsPreviewBlock(gradient: services.spaces().first?.gradient ?? [])
    preview.preview.setShowsToolbar(toolbar.isVisible, animated: false)
    self.preview = preview.preview
    let showToolbar = toggle(.appearance, "showToolbar", on: toolbar.isVisible) { [weak self] on in
      self?.settings.toolbar.isVisible = on
    }
    let fullURL = toggle(.appearance, "showFullURL", on: toolbar.showsFullURL) { [weak self] on in
      self?.settings.toolbar.showsFullURL = on
    }
    let toolbarRow = SettingsRowView(label: "Show Toolbar", trailing: [showToolbar])
    self.toolbarRow = toolbarRow
    showToolbarRow()
    let fullURLRow = row("Show the full URL", "When off, the Toolbar shows the site\u{2019}s name only.", [fullURL])
    toolbarSwitch = showToolbar
    fullURLSwitch = fullURL
    self.fullURLRow = fullURLRow
    let navigation = settings.tabNavigation
    let favorites = toggle(.appearance, "countFavorites", on: navigation.countsFavorites) { [weak self] on in
      self?.settings.tabNavigation.countsFavorites = on
    }
    let ninth = toggle(.appearance, "ninthTab", on: navigation.ninthOpensNinth) { [weak self] on in
      self?.settings.tabNavigation.ninthOpensNinth = on
    }
    countFavoritesSwitch = favorites
    ninthTabSwitch = ninth
    let reorderHaptics = toggle(.appearance, "reorderHaptics", on: settings.playsReorderHaptics) { [weak self] on in
      self?.settings.playsReorderHaptics = on
    }
    reorderHapticsSwitch = reorderHaptics
    applyToolbarSetting(animated: false)
    return [
      SettingsSectionView(title: nil, body: SettingsGroupView([preview])),
    ] + websitesBlocks() + [
      section("Toolbar", [toolbarRow, fullURLRow]),
      section("Sidebar", [
        row("Count Favorites in Command-1 to Command-8", nil, [favorites]),
        row("Command-9 opens the ninth tab", "When off, Command-9 opens the last tab.", [ninth]),
        row("Haptic feedback when reordering tabs", nil, [reorderHaptics]),
      ]),
    ]
  }

  /// Show Toolbar and Show the full URL follow the shared setting (Settings, the View menu, Cmd-Shift-D); the full
  /// URL row is dimmed while the Toolbar is off.
  func applyToolbarSetting(animated: Bool) {
    let toolbar = settings.toolbar
    toolbarSwitch?.setOn(toolbar.isVisible, animated: animated)
    fullURLSwitch?.setOn(toolbar.showsFullURL, animated: animated)
    fullURLRow?.setDimmed(!toolbar.isVisible)
    if let preview, preview.showsToolbar != toolbar.isVisible {
      preview.setShowsToolbar(toolbar.isVisible, animated: animated)
    }
  }

  // MARK: Shortcuts

  private func shortcutsBlocks() -> [SettingsBlockView] {
    refreshShortcutCatalog()
    let search = SettingsFixedBlock(shortcutsSearch, height: SettingsMetrics.searchHeight)
    return [search] + keyHoldBlocks()
      + shortcutSectionBlocks(ShortcutCatalog.filter(shortcutSections, query: shortcutsSearch.stringValue))
      + extensionShortcutBlocks() + [shortcutsFooter()]
  }

  private func refreshShortcutCatalog() {
    shortcutSections = services.shortcutsMenu().map {
      ShortcutCatalog.sections(from: $0, includeEditableWithoutBindings: services.shortcutEditor != nil)
    } ?? []
    guard let editor = services.shortcutEditor else { return }
    let editable = Set(editor.catalog.map(\.id))
    // Model observers have no ordering guarantee: the menu's binding observer may run after this one.
    for section in shortcutSections.indices {
      for index in shortcutSections[section].entries.indices {
        let entry = shortcutSections[section].entries[index]
        guard let id = entry.actionID, editable.contains(id) else { continue }
        let binding = editor.binding(for: id)
        let current = binding.flatMap { ShortcutCatalog.entry(for: $0) }
        shortcutSections[section].entries[index].keys = current?.keys ?? []
        shortcutSections[section].entries[index].spoken = current?.spoken ?? "None"
      }
    }
  }

  private func shortcutSectionBlocks(_ sections: [ShortcutCatalog.Section]) -> [SettingsBlockView] {
    sections.map { section in
      self.section(section.title, section.entries.map { entry in
        if let id = entry.actionID, let editor = services.shortcutEditor,
           editor.catalog.contains(where: { $0.id == id }) {
          let button = shortcutRecorder(for: id, title: entry.displayTitle)
          let isChanged = editor.isChanged(id) && editor.binding(for: id) != nil
          let popUp = isChanged && editor.canChangePriority(of: id)
            ? [shortcutPriorityPopUp(for: id, title: entry.displayTitle)] : []
          let row = SettingsRowView(label: entry.title,
                                    caption: isChanged && popUp.isEmpty ? editor.fixedReason(for: id) : nil,
                                    trailing: popUp + [button])
          row.menu = button.menu
          return row
        }
        let keys = SettingsKeycapsView(keys: entry.keys, spoken: entry.spoken)
        let row = SettingsRowView(label: entry.title, caption: entry.reason,
                                  trailing: [keys] + shortcutRangeEnd(entry))
        row.setAccessibilityElement(true)
        row.setAccessibilityRole(.staticText)
        row.setAccessibilityLabel(([entry.displayTitle, entry.spoken] + [entry.reason].compactMap { $0 })
          .joined(separator: ", "))
        return row
      })
    }
  }

  /// "to" and the last keycaps of a numbered family.
  private func shortcutRangeEnd(_ entry: ShortcutCatalog.Entry) -> [NSView] {
    guard let last = entry.lastKeys else { return [] }
    let to = ShortcutRangeLabel(labelWithString: "to")
    to.font = ShellType.caption.font
    to.textColor = ShellTokens.secondaryText.resolve(window?.contentView?.archiveFlavor ?? .light).nsColor()
    return [to, SettingsKeycapsView(keys: last, spoken: "")]
  }

  private func shortcutsFooter() -> SettingsBlockView {
    let note = settingsLabel("Control-click a shortcut to choose who gets it first, Arkt or the website.", size: 12)
    note.textColor = ShellTokens.secondaryText.resolve(window?.contentView?.archiveFlavor ?? .light).nsColor()
    let reset = ArchiveLinkButton(style: .destructive, title: "Reset All Shortcuts...", fontSize: 13)
    let target = SettingsActionTarget { [weak self] in self?.askToResetShortcuts() }
    actionTargets.append(target)                 // targets are weak
    reset.target = target
    reset.action = #selector(SettingsActionTarget.fire(_:))
    identify(reset, .shortcuts, "resetAll")
    reset.isEnabled = services.shortcutEditor?.hasChanges ?? false
    reset.disabledOpacity = Float(SettingsTokens.disabledControlAlpha)
    shortcutResetAll = reset
    let holder = NSView()
    holder.addSubview(note)
    holder.addSubview(reset)
    return SettingsFixedBlock(holder, height: 34) { view, rect in
      view.frame = rect
      let resetSize = reset.intrinsicContentSize                     // its text ends where the groups' controls do
      reset.frame = NSRect(x: rect.width - 12 + reset.textInset - resetSize.width,
                           y: ((rect.height - resetSize.height) / 2).rounded(),
                           width: resetSize.width, height: resetSize.height)
      let width = max(40, reset.frame.minX - 16 - 10)
      let height = settingsTextHeight(note, width: width)
      note.frame = NSRect(x: 10, y: ((rect.height - height) / 2).rounded(), width: width, height: height)
    }
  }

  /// Sets the Shortcuts search, as typing does.
  public func setShortcutSearch(_ text: String) {
    if shortcutsSearch.stringValue != text { shortcutsSearch.stringValue = text }
    applyShortcutSearch()
  }

  func applyShortcutSearch() {
    refreshShortcutCatalog()
    guard let pane = shortcutsPaneIfBuilt, let search = pane.blocks.first, let footer = pane.blocks.last else {
      return
    }
    let found = ShortcutCatalog.filter(shortcutSections, query: shortcutsSearch.stringValue)
    let focused = window?.firstResponder as? SettingsPopUpButton
    pane.setBlocks([search] + keyHoldBlocks() + shortcutSectionBlocks(found) + extensionShortcutBlocks() + [footer])
    if let focused { keepFocus(of: focused) }
    if selectedPane == .shortcuts { layoutPane() }
    updateKeyViewLoop()
  }

  /// The titles of the Shortcuts rows shown now.
  public var visibleShortcutTitles: [String] {
    ShortcutCatalog.filter(shortcutSections, query: shortcutsSearch.stringValue).flatMap(\.entries).map(\.title)
  }

  /// The Shortcuts pane, once built (the search field sits in it).
  private var shortcutsPaneIfBuilt: SettingsPaneView? { shortcutsSearch.enclosingPane }

  // MARK: Privacy and Security

  private func privacyBlocks() -> [SettingsBlockView] {
    [passwordsSection()].compactMap { $0 } + trackingBlocks() + clearBrowsingDataBlocks() + [crashReportsSection()]
  }

  /// The list opens in a tab, where macOS asks before it shows a password (#632), and of several profiles in a Space of
  /// the one it names (#610).
  private func passwordsSection() -> SettingsSectionView? {
    guard let page = services.passwordPage(), let openInBrowser = services.openInBrowser else { return nil }
    let profile = passwordProfile, openPage = services.dataProfiles?.openPage
    shownPasswordProfile = profile
    let open = pill(.privacy, "savedPasswords", "Open") {
      if let profile, let openPage { openPage(page, profile.id) } else { openInBrowser(page) }
    }
    let list = profile.map { "Opens the \($0.name) profile\u{2019}s list" } ?? "Opens the list"
    open.setAccessibilityLabelWithCell("Open saved passwords")
    return section("Passwords", [
      row("Saved passwords", "\(list) in a tab. macOS asks before a password is shown.", [open]),
    ])
  }

  /// The Passwords section again when it would name another profile; the rest of the pane stays.
  func refreshPasswords() {
    guard let pane = builtPane(.privacy), passwordProfile != shownPasswordProfile,
          let section = passwordsSection() else { return }
    let focused = (window?.firstResponder as? NSView)?.accessibilityIdentifier()
    pane.setBlocks([section] + pane.blocks.dropFirst())
    if selectedPane == .privacy { fitWindowToPane() }
    updateKeyViewLoop()
    let button = AXID.Settings.control(SettingsPane.privacy.rawValue, "savedPasswords")
    if focused == button { window?.makeFirstResponder(Self.view(button, in: pane)) }
  }

  // MARK: Advanced

  private func advancedBlocks() -> [SettingsBlockView] {
    let services = services
    let importButton = pill(.advanced, "importBrowserData", "Import...") {
      services.importBrowserData()
    }
    self.importButton = importButton
    let reveal = pill(.advanced, "showDataFolder", "Show in Finder") { services.showDataFolder?() }
    let importRow = row("Import browser data", "Spaces, pinned tabs, folders and Favorites from another browser.",
                        [importButton])
    // After the row: a row enables the controls it holds.
    importButton.isEnabled = services.canImportBrowserData()
    let folderRow = row("Arkt\u{2019}s data folder", "The sidebar, the Archive and their backups.", [reveal])
    reveal.isEnabled = services.showDataFolder != nil
    return [
      section("Data", [importRow, folderRow]),
      section("Reset", [
        row("Reset all settings", "Your Spaces, tabs and the Archive stay as they are.",
            [destructive(.advanced, "resetAll", "Reset...") { [weak self] in self?.askToResetSettings() }]),
      ]),
    ]
  }

  // MARK: Inspection (tests)

  /// Enabled primary (mustard) actions in `pane`: at most one per surface.
  public func primaryActionCount(in pane: SettingsPane) -> Int {
    func count(_ view: NSView) -> Int {
      let own = (view as? ArchivePillButton).map { $0.style == .primary && $0.isEnabled ? 1 : 0 } ?? 0
      return own + view.subviews.map(count).reduce(0, +)
    }
    guard let view = paneContainer.subviews.first as? SettingsPaneView, view.pane == pane else { return 0 }
    return count(view)
  }

  /// Every text the shown pane and the chrome draw: labels, captions, notes, button titles, keycap names.
  public func visibleTexts() -> [String] {
    func collect(_ view: NSView) -> [String] {
      var texts: [String] = []
      switch view {
      case let field as NSSearchField: texts.append(field.placeholderAttributedString?.string ?? "")
      case let field as NSTextField: texts.append(field.stringValue)
      case let pill as ArchivePillButton: texts.append(pill.title)
      case let link as ArchiveLinkButton: texts.append(link.title)
      case let popUp as SettingsPopUpButton: texts += popUp.items
      case let row as SettingsRowView: texts.append(row.accessibilityLabel() ?? "")
      default: break
      }
      return texts.filter { !$0.isEmpty } + view.subviews.flatMap(collect)
    }
    return collect(paneContainer) + panes.map(\.label) + [titleLabel.stringValue]
  }

  /// The Appearance preview shows the Toolbar strip.
  public var appearancePreviewShowsToolbar: Bool { preview?.showsToolbar ?? false }
}

/// A closure as a target-action target.
@MainActor
final class SettingsActionTarget: NSObject {
  private let body: @MainActor () -> Void

  init(_ body: @escaping @MainActor () -> Void) { self.body = body }

  @objc func fire(_ sender: Any?) { body() }
}

extension NSView {
  /// The settings pane this view sits in.
  var enclosingPane: SettingsPaneView? {
    var view = superview
    while let current = view {
      if let pane = current as? SettingsPaneView { return pane }
      view = current.superview
    }
    return nil
  }
}
