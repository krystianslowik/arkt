import Foundation

/// The two groups of a column on the Library's board (#635).
enum SpacesGroup: Hashable, Sendable {
  case pinned, today

  var title: String {
    switch self {
    case .pinned: "Pinned"
    case .today: "Today"
    }
  }

  func location(in space: SpaceID) -> SidebarLocation {
    switch self {
    case .pinned: .pinned(space)
    case .today: .today(space)
    }
  }
}

/// One line of a column: a group's heading, or a row of the sidebar. A Split View is one line, as the board always
/// moves it whole; a folder's rows follow it while it is open.
enum SpacesLine: Hashable, Sendable {
  case heading(SpacesGroup)
  case row(NodeID, level: Int)

  var node: NodeID? {
    if case .row(let node, _) = self { node } else { nil }
  }
}

/// What a column shows.
struct SpacesColumn: Equatable, Sendable {
  var id: SpaceID
  var title: String
  var lines: [SpacesLine]
  /// The tabs in it, those in folders and Split Views included; with a search, the ones found.
  var tabCount: Int

  var nodes: [NodeID] { lines.compactMap(\.node) }

  var accessibilityLabel: String { "\(title), \(tabCount.formatted()) \(tabCount == 1 ? "tab" : "tabs")" }
}

/// What the board reads from the sidebar. Pure: no views, no windows.
@MainActor
struct SpacesBoardModel {
  let source: any SidebarSource
  /// The search; empty shows everything.
  var query = ""
  /// The folders whose rows show. The board's own: it starts with every folder closed and changes none in the sidebar.
  var openFolders: Set<NodeID> = []

  private var needle: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
  var isSearching: Bool { !needle.isEmpty }

  func columns() -> [SpacesColumn] { source.spaceOrder.compactMap(column) }

  func column(_ space: SpaceID) -> SpacesColumn? {
    guard let info = source.space(space) else { return nil }
    var lines: [SpacesLine] = []
    var count = 0
    for group in [SpacesGroup.pinned, .today] {
      let found = rows(at: group.location(in: space), level: 0)
      count += found.count
      if !found.lines.isEmpty { lines += [.heading(group)] + found.lines }
    }
    return SpacesColumn(id: space, title: info.title, lines: lines, tabCount: count)
  }

  private func rows(at location: SidebarLocation, level: Int, matchAll: Bool = false)
    -> (lines: [SpacesLine], count: Int) {
    var lines: [SpacesLine] = []
    var count = 0
    for id in source.children(of: location) {
      switch source.node(id) {
      case .folder?:
        // A folder found by its name counts with all its rows, one found through its tabs with those.
        let named = !matchAll && isSearching && matches(title(of: id))
        let inside = rows(at: .folder(id), level: level + 1, matchAll: matchAll || named)
        guard !isSearching || matchAll || named || !inside.lines.isEmpty else { continue }
        lines.append(.row(id, level: level))
        if isOpen(id) || (isSearching && !named && !matchAll) { lines += inside.lines }
        count += inside.count
      case .split?:
        let panes = source.children(of: .split(id))
        guard matchAll || !isSearching || matches(title(of: id)) || panes.contains(where: matches) else { continue }
        lines.append(.row(id, level: level))
        count += panes.count
      case .tab?:
        guard matchAll || !isSearching || matches(id) else { continue }
        lines.append(.row(id, level: level))
        count += 1
      case nil: continue
      }
    }
    return (lines, count)
  }

  func isOpen(_ folder: NodeID) -> Bool { openFolders.contains(folder) }

  /// A tab is found by its title or its site.
  private func matches(_ id: NodeID) -> Bool {
    if matches(title(of: id)) { return true }
    guard case .tab(_, let url, _)? = source.node(id), let host = HostDisplay.host(of: url) else { return false }
    return matches(host)
  }

  /// As the Archive's search: case, accents and width do not matter.
  private func matches(_ text: String) -> Bool {
    text.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != nil
  }

