import AppKit
import EngineAPI

/// What another window of the set holds for a row (Tab Handoff, #300).
public enum LiveTabHandoff: Equatable, Sendable {
  /// No other window has a page for the row.
  case notLive
  /// Another window let go of the row's page; the caller moves it.
  /// A pending JavaScript dialog of the page travels with it (`dialog`), and so do a permission question and what
  /// the page asks for (`prompts`).
  case released(TabID, dialog: JavaScriptDialog? = nil, question: PermissionRequest? = nil, prompts: [PagePrompt] = [])
  /// Another window has the page and keeps it (its close is held behind a leave-site prompt).
  case held
}

// MARK: - Tab Handoff (#300, BH-066)

/// Two windows show the same Space, and a tab's page is loaded in one window at a time. Selecting a row whose page is
/// live in another window moves that page here with the engine's no-reload move (`moveTab`, #314), with its history
/// and state (a page of another profile opens again from its address, #610); the window it left shows a
/// `PageNoticeView` where it showed the page, and selecting the row there moves it back. PARITY(BH-066): the move is
/// Arc's Tab Handoff; the placeholder's wording and look are [I].
extension ShellWindowController {
  /// Maps `tab`, which another window just let go of for `node`, and moves it into this window's engine window. The
  /// caller shows it.
  func adoptHandedOffTab(_ tab: TabID, for node: NodeID, dialog: JavaScriptDialog? = nil,
                         question: PermissionRequest? = nil, prompts: [PagePrompt] = []) -> TabID? {
    let slot = self.slot(of: engineProfile(of: node))
    guard let target = ensureEngineWindow(in: slot), engine.canMoveTab(tab, to: target) else {
      // #610: a page cannot change its profile. Its address opens in the row's.
      let url = engine.snapshot(of: tab)?.url ?? Self.blankPage
      engine.closeTab(tab, mode: .skipUnloadHandlers)
      return openPage(url, for: node, in: slot)
    }
    lifecycle.send(.pageOpened, in: slot.profile)
    tabsByNode[node] = tab
    nodeByTab[tab] = node
    sidebarController.markLoaded(node: node)
    // Before the move, so an end the engine reports for the move itself (a confirm or prompt of a tab that stops
    // being active, as Chromium answers a hidden tab's) finds the dialog. Its panel shows once the page is shown.
    if let dialog { javaScriptDialogs.adopt(dialog) }
    if let question { messageCards.adopt(question) }
    pagePrompts.adopt(prompts)
    let shown = currentTab
    slot.activeTab = tab                           // the move's own activation is this window's request
    engine.moveTab(tab, to: target)
    // What is active here stays the shell's choice.
    if let shown, self.slot(ofTab: shown) === slot { activateEngineTab(shown) }
    if let snapshot = engine.snapshot(of: tab) { replay(snapshot, into: node) }
    return tab
  }

  /// Lets go of `node`'s page for another window, which moves it next: the mappings go first, so the tab's later
  /// events reach that window only. The row stays (not loaded here); a shown page leaves the placeholder, a shown pane
  /// closes as when its page closed. The engine's next pick of an active tab here is not followed. `.notLive` for a
  /// row without a page here, `.held` for one whose close is held behind a prompt (it stays).
  func releaseLiveTab(of node: NodeID) -> LiveTabHandoff {
    guard let tab = tabsByNode[node] else { return .notLive }
    guard let snapshot = engine.snapshot(of: tab), !snapshot.isClosing else { return .held }
    tabsByNode[node] = nil
    nodeByTab[tab] = nil
    peek.sourceWillLeave(tab)                      // its hidden Peek closes here (#348)
    findBar.forget(tab)                            // the engine ends its find with the move, no stop call (#134)
    zoomPill.forget(tab)                           // the pill stays with this window's page (#579)
    let dialog = javaScriptDialogs.release(tab)    // its panel goes with it; the new window shows it (#464)
    let question = messageCards.release(tab)
    let prompts = pagePrompts.release(tab)         // a typed password stays behind and is dropped (#122)
    let slot = self.slot(ofTab: tab)
    let wasCurrent = currentTab == tab
    let wasShown = visibleNodes.contains(node)
    if wasCurrent { currentTab = nil }
    let emptiedWindow = !hasPages(in: slot)
    if tab == slot.activeTab {
      slot.activeTab = nil
      if !emptiedWindow { expectEngineReactivation(in: slot) }
    }
    // The engine closes a window whose last tab moved out; this window stays open without one (as after New Window).
    if emptiedWindow { lifecycle.send(.lastPageLeft, in: slot.profile) }
    sidebarController.deactivate(node: node)
    if wasShown { setShown(shownNodes.filter { $0 != node }) }
    if splitState.panes.contains(node) {
      paneDidClose(node, wasFocused: wasCurrent)
    } else {
      hiddenPaneDidClose(node)
    }
    if wasShown, currentTab == nil { showHandoffPlaceholder(for: node) }
    refreshMediaTray()                             // its row goes with the page (#117)
    return .released(tab, dialog: dialog, question: question, prompts: prompts)
  }

  /// The card shows the placeholder for `node` until another tab is shown.
  private func showHandoffPlaceholder(for node: NodeID) {
    let theme = noticeTheme(for: node)
    let placeholder = handoffPlaceholder ?? PageNoticeView(.movedAway, theme: theme)
    if handoffPlaceholder == nil {
      wireNotice(placeholder)
      handoffPlaceholder = placeholder
    }
    placeholder.node = node
    placeholder.show(theme: theme)
    hideSplit()
    rootView.card.setContent(placeholder)
    refreshAddress()
  }
}
