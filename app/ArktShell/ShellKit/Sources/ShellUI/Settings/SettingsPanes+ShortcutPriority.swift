import AppKit

/// Who gets a shortcut first, the page or Arkt (#441, BH-200): a pop-up in each row the user changed, and the same
/// choice in every row's context menu.
extension SettingsWindowController {
  func shortcutPriorityPopUp(for id: ShortcutActionID, title: String) -> SettingsPopUpButton {
    if let existing = shortcutPriorityPopUps[id] { return existing }
    let control = popUp(.shortcuts, "priority.\(id.rawValue)", ShortcutPriority.allCases.map(\.title),
                        services.shortcutEditor?.priority(for: id).title ?? "")
    control.setAccessibilityLabelWithCell("Priority for \(title)")
    control.onChange = { [weak self] chosen in
      guard let priority = ShortcutPriority.allCases.first(where: { $0.title == chosen }) else { return }
      self?.chooseShortcutPriority(priority, for: id)
    }
    shortcutPriorityPopUps[id] = control
    if let editor = services.shortcutEditor { refreshShortcutPriorities(editor) }
    return control
  }

  /// The three choices, or why there is none.
  func addPriorityItems(to menu: NSMenu, for id: ShortcutActionID) {
    menu.autoenablesItems = false
    menu.addItem(.separator())
    for priority in ShortcutPriority.allCases {
      let target = SettingsActionTarget { [weak self] in self?.chooseShortcutPriority(priority, for: id) }
      actionTargets.append(target)                 // targets are weak
      let item = NSMenuItem(title: priority.title, action: #selector(SettingsActionTarget.fire(_:)), keyEquivalent: "")
      item.target = target
      menu.addItem(item)
      shortcutPriorityItems[id, default: [:]][priority] = item
    }
  }

  private func chooseShortcutPriority(_ priority: ShortcutPriority, for id: ShortcutActionID) {
    cancelShortcutRecording()
    services.shortcutEditor?.setPriority(priority, for: id)
  }

  func refreshShortcutPriorities(_ editor: ShortcutEditorModel) {
    for (id, items) in shortcutPriorityItems {
      let current = editor.priority(for: id)
      let canChange = editor.canChangePriority(of: id), hasKey = editor.binding(for: id) != nil
      for (priority, item) in items {
        let isOff = priority == .website && !editor.canPreferWebsite(id)
        item.state = hasKey && priority == current ? .on : .off
        item.isEnabled = hasKey && canChange && !isOff
        // A command that is always Arkt's shows that one line, with the reason.
        item.isHidden = !canChange && priority != .arkt
        item.subtitle = !canChange ? ShortcutPriority.fixedReason : isOff ? ShortcutPriority.websiteReason : nil
      }
    }
    for (id, popUp) in shortcutPriorityPopUps {
      popUp.show(editor.priority(for: id).title)
      popUp.unavailable = editor.canPreferWebsite(id) ? [:]
        : [ShortcutPriority.website.title: ShortcutPriority.websiteReason]
    }
  }

  /// A choice rebuilds the rows. The keyboard stays on its pop-up, or goes to the row's recorder when the row is back
  /// at its default and has none.
  func keepFocus(of popUp: SettingsPopUpButton) {
    guard let window, window.firstResponder !== popUp else { return }
    let id = shortcutPriorityPopUps.first { $0.value === popUp }?.key
    let next: NSView? = popUp.window === window ? popUp : id.flatMap { shortcutRecorders[$0] }
    if let next, next.window === window { window.makeFirstResponder(next) }
  }

  /// "Edit the shortcut" (BH-195): the Shortcuts pane searched for the command, with the keyboard on its recorder.
  public func show(shortcut id: ShortcutActionID) {
    show(pane: .shortcuts)
    guard let title = services.shortcutEditor?.catalog.first(where: { $0.id == id })?.title else { return }
    setShortcutSearch(title)
    if let recorder = shortcutRecorders[id], recorder.window === window { window?.makeFirstResponder(recorder) }
  }
}