  /// A row's title, as the sidebar writes it: a Split View without a name has the titles of its tabs.
  func title(of id: NodeID) -> String {
    switch source.node(id) {
    case .tab(_, let url, let title)?: HostDisplay.title(title, for: url)
    case .folder(_, let title)?: title
    case .split?:
      source.splitTitle(id) ?? source.children(of: .split(id)).map(title(of:)).joined(separator: " | ")
    case nil: ""
    }
  }

  /// "<title>, pinned" or "<title>" (design/library-spaces); a folder and a Split View say what they are.
  func accessibilityLabel(of id: NodeID) -> String {
    var parts = [title(of: id)]
    switch source.node(id) {
    case .folder?:
      let count = SidebarShare.tabs(in: [id], of: source).count
      parts += ["folder", "\(count.formatted()) \(count == 1 ? "tab" : "tabs")"]
    case .split?: parts.append("Split View")
    case .tab?, nil: break
    }
    if case .pinned? = source.section(containing: id) { parts.append("pinned") }
    return parts.joined(separator: ", ")
  }

  // MARK: Drops

  /// Where a drop lands, and how the column shows it.
  struct Drop: Equatable, Sendable {
    enum Mark: Equatable, Sendable {
      /// The whole column is the target.
      case column
      /// A line before this line (the number of lines: after the last), indented to `level`.
      case line(before: Int, level: Int)
      /// The folder on this line takes the rows.
      case folder(line: Int)
    }
    var place: SpacesPlace
    var mark: Mark
  }

  /// The drop of `dragged` over `line` (nil: the header, the well or below the last line) at `fraction` of its height,
  /// 0 at its top. Nil where nothing may land: inside a dragged folder.
  func drop(of dragged: [NodeID], in column: SpacesColumn, over line: Int?, below: Bool, fraction: CGFloat) -> Drop? {
    let whole = Drop(place: .space(column.id), mark: .column)
    guard let line, column.lines.indices.contains(line) else {
      // Below the rows of Today is the end of Today; anywhere else the rows keep their sections.
      guard below, column.lines.contains(.heading(.today)) else { return whole }
      let end = source.children(of: .today(column.id)).count
      return Drop(place: .at(.today(column.id), index: end), mark: .line(before: column.lines.count, level: 0))
    }
    let upper = fraction < 0.5
    switch column.lines[line] {
    case .heading(.pinned):
      return Drop(place: .at(.pinned(column.id), index: 0), mark: .line(before: line + 1, level: 0))
    case .heading(.today) where upper:
      let end = source.children(of: .pinned(column.id)).count
      return Drop(place: .at(.pinned(column.id), index: end), mark: .line(before: line, level: 0))
    case .heading(.today):
      return Drop(place: .at(.today(column.id), index: 0), mark: .line(before: line + 1, level: 0))
    case .row(let node, let level):
      guard let location = source.parent(of: node),
            let index = source.children(of: location).firstIndex(of: node),
            !isInside(node, dragged) else { return nil }
      if case .folder? = source.node(node), !dragged.contains(node) {
        let showsRows = line + 1 < column.lines.count && depth(column.lines[line + 1]) > level
        if fraction > 0.75, showsRows {
          return Drop(place: .at(.folder(node), index: 0), mark: .line(before: line + 1, level: level + 1))
        }
        if fraction >= 0.25, fraction <= 0.75 {
          let end = source.children(of: .folder(node)).count
          return Drop(place: .at(.folder(node), index: end), mark: .folder(line: line))
        }
      }
      if upper { return Drop(place: .at(location, index: index), mark: .line(before: line, level: level)) }
      // After the row and everything shown under it.
      var end = line + 1
      while end < column.lines.count, depth(column.lines[end]) > level { end += 1 }
      return Drop(place: .at(location, index: index + 1), mark: .line(before: end, level: level))
    }
  }

  private func depth(_ line: SpacesLine) -> Int {
    if case .row(_, let level) = line { level } else { -1 }
  }

  /// Whether `node` is in one of `containers`.
  private func isInside(_ node: NodeID, _ containers: [NodeID]) -> Bool {
    var location = source.parent(of: node)
    while let container = location?.containerNode {
      if containers.contains(container) { return true }
      location = source.parent(of: container)
    }
    return false
  }
}
