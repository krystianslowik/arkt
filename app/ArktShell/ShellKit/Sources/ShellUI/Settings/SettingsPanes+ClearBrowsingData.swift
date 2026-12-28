import AppKit

/// Settings > Privacy and Security > Data: Clear browsing data (#637). The row shows only while the engine can clear
/// (`SettingsServices.browsingDataTarget`); until then the pane's last line says it is coming. It clears the profile of
/// the Space in front, which the sheet names. Its caption follows that profile's clearing, which goes on when the sheet
/// or this window closes.
extension SettingsWindowController {
  static let clearBrowsingDataCaption = "History, cookies and cached files, for a time range."
  static let clearedCaption = "Cleared just now"
  /// How long "just now" holds; the pane reads it when it shows and when the app comes back.
  static let clearedCaptionTime: TimeInterval = 60

  func clearBrowsingDataBlocks() -> [SettingsBlockView] {
    guard services.browsingDataTarget != nil else { return [] }
    let button = destructive(.privacy, "clearBrowsingData", "Clear...") { [weak self] in
      guard let self, let window, let target = services.browsingDataTarget?() else { return }
      target.clearer?.showSheet(on: window, profileName: target.profileName)
    }
    button.setAccessibilityLabelWithCell("Clear browsing data")
    let row = row("Clear browsing data", Self.clearBrowsingDataCaption, [button])
    clearBrowsingDataRow = row
    refreshClearBrowsingDataRow()
    return [SettingsSectionView(title: "Data", body: SettingsGroupView([row]), note: nil)]
  }

  func refreshClearBrowsingDataRow() {
    guard let row = clearBrowsingDataRow, let target = services.browsingDataTarget?() else { return }
    let clearer = target.clearer
    clearer?.observe(self) { [weak self] in self?.refreshClearBrowsingDataRow() }
    let caption = switch clearer?.status ?? .idle {
    case .clearing: ClearBrowsingDataState.clearingText
    case .failed(let kinds): ClearBrowsingDataState.failure(kinds)
    case .cleared(let date) where (clearer?.now() ?? .now).timeIntervalSince(date) < Self.clearedCaptionTime:
      Self.clearedCaption
    case .cleared, .idle: Self.clearBrowsingDataCaption
    }
    row.setCaption(caption)
    for case let button as NSControl in row.trailing { button.isEnabled = clearer?.isClearing == false }
  }
}
