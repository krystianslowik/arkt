import Foundation

/// What an item of the menu of a Space does (#1271, design/space-menu). It acts on the Space that was clicked.
public enum SpaceMenuAction: Hashable, Sendable {
  case newTab
  case newFolder
  /// A new Space right after this one.
  case newSpace
  case rename
  case setPinnedCollapsed(Bool)
  case resetPinnedTabs
  case clearToday
  case copyAllLinks(markdown: Bool)
  case moveLeft
  case moveRight
  case delete
}

/// What the menu needs to know about the clicked Space.
public struct SpaceMenuState: Equatable, Sendable {
  /// The Space is the current one of the window, the one the menu bar's keys act on.
  public var isCurrent = false
  /// Nil leaves Collapse Pinned out: the board shows every tab.
  public var isPinnedCollapsed: Bool? = false
  public var hasPinned = false
  public var hasTabs = false
  public var canResetPinned = false
  public var canClearToday = false
  public var canMoveLeft = false
  public var canMoveRight = false
  public var canDelete = false
  public var hasMoreProfiles = false
  /// New Tab, New Folder and New Space need a window that shows this Space. Only the board can lack one.
  public var canAdd = true

  public init() {}
}

/// The commands of the menu of a Space, the same at its name, its dot and its column on the board. An item that makes
/// no sense now is off, not hidden; Profile shows only with more than one profile, and is off until it can be chosen
/// here (#101). The items name the command whose key they show, and only for the current Space, as the key acts on
/// that one.
@MainActor
public enum SpaceMenu {
  public static func entries(for space: SpaceID, state: SpaceMenuState) -> [SidebarMenuEntry] {
    func item(_ title: String, _ action: SpaceMenuAction, key: ShortcutActionID? = nil,
              isEnabled: Bool = true) -> SidebarMenuEntry {
      SidebarMenuEntry(title: title, action: .space(action, space), command: state.isCurrent ? key : nil,
                       isEnabled: isEnabled)
    }
    var items = [item("New Tab", .newTab, key: ShortcutCommands.newTab, isEnabled: state.canAdd),
                 item("New Folder", .newFolder, isEnabled: state.canAdd),
                 item("New Space", .newSpace, isEnabled: state.canAdd), .separator, item("Rename", .rename)]
    if state.hasMoreProfiles { items.append(.unavailable("Profile")) }
    items.append(.separator)
    if let isCollapsed = state.isPinnedCollapsed {
      items.append(item(isCollapsed ? "Expand Pinned" : "Collapse Pinned", .setPinnedCollapsed(!isCollapsed),
                        isEnabled: state.hasPinned))
    }
    items += [
      item("Reset Pinned Tabs", .resetPinnedTabs, isEnabled: state.canResetPinned),
      item("Clear Today Tabs", .clearToday, key: ShortcutCommands.clearTodayTabs, isEnabled: state.canClearToday),
      item("Copy All Links", .copyAllLinks(markdown: false), isEnabled: state.hasTabs),
      SidebarMenuEntry(title: "Copy All as Markdown Links", action: .space(.copyAllLinks(markdown: true), space),
                       modifiers: .option, isEnabled: state.hasTabs, isAlternate: true),
      .separator,
      item("Move Left", .moveLeft, isEnabled: state.canMoveLeft),
      item("Move Right", .moveRight, isEnabled: state.canMoveRight),
      .separator,
      item("Delete Space...", .delete, isEnabled: state.canDelete),
    ]
    return items
  }
}
