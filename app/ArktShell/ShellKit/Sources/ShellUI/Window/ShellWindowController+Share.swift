import AppKit

/// Share in the sidebar menus (#362) and in the File menu (#1171): the system share sheet with web links.
extension ShellWindowController {
  /// The address `node`'s open page shows; nil without an open page.
  func pageURL(of node: NodeID) -> URL? {
    tabsByNode[node].flatMap { engine.snapshot(of: $0)?.url }
  }

  /// Opens the share sheet at the first of `ids`. Nothing opens without a link: the rows can change while their menu
  /// is open.
  func share(_ ids: [NodeID]) {
    let links = SidebarShare.links(of: ids, in: sidebar, page: pageURL(of:))
    guard !links.isEmpty, let anchor = sidebarController.shareAnchor(for: ids) else { return }
    showSharePicker(SidebarShareRequest(links: links, view: anchor.view, rect: anchor.rect))
  }

  // MARK: File > Share (#1171, KB-043)

  /// Shares the page the window shows: an open Peek's, as Copy URL does, else the current tab's (in a split the focused
  /// pane's). Other selected rows do not count. The sheet opens at the tab's row; a page without a row on screen has it
  /// below its own top edge.
  @objc public func shareCurrentPage(_ sender: Any?) {
    guard let link = currentPageLink else { return }
    if !peek.isOpen, isSidebarVisible, let node = currentNode,
       let row = sidebarController.shareRow(for: [node] + [splitState.split].compactMap { $0 }) {
      return showSharePicker(SidebarShareRequest(links: [link], view: row.view, rect: row.rect))
    }
    let page = currentPageArea
    showSharePicker(SidebarShareRequest(links: [link], view: rootView,
                                        rect: NSRect(x: page.midX.rounded(), y: page.minY, width: 1, height: 1),
                                        edge: .maxY))         // the root view is flipped: below
  }

  func validateShareMenuItem(_ item: NSMenuItem) -> Bool? {
    item.action == #selector(shareCurrentPage(_:)) ? currentPageLink != nil : nil
  }

  /// The web link of the page the window shows, without a name and password; nil without one.
  private var currentPageLink: URL? {
    if let session = peek.session {
      let url = engine.snapshot(of: session.tab)?.url ?? session.url
      return SidebarShare.isShareable(url) ? url.withoutLogin : nil
    }
    if let node = currentNode { return SidebarShare.links(of: [node], in: sidebar, page: pageURL(of:)).first }
    guard let url = currentTab.flatMap({ engine.snapshot(of: $0)?.url }), SidebarShare.isShareable(url) else {
      return nil
    }
    return url.withoutLogin
  }

  /// Where that page is, in the root view.
  private var currentPageArea: NSRect {
    rootView.layoutSubtreeIfNeeded()
    if let card = peek.overlay?.card { return card.convert(card.bounds, to: rootView) }
    let split = rootView.split
    if rootView.showsSplit, split.paneCards.indices.contains(split.focusedIndex) {
      return rootView.convert(split.paneCards[split.focusedIndex].frame, from: split)
    }
    return rootView.card.frame
  }
}
