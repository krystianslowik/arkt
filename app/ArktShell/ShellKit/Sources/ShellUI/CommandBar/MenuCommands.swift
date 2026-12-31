import AppKit

/// The menu commands the command bar offers (#561, BH-114; design/command-bar/README.md, "Commands"): the ones that
/// Settings > Shortcuts lists one by one, which leaves out hidden second keys, numbered families and what macOS adds.
///
/// What can be used is asked for `responder`, the first responder of the window under the bar, never for the bar's own
/// field: Copy and Select All are the page's.
@MainActor
enum MenuCommands {
  /// Where the bar is already.
  private static let excluded: Set<ShortcutActionID> = [ShortcutCommands.openLocation, ShortcutCommands.searchMenus]

  /// The commands whose answer follows the keyboard: text editing, and what asks for the key window or the focused
  /// row. They are asked before the bar takes the keyboard; asked later, Undo would answer for the bar's own field.
  /// Add a new command here when its check looks at the key window or the focus: no test notices a missing one, because
  /// the window tests have no key window.
  private static let keyboardActions: Set<Selector> = [
    #selector(ReopenUndoRouter.undo(_:)), Selector(("redo:")), #selector(NSText.cut(_:)), #selector(NSText.copy(_:)),
    #selector(NSText.paste(_:)), #selector(NSText.selectAll(_:)),
    #selector(NSResponder.centerSelectionInVisibleArea(_:)), #selector(ShellWindowController.reopenClosedTab(_:)),
    #selector(ShellWindowController.showSitePreview(_:)),
  ]

  /// The commands whose check renames or hides them ("Hide Sidebar", "Show Sidebar"): their name is known only after it.
  /// `MenuSearchTests` holds the list against the real menu.
  static let renamingActions: Set<Selector> = [
    #selector(ShellWindowController.toggleSidebarVisibility(_:)), #selector(ShellWindowController.toggleToolbar(_:)),
    #selector(ShellWindowController.convertSplitOrientation(_:)), #selector(ShellWindowController.pinCurrentTab(_:)),
    #selector(ShellWindowController.togglePinnedSection(_:)), Selector(("togglePictureInPicture:")),
    #selector(NSWindow.toggleFullScreen(_:)),
  ]

  /// The commands of the app whose check answers from the one before and starts the next: left out until their name
  /// matches, they would be missing the first time.
  private static let refreshingActions: Set<Selector> = [Selector(("clearArchive:")), Selector(("importFromArc:"))]

  /// The commands that can be used now, in the menu bar's order, with the titles and keys it shows now.
  static func available(in menu: NSMenu?, from responder: NSResponder?) -> [CommandBarResults.Command] {
    items(in: menu).compactMap { command($0.id, $0.item, $0.menus, from: responder) }
  }

  /// The commands of `available` by name, in the same order, and some that cannot be used. The list shows three, and
  /// the checks and keys of all are most of the cost (#1032).
  struct Names {
    private(set) var commands: [CommandBarResults.Command] = []
    /// Those that only have a name so far.
    private var unchecked: [ShortcutActionID: (item: NSMenuItem, menus: [String])] = [:]

    init() {}

    /// Checks only what has to be: see `renamingActions` and `refreshingActions`. `asked`: what `followingTheKeyboard`
    /// answered when the bar opened.
    @MainActor
    init(in menu: NSMenu?, from responder: NSResponder?, asked: [CommandBarResults.Command]) {
      for (id, item, menus) in MenuCommands.items(in: menu) {
        guard let action = item.action else { continue }
        if keyboardActions.contains(action) {
          if let command = asked.first(where: { $0.id == id }) { commands.append(command) }
        } else if renamingActions.contains(action) || refreshingActions.contains(action) {
          if let command = MenuCommands.command(id, item, menus, from: responder) { commands.append(command) }
        } else {
          commands.append(CommandBarResults.Command(id: id, title: item.title, menus: ""))
          unchecked[id] = (item, menus)
        }
      }
    }

    /// `command` as it is shown, nil when it cannot be used.
    @MainActor
    func check(_ command: CommandBarResults.Command, from responder: NSResponder?) -> CommandBarResults.Command? {
      guard let (item, menus) = unchecked[command.id] else { return command }
      return MenuCommands.command(command.id, item, menus, from: responder)
    }
  }

