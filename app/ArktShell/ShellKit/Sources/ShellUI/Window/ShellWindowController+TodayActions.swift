import AppKit
import EngineAPI

/// The bottom bar's Clear menu (BH-033) and the two Clear actions behind it (#110): Clear Today Tabs archives every
/// Today row of the current Space (BH-075, KB-019), Clear unselected Today tabs only the rows with nothing selected
/// (BH-078). A row whose page plays media stays in both (BH-076), and so does a folder or split holding one: its
/// page is the one that must not be closed.
extension ShellWindowController {
  /// The identifier that marks the bottom bar's menu in `menuNeedsUpdate(_:)`; the menu is otherwise an ordinary
  /// context menu on the archive button.
  static let todayBarMenuIdentifier = NSUserInterfaceItemIdentifier("dev.arkt.todayBarMenu")

  /// Puts the Clear items on the bottom bar's archive button [I]: the spec gives the strings (BH-033) but not the
  /// control, and the archive button is the bottom bar's only item without an action. The second item needs a
  /// selection of Today rows, so the menu disables it until there is one.
  func wireTodayBarMenu() {
    let menu = NSMenu(title: "")
    menu.identifier = Self.todayBarMenuIdentifier
    menu.autoenablesItems = false
    menu.delegate = self
    let clear = NSMenuItem(title: "Clear Today Tabs", action: #selector(clearTodayTabs(_:)), keyEquivalent: "")
    clear.target = self
    let unselected = NSMenuItem(title: "Clear unselected Today tabs",
                                action: #selector(clearUnselectedTodayTabs(_:)), keyEquivalent: "")
    unselected.target = self
    menu.addItem(clear)
    menu.addItem(unselected)
    let archiveButton = sidebarController.view.archiveButton
    archiveButton.menu = menu
    archiveButton.target = self
    archiveButton.action = #selector(showArchiveInLibrary(_:))
    updateTodayBarMenu(menu)
  }

  /// The sidebar's Archive button (#1199): the Library on the Archive. Its menu stays on the right click.
  @objc func showArchiveInLibrary(_ sender: Any?) { onShowLibrary?(.archive) }

  /// File > Clear Today Tabs (Shift-Cmd-K, KB-019, BH-075): the Today rows of the current Space go to the Archive,
  /// except the ones a window shows (#429).
  @objc public func clearTodayTabs(_ sender: Any?) {
    guard let space = currentSpace else { return }
    clearToday(space)
  }

  /// Every Clear (#413, design/clear-today-tabs): the control above Today, File > Clear Today Tabs, Shift-Cmd-K and
  /// the bottom bar's two items. While the sidebar is on screen the rows `scope` takes collapse upward together on one
  /// spring before they go to the Archive (Reduce Motion: they fade in place); otherwise they go at once. The model
  /// changes when the motion ends, and only for the rows the Clear rules still take then (a row activated, shown in
  /// another window or playing media meanwhile stays). A Clear while one runs is ignored.
  func clearTodayRows(of space: SpaceID, scope: TodayClearPolicy.Scope) {
    let rows = todayRows(of: space, scope: scope)
    guard !rows.isEmpty else { return }
    guard let outline = sidebarController.outline(containing: rows[0]) else {
      archiveToday(rows)
      return
    }
    outline.runTodayExit(rows) { [weak self] in
      guard let self else { return }
      let still = Set(self.todayRows(of: space, scope: scope))
      let remaining = rows.filter(still.contains)
      if !remaining.isEmpty { self.archiveToday(remaining) }
    }
  }

  /// Ends a Clear's exit now, so its rows are archived before the window closes, the app quits, the window is
  /// minimized or an Undo reads the stack. Every Space of the window: a page a Space switch hid has settled already.
  public func settlePendingClear() {
    for space in sidebar.spaceOrder {
      guard let first = sidebar.children(of: .today(space)).first,
            let outline = sidebarController.outline(containing: first) else { continue }
      outline.todayClear.settleNow()
    }
  }

  /// Runs an Undo (`body`); rows a Clear archived come back on the reverse of its spring (#413).
  func withTodayReturnMotion(_ body: () -> Bool) -> Bool {
    guard let outline = sidebarController.currentPage?.outlineController else { return body() }
    return outline.returningClearedRows(body)
  }

  /// The bottom bar's Clear unselected Today tabs (BH-078): the Today rows with nothing selected go, the selected
  /// ones stay; with no selected Today row the action does nothing.
  @objc public func clearUnselectedTodayTabs(_ sender: Any?) {
    guard let space = currentSpace else { return }
    clearUnselectedToday(space)
  }

  /// Clears the unselected Today rows of `space` (BH-078), as one undo unit like Clear Today Tabs.
  func clearUnselectedToday(_ space: SpaceID) {
    let selected = Set(sidebarController.selectedNodes)
    guard Self.holdsSelection(sidebar.children(of: .today(space)), selected, tabs: { self.tabs(in: $0) }) else {
      return
    }
    clearTodayRows(of: space, scope: .unselected)
  }

  /// True when a Clear would take a row: the menu bar item's enabled rule.
  var canClearToday: Bool { currentSpace.map(canClearToday(in:)) ?? false }

  func canClearToday(in space: SpaceID) -> Bool {
    !todayRows(of: space, scope: .all, limit: 1).isEmpty          // asked at every Cmd-T (#561)
  }

  /// True when the menu's second item would clear something: a Today row is selected, and at least one row would go
  /// (unselected and not playing media).
  var canClearUnselectedToday: Bool {
    guard let space = currentSpace else { return false }
    return !todayRows(of: space, scope: .unselected, limit: 1).isEmpty
      && Self.holdsSelection(sidebar.children(of: .today(space)), Set(sidebarController.selectedNodes),
                             tabs: { self.tabs(in: $0) })
  }

  /// The rows a Clear takes, in Today order (BH-075, BH-076, BH-078, #429). A row showing in this window (the current
  /// tab, both panes of a shown Split View) or in another window stays, whatever the scope. A row counts as selected when it or any tab
  /// inside it is (a selected tab in a folder keeps the folder), and as playing when any of its pages plays media, in
  /// any window (#1271). A row with open Developer Tools stays like a playing one (#996).
  /// So does a row whose page would ask before it closes, when the Clear could not let it ask: a page of another
  /// window, one inside a folder, which goes whole, or a hidden Peek, which closes with its page without a question.
  /// A loose row of this window goes through its page's own question.
  /// The row holding the current tab always reads as selected (as `SidebarSelection` seeds it), so Clear unselected
  /// never archives the shown page, nor tears its Split View apart, even after a Cmd-click deselected it.
  func todayRows(of space: SpaceID, scope: TodayClearPolicy.Scope, limit: Int = .max) -> [NodeID] {
    let selected = scope == .all ? [] : Set(sidebarController.selectedNodes)
    let current = currentNode
    let shown = visibleNodes.union(current.map { [$0] } ?? []).union(otherWindowsVisibleNodes?() ?? [])
    return TodayClearPolicy.rows(
      sidebar.children(of: .today(space)), scope: scope, limit: limit,
      isSelected: { row in
        Self.holdsSelection([row], selected, tabs: { self.tabs(in: $0) })
          || current.map(self.tabs(in: row).contains) == true
      },
      playsMedia: { row in
        let isFolder = if case .folder? = self.sidebar.node(row) { true } else { false }
        return self.tabs(in: row).contains {
          self.pagePlaysMedia($0) || self.pageHasOpenTools($0) || self.otherWindowsKeepPage?($0) == true
            || (isFolder ? self.pageHoldsClose($0) : self.hiddenPeekHoldsClose($0))
        }
      },
      isShown: { row in self.tabs(in: row).contains(where: shown.contains) })
  }

  /// Whether a page plays media now (BH-076): the engine's audible state, which Chromium also reports for a muted
  /// page that plays, or its camera, microphone, shared screen or video in its own window (#117: a quiet call
  /// makes no sound). A page that is not loaded cannot play, so a row without one is never exempt.
  func pagePlaysMedia(_ node: NodeID) -> Bool {
    tabsByNode[node].map(playsMedia) ?? false
  }

  /// Whether closing the page of `node` unasked would end something the user has there: media, open Developer Tools, or
  /// what the page asks about before it closes. Counts the Peek it keeps hidden. The unloading of Favorites and the
  /// Clear of another window leave such a page alone.
  func pageIsInUse(_ node: NodeID) -> Bool {
    pagePlaysMedia(node) || pageHasOpenTools(node) || pageHoldsClose(node)
  }

  /// Whether the page of `tab` plays media, or the Peek it keeps hidden does: closing the page closes that Peek too
  /// (#117). Auto-archive, Clear, Close Oldest and the unloading of Favorites all ask this.
  func playsMedia(_ tab: TabID) -> Bool {
    [tab, peek.hiddenPeeks[tab]?.tab].contains { $0.flatMap(engine.snapshot(of:))?.isPlayingOrRecording == true }
  }

  /// Whether `rows` hold any of `selected`: a row itself, or a tab inside it (`tabs` answers for a row).
  static func holdsSelection(_ rows: [NodeID], _ selected: Set<NodeID>,
                             tabs: (NodeID) -> [NodeID]) -> Bool {
    guard !selected.isEmpty else { return false }
    return rows.contains { row in selected.contains(row) || tabs(row).contains(where: selected.contains) }
  }

  /// Enables the two items for the current Space and its selection, and gives the first its command's current key
  /// (#1053).
  func updateTodayBarMenu(_ menu: NSMenu) {
    let binding = ShortcutCatalog.menuBinding(for: ShortcutCommands.clearTodayTabs)
    menu.item(at: 0)?.keyEquivalent = binding?.key ?? ""
    menu.item(at: 0)?.keyEquivalentModifierMask = binding?.modifiers ?? []
    menu.item(at: 0)?.isEnabled = canClearToday
    menu.item(at: 1)?.isEnabled = canClearUnselectedToday
  }
}

extension ShellWindowController: NSMenuDelegate {
  public func menuNeedsUpdate(_ menu: NSMenu) {
    guard menu.identifier == Self.todayBarMenuIdentifier else { return }
    updateTodayBarMenu(menu)
  }
}
