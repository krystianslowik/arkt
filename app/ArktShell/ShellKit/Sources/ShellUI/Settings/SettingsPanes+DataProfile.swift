import AppKit
import EngineAPI

/// Which profile Settings > Extensions, its shortcuts and Sites show (#610). With two or more profiles each of them has
/// a Profile row with a pop-up, as the Library's History has: it starts at the profile of the Space in front and stays
/// until Settings closes. With one profile there is no row, and everything is Default's.
extension SettingsWindowController {
  static func profileOpeningNote(_ name: String) -> String { "Opening the \(name) profile..." }
  static func profileFailedNote(_ name: String) -> String { "The \(name) profile didn\u{2019}t open." }
  static func noSpaceNote(_ name: String) -> String { "No Space uses the \(name) profile yet." }

  /// The extensions the panes show and change; nil while the chosen profile is not open.
  var shownExtensions: (any EngineExtensions)? {
    guard let data = choosableProfiles else { return services.extensions }
    return services.extensions == nil ? nil : data.extensions(profileChoice.chosen)
  }

  var shownSiteSettings: (any EngineSiteSettings)? {
    guard let data = choosableProfiles else { return services.siteSettings }
    return services.siteSettings == nil ? nil : data.siteSettings(profileChoice.chosen)
  }

  private var choosableProfiles: SettingsDataProfiles? { profileChoice.profiles.isEmpty ? nil : services.dataProfiles }

  private func listedProfiles() -> [HistoryProfile] {
    let all = services.dataProfiles?.all() ?? []
    return all.count > 1 ? all : []
  }

  // MARK: Choosing

  /// The window opens: on `profile`, else on the one of the Space in front.
  func beginProfileChoice(_ profile: EngineProfileID?) {
    guard let data = services.dataProfiles else { return }
    profileChoice.profiles = listedProfiles()
    setChosenProfile(profile ?? data.front())
    profileChoice.observation = data.observe { [weak self] in self?.profilesDidChange() }
  }

  func endProfileChoice() {
    profileChoice.observation?.cancel()
    profileChoice.observation = nil
    profileChoice.opening = nil
  }

  /// Shows `profile` in the three panes; nothing of the one before stays, neither a question nor a load under way.
  func chooseProfile(_ profile: EngineProfileID) {
    guard profile != profileChoice.chosen else { return }
    setChosenProfile(profile)
    drawChosenProfile()
  }

  private func setChosenProfile(_ profile: EngineProfileID) {
    let chosen = profileChoice.profiles.contains { $0.id == profile } ? profile : .default
    profileChoice.opening = nil
    if chosen != profileChoice.chosen {
      cancelShortcutRecording()
      stopObservingInstalledExtensions()
      forgetExtensionShortcuts()
      profileChoice.chosen = chosen
    }
    guard let data = choosableProfiles, !data.isOpen(chosen) else { return }
    let opening = UUID()
    profileChoice.opening = opening
    Task { [weak self] in
      _ = await data.open(chosen)
      guard let self, self.profileChoice.opening == opening else { return }
      self.profileChoice.opening = nil
      self.drawChosenProfile()
      if let failure = self.unopenedProfileNote() { self.announce(failure) }
    }
  }

  /// Try Again: the button goes while the profile opens, so the keyboard moves to the pop-up above it.
  private func retryProfile(_ pane: SettingsPane) {
    let button = (window?.firstResponder as? NSView)?.accessibilityIdentifier()
    let hadFocus = button == AXID.Settings.control(pane.rawValue, "retryProfile")
    setChosenProfile(profileChoice.chosen)
    drawChosenProfile()
    guard hadFocus, let built = builtPane(pane) else { return }
    window?.makeFirstResponder(Self.view(AXID.Settings.control(pane.rawValue, "profile"), in: built))
  }

  /// A profile was added, renamed or deleted. A deleted one gives way to Default.
  private func profilesDidChange() {
    refreshPasswords()
    let profiles = listedProfiles()
    guard profiles != profileChoice.profiles else { return }
    profileChoice.profiles = profiles
    if profileChoice.chosen != .default, !profiles.contains(where: { $0.id == profileChoice.chosen }) {
      setChosenProfile(.default)
    }
    drawChosenProfile()
  }