  /// Only the commands whose answer follows the keyboard. Every show asks for them, so the walk ends with the last one
  /// (#1032).
  static func followingTheKeyboard(in menu: NSMenu?, from responder: NSResponder?) -> [CommandBarResults.Command] {
    var found: [CommandBarResults.Command] = []
    var left = keyboardActions
    func collect(_ menu: NSMenu, _ menus: [String]) {
      for item in menu.items {
        if left.isEmpty { return }
        if let submenu = item.submenu {
          if !item.isHidden { collect(submenu, menus + [item.title]) }
        } else if let action = item.action, left.contains(action), let id = ShortcutCommands.command(for: item)?.id {
          left.remove(action)
          if let command = command(id, item, menus, from: responder) { found.append(command) }
        }
      }
    }
    if let menu { collect(menu, []) }
    return found
  }

  private static func command(_ id: ShortcutActionID, _ item: NSMenuItem, _ menus: [String],
                              from responder: NSResponder?) -> CommandBarResults.Command? {
    guard let target = target(of: item, from: responder), isEnabled(item, target) else { return nil }
    let keys = ShortcutCatalog.entry(for: item)
    // The title is read after the check, which may change it ("Hide Toolbar").
    return CommandBarResults.Command(id: id, title: item.title, menus: menus.joined(separator: " > "),
                                     shortcut: keys?.keys.joined() ?? "", spokenShortcut: keys?.spoken ?? "")
  }

  /// Runs `id` as its menu item would, for the window whose first responder is `responder`. False when the command
  /// cannot be used any more.
  static func run(_ id: ShortcutActionID, in menu: NSMenu?, from responder: NSResponder?) -> Bool {
    guard let item = items(in: menu).first(where: { $0.id == id })?.item, let action = item.action,
          let target = target(of: item, from: responder), isEnabled(item, target) else { return false }
    return NSApp.sendAction(action, to: target, from: item)
  }

  static func item(for id: ShortcutActionID, in menu: NSMenu) -> NSMenuItem? {
    for item in menu.items where !item.isHidden {
      if let submenu = item.submenu {
        if let found = self.item(for: id, in: submenu) { return found }
      } else if ShortcutCommands.command(for: item)?.id == id {
        return item
      }
    }
    return nil
  }

  private static func items(in menu: NSMenu?) -> [(id: ShortcutActionID, item: NSMenuItem, menus: [String])] {
    var found: [(id: ShortcutActionID, item: NSMenuItem, menus: [String])] = []
    var seen = excluded
    func collect(_ menu: NSMenu, _ menus: [String]) {
      for item in menu.items where !item.isHidden {
        if let submenu = item.submenu {
          collect(submenu, menus + [item.title])
        } else if let id = ShortcutCommands.command(for: item)?.id, seen.insert(id).inserted {
          found.append((id, item, menus))
        }
      }
    }
    if let menu { collect(menu, []) }
    return found
  }

  /// The object that answers the item: its own target, else the first that has the action, from `responder` up, then
  /// the app.
  private static func target(of item: NSMenuItem, from responder: NSResponder?) -> NSObject? {
    guard let action = item.action else { return nil }
    if let target = item.target as? NSObject { return target.responds(to: action) ? target : nil }
    var next = responder
    while let current = next {
      if current.responds(to: action) { return current }
      if let other = current.supplementalTarget(forAction: action, sender: item) as? NSObject,
         other.responds(to: action) { return other }
      if let window = current as? NSWindow, let delegate = window.delegate as? NSObject, delegate.responds(to: action) {
        return delegate
      }
      next = current.nextResponder
    }
    return [NSApp, NSApp.delegate as? NSObject].compactMap { $0 }.first { $0.responds(to: action) }
  }

  private static func isEnabled(_ item: NSMenuItem, _ target: NSObject) -> Bool {
    if item.menu?.autoenablesItems == false { return item.isEnabled }
    if let validator = target as? NSMenuItemValidation { return validator.validateMenuItem(item) }
    if let validator = target as? NSUserInterfaceValidations { return validator.validateUserInterfaceItem(item) }
    return true
  }
}
