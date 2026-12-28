import AppKit

/// Fn-F enters and leaves full screen, as Ctrl-Cmd-F does (KB-052). A window takes it before its page, which would type
/// an "f".
enum FullScreenKey {
  /// The key that types "f", wherever the layout has it; on a layout without Latin letters the US place of F.
  @MainActor
  static func matches(_ event: NSEvent) -> Bool {
    guard event.type == .keyDown,
          event.modifierFlags.intersection([.function, .command, .option, .control, .shift]) == .function else {
      return false
    }
    return ShortcutCatalog.matches(ShortcutBinding(key: "f", modifiers: []),
                                   typed: [event.charactersIgnoringModifiers ?? ""], keyCode: Int(event.keyCode),
                                   modifiers: [])
  }
}
