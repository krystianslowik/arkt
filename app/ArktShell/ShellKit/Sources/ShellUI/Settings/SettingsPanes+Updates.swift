import AppKit

/// Settings > General > Updates (#126): the switch for automatic updates, and a row that says what the updater does and
/// offers the one thing to do about it. Arkt > Check for Updates... is answered here too.
extension SettingsWindowController {
  func updatesSection() -> SettingsSectionView? {
    guard let updates = services.updates else { return nil }
    let control = toggle(.general, "updateAutomatically", on: updates.checksAutomatically) { [weak updates] on in
      updates?.checksAutomatically = on
    }
    updatesSwitch = control
    let button = pill(.general, "updateAction", UpdateRow.Action.check.title) { [weak self] in self?.updateButtonPressed() }
    updatesButton = button
    let content = updates.row
    let status = row(content.label, content.caption, [button])
    updatesRow = status
    show(content, in: status, button)
    updates.onRowChange = { [weak self] in self?.refreshUpdatesRow() }
    return section("Updates", [
      row("Update Arkt automatically", "Downloads new versions and installs them when you quit.", [control]),
      status,
    ])
  }

  func refreshUpdatesRow() {
    guard let updates = services.updates, let row = updatesRow, let button = updatesButton else { return }
    show(updates.row, in: row, button)
    guard row.enclosingPane?.superview != nil else { return }
    layoutPane()
    updateKeyViewLoop()
  }

  /// In place: a row of its own for each state would take the focus from the button that was just pressed.
  private func show(_ content: UpdateRow, in row: SettingsRowView, _ button: ArchivePillButton) {
    row.setLabel(content.label)
    row.setCaption(content.caption)
    let title = (content.action ?? .check).title
    if button.title != title {
      button.title = title
      button.setAccessibilityLabelWithCell(title)
      row.needsLayout = true
    }
    if (content.action == nil) != row.trailing.isEmpty { row.setTrailing(content.action == nil ? [] : [button]) }
    button.disabledOpacity = Float(SettingsTokens.disabledControlAlpha)
    button.isEnabled = content.isEnabled
  }

  private func updateButtonPressed() {
    guard let updates = services.updates, let window else { return }
    switch updates.row.action {
    case .check: updates.check()
    case .restart: services.restartToUpdate(window)
    case .openDownloadPage: services.openInBrowser?(UpdateCenter.downloadPage)
    case nil: break
    }
  }

  /// Reset all settings: automatic again.
  func resetUpdates() {
    services.updates?.checksAutomatically = true
    updatesSwitch?.setOn(true, animated: true)
  }
}
