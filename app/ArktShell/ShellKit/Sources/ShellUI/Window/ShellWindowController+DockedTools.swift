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
      let isFullscreen = tab.flatMap { engine.snapshot(of: $0)?.isTabFullscreen } ?? false
      card.setDockedTools(isFullscreen ? nil : tab.flatMap { service.dockedTools(of: $0) })
    }
  }

  /// `tab`'s tools came, went, changed sides or moved their divider. What lies over the page follows at once. New tools
  /// take the keyboard; when they go and had it, the page gets it.
  func dockedToolsChanged(in tab: TabID) {
    let hadTools = card(showing: tab)?.dockedTools != nil
    let hadKeyboard = card(showing: tab)?.dockedTools?.holdsKeyboard ?? false
    refreshDockedTools()
    guard let card = card(showing: tab) else { return }
    card.needsLayout = true
    card.layoutSubtreeIfNeeded()
    placeMessagesAgain()
    guard tab == currentTab, !peek.isOpen, !commandBar.isVisible, let window, window.attachedSheet == nil
    else { return }
    if let tools = card.dockedTools {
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
    permissionPrompts.refresh()
    statusPill.refresh()
    placeSheetAgain()
  }

  /// What a dialog or a permission question of `tab` points at: its page while that is on screen, and the whole page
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

  /// An F6 that neither the page nor the tools used: from the page to its docked tools, from there to the infobar
  /// strip, and from the strip (which handles its own F6) or without one back to the page.
  func moveKeyboardOnF6(_ event: NSEvent, in tab: TabID?) -> Bool {
    guard InfobarPanel.isStripShortcut(event), !peek.isOpen, let current = currentTab, tab == nil || tab == current,
          let tools = card(showing: current)?.dockedTools else { return focusInfobarStrip(event, in: tab) }
    if !tools.holdsKeyboard {
      tools.tools.focus()
    } else if !focusInfobarStrip(event, in: current) {
      engine.focusPage(of: current)
    }
    return true
  }
}
