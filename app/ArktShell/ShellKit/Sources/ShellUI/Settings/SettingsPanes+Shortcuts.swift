import AppKit
import Carbon.HIToolbox

/// The recorder field of the app and the extension shortcut rows (#119, #597).
@MainActor
class ShortcutRecorderButton: ArchivePillButton {
  init() { super.init(style: .neutral, title: "") }

  override var showsValue: Bool { true }

  override var acceptsFirstResponder: Bool { true }
  /// Focus left the recorder (a click on another control, the search field); the owner stops listening.
  var onResign: (@MainActor () -> Void)?

  override func resignFirstResponder() -> Bool {
    let resigned = super.resignFirstResponder()
    if resigned { onResign?() }
    return resigned
  }
}

/// A label that a row can place by its intrinsic size: a plain one leaves out the text's side insets and is clipped.
/// It draws its color as given, like `TokenLabel` (#1188).
final class ShortcutRangeLabel: NSTextField {
  override func draw(_ dirtyRect: NSRect) { super.draw(dirtyRect) }
  override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }
}

extension SettingsWindowController {
  /// BH-199's system-shortcut warning.
  static let systemShortcutWarning = "System shortcuts may take priority over this shortcut."

  func observeShortcutEditor() {
    guard shortcutObserver == nil, let editor = services.shortcutEditor else { return }
    shortcutObserver = editor.observe { [weak self] in self?.refreshShortcutPresentation() }
    refreshShortcutControls()
  }

  func shortcutRecorder(for id: ShortcutActionID, title: String) -> NSButton {
    if let existing = shortcutRecorders[id] { return existing }
    let button = ShortcutRecorderButton()
    button.setAccessibilityIdentifierWithCell("settings.shortcuts.record.\(id.rawValue)")
    button.setAccessibilityLabelWithCell("Record shortcut for \(title)")
    button.onResign = { [weak self] in
      guard let self, let editor = self.services.shortcutEditor, editor.recordingAction == id,
            !editor.hasConflict else { return }
      self.cancelShortcutRecording()
    }
    let target = SettingsActionTarget { [weak self, weak button] in
      guard let self, let button, let editor = self.services.shortcutEditor else { return }
      self.cancelShortcutRecording()
      self.shortcutWarningView?.removeFromSuperview()
      self.shortcutWarningView = nil
      editor.beginRecording(id)
      self.window?.makeFirstResponder(button)
      self.refreshShortcutControls()
    }
    actionTargets.append(target)
    button.target = target
    button.action = #selector(SettingsActionTarget.fire(_:))
    let menu = NSMenu()
    let resetTarget = SettingsActionTarget { [weak self] in
      guard let self, let editor = self.services.shortcutEditor else { return }
      self.cancelShortcutRecording()
      editor.reset(id)
      self.refreshShortcutPresentation()
      if editor.hasConflict { self.showShortcutConflict() }
    }
    actionTargets.append(resetTarget)
    let reset = NSMenuItem(title: "Reset Shortcut to Default", action: #selector(SettingsActionTarget.fire(_:)),
                           keyEquivalent: "")
    reset.target = resetTarget
    menu.addItem(reset)
    button.menu = menu
    shortcutRecorders[id] = button
    refreshShortcutControls()
    return button
  }

  func refreshShortcutControls() {
    guard let editor = services.shortcutEditor else { return }
    for (id, button) in shortcutRecorders {
      button.toolTip = nil
      if editor.recordingAction == id && !editor.hasConflict {
        button.title = "Type shortcut…"
      } else if let blocked = editor.blockedOverrides[id], let first = blocked.first {
        button.title = "Unavailable"
        let owners = blocked.map(\.title).joined(separator: ", ")
        let message = "Saved \(ShortcutCatalog.words(for: first.binding)) is unavailable because it is used by \(owners). Record another shortcut or reset it."
        button.toolTip = message
        button.setAccessibilityValueWithCell(message)
        continue
      } else if let binding = editor.binding(for: id) {
        button.title = shortcutDescription(binding)
      } else {
        button.title = "Set Shortcut"
        button.setAccessibilityValueWithCell("None")
        continue
      }
      button.setAccessibilityValueWithCell(button.title)
    }
    shortcutResetAll?.isEnabled = !editor.overrides.isEmpty
    warnBeforeQuittingSwitch?.enclosingSettingsRow?.setCaption(quitWarningCaption)
    libraryRow?.setCaption(libraryCaption)
    showToolbarRow()
    syncExtensionShortcutSuspension()
  }

