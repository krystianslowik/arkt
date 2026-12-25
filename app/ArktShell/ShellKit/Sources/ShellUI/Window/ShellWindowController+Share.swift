import AppKit

/// Share in the sidebar menus (#362): the system share sheet with the web links of the chosen rows.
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
}
