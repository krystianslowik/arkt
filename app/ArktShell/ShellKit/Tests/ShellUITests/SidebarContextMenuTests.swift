import AppKit
import Foundation
import Testing
@testable import ShellUI

/// The sidebar context menus of design/tab-context-menus (#105): titles, order, separators (""), key equivalents,
/// enabled rules, Option alternates and the actions, per row kind. Built as values, so no window is needed.
@MainActor
struct SidebarContextMenuTests {
  private let sidebar = StubSidebar()
  private let work: SpaceID
  private let personal: SpaceID
  private let url = URL(string: "https://example.com/a")!

  init() {
    work = sidebar.addSpace(title: "Work")
    personal = sidebar.addSpace(title: "Personal")
  }

  private var context: SidebarMenuContext {
    SidebarMenuContext(spaces: [(work, "Work"), (personal, "Personal")])
  }

  private func entries(_ target: SidebarMenuTarget, _ context: SidebarMenuContext? = nil) -> [SidebarMenuEntry] {
    SidebarContextMenu.entries(for: target, in: sidebar, context: context ?? self.context)
  }

  /// Titles of the primary items: Option alternates are hidden until Option is held.
  private func titles(_ entries: [SidebarMenuEntry]) -> [String] {
    entries.filter { !$0.isAlternate }.map(\.title)
  }

  private func entry(_ title: String, in entries: [SidebarMenuEntry]) throws -> SidebarMenuEntry {
    try #require(entries.first { $0.title == title }, "no item \(title)")
  }

  // MARK: 3.1 Today tab

