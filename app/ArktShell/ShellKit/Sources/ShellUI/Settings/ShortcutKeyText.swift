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
  /// The key a text names for a command, looked up by its id; nil when it has none, a saved but Unavailable one
  /// included. The source is always the shortcut editor's model: `editor`, or the one bound to `menu`. A menu without
  /// one (tests) answers with its own keys.
  static func keyText(for id: ShortcutActionID, in menu: NSMenu? = NSApp?.mainMenu,
                      editor: ShortcutEditorModel? = nil) -> ShortcutKeyText? {
    let binding: ShortcutBinding? = if let model = editor ?? menu.flatMap(boundModel(of:)) {
      model.binding(for: id)
    } else {
      menu.flatMap { definitions(from: $0).first { $0.id == id }?.defaultBinding }
    }
    return binding.flatMap(ShortcutKeyText.init)
  }
}
