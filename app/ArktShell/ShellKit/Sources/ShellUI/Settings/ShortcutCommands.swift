import AppKit
import EngineAPI

/// Main-menu items that differ only by a number and follow what is open now, so none is a command of its own. Settings,
/// Shortcuts lists each family in one read-only row.
enum ShortcutFamily: CaseIterable, Hashable {
  case sidebarItem, lastSidebarItem, space, splitPane

  @MainActor var title: String {
    switch self {
    case .sidebarItem: "Go to Sidebar Item 1 to 8"
    case .lastSidebarItem: "Go to Last Sidebar Item"
    case .space: "Go to Space 1 to \(SpacesMenu.keyedCount)"
    case .splitPane: "Switch to Split View 1 to \(SplitMenu.focusItemCount)"
    }
  }

  var reason: String {
    switch self {
    case .sidebarItem, .lastSidebarItem: "Follows the order of the sidebar, so it can\u{2019}t be changed."
    case .space: "Follows the order of your Spaces, so it can\u{2019}t be changed."
    case .splitPane: "Follows the order of the panes, so it can\u{2019}t be changed."
    }
  }

  /// Each member's name and key, in order.
  @MainActor var members: [(title: String, binding: ShortcutBinding)] {
    func numbered(_ name: String, _ count: Int, _ flags: NSEvent.ModifierFlags) -> [(String, ShortcutBinding)] {
      (1...count).map { ("\(name) \($0)", ShortcutBinding(key: "\($0)", modifiers: flags)) }
    }
    return switch self {
    case .sidebarItem: numbered("Go to Sidebar Item", 8, .command)
    case .lastSidebarItem: [(title, ShortcutBinding(key: "9", modifiers: .command))]
    case .space: numbered("Go to Space", SpacesMenu.keyedCount, .control)
    case .splitPane: numbered("Switch to Split View", SplitMenu.focusItemCount, [.control, .shift])
    }
  }
}

/// Which main-menu items are commands Settings, Shortcuts can change (#946). `MainMenu`'s coverage test fails for an
/// item that is in neither table; items macOS adds itself are in none and stay read-only.
@MainActor
enum ShortcutCommands {
  struct Command {
    /// Stored in the user's overrides: never change one.
    let id: ShortcutActionID
    /// Listed, never recorded.
    var readOnlyReason: String?
    /// The list's name for an item that a window retitles to something else (Settings: Close Window for Archive Tab).
    var title: String?
  }

  static let newLittleArktWindow = ShortcutActionID("newLittleArktWindow")
  static let quit = ShortcutActionID("quit")
  // The commands whose key a text names (#1021) or a sidebar menu takes (#1053).
  static let newTab = ShortcutActionID("newTab")
  static let openLocation = ShortcutActionID("openLocation")
  static let searchMenus = ShortcutActionID("searchMenus")
  static let closeTab = ShortcutActionID("closeTab")
  static let pinCurrentTab = ShortcutActionID("pinCurrentTab")
  static let clearTodayTabs = ShortcutActionID("clearTodayTabs")
  static let copyCurrentURL = ShortcutActionID("copyCurrentURL")
  static let toggleToolbar = ShortcutActionID("toggleToolbar")
  static let downloads = ShortcutActionID("page.downloads")
  /// The commands no page may ever hold (#441).
  static let alwaysArktFirst: Set<ShortcutActionID> = [
    quit, closeTab, ShortcutActionID("performClose"), newTab, ShortcutActionID("newWindow"),
    ShortcutActionID("newIncognitoWindow"),
  ]

  /// The item's command; nil for a hidden second key, a numbered family and an item macOS added.
  static func command(for item: NSMenuItem) -> Command? {
    item.isHidden ? nil : commandOfAction(of: item)
  }

  /// The command a hidden second key runs (Command-= for Zoom In); nil for any other item.
  static func command(forSecondKeyOf item: NSMenuItem) -> Command? {
    item.isHidden && item.allowsKeyEquivalentWhenHidden ? commandOfAction(of: item) : nil
  }

  private static func commandOfAction(of item: NSMenuItem) -> Command? {
    guard item.submenu == nil, let action = item.action else { return nil }
    if action == #selector(ShellWindow.commandDispatch(_:)) { return pageCommands[item.tag] }
    return commands[NSStringFromSelector(action)]
  }

