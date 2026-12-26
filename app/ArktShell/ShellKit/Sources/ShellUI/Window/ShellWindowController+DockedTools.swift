import AppKit
import EngineAPI

// Developer Tools docked in the page's card (#996, design/docked-tools). The tools belong to a tab and show with it, in
// the single card and in each pane of a split, also in a private window. The engine announces their changes but not a
// tab switch, so the shell asks again each time it shows other pages. Nothing about them is stored here.
extension ShellWindowController {
  /// The card that shows `tab`'s page; nil while the page is not on a card of this window (a Peek has its own).
  func card(showing tab: TabID) -> ContentCardView? {
    guard let page = engine.contentView(for: tab) else { return nil }
    return pageCards.first { $0.contentView === page }
  }

  /// Gives every card the tools of the page it shows, and takes them off the rest. A page in full screen has none.
  func refreshDockedTools() {
    guard let service = engine.dockedTools else { return }
    let tabs = Array(tabsByNode.values) + privateTabs
    for card in pageCards {
      let tab = card.contentView.flatMap { page in tabs.first { engine.contentView(for: $0) === page } }
      if let tab { service.setDockingAllowed(true, in: tab) }        // it may have been a Peek's page
      giveTools(of: tab, to: card)
    }
    giveKeyboardOfHiddenPageToTools()
  }

  private func giveTools(of tab: TabID?, to card: ContentCardView) {
    let isFullscreen = tab.flatMap { engine.snapshot(of: $0)?.isTabFullscreen } ?? false
    card.setDockedTools(isFullscreen ? nil : tab.flatMap { engine.dockedTools?.dockedTools(of: $0) })
  }

  private func giveKeyboardOfHiddenPageToTools() {
    // The page may have had the keyboard before its tools hid it, or got it before they came back with it.
    if let holder = window?.firstResponder as? NSView { _ = toolsTakeKeyboard(insteadOf: holder) }
  }

  // MARK: Archiving

  /// Whether `node`'s page is being inspected, by docked tools or by tools in their own window. Clear Today and
  /// auto-archive leave it alone: they would close the tools with their console without a word.
  func pageHasOpenTools(_ node: NodeID) -> Bool {
    engineTab(of: node).flatMap { engine.dockedTools?.hasOpenTools($0) } ?? false
  }

  /// The inspected tabs and the splits they are panes of, for auto-archive.
  var nodesWithOpenTools: Set<NodeID> {
    var result: Set<NodeID> = []
    for node in tabsByNode.keys where pageHasOpenTools(node) {
      result.insert(node)
      if case .split(let split)? = sidebar.parent(of: node) { result.insert(split) }
    }
    return result
  }

  // MARK: Keyboard

  func wireDockedToolsKeyboard(of window: ShellWindow) {
    window.takesKeyboardInstead = { [weak self] view in self?.toolsTakeKeyboard(insteadOf: view) ?? false }
    window.keyboardDidMove = { [weak self] view in self?.focusPaneOfTools(holding: view) }
  }

  /// A page that its tools hide never has the keyboard, whoever gives it (F6, a tab switch, the engine): the tools get
  /// it. False when `view` is in no such page.
  private func toolsTakeKeyboard(insteadOf view: NSView) -> Bool {
    guard let card = pageCards.first(where: { card in card.contentView.map(view.isDescendant(of:)) ?? false }),
          card.toolsHidePage, let tools = card.dockedTools else { return false }
    tools.tools.focus()
    return tools.holdsKeyboard
  }

  /// The keyboard went to `view`. In the tools of another pane it makes that pane the current one, so that Cmd-W closes
  /// the tab whose tools have it.
  private func focusPaneOfTools(holding view: NSView) {
    let split = rootView.split
    guard splitState.split != nil,
          let index = split.paneCards.firstIndex(where: { card in
            card.dockedTools.map(view.isDescendant(of:)) ?? false
          }), index != split.focusedIndex || currentTab == nil else { return }
    focusPane(at: index)                                              // gives the keyboard to that pane's page
    if let window, window.firstResponder !== view { window.makeFirstResponder(view) }
  }

  /// `tab`'s tools came, went, changed sides or moved their divider. What lies over the page follows at once. New tools
  /// take the keyboard; when they go and had it, the page gets it. The bar of device mode does neither: its tools have
  /// the keyboard in their own window. Asked for each step of a dragged divider, so it looks at this tab only.
  func dockedToolsChanged(in tab: TabID) {
    guard let card = card(showing: tab) else { return }               // asked again when the tab shows
    let hadTools = card.dockedTools?.isMainPart ?? false
    let hadKeyboard = card.dockedTools?.holdsKeyboard ?? false
    giveTools(of: tab, to: card)
    giveKeyboardOfHiddenPageToTools()
    card.needsLayout = true
    card.layoutSubtreeIfNeeded()
    placeMessagesAgain()
    guard tab == currentTab, !peek.isOpen, !commandBar.isVisible, let window, window.attachedSheet == nil
    else { return }
    if let tools = card.dockedTools, tools.isMainPart {
      if !hadTools { tools.tools.focus() }
    } else if hadTools, hadKeyboard || window.firstResponder == nil || window.firstResponder === window {
      // The engine took the view out before it told us, and AppKit gave its keyboard to the window.
      engine.focusPage(of: tab)
    }
  }

  private func placeMessagesAgain() {
    infobarStrips.refresh()
    refreshInfobarHeights()
    javaScriptDialogs.refresh()
    messageCards.refresh()
    statusPill.refresh()
    placeSheetAgain()
  }

  /// What a dialog or a message card of `tab` points at: its page while that is on screen, and the whole page
  /// area of its card while docked tools leave the page too little room.
  func pageMessageAnchor(of tab: TabID) -> NSView? {
    if let anchor = card(showing: tab)?.pageMessageAnchor, anchor.window != nil, !anchor.isHiddenOrHasHiddenAncestor {
      return anchor
    }
    guard let view = engine.contentView(for: tab), view.window != nil, !view.isHiddenOrHasHiddenAncestor else {
      return nil
    }
    return view
  }

  /// An F6 that neither the page nor the tools used: from the page to its docked tools, from there to the card or
  /// infobar strip over the page (which handle their own F6), and without one back to the page.
  func moveKeyboardOnF6(_ event: NSEvent, in tab: TabID?) -> Bool {
    guard InfobarPanel.isStripShortcut(event), !peek.isOpen, let current = currentTab, tab == nil || tab == current,
          let card = card(showing: current), let tools = card.dockedTools, !card.pageCoversTools
    else { return focusInfobarStrip(event, in: tab) }
    if !tools.holdsKeyboard {
      tools.tools.focus()
    } else if !focusInfobarStrip(event, in: current) {
      engine.focusPage(of: current)
    }
    return true
  }
}
