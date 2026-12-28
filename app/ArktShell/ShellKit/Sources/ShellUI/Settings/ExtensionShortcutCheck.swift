import AppKit
import EngineAPI

/// Keeps Arkt's keys with Arkt when the profile's extension commands change outside Settings (#1033): an extension that
/// is turned on again loads with its saved shortcut, which may be Arkt's by now, since a turned off extension's
/// commands are in no list a reset could ask. Arkt's shortcut keeps the key, as it does for a manifest's suggestion
/// (the engine clears one the main menu has); the extension's row in Settings then offers Set Shortcut.
///
/// Lives as long as the session, whether Settings was opened or not. Use in Settings is not undone: it takes the key
/// from Arkt's command before the engine reports the extension's.
@MainActor
public final class ExtensionShortcutCheck {
  private let model: ExtensionShortcutsModel
  private var observation: EngineObservation?

  /// `keptOwners`: the keys Arkt keeps, as for `ExtensionShortcutsModel`. The commands listed now are checked at once.
  public init(engine: any EngineExtensions, editor: ShortcutEditorModel,
              shifted: @escaping @MainActor (UInt16) -> String? = ExtensionShortcutsModel.currentLayoutShifted,
              keptOwners: @escaping @MainActor () -> [ShortcutBinding: [String]]) {
    model = ExtensionShortcutsModel(engine: engine, editor: editor, shifted: shifted, keptOwners: keptOwners)
    observation = engine.observeExtensions { [weak self] event in
      if event == .commandsChanged { self?.run() }
    }
    run()
  }

  /// The check for the app's main menu, read again each time.
  public convenience init(engine: any EngineExtensions, editor: ShortcutEditorModel) {
    let editable = Set(editor.catalog.map(\.id))
    self.init(engine: engine, editor: editor) { ShortcutCatalog.keptOwnerIndex(in: NSApp.mainMenu, editable: editable) }
  }

  private func run() {
    let index = model.ownerIndex()
    for command in index.commands {
      guard let shortcut = command.shortcut, model.isArktKey(shortcut, in: index) else { continue }
      _ = model.engine.setExtensionCommandShortcut(command.id, to: nil, scope: command.scope, replacingConflict: false)
    }
  }
}

extension ExtensionShortcutsModel {
  /// Whether Arkt itself has `shortcut`: one of its commands, or a key it keeps.
  func isArktKey(_ shortcut: ExtensionShortcut, in index: OwnerIndex) -> Bool {
    // The id only leaves out the command's own row, which is not one of Arkt's.
    owners(of: shortcut, excluding: ExtensionCommandID(extensionID: "", name: ""), in: index).contains {
      switch $0 {
      case .appAction, .arkt: true
      case .extensionCommand: false
      }
    }
  }
}

/// Arkt keeps its keys in every profile that was opened (#1033, #610): one check for each, gone with its profile.
@MainActor
public final class ExtensionShortcutChecks {
  private let engine: any EngineClient
  private let editor: ShortcutEditorModel
  private var checks: [EngineProfileID: ExtensionShortcutCheck] = [:]
  var profiles: Set<EngineProfileID> { Set(checks.keys) }

  /// Takes the two handlers of `windows`, and starts with the profiles that are open.
  public init(windows: ShellWindowSet, engine: any EngineClient, editor: ShortcutEditorModel) {
    self.engine = engine
    self.editor = editor
    windows.openedProfiles.forEach(check)
    windows.onProfileOpened = { [weak self] in self?.check($0) }
    windows.onProfileDeleted = { [weak self] in self?.checks[$0] = nil }
  }

  private func check(_ profile: EngineProfileID) {
    guard checks[profile] == nil, let extensions = engine.extensions(of: profile) else { return }
    checks[profile] = ExtensionShortcutCheck(engine: extensions, editor: editor)
  }
}
