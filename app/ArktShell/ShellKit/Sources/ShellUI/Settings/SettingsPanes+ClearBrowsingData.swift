import AppKit

/// Settings > Privacy and Security > Data: Clear browsing data (#637). The row shows only while the engine can clear
/// (`SettingsServices.clearBrowsingData`); until then the pane's last line says it is coming.
extension SettingsWindowController {
  static let clearBrowsingDataCaption = "History, cookies and cached files, for a time range."
  static let clearedCaption = "Cleared just now"
  /// How long "just now" holds; the pane reads it when it shows and when the app comes back.
  static let clearedCaptionTime: TimeInterval = 60

  func clearBrowsingDataBlocks() -> [SettingsBlockView] {
    guard let clear = services.clearBrowsingData else { return [] }
    let button = destructive(.privacy, "clearBrowsingData", "Clear...") { [weak self] in
      guard let self, let window else { return }
      clear(window) { [weak self] _ in self?.showCleared() }
    }
    button.setAccessibilityLabelWithCell("Clear browsing data")
    let row = row("Clear browsing data", Self.clearBrowsingDataCaption, [button])
    clearBrowsingDataRow = row
    return [SettingsSectionView(title: "Data", body: SettingsGroupView([row]), note: nil)]
  }

  private func showCleared() {
    browsingDataClearedAt = clock()
    refreshClearBrowsingDataRow()
  }

  func refreshClearBrowsingDataRow() {
    let isRecent = browsingDataClearedAt.map { clock().timeIntervalSince($0) < Self.clearedCaptionTime } ?? false
    clearBrowsingDataRow?.setCaption(isRecent ? Self.clearedCaption : Self.clearBrowsingDataCaption)
  }
}
