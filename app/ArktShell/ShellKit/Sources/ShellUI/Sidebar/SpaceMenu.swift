import Foundation

/// What an item of the menu of a Space does (#1271, design/space-menu). It acts on the Space that was clicked.
public enum SpaceMenuAction: Hashable, Sendable {
  case newTab
  case newFolder
  /// A new Space right after this one.
  case newSpace
  case rename
  /// Another profile for the Space, by id.
  case setProfile(String)
  case setPinnedCollapsed(Bool)
  case resetPinnedTabs
  case clearToday
  case copyAllLinks(markdown: Bool)
  case moveLeft
  case moveRight
  case delete
}

/// A profile in the menu.
public struct SpaceMenuProfile: Equatable, Sendable {
  public var id: String
  public var name: String
  /// The Space has it now.
  public var isCurrent: Bool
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
  /// The profiles to choose from (`ProfileMover.choices`); empty leaves Profile out.
  public var profiles: [SpaceMenuProfile] = []
  public var canChangeProfile = true

  public init() {}
}

/// The commands of the menu of a Space, the same at its name, its dot and its column on the board. An item that makes
/// no sense now is off, not hidden; Profile shows only with more than one profile, with a mark at the Space's own
/// (#610). The items name the command whose key they show, and only for the current Space, as the key acts on
/// that one.
@MainActor
public enum SpaceMenu {
  /// Over the profiles: what choosing one changes.
  static let profileHeading = "Websites see you as"

  public static func entries(for space: SpaceID, state: SpaceMenuState) -> [SidebarMenuEntry] {
    func item(_ title: String, _ action: SpaceMenuAction, key: ShortcutActionID? = nil,
              isEnabled: Bool = true) -> SidebarMenuEntry {
      SidebarMenuEntry(title: title, action: .space(action, space), command: state.isCurrent ? key : nil,
                       isEnabled: isEnabled)
    }
    var items = [item("New Tab", .newTab, key: ShortcutCommands.newTab),
                 item("New Folder", .newFolder),
                 item("New Space", .newSpace), .separator, item("Rename", .rename)]
    if !state.profiles.isEmpty {
      let choices = state.profiles.map { profile in
        var choice = item(profile.name, .setProfile(profile.id))
        choice.isSelected = profile.isCurrent
        return choice
      }
      items.append(SidebarMenuEntry(title: "Profile", action: nil, isEnabled: state.canChangeProfile, submenu: [.header(profileHeading)] + choices))
    }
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
