import AppKit

/// Menu commands in the command bar (#561, BH-114).
extension ShellWindowController {
  func wireMenuCommands() {
    commandBar.keyboardCommandsProvider = { [weak self] in
      guard let self else { return [] }
      return MenuCommands.followingTheKeyboard(in: menuProvider(), from: focusedResponder)
    }
    var names = MenuCommands.Names()
    commandBar.commandsProvider = { [weak self] in
      guard let self else { return [] }
      names = MenuCommands.Names(in: menuProvider(), from: focusedResponder, asked: commandBar.keyboardCommands)
      return names.commands
    }
    commandBar.commandCheck = { [weak self] in names.check($0, from: self?.focusedResponder) }
    commandBar.onRunCommand = { [weak self] id in
      guard let self, MenuCommands.run(id, in: menuProvider(), from: focusedResponder) else { NSSound.beep(); return }
      if !isPrivateWindow { commandBar.settings.noteCommandUsed(id) }
    }
  }

  /// What has the keyboard in this window, also while the bar's own window has it.
  private var focusedResponder: NSResponder? { window?.firstResponder ?? window }

  /// File > Search Menus... and holding Control: the bar with the menu commands first. Chosen again, it closes.
  @objc public func searchMenus(_ sender: Any?) { commandBar.toggleMenuSearch() }

  /// The key-down is the current shortcut of `id`.
  func isShortcut(_ event: NSEvent, for id: ShortcutActionID) -> Bool {
    guard let item = menuProvider().flatMap({ MenuCommands.item(for: id, in: $0) }), !item.keyEquivalent.isEmpty
    else { return false }
    return ShortcutCatalog.matches(
      ShortcutBinding(key: item.keyEquivalent, modifiers: item.keyEquivalentModifierMask),
      typed: [event.charactersIgnoringModifiers ?? "", event.characters(byApplyingModifiers: []) ?? ""],
      keyCode: Int(event.keyCode), modifiers: event.modifierFlags)
  }
}
