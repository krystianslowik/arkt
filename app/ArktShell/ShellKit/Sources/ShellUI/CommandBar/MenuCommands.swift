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

  /// The commands that can be used now, in the menu bar's order, with the titles and keys it shows now.
  static func available(in menu: NSMenu?, from responder: NSResponder?) -> [CommandBarResults.Command] {
    items(in: menu).compactMap { entry in
      guard let target = target(of: entry.item, from: responder), isEnabled(entry.item, target) else { return nil }
      let keys = ShortcutCatalog.entry(for: entry.item)
      return CommandBarResults.Command(id: entry.id, title: entry.item.title,      // after the check, which may retitle it
                                       menus: entry.menus.joined(separator: " > "),
                                       shortcut: keys?.keys.joined() ?? "", spokenShortcut: keys?.spoken ?? "")
    }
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