  /// The quit warning asks whichever way Arkt is quit; the caption names Quit's key while it has one.
  var quitWarningCaption: String {
    guard let key = keyText(for: ShortcutCommands.quit) else { return "Arkt asks before it quits." }
    return "\(key.hyphenated) asks before Arkt quits."
  }

  /// A command's current key, for the panes' texts (#1021).
  func keyText(for id: ShortcutActionID) -> ShortcutKeyText? {
    ShortcutCatalog.keyText(for: id, in: services.shortcutsMenu(), editor: services.shortcutEditor)
  }

  /// Show Toolbar's "Also with" and its keycaps; neither while the command has no key.
  func showToolbarRow() {
    guard let toolbarRow else { return }
    let key = keyText(for: ShortcutCommands.toggleToolbar)
    if let shown = toolbarRow.captionAccessory as? SettingsKeycapsView, shown.keys == key?.keys { return }
    toolbarRow.setCaption(key == nil ? nil : "Also with",
                          accessory: key.map { SettingsKeycapsView(keys: $0.keys, spoken: $0.spoken) })
  }

  private func refreshShortcutPresentation() {
    refreshShortcutControls()
    // A record operation notifies before it releases the recorder. Rebuild after that operation completes.
    if services.shortcutEditor?.recordingAction == nil { applyShortcutSearch() }
  }

  func shortcutDescription(_ binding: ShortcutBinding) -> String {
    ShortcutCatalog.entry(for: binding)?.spoken ?? binding.key.uppercased()
  }