  @Test func todayTabMenuMatchesTheDesign() throws {
    let tab = sidebar.addTab(url: url, title: "T", in: .today(work))
    let menu = entries(.rows([tab]))
    #expect(titles(menu) == ["Rename", "Duplicate", "Pin Tab", "Move To", "", "Copy Link", "Share", "",
                             "Archive Below", "Archive"])
    #expect(try entry("Pin Tab", in: menu).command == ShortcutCommands.pinCurrentTab)
    #expect(try entry("Archive", in: menu).command == ShortcutCommands.closeTab)
    #expect(try entry("Rename", in: menu).action == .rename(tab))
    #expect(try entry("Duplicate", in: menu).action == .duplicate([tab]))
    #expect(try entry("Pin Tab", in: menu).action == .pinToggle([tab]))
    #expect(try entry("Archive", in: menu).action == .archive([tab]))
    #expect(try entry("Copy Link", in: menu).action == .copyLinks([tab], markdown: false))
  }

  @Test func copyLinkHasAMarkdownOptionAlternate() throws {
    let tab = sidebar.addTab(url: url, title: "T", in: .today(work))
    let menu = entries(.rows([tab]))
    let index = try #require(menu.firstIndex { $0.title == "Copy Link" })
    let alternate = menu[index + 1]
    #expect(alternate.title == "Copy Link as Markdown")
    #expect(alternate.isAlternate)
    #expect(alternate.modifiers == .option)
    #expect(alternate.action == .copyLinks([tab], markdown: true))
  }

  /// BH-077: Archive Below needs a Today tab below this one.
  @Test func archiveBelowIsEnabledOnlyWithATabBelow() throws {
    let top = sidebar.addTab(url: url, title: "A", in: .today(work))
    let bottom = sidebar.addTab(url: url, title: "B", in: .today(work))
    #expect(try entry("Archive Below", in: entries(.rows([top]))).isEnabled)
    #expect(try entry("Archive Below", in: entries(.rows([top]))).action == .archiveBelow(top))
    #expect(try !entry("Archive Below", in: entries(.rows([bottom]))).isEnabled)
  }

  /// Move To: Favorites, a separator, then every Space in order with the row's own Space disabled (design 3.1).
  @Test func moveToListsFavoritesThenTheSpacesWithTheCurrentOneDisabled() throws {
    let tab = sidebar.addTab(url: url, title: "T", in: .today(work))
    let submenu = try #require(try entry("Move To", in: entries(.rows([tab]))).submenu)
    #expect(submenu.map(\.title) == ["Favorites", "", "Work", "Personal"])
    #expect(submenu[0].action == .moveToFavorites([tab]))
    #expect(!submenu[2].isEnabled)
    #expect(submenu[3].isEnabled)
    #expect(submenu[3].action == .moveToSpace([tab], personal))
  }

  // MARK: 3.2 Pinned tab

  @Test func pinnedTabMenuMatchesTheDesignAndKeepsSeparateFromPinnedTab() throws {
    let tab = sidebar.addTab(url: url, title: "P", in: .pinned(work))
    let menu = entries(.rows([tab]))
    #expect(titles(menu) == ["Rename", "Duplicate", "Unpin Tab", "", "Back to Pinned URL",
                             "Replace Pin with Current Page", "Separate From Pinned Tab", "Edit Pinned URL\u{2026}",
                             "", "Move To", "", "Copy Link", "Share", "", "Close and Keep Pinned"])
    #expect(try entry("Close and Keep Pinned", in: menu).action == .archive([tab]))
    #expect(try entry("Close and Keep Pinned", in: menu).command == ShortcutCommands.closeTab)
    #expect(try entry("Edit Pinned URL\u{2026}", in: menu).isEnabled, "the Edit Pin popover (#363)")
    #expect(try entry("Edit Pinned URL\u{2026}", in: menu).action == .editPin(tab, focus: .url))
    #expect(try entry("Rename", in: menu).action == .rename(tab), "a pinned row keeps its inline rename (#363)")
  }

  /// BH-057, BH-060, BH-061: the reset family needs a page that left its pinned URL.
  @Test func theResetFamilyFollowsTheNavigatedState() throws {
    let tab = sidebar.addTab(url: url, title: "P", in: .pinned(work))
    let resting = entries(.rows([tab]))
    let navigated = entries(.rows([tab]), SidebarMenuContext(spaces: [(work, "Work")], navigatedPins: [tab]))
    for title in ["Back to Pinned URL", "Replace Pin with Current Page", "Separate From Pinned Tab"] {
      #expect(try !entry(title, in: resting).isEnabled)
      #expect(try entry(title, in: navigated).isEnabled)
    }
    #expect(try entry("Back to Pinned URL", in: navigated).action == .resetPinned(tab))
  }

  /// A tab inside a pinned folder is pinned through its folder: no Unpin Tab.
  @Test func aFolderedPinnedTabHasNoPinToggle() {
    let folder = sidebar.addFolder(title: "F", in: .pinned(work))
    let tab = sidebar.addTab(url: url, title: "P", in: .folder(folder))
    #expect(!titles(entries(.rows([tab]))).contains("Unpin Tab"))
  }

  // MARK: 3.3 Favorite

  /// A split in the Favorites (#788, design/favorite-split-tile): Separate All Tabs and Convert, then the Favorite
  /// items that act on a split. No Rename... until #847, not even disabled.
  @Test func favoriteSplitMenuMatchesTheDesign() throws {
    let split = sidebar.addSplit(in: .favorites(profile: "default"))
    sidebar.addTab(url: url, title: "L", in: .split(split))
    sidebar.addTab(url: url, title: "R", in: .split(split))
    let menu = entries(.favorite(split))
    #expect(titles(menu) == ["Separate All Tabs", "Convert to Vertical Split View", "", "Copy Links",
                             "Share Split View", "", "Remove from Favorites", "Close and Keep Favorite"])
    #expect(try entry("Separate All Tabs", in: menu).action == .separateSplit(split))
    #expect(try entry("Convert to Vertical Split View", in: menu).action == .convertSplit(split))
    #expect(try entry("Copy Links as Markdown", in: menu).isAlternate)
    #expect(try entry("Close and Keep Favorite", in: menu).command == ShortcutCommands.closeTab)
    #expect(menu.filter { !$0.isSeparator }.allSatisfy { $0.isEnabled })

    let vertical = sidebar.addSplit(in: .favorites(profile: "default"),
                                    layout: SplitLayoutInfo(orientation: .vertical, widthFactors: [0.5, 0.5]))
    sidebar.addTab(url: url, title: "T", in: .split(vertical))
    sidebar.addTab(url: url, title: "B", in: .split(vertical))
    #expect(titles(entries(.favorite(vertical)))[1] == "Convert to Horizontal Split View")
  }

  @Test func favoriteMenuMatchesTheDesign() throws {
    let favorite = sidebar.addTab(url: url, title: "F", in: .favorites(profile: "default"))
    let menu = entries(.favorite(favorite))
    #expect(titles(menu) == ["Rename\u{2026}", "Change Icon", "Reset Icon", "", "Back to Pinned URL", "Edit Pinned URL\u{2026}", "",
                             "Copy Link", "Share", "", "Remove from Favorites", "Close and Keep Favorite"])
    #expect(try entry("Remove from Favorites", in: menu).action == .removeFromFavorites(favorite))
    #expect(try entry("Close and Keep Favorite", in: menu).action == .archive([favorite]))
    #expect(try !entry("Back to Pinned URL", in: menu).isEnabled)
    #expect(try entry("Rename\u{2026}", in: menu).action == .editPin(favorite, focus: .name),
            "a tile shows no title to edit in place: Rename opens the Edit Pin popover on Name (#363)")
    #expect(try entry("Edit Pinned URL\u{2026}", in: menu).action == .editPin(favorite, focus: .url))
    #expect(try entry("Rename\u{2026}", in: menu).isEnabled)
    #expect(try entry("Edit Pinned URL\u{2026}", in: menu).isEnabled)
    #expect(try entry("Change Icon", in: menu).isEnabled)
    #expect(try !entry("Reset Icon", in: menu).isEnabled)
  }

  // MARK: 3.4 Folder

  @Test func folderMenuMatchesTheDesign() throws {
    let folder = sidebar.addFolder(title: "F", in: .pinned(work))
    let menu = entries(.rows([folder]))
    #expect(titles(menu) == ["Rename", "Change Icon", "Reset Icon", "", "Duplicate", "Share", "", "Copy All Links",
                             "Paste URL as New Tab", "", "Move To", "Delete"])
    #expect(try !entry("Share", in: menu).isEnabled, "an empty folder has no link (#362)")
    #expect(try entry("Change Icon", in: menu).isEnabled)
    #expect(try !entry("Reset Icon", in: menu).isEnabled)
    #expect(try entry("Delete", in: menu).action == .deleteFolder(folder))
    #expect(try entry("Copy All Links", in: menu).action == .copyLinks([folder], markdown: false))
    let alternate = try entry("Copy All as Markdown Links", in: menu)
    #expect(alternate.isAlternate)
    #expect(alternate.action == .copyLinks([folder], markdown: true))
    let moveTo = try #require(try entry("Move To", in: menu).submenu)
    #expect(moveTo.map(\.title) == ["Work", "Personal"], "folders cannot be Favorites")
  }

  @Test func resetIconIsEnabledOnlyForTheNodeWithAnOverride() throws {
    let favorite = sidebar.addTab(url: url, title: "F", in: .favorites(profile: "default"))
    let folder = sidebar.addFolder(title: "Folder", in: .pinned(work))
    sidebar.setNodeIcon(favorite, to: .symbol("star"))
    #expect(try entry("Reset Icon", in: entries(.favorite(favorite))).isEnabled)
    #expect(try !entry("Reset Icon", in: entries(.rows([folder]))).isEnabled)
    sidebar.setNodeIcon(favorite, to: nil)
    sidebar.setNodeIcon(folder, to: .emoji("\u{1F680}"))
    #expect(try !entry("Reset Icon", in: entries(.favorite(favorite))).isEnabled)
    #expect(try entry("Reset Icon", in: entries(.rows([folder]))).isEnabled)
  }

  @Test func pasteURLAsNewTabNeedsAURLOnTheClipboard() throws {
    let folder = sidebar.addFolder(title: "F", in: .pinned(work))
    #expect(try !entry("Paste URL as New Tab", in: entries(.rows([folder]))).isEnabled)
    let withURL = SidebarMenuContext(spaces: [(work, "Work")], clipboardHasURL: true)
    let item = try entry("Paste URL as New Tab", in: entries(.rows([folder]), withURL))
    #expect(item.isEnabled)
    #expect(item.action == .pasteURLAsNewTab(.folder(folder)))
  }

  // MARK: 3.5 Split and 3.6 pane

  @Test func splitMenuMatchesTheDesign() throws {
    let split = sidebar.addSplit(in: .today(work))
    sidebar.addTab(url: url, title: "L", in: .split(split))
    sidebar.addTab(url: url, title: "R", in: .split(split))
    let menu = entries(.rows([split]))
    #expect(titles(menu) == ["Rename", "Duplicate Split View", "", "Separate All Tabs",
                             "Convert to Vertical Split View", "", "Pin Tab", "Move To", "Share Split View"])
    #expect(try entry("Rename", in: menu).isEnabled, "a split takes a name (#787)")
    #expect(try entry("Rename", in: menu).action == .rename(split), "the row's inline field, as tabs and folders")
    #expect(try entry("Separate All Tabs", in: menu).action == .separateSplit(split))
    #expect(try entry("Pin Tab", in: menu).action == .pinToggle([split]))
  }

  @Test func paneMenuMatchesTheDesign() throws {
    let split = sidebar.addSplit(in: .today(work))
    let left = sidebar.addTab(url: url, title: "L", in: .split(split))
    let right = sidebar.addTab(url: url, title: "R", in: .split(split))
    let menu = entries(.rows([left]))
    #expect(titles(menu) == ["Mute", "Duplicate Split View", "Archive Below", "Share", "",
                             "Remove Tab from Split View", "Archive"])
    #expect(try !entry("Mute", in: menu).isEnabled, "a pane without a page has nothing to mute")
    #expect(try entry("Duplicate Split View", in: menu).action == .duplicateSplit(split))
    #expect(try entry("Archive Below", in: menu).isEnabled)
    #expect(try !entry("Archive Below", in: entries(.rows([right]))).isEnabled)
    #expect(try entry("Remove Tab from Split View", in: menu).action == .removePane(left))
    #expect(try entry("Archive", in: menu).action == .archive([left]))
  }

  // MARK: Mute (#364, BH-126)

  @Test func paneMuteTogglesForALoadedPane() throws {
    let split = sidebar.addSplit(in: .today(work))
    let left = sidebar.addTab(url: url, title: "L", in: .split(split))
    sidebar.addTab(url: url, title: "R", in: .split(split))
    var loaded = context
    loaded.loadedTabs = [left]
    let mute = try entry("Mute", in: entries(.rows([left]), loaded))
    #expect(mute.isEnabled)
    #expect(mute.action == .toggleMute(left))

    loaded.audio = [left: .muted]
    let menu = entries(.rows([left]), loaded)
    #expect(titles(menu).first == "Unmute")
    #expect(try entry("Unmute", in: menu).action == .toggleMute(left))
  }

  @Test func todayTabOffersMuteOnlyWhilePlayingOrMuted() throws {
    let tab = sidebar.addTab(url: url, title: "T", in: .today(work))
    var playing = context
    playing.loadedTabs = [tab]
    #expect(!titles(entries(.rows([tab]), playing)).contains("Mute"), "a silent tab keeps the design's menu")

    playing.audio = [tab: .playing]
    #expect(titles(entries(.rows([tab]), playing)) == ["Rename", "Duplicate", "Pin Tab", "Move To", "", "Mute", "",
                                                       "Copy Link", "Share", "", "Archive Below", "Archive"])
    #expect(try entry("Mute", in: entries(.rows([tab]), playing)).action == .toggleMute(tab))

    playing.audio = [tab: .muted]
    #expect(try entry("Unmute", in: entries(.rows([tab]), playing)).isEnabled)
  }

  /// A row that shows sound has a page, so its Mute is never shown disabled: a disabled item takes the click and
  /// sends nothing (#364, menu clicks that did not reach the shell).
  @Test(arguments: [TabAudio.playing, .muted])
  func soundingRowMuteIsEnabledWithoutLoadedState(_ audio: TabAudio) throws {
    let tab = sidebar.addTab(url: url, title: "T", in: .today(work))
    let split = sidebar.addSplit(in: .today(work))
    let pane = sidebar.addTab(url: url, title: "L", in: .split(split))
    sidebar.addTab(url: url, title: "R", in: .split(split))
    var sounding = context
    sounding.audio = [tab: audio, pane: audio]
    #expect(try entry(audio.toggleTitle, in: entries(.rows([tab]), sounding)).isEnabled)
    #expect(try entry(audio.toggleTitle, in: entries(.rows([pane]), sounding)).isEnabled)
  }

  @Test func pinnedTabOffersMuteWhilePlaying() throws {
    let tab = sidebar.addTab(url: url, title: "P", in: .pinned(work))
    var playing = context
    playing.loadedTabs = [tab]
    playing.audio = [tab: .playing]
    let menu = titles(entries(.rows([tab]), playing))
    let moveTo = try #require(menu.firstIndex(of: "Move To"))
    #expect(Array(menu[moveTo...(moveTo + 3)]) == ["Move To", "", "Mute", ""])
  }

  @Test func audioStateFollowsMuteFirst() {
    #expect(TabAudio(isAudible: false, isMuted: false) == .silent)
    #expect(TabAudio(isAudible: true, isMuted: false) == .playing)
    #expect(TabAudio(isAudible: true, isMuted: true) == .muted)
    #expect(TabAudio(isAudible: false, isMuted: true) == .muted, "a muted tab shows its state so it can be unmuted")
    #expect(TabAudio.playing.toggleTitle == "Mute")
    #expect(TabAudio.muted.toggleTitle == "Unmute")
    #expect(TabAudio.silent.toggleTitle == "Mute")
  }

  // MARK: 3.7 Multi-selection

  @Test func multiSelectionMenuMatchesTheDesign() throws {
    let ids = (0..<3).map { sidebar.addTab(url: url, title: "T\($0)", in: .today(work)) }
    let menu = entries(.rows(ids))
    #expect(titles(menu) == ["Open in Split View", "New Folder", "", "Duplicate", "Pin Tabs", "Move To", "",
                             "Copy Links", "Share", "", "Archive"])
    #expect(try entry("Open in Split View", in: menu).action == .openInSplitView(ids))
    #expect(try entry("New Folder", in: menu).action == .newFolder(ids))
    #expect(try entry("Archive", in: menu).action == .archive(ids))
    #expect(try entry("Pin Tabs", in: menu).action == .pinToggle(ids))
  }

  /// BH-116, BH-117: Open in Split View takes 2 to 4 plain tabs.
  @Test func openInSplitViewNeedsTwoToFourPlainTabs() throws {
    let ids = (0..<5).map { sidebar.addTab(url: url, title: "T\($0)", in: .today(work)) }
    #expect(try entry("Open in Split View", in: entries(.rows(Array(ids.prefix(4))))).isEnabled)
    #expect(try !entry("Open in Split View", in: entries(.rows(ids))).isEnabled)
    let split = sidebar.addSplit(in: .today(work))
    sidebar.addTab(url: url, title: "L", in: .split(split))
    #expect(try !entry("Open in Split View", in: entries(.rows([ids[0], split]))).isEnabled)
  }

  @Test func aSelectionOfPinnedTabsOffersUnpinTabs() throws {
    let ids = (0..<2).map { sidebar.addTab(url: url, title: "P\($0)", in: .pinned(work)) }
    #expect(titles(entries(.rows(ids))).contains("Unpin Tabs"))
  }

  // MARK: 3.8 Empty area

  @Test func emptyAreaMenuMatchesTheDesign() throws {
    let menu = entries(.empty(work))
    #expect(titles(menu) == ["New Tab", "New Folder", "Paste URL as New Tab", "", "Clear Today Tabs"])
    #expect(try entry("New Tab", in: menu).command == ShortcutCommands.newTab)
    #expect(try entry("New Tab", in: menu).action == .newTab)
    #expect(try entry("New Folder", in: menu).action == .newEmptyFolder(work))
    #expect(try entry("Paste URL as New Tab", in: menu).action == .pasteURLAsNewTab(.today(work)))
    #expect(try !entry("Clear Today Tabs", in: menu).isEnabled, "the Space has no Today tabs")
    #expect(try entry("Clear Today Tabs", in: menu).command == ShortcutCommands.clearTodayTabs, "KB-019 (#110)")
    sidebar.addTab(url: url, title: "T", in: .today(work))
    let filled = try entry("Clear Today Tabs", in: entries(.empty(work)))
    #expect(filled.isEnabled)
    #expect(filled.action == .clearToday(work))
  }

  // MARK: Keys (#1053)

  /// Every menu with a key in it, and its items' commands by title. No other item shows a key: the menu bar is the
  /// only place one fires from when no menu is open.
  private func keyedMenus() -> [(entries: [SidebarMenuEntry], commands: [String: ShortcutActionID])] {
    let tabs = (0..<2).map { sidebar.addTab(url: url, title: "T\($0)", in: .today(work)) }
    let pinned = sidebar.addTab(url: url, title: "P", in: .pinned(work))
    let favorite = sidebar.addTab(url: url, title: "F", in: .favorites(profile: "default"))
    let favoriteSplit = sidebar.addSplit(in: .favorites(profile: "default"))
    let split = sidebar.addSplit(in: .today(work))
    let pane = sidebar.addTab(url: url, title: "L", in: .split(split))
    let (pin, close) = (ShortcutCommands.pinCurrentTab, ShortcutCommands.closeTab)
    return [
      (entries(.rows([tabs[0]])), ["Pin Tab": pin, "Archive": close]),
      (entries(.rows([pinned])), ["Unpin Tab": pin, "Close and Keep Pinned": close]),
      (entries(.favorite(favorite)), ["Close and Keep Favorite": close]),
      (entries(.favorite(favoriteSplit)), ["Close and Keep Favorite": close]),
      (entries(.rows([split])), ["Pin Tab": pin]),
      (entries(.rows([pane])), ["Archive": close]),
      (entries(.rows(tabs)), ["Pin Tabs": pin, "Archive": close]),
      (entries(.empty(work)), ["New Tab": ShortcutCommands.newTab,
                               "Clear Today Tabs": ShortcutCommands.clearTodayTabs]),
    ]
  }

  /// The keys the built menus show, against `expected` for each item's command.
  private func expectKeys(_ expected: [ShortcutActionID: ShortcutBinding], in shortcuts: NSMenu,
                          sourceLocation: SourceLocation = #_sourceLocation) {
    for (entries, commands) in keyedMenus() {
      let menu = SidebarContextMenu.menu(entries, target: sidebar, action: #selector(NSObject.isEqual(_:)),
                                         shortcuts: shortcuts)
      #expect(Set(commands.keys).isSubset(of: menu.items.map(\.title)), sourceLocation: sourceLocation)
      for item in menu.items where !item.isSeparatorItem {
        let binding = commands[item.title].flatMap { expected[$0] }
        #expect(item.keyEquivalent == binding?.key ?? "", "\(item.title)", sourceLocation: sourceLocation)
        if let binding {
          #expect(item.keyEquivalentModifierMask == binding.modifiers, "\(item.title)", sourceLocation: sourceLocation)
        }
      }
    }
  }

  private static let defaultKeys: [ShortcutActionID: ShortcutBinding] = [
    ShortcutCommands.closeTab: ShortcutBinding(key: "w", modifiers: .command),
    ShortcutCommands.pinCurrentTab: ShortcutBinding(key: "d", modifiers: .command),
    ShortcutCommands.newTab: ShortcutBinding(key: "t", modifiers: .command),
    ShortcutCommands.clearTodayTabs: ShortcutBinding(key: "k", modifiers: [.command, .shift]),
  ]

  /// Runs `body` with the app's menu bound to a shortcut editor that loaded `saved`.
  private func withShortcuts(saved: [ShortcutActionID: ShortcutBinding] = [:],
                             _ body: (NSMenu, ShortcutEditorModel) throws -> Void) throws {
    _ = NSApplication.shared                    // the app's menu sets its Services and Window menus on it
    let suite = "dev.arkt.tests.contextMenuKeys.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let menu = MainMenu.make(commands: AppCommands()).menu
    let catalog = ShortcutCatalog.definitions(from: menu)
    let writer = ShortcutEditorModel(catalog: catalog, defaults: defaults)
    for (id, binding) in saved { writer.setBinding(binding, for: id) }
    let model = ShortcutEditorModel(catalog: catalog, defaults: defaults)
    ShortcutCatalog.bind(model: model, to: menu)
    defer { ShortcutCatalog.unbind(from: menu) }
    try body(menu, model)
  }

  @Test func theItemsShowTheirCommandsDefaultKeys() throws {
    try withShortcuts { menu, _ in expectKeys(Self.defaultKeys, in: menu) }
  }

  /// A shifted character and an arrow included: the menus set them as the menu bar does.
  @Test func theItemsShowChangedKeys() throws {
    let rightArrow = String(try #require(UnicodeScalar(NSRightArrowFunctionKey)))
    let changed: [ShortcutActionID: ShortcutBinding] = [
      ShortcutCommands.closeTab: ShortcutBinding(key: "u", modifiers: .command),
      ShortcutCommands.pinCurrentTab: ShortcutBinding(key: "u", modifiers: [.command, .control]),
      ShortcutCommands.newTab: ShortcutBinding(key: rightArrow, modifiers: [.command, .control, .option]),
      ShortcutCommands.clearTodayTabs: ShortcutBinding(key: "+", modifiers: [.command, .control, .shift]),
    ]
    try withShortcuts { menu, model in
      model.needsShift = { $0 == "+" }                // by the test, not by this Mac's keyboard layout
      for (id, binding) in changed { model.setBinding(binding, for: id) }
      // A character typed with Shift stands without it (#1068).
      var held = changed
      held[ShortcutCommands.clearTodayTabs] = ShortcutBinding(key: "+", modifiers: [.command, .control])
      expectKeys(held, in: menu)
    }
  }

  @Test func theItemsOfCommandsWithoutAKeyShowNone() throws {
    try withShortcuts { menu, model in
      for id in Self.defaultKeys.keys { model.setBinding(nil, for: id) }
      expectKeys([:], in: menu)
    }
  }

  /// Each command in turn is saved on Cmd-C, which Copy keeps: the saved key does nothing, so its items show none.
  @Test func theItemsOfAnUnavailableKeyShowNone() throws {
    for id in Self.defaultKeys.keys {
      try withShortcuts(saved: [id: ShortcutBinding(key: "c", modifiers: .command)]) { menu, model in
        #expect(model.blockedOverrides[id] != nil)
        expectKeys(Self.defaultKeys.filter { $0.key != id }, in: menu)
      }
    }
  }
}
