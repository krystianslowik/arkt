import AppKit

/// A command's current key in the forms a text needs (#1021). There is none for a command without a key.
struct ShortcutKeyText: Equatable, Sendable {
  /// One string per keycap, in the menu's order: Control, Option, Shift, Command, then the key.
  let keys: [String]
  /// As VoiceOver reads it: "Shift Command C", "Command Comma".
  let spoken: String
  /// As a sentence names it: "Shift-Command-C", "Option-Command-Right Arrow".
  let hyphenated: String

  /// As a menu shows it.
  var glyphs: String { keys.joined() }

  @MainActor
  init?(_ binding: ShortcutBinding) {
    guard let entry = ShortcutCatalog.entry(for: binding) else { return nil }
    keys = entry.keys
    spoken = ShortcutCatalog.words(for: binding)
    // Hyphens between the modifiers and the key, not inside "Right Arrow".
    hyphenated = spoken.split(separator: " ", maxSplits: entry.keys.count - 1).joined(separator: "-")
  }
}

extension ShortcutCatalog {
  /// A command's current key, looked up by its id; nil when it has none, a saved but Unavailable one included. The
  /// source is always the shortcut editor's model: `editor`, or the one bound to `menu`. A menu without one (tests)
  /// answers with its own keys.
  static func binding(for id: ShortcutActionID, in menu: NSMenu? = NSApp?.mainMenu,
                      editor: ShortcutEditorModel? = nil) -> ShortcutBinding? {
    if let model = editor ?? menu.flatMap(boundModel(of:)) { return model.binding(for: id) }
    return menu.flatMap { definitions(from: $0).first { $0.id == id }?.defaultBinding }
  }

  /// `binding(for:in:editor:)` as a menu item holds it (`ShortcutEditorModel.menuBinding(for:)`).
  static func menuBinding(for id: ShortcutActionID, in menu: NSMenu? = NSApp?.mainMenu) -> ShortcutBinding? {
    if let model = menu.flatMap(boundModel(of:)) { return model.menuBinding(for: id) }
    return binding(for: id, in: menu)
  }

  /// `binding(for:in:editor:)` as a text names it.
  static func keyText(for id: ShortcutActionID, in menu: NSMenu? = NSApp?.mainMenu,
                      editor: ShortcutEditorModel? = nil) -> ShortcutKeyText? {
    binding(for: id, in: menu, editor: editor).flatMap(ShortcutKeyText.init)
  }
}
