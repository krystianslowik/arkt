import AppKit

/// Which links the Share items of the sidebar menus share (#362, KB-043, BH-095, BH-126): the web links of the tabs
/// in the chosen rows, in sidebar order, a folder's nested tabs and a split's panes included. Any other link is left
/// out.
enum SidebarShare {
  /// Only http and https links with a host: nobody else can open a local file or an internal page.
  static func isShareable(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
    return url.host()?.isEmpty == false
  }

  /// The tabs in `ids`, in sidebar order.
  @MainActor
  static func tabs(in ids: [NodeID], of source: any SidebarSource) -> [NodeID] {
    ids.flatMap { id -> [NodeID] in
      switch source.node(id) {
      case .tab?: return [id]
      case let container?:
        guard let inner = container.childLocation else { return [] }
        return tabs(in: source.children(of: inner), of: source)
      case nil: return []
      }
    }
  }

  /// The links of `ids`. `page` is the address a tab's open page shows, nil without one: then the saved link counts,
  /// as for Copy Link. A tab counts once, also when its folder is chosen with it. A name and
  /// password in a link are left out (#1172).
  @MainActor
  static func links(of ids: [NodeID], in source: any SidebarSource, page: (NodeID) -> URL?) -> [URL] {
    var seen: Set<NodeID> = []
    return tabs(in: ids, of: source).compactMap { id in
      guard seen.insert(id).inserted, case .tab(_, let saved, _)? = source.node(id) else { return nil }
      let link = page(id) ?? saved
      return isShareable(link) ? link.withoutLogin : nil
    }
  }
}

/// What the share picker is opened with: the links, and the row or the page edge it points at.
struct SidebarShareRequest {
  var links: [URL]
  var view: NSView
  /// In `view`'s coordinates.
  var rect: NSRect
  /// The side of `rect` it opens on: beside a row, below the top edge of a page.
  var edge = NSRectEdge.maxX
}

/// The system share sheet of one window. AppKit does not document that it keeps an open picker, so this holds it until
/// the next Share or until the window goes.
@MainActor
final class SystemSharePicker {
  private var picker: NSSharingServicePicker?
  /// Puts the picker on screen; tests replace it.
  private let present: @MainActor (NSSharingServicePicker, SidebarShareRequest) -> Void
  /// Takes it off again; tests replace it.
  private let dismiss: @MainActor (NSSharingServicePicker) -> Void

  init(present: @escaping @MainActor (NSSharingServicePicker, SidebarShareRequest) -> Void = { picker, request in
    picker.show(relativeTo: request.rect, of: request.view, preferredEdge: request.edge)
  }, dismiss: @escaping @MainActor (NSSharingServicePicker) -> Void = { $0.close() }) {
    self.present = present
    self.dismiss = dismiss
  }

  func show(_ request: SidebarShareRequest) {
    let picker = NSSharingServicePicker(items: request.links)
    self.picker = picker
    present(picker, request)
  }

  /// The window closes: an open sheet goes with it and does not keep it in memory.
  func close() {
    picker.map(dismiss)
    picker = nil
  }
}

extension SidebarController {
  /// Where the share sheet of `ids` points: the first of their rows or Favorite tiles on screen, held to the sidebar's
  /// edges; the sidebar itself when none is. In the coordinates of the window's content view.
  func shareAnchor(for ids: [NodeID]) -> (view: NSView, rect: NSRect)? {
    guard let host = view.window?.contentView else { return nil }
    return shareRow(for: ids) ?? (host, view.convert(view.bounds, to: host))
  }

  /// The same without the sidebar as a last place: nil when none of the rows is on screen.
  func shareRow(for ids: [NodeID]) -> (view: NSView, rect: NSRect)? {
    guard let host = view.window?.contentView else { return nil }
    host.layoutSubtreeIfNeeded()
    let sidebar = view.convert(view.bounds, to: host)
    return ids.lazy.compactMap { self.shareRowFrame($0, in: host) }
      .map { $0.intersection(sidebar) }.first { !$0.isEmpty }.map { (host, $0) }
  }

  private func shareRowFrame(_ node: NodeID, in host: NSView) -> NSRect? {
    if let tile = view.favorites.tile(for: node) { return tile.convert(tile.bounds, to: host) }
    guard let outline = currentPage?.outlineController else { return nil }
    let row = outline.row(for: node)
    guard row >= 0 else { return nil }
    let visible = outline.outlineView.rect(ofRow: row).intersection(outline.outlineView.visibleRect)
    return visible.isEmpty ? nil : outline.outlineView.convert(visible, to: host)
  }
}