  static func family(for item: NSMenuItem) -> ShortcutFamily? {
    switch item.action {
    case #selector(ShellWindowController.goToSidebarItem(_:)): item.tag == 9 ? .lastSidebarItem : .sidebarItem
    case #selector(ShellWindowController.goToSpace(_:)): .space
    case #selector(ShellWindowController.focusSplitPane(_:)): .splitPane
    default: nil
    }
  }

  private static let textEditing = "Used for text editing."

  /// By selector; the id is the selector without its colon.
  private static let commands: [String: Command] = {
    let rebindable = [
      // Arkt
      "orderFrontStandardAboutPanel:", "checkForUpdates:", "showSettings:", "hide:", "hideOtherApplications:", "unhideAllApplications:",
      "quit:",
      // File
      "newTab:", "newWindow:", "newIncognitoWindow:", "newBlankWindow:", "newLittleArktWindow:", "openLocation:",
      "reopenClosedTab:", "clearTodayTabs:", "performClose:", "pinCurrentTab:", "resetTab:", "shareCurrentPage:",
      "capturePage:", "captureFullPage:", "importFromArc:",
      // Edit
      "copyCurrentURL:", "copyCurrentURLAsMarkdown:", "copyCurrentURLAsQuote:", "pasteURLAsNewTab:",
      "centerSelectionInVisibleArea:",
      // View
      "toggleSidebarVisibility:", "toggleToolbar:", "showSitePreview:", "addSplitPane:", "closeSplitPane:",
      "separatePageFromSplit:", "expandCurrentSplit:", "convertSplitOrientation:", "addSplitRight:", "addSplitLeft:",
      "addSplitTop:", "addSplitBottom:", "nextSplitPane:", "previousSplitPane:", "toggleFullScreen:",
      "clearSiteCookiesAndReload:", "clearSiteCacheAndReload:", "openNetworkInspector:",
      "togglePictureInPicture:",
      // Spaces
      "newSpace:", "renameSpace:", "moveSpaceLeft:", "moveSpaceRight:", "resetSpace:", "togglePinnedSection:",
      "nextSpace:", "previousSpace:", "deleteSpace:",
      // Tabs
      "nextSidebarTab:", "previousSidebarTab:", "cycleRecentTabForward:", "cycleRecentTabBackward:",
      "revealCurrentTab:", "revealTabInSidebar:", "duplicateSelectedTabs:", "newFolder:", "collapseAllFolders:",
      "expandAllFolders:",
      // Window, Help
      "performMiniaturize:", "miniaturizeAll:", "performZoom:", "showLibrary:", "showArchive:", "clearArchive:",
      "arrangeInFront:", "showWelcome:",
    ]
    var table: [String: Command] = [:]
    for selector in rebindable { table[selector] = Command(id: ShortcutActionID(String(selector.dropLast()))) }
    table["searchMenus:"] = Command(id: searchMenus)
    table["closeTab:"] = Command(id: ShortcutActionID("closeTab"), title: "Archive Tab")
    // A field must never lose these keys (maintainer decision 2026-11-16, #828).
    table["undo:"] = Command(id: ShortcutActionID("undo"), readOnlyReason: textEditing)
    table["redo:"] = Command(id: ShortcutActionID("redo"), readOnlyReason: textEditing)
    table["cut:"] = Command(id: ShortcutActionID("cut"), readOnlyReason: textEditing)
    table["copy:"] = Command(id: ShortcutActionID("copy"), readOnlyReason: textEditing)
    table["paste:"] = Command(id: ShortcutActionID("paste"), readOnlyReason: textEditing)
    table["selectAll:"] = Command(id: ShortcutActionID("selectAll"), readOnlyReason: textEditing)
    return table
  }()

  /// Page commands by tag. The ids are names, as Chromium's numbers can change with a roll.
  private static let pageCommands: [Int: Command] = {
    let names: [(EngineCommand, String)] = [
      (.savePage, "savePage"), (.print, "print"), (.find, "find"), (.findNext, "findNext"),
      (.findPrevious, "findPrevious"), (.viewSource, "viewSource"), (.devTools, "devTools"), (.inspect, "inspect"),
      (.console, "console"), (.stop, "stop"), (.reload, "reload"), (.reloadBypassingCache, "reloadBypassingCache"),
      (.zoomReset, "zoomReset"), (.zoomIn, "zoomIn"), (.zoomOut, "zoomOut"), (.back, "back"), (.forward, "forward"),
      (.history, "history"), (.downloads, "downloads"),
    ]
    return Dictionary(uniqueKeysWithValues: names.map {
      ($0.0.rawValue, Command(id: ShortcutActionID("page.\($0.1)")))
    })
  }()
}