  /// The panes that are built follow, with the keyboard focus on the same control.
  private func drawChosenProfile() {
    let focused = (window?.firstResponder as? NSView)?.accessibilityIdentifier()
    observeInstalledExtensions()
    observeExtensionShortcuts()
    refreshExtensionsPane()
    builtPane(.sites)?.setBlocks(sitesBlocks())
    applyShortcutSearch()
    if selectedPane == .sites || selectedPane == .extensions { fitWindowToPane() }
    updateKeyViewLoop()
    if let focused, !focused.isEmpty, window?.firstResponder === window, let pane = builtPane(selectedPane),
       let view = Self.view(focused, in: pane) { window?.makeFirstResponder(view) }
  }

  // MARK: Drawing

  /// The Profile row of `pane`; nil with one profile.
  func profileRow(_ pane: SettingsPane) -> SettingsRowView? {
    let choice = profileChoice
    guard !choice.profiles.isEmpty else { return nil }
    let picker = popUp(pane, "profile", choice.profiles.map(\.name), choice.name)
    picker.maximumWidth = Self.pickerWidth
    picker.toolTip = choice.name
    picker.setAccessibilityLabelWithCell("Profile")
    picker.onChange = { [weak self] name in
      guard let id = choice.profiles.first(where: { $0.name == name })?.id else { return }
      // Once the menu is closed: the pop-up goes with the pane's rows.
      RunLoop.main.perform(inModes: [.default]) { MainActor.assumeIsolated { self?.chooseProfile(id) } }
    }
    return SettingsRowView(label: "Profile", trailing: [picker])
  }

  /// What stands in place of the content while the chosen profile is not open; nil when it is.
  func unopenedProfileNote() -> String? {
    guard let data = choosableProfiles, !data.isOpen(profileChoice.chosen) else { return nil }
    let name = profileChoice.name
    return profileChoice.opening == nil ? Self.profileFailedNote(name) : Self.profileOpeningNote(name)
  }

  /// That note as a block, with Try Again once the profile did not open.
  func unopenedProfileBlock(_ pane: SettingsPane) -> SettingsBlockView? {
    guard let note = unopenedProfileNote() else { return nil }
    guard profileChoice.opening == nil else { return SiteSettingsNoteView(note) }
    let button = pill(pane, "retryProfile", "Try Again") { [weak self] in self?.retryProfile(pane) }
    button.setAccessibilityLabelWithCell("Try Again, \(profileChoice.name) profile")
    return SiteSettingsNoteView(note, button: button)
  }

  // MARK: The password page

  /// The profile whose passwords Settings opens: that of the Space in front of the window it was asked from. Nil with one
  /// profile.
  var passwordProfile: HistoryProfile? {
    guard let front = services.dataProfiles?.front() else { return nil }
    return listedProfiles().first { $0.id == front }
  }

  // MARK: Pages of the profile

  /// Why no page of the chosen profile can open; nil when one can.
  var reasonForNoPage: String? {
    guard let data = choosableProfiles, !data.hasSpace(profileChoice.chosen) else { return nil }
    return Self.noSpaceNote(profileChoice.name)
  }

  /// The engine opens the options in its last active window, so a Space of the profile comes to the front first.
  func openExtensionOptions(_ extensionID: String) {
    guard reasonForNoPage == nil else { return }
    if let data = choosableProfiles { _ = data.showSpace(profileChoice.chosen) }
    shownExtensions?.openExtensionOptionsPage(extensionID)
  }

  /// The same for the report page of the Web Store. Without a Space the extension goes, and nothing is reported.
  func uninstallExtension(_ extensionID: String, reportAbuse: Bool) {
    let reports = reportAbuse && reasonForNoPage == nil
    let window = reports ? choosableProfiles?.showSpace(profileChoice.chosen) : nil
    shownExtensions?.uninstallExtension(extensionID, reportAbuse: reports, in: window)
  }

  func openWebStore() {
    guard let data = choosableProfiles else {
      services.openWebStore?()
      return
    }
    data.openPage(OnboardingController.Options.chromeWebStore, profileChoice.chosen)
  }

  func openExtensionsPage(_ url: URL) {
    guard let data = choosableProfiles else {
      services.openInBrowser?(url)
      return
    }
    data.openPage(url, profileChoice.chosen)
  }
}
