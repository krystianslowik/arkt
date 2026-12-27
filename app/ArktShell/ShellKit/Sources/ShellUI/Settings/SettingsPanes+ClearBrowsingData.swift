import AppKit

/// Settings > Privacy and Security > Data: Clear browsing data (#637). The row shows only while the engine can clear
/// (`SettingsServices.browsingDataClearer`); until then the pane's last line says it is coming. Its caption follows
/// the clearing, which goes on when the sheet or this window closes.
extension SettingsWindowController {
  static let clearBrowsingDataCaption = "History, cookies and cached files, for a time range."
  static let clearedCaption = "Cleared just now"
  /// How long "just now" holds; the pane reads it when it shows and when the app comes back.
  static let clearedCaptionTime: TimeInterval = 60

  func clearBrowsingDataBlocks() -> [SettingsBlockView] {
    guard let clearer = services.browsingDataClearer else { return [] }
    let button = destructive(.privacy, "clearBrowsingData", "Clear...") { [weak self] in
      if let window = self?.window { clearer.showSheet(on: window) }
    }
    button.setAccessibilityLabelWithCell("Clear browsing data")
    let row = row("Clear browsing data", Self.clearBrowsingDataCaption, [button])
    clearBrowsingDataRow = row
    clearer.observe(self) { [weak self] in self?.refreshClearBrowsingDataRow() }
    refreshClearBrowsingDataRow()
    return [SettingsSectionView(title: "Data", body: SettingsGroupView([row]), note: nil)]
  }

  func refreshClearBrowsingDataRow() {
    guard let row = clearBrowsingDataRow, let clearer = services.browsingDataClearer else { return }
    let caption = switch clearer.status {
    case .clearing: ClearBrowsingDataState.clearingText
    case .failed(let kinds): ClearBrowsingDataState.failure(kinds)
    case .cleared(let date) where clearer.now().timeIntervalSince(date) < Self.clearedCaptionTime: Self.clearedCaption
    case .cleared, .idle: Self.clearBrowsingDataCaption
    }
    row.setCaption(caption)
    for case let button as NSControl in row.trailing { button.isEnabled = !clearer.isClearing }
  }
}