  func handleShortcutKey(_ event: NSEvent) -> Bool {
    if extensionShortcuts?.recordingCommand != nil { return handleExtensionShortcutKey(event) }
    guard selectedPane == .shortcuts, let editor = services.shortcutEditor,
          editor.recordingAction != nil else { return false }
    if editor.hasConflict {
      if [kVK_Escape, kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(event.keyCode)) {
        editor.keepExisting()
        dismissShortcutConflict()
        refreshShortcutControls()
        return true
      }
      // The notice is the one thing to answer: other shortcuts go neither to the menu nor to the panes. Tab and Space
      // still move between and press its buttons.
      return !event.modifierFlags.intersection([.command, .control]).isEmpty
    }
    guard let id = editor.recordingAction, let recorder = shortcutRecorders[id],
          window?.firstResponder === recorder else {
      cancelShortcutRecording()
      return false
    }
    if Int(event.keyCode) == kVK_Tab && event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
      cancelShortcutRecording()
      if event.modifierFlags.contains(.shift) { window?.selectPreviousKeyView(nil) }
      else { window?.selectNextKeyView(nil) }
      return true
    }
    editor.record(event: event)
    refreshShortcutPresentation()
    showShortcutRejection(editor.rejection, for: event)
    if editor.hasConflict {
      showShortcutConflict()
    } else if editor.rejection == nil, editor.recordingAction == nil, let binding = editor.binding(for: id),
              services.isSystemShortcut(binding) {
      showShortcutWarning()
    }
    return true
  }

  /// Why the recorder refused a key (maintainer decision 2026-11-16), in the warning's place; nil removes it.
  func showShortcutRejection(_ rejection: ShortcutEditorModel.Rejection?, for event: NSEvent) {
    shortcutWarningView?.removeFromSuperview()
    shortcutWarningView = nil
    guard let rejection, let root = window?.contentView, let key = event.charactersIgnoringModifiers else { return }
    let reason = switch rejection {
    case .needsCommandOrControl:
      "shortcuts need Command or Control (F1 to F20 can be used alone), so typing keeps working."
    case .textEditing: "text fields use it to move, select or delete text."
    case .confirmOrFocusKey: "Return, Tab and Escape confirm, move focus and cancel."
    case .notAnExtensionKey:
      "extension shortcuts use a letter, a digit, comma, period, Space, an arrow, Home, End, Page Up, Page Down, "
        + "Insert or Forward Delete."
    case .optionWithCommandOrControl: "extension shortcuts can\u{2019}t combine Option with Command or Control."
    }
    let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
    let keys = [kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(event.keyCode)) && flags.isEmpty
      ? "Return" : ShortcutCatalog.words(for: ShortcutBinding(key: key, modifiers: flags))
    let notice = settingsLabel("\(keys) can\u{2019}t be a shortcut: \(reason)", size: 12)
    notice.setAccessibilityIdentifier("settings.shortcuts.rejected")
    notice.frame = NSRect(x: 40, y: 85, width: root.bounds.width - 80, height: 34)
    root.addSubview(notice)
    shortcutWarningView = notice
  }

  func cancelShortcutRecording() {
    services.shortcutEditor?.cancelRecording()
    cancelExtensionShortcutRecording()
    shortcutWarningView?.removeFromSuperview()
    shortcutWarningView = nil
    dismissShortcutConflict()
    refreshShortcutControls()
    syncExtensionShortcutSuspension()
    if extensionRowsNeedRefresh { refreshExtensionRows() }
  }

  func dismissShortcutConflict() {
    window?.defaultButtonCell = nil
    shortcutConflictView?.removeFromSuperview()
    shortcutConflictView = nil
  }

  private func showShortcutConflict() {
    guard let editor = services.shortcutEditor, let binding = editor.pendingShortcut else { return }
    let protected = editor.protectedConflicts.first
    let title = protected?.title ?? editor.conflictingActions.first.flatMap { id in
      editor.catalog.first(where: { $0.id == id })?.title
    } ?? editor.extensionConflicts.first?.title
    guard let title else { return }
    var explanation = protected == nil ? "" : " " + (protected?.remedy
      ?? "This command cannot be changed here; keep the existing shortcut and try another.")
    if protected == nil, !editor.extensionConflicts.isEmpty { explanation = " Using it here removes it there." }
    if protected == nil {
      explanation += Self.unavailableNote(editor.unavailableCommands(where: { $0.canonical == binding.canonical },
                                                                     except: editor.recordingAction))
    }
    // Ctrl-Space and Ctrl-1 ... 9 are both Arkt items and macOS shortcuts, so the notice carries the system warning too.
    let system = services.isSystemShortcut(binding) ? " \(Self.systemShortcutWarning)" : ""
    presentShortcutConflict(
      message: "\(ShortcutCatalog.words(for: binding)) is already used by \(title).\(explanation)\(system)",
      useTitle: "Use Shortcut", canUse: protected == nil,
      keep: { [weak self] in self?.cancelShortcutRecording() },
      use: { [weak self] in
        guard let self, let editor = self.services.shortcutEditor else { return }
        let id = editor.recordingAction
        editor.useRecordedShortcut()
        // Still a conflict: a protected owner, or the engine kept an extension's shortcut. The notice stays.
        if editor.hasConflict {
          self.showShortcutConflict()
          return
        }
        self.dismissShortcutConflict()
        self.refreshShortcutPresentation()
        if let id, let binding = editor.binding(for: id), self.services.isSystemShortcut(binding) {
          self.showShortcutWarning()
        }
      })
  }

  /// The conflict notice of the app and the extension recorders: the message, Keep Existing (the default, Return,
  /// #590) and Use, which is unavailable while a command Settings cannot change holds the shortcut.
  func presentShortcutConflict(message text: String, useTitle: String, canUse: Bool,
                               keep keepAction: @escaping @MainActor () -> Void,
                               use useAction: @escaping @MainActor () -> Void) {
    guard let root = window?.contentView else { return }
    dismissShortcutConflict()
    let panel = NSView(frame: NSRect(x: 40, y: 105, width: max(300, root.bounds.width - 80), height: 130))
    panel.wantsLayer = true
    // Resolved in the window's appearance, not the process's (a light Settings window on a dark system).
    root.effectiveAppearance.performAsCurrentDrawingAppearance {
      panel.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    }
    ControlStyle.round(panel.layer, corner: ShellRadius.popover)
    panel.autoresizingMask = [.width]
    let message = settingsLabel(text, size: 13)
    message.setAccessibilityIdentifierWithCell("settings.shortcuts.conflict.message")
    message.frame = NSRect(x: 12, y: 12, width: panel.bounds.width - 24, height: 64)
    message.autoresizingMask = [.width]
    panel.addSubview(message)
    // Neither is the main button: Return keeps the shortcut, since Use takes it from another command (#590).
    let keep = ArchivePillButton(style: .neutral, title: "Keep Existing")
    let use = ArchivePillButton(style: .neutral, title: useTitle)
    keep.setAccessibilityIdentifierWithCell("settings.shortcuts.conflict.keep")
    use.setAccessibilityIdentifierWithCell("settings.shortcuts.conflict.use")
    use.isEnabled = canUse
    if !canUse { use.toolTip = "This shortcut belongs to a command that cannot be changed here." }
    let keepTarget = SettingsActionTarget(keepAction)
    let useTarget = SettingsActionTarget(useAction)
    actionTargets.append(contentsOf: [keepTarget, useTarget])
    keep.target = keepTarget
    keep.action = #selector(SettingsActionTarget.fire(_:))
    use.target = useTarget
    use.action = #selector(SettingsActionTarget.fire(_:))
    panel.addSubview(keep)
    panel.addSubview(use)
    ButtonGroup(cancel: keep, action: use)
      .placeRow(in: NSRect(x: 12, y: 86, width: panel.bounds.width - 24, height: keep.metrics.height), at: .trailing)
    for button in [keep, use] { button.autoresizingMask = [.minXMargin] }
    keep.nextKeyView = use
    use.nextKeyView = keep
    root.addSubview(panel)
    shortcutConflictView = panel
    window?.defaultButtonCell = keep.cell as? NSButtonCell
    window?.makeFirstResponder(keep)
  }

  func showShortcutWarning() {
    shortcutWarningView?.removeFromSuperview()
    guard let root = window?.contentView else { return }
    let warning = settingsLabel(Self.systemShortcutWarning, size: 12)
    warning.setAccessibilityIdentifier("settings.shortcuts.systemConflict")
    warning.frame = NSRect(x: 40, y: 85, width: root.bounds.width - 80, height: 28)
    root.addSubview(warning)
    shortcutWarningView = warning
  }

  /// What Reset All left alone and why, in the warning's place. Three names at most; the tooltip and VoiceOver have all.
  func showShortcutsNotReset(_ kept: [(definition: ShortcutDefinition, owners: [ShortcutEditorModel.ProtectedConflict])]) {
    guard !kept.isEmpty, let root = window?.contentView else { return }
    shortcutWarningView?.removeFromSuperview()
    let unavailable = Set(services.shortcutEditor?.blockedOverrides.keys.map { $0 } ?? [])
    let all = Self.notResetText(kept, unavailable: unavailable, limit: kept.count)
    let notice = settingsLabel(Self.notResetText(kept, unavailable: unavailable, limit: 3), size: 12)
    notice.toolTip = all
    notice.setAccessibilityIdentifier("settings.shortcuts.notReset")
    notice.setAccessibilityValueWithCell(all)
    notice.setAccessibilityHelpWithCell("")   // the tooltip has the same words
    let width = root.bounds.width - 80
    let height = notice.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)).height
    notice.frame = NSRect(x: 40, y: 85, width: width, height: max(34, height ?? 0))
    root.addSubview(notice)
    shortcutWarningView = notice
    announce(all)
  }

  static func notResetText(_ kept: [(definition: ShortcutDefinition, owners: [ShortcutEditorModel.ProtectedConflict])],
                           unavailable: Set<ShortcutActionID> = [], limit: Int) -> String {
    let names = kept.map { ShortcutCatalog.Entry(title: $0.definition.title, keys: [], spoken: "").displayTitle }
    if kept.count == 1, let owner = kept[0].owners.first {
      return "\(names[0]) was not reset, because \(owner.title) uses \(ShortcutCatalog.words(for: owner.binding))."
        + (unavailable.contains(kept[0].definition.id) ? " Its current shortcut is unavailable." : "")
    }
    let blocked = zip(kept, names).filter { unavailable.contains($0.0.definition.id) }.map(\.1)
    let note = switch blocked.count {
    case 0: ""
    case 1: " The current shortcut of \(blocked[0]) is unavailable."
    default: " The current shortcuts of \(list(blocked, limit: limit)) are unavailable."
    }
    return "\(list(names, limit: limit)) were not reset, because extensions use their default shortcuts.\(note)"
  }

  /// What a conflict notice adds when Use also clears commands that are Unavailable on the key; empty for none.
  static func unavailableNote(_ titles: [String]) -> String {
    guard !titles.isEmpty else { return "" }
    let names = titles.map { ShortcutCatalog.Entry(title: $0, keys: [], spoken: "").displayTitle }
    return " Using it here also removes the unavailable shortcut saved for \(list(names, limit: 3))."
  }

  /// "A, B, C and 2 more".
  private static func list(_ names: [String], limit: Int) -> String {
    var shown = Array(names.prefix(limit))
    if names.count > limit { shown.append("\(names.count - limit) more") }
    guard shown.count > 1 else { return shown.first ?? "" }
    let last = shown.removeLast()
    return "\(shown.joined(separator: ", ")) and \(last)"
  }
}
