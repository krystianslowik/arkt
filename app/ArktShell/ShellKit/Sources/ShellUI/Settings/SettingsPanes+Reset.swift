import AppKit

/// Settings > Advanced > Reset all settings (#617; docs/design/settings.md, section 3): the red Reset... link opens the
/// shared dialog sheet on the Settings window (alerts design 3.1 to 3.3). Focus starts on Cancel, the destructive
/// Reset Settings has no Return key, and Escape cancels. Reset Settings returns every preference to its default
/// (`AppSettings.resetToDefaults`), the archive rows through the app and the engine's own (#616, #629) through the
/// engine; Spaces, tabs, history, the Archive, extensions, profiles and what one site may do are not settings and are
/// not touched.
extension SettingsWindowController {
  static let resetSettingsWidth: CGFloat = 400

  /// The sheet's content: the row's caption as the reassurance, "Reset Settings" as the destructive answer.
  static var resetSettingsContent: DialogContent {
    DialogContent(title: "Reset all settings?",
                  paragraphs: [.init("Every setting returns to its default. Your Spaces, tabs and archived items "
                    + "stay as they are.")],
                  primaryTitle: "Reset Settings", cancelTitle: "Cancel", defaultButton: .none, isDestructive: true,
                  primaryHelp: "Returns every setting to its default", width: resetSettingsWidth)
  }

  /// Reset...: shows the confirmation on the Settings window; one at a time.
  func askToResetSettings() {
    guard resetSheet == nil, let window else { return }
    let sheet = DialogSheet(content: Self.resetSettingsContent)
    sheet.view.primaryButton.setAccessibilityIdentifierWithCell(AXID.Settings.resetConfirm)
    sheet.onAnswer = { [weak self] answer in
      self?.resetSheet = nil
      if answer == .primary { self?.resetSettings() }
    }
    resetSheet = sheet
    sheet.begin(on: window)
  }

  /// Every preference back to its default; the shown controls follow (the switches through the observers, the
  /// archive pop-ups here, since their values live in the app).
  func resetSettings() {
    settings.resetToDefaults()
    resetEnginePreferences()
    resetUpdates()
    guard let rows = services.archiveRows else { return }
    rows.reset()
    archiveTabsPopUp?.show(rows.tabsAfter())
    archiveLittleArktPopUp?.show(rows.littleArktAfter())
    refreshProfilesPane()                         // each profile's own time (#611)
  }

  /// Settings > Shortcuts > Reset All Shortcuts... (maintainer decision 2026-11-16): asks first on the same sheet;
  /// Cancel is the default answer and Escape's.
  /// `leavesExtensions`: an extension uses the default of a changed command, so not every shortcut returns.
  static func resetShortcutsContent(leavesExtensions: Bool) -> DialogContent {
    DialogContent(title: leavesExtensions ? "Reset shortcuts to their defaults?"
                    : "Reset all shortcuts to their defaults?",
                  paragraphs: [.init(leavesExtensions
                    ? "Shortcuts you changed or cleared return to their defaults. Shortcuts used by extensions are left "
                      + "alone."
                    : "Every shortcut you changed or cleared returns to its default.")],
                  primaryTitle: "Reset All", cancelTitle: "Cancel", defaultButton: .cancel, isDestructive: true,
                  primaryHelp: leavesExtensions ? "Returns shortcuts to their defaults, except those extensions use"
                    : "Returns every shortcut to its default", width: resetSettingsWidth)
  }

  func askToResetShortcuts() {
    guard resetSheet == nil, let window, let editor = services.shortcutEditor else { return }
    cancelShortcutRecording()
    let sheet = DialogSheet(content: Self.resetShortcutsContent(leavesExtensions: !editor.extensionHeldDefaults.isEmpty))
    sheet.view.primaryButton.setAccessibilityIdentifierWithCell(AXID.Settings.resetShortcutsConfirm)
    sheet.onAnswer = { [weak self] answer in
      self?.resetSheet = nil
      guard answer == .primary, let self else { return }
      let kept = editor.resetAll()
      self.cancelShortcutRecording()
      self.showShortcutsNotReset(kept)
    }
    resetSheet = sheet
    sheet.begin(on: window)
  }
}
