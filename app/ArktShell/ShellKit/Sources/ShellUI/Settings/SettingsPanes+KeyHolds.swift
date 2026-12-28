import AppKit
import EngineAPI

/// Settings > Shortcuts > Hold a key (#561, BH-114; design/look-2027, `settings-shortcuts`): the holds, all off by
/// default. The search field finds them like the shortcuts below.
extension SettingsWindowController {
  func keyHoldBlocks() -> [SettingsBlockView] {
    let query = shortcutsSearch.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    var holds = [
      (label: "Open the command bar when I hold Command", symbol: "\u{2318}", caption: String?.none,
       control: keyHoldSwitch(\.commandHoldSwitch, "holdCommand", \.opensCommandBarOnCommandHold)),
      (label: "Search menus when I hold Control", symbol: "\u{2303}", caption: "Finds any menu command by its name.",
       control: keyHoldSwitch(\.controlHoldSwitch, "holdControl", \.searchesMenusOnControlHold)),
    ]
    if services.offersCapture {                                                     // #646
      holds.append((label: "Capture when I hold Command and Shift and drag", symbol: "\u{21E7}\u{2318}",
                    caption: "Drag on a page. The area is copied and saved when you let go.",
                    control: keyHoldSwitch(\.heldDragSwitch, "heldDrag", \.capturesOnHeldDrag)))
    }
    let name = SearchText.fold(query)
    let rows = holds.filter { name.isEmpty || SearchText.fold($0.label).contains(name) }.map { hold in
      let row = SettingsRowView(label: "\(hold.label) \(hold.symbol)", caption: hold.caption, trailing: [hold.control])
      hold.control.setAccessibilityLabelWithCell(hold.label)          // after the row, which names it with the symbol
      return row
    }
    guard !rows.isEmpty else { return [] }
    return [section("Hold a key", rows,
                    note: "Hold the key alone for a moment. Pressing another key or clicking cancels it.")]
  }

  /// Made once and kept while the search rebuilds the rows.
  private func keyHoldSwitch(_ stored: ReferenceWritableKeyPath<SettingsWindowController, SettingsSwitch?>,
                             _ name: String, _ value: ReferenceWritableKeyPath<AppSettings, Bool>) -> SettingsSwitch {
    if let existing = self[keyPath: stored] { return existing }
    let control = toggle(.shortcuts, name, on: settings[keyPath: value]) { [weak self] on in
      self?.settings[keyPath: value] = on
    }
    self[keyPath: stored] = control
    return control
  }
}
