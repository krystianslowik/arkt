import AppKit
import EngineAPI

/// Where rows dropped on the Library's board land (#635).
public enum SpacesPlace: Equatable, Sendable {
  /// The Space, each row in the section it was in: pinned rows at the end of Pinned, the others on top of Today. What
  /// "Move To" in the sidebar does.
  case space(SpaceID)
  /// Together at `index` of the location, measured before the rows leave their old places.
  case at(SidebarLocation, index: Int)
}

/// Why the board cannot move rows.
public enum SpacesMoveError: Error, Equatable, Sendable {
  /// The Space has another profile: the pages have to load again there, which `ProfileMover` asks first (#611).
  case otherProfile
  /// The Space or folder is gone, or the rows would end up inside themselves.
  case invalid
}

/// A move that was made, with what an undo needs: each row's old place among its old neighbors.
public struct SpacesMove: Equatable, Sendable {
  struct Row: Equatable, Sendable {
    var node: NodeID
    /// Where it was, and the rows there, itself included.
    var from: SidebarLocation
    var order: [NodeID]
    /// The section it was in, for a folder that is gone by the time of the undo.
    var section: SidebarLocation
    /// Where the move put it: an undo leaves a row that has moved on since alone.
    var to: SidebarLocation
  }

  var rows: [Row]
  /// The addresses pinned tabs had: in Today a tab takes the address of its open page.
  var pinnedURLs: [NodeID: URL]
  /// The Space the rows went to.
  public var space: SpaceID
  public var nodes: [NodeID] { rows.map(\.node) }
  /// False for rows that only changed places in their Space.
  public var changedSpace: Bool
  /// The tabs that got another profile (#101): their pages have to open again, also when the move is undone.
  public var changedProfile: [NodeID] = []
}

/// Moves rows between Spaces for the Library's board (#635), by the sidebar's rules. The Library belongs to no window,
/// so the rules a window follows for its own drags are applied here for all of them:
///
/// - One write for each section, and a Split View is always moved whole: a pane stands for its split.
/// - A tab arriving in Today takes the address of its open page, in whichever window that is, and its idle clock
///   restarts (as `ShellWindowController.move(_:to:at:)` does).
/// - A window that shows a moved tab follows it to its new Space, so its page stays as it is and no automatic pass
///   takes it for a hidden, idle one.
@MainActor
public final class SpacesMover {
  private let source: any SidebarSource
  private let windows: @MainActor () -> [ShellWindowController]
  /// Restarts the idle clock of a tab that arrived in Today.
  public var restartIdleClock: (@MainActor (NodeID) -> Void)?

  /// `windows`: the open windows; the private ones are left out here, as they show no rows.
  public init(source: any SidebarSource, windows: @escaping @MainActor () -> [ShellWindowController]) {
    self.source = source
    self.windows = windows
  }

  /// What `ids` move as, in their order: a pane stands for its split, a row inside another moved one goes with that
  /// one, and rows without a Space (Favorites, rows that are gone) are left out.
  public func moved(_ ids: [NodeID]) -> [NodeID] {
    var seen: Set<NodeID> = []
    let whole = ids.compactMap { id -> NodeID? in
      guard source.node(id) != nil, source.spaceID(containing: id) != nil else { return nil }
      let row = if case .split(let split)? = source.parent(of: id) { split } else { id }
      return seen.insert(row).inserted ? row : nil
    }
    return whole.filter { !isInside($0, any: seen) }
  }

  private func isInside(_ id: NodeID, any containers: Set<NodeID>) -> Bool {
    var location = source.parent(of: id)
    while let container = location?.containerNode {
      if containers.contains(container) { return true }
      location = source.parent(of: container)
    }
    return false
  }

  /// Moves `ids` to `place`. Nil when nothing changes: they are there already. A throw moves nothing. `acrossProfiles`:
  /// the user agreed that pages open again in another profile, and the windows let go of them.
  @discardableResult
  public func move(_ ids: [NodeID], to place: SpacesPlace, acrossProfiles: Bool = false) throws -> SpacesMove? {
    var nodes = moved(ids)
    let space: SpaceID
    var writes: [(nodes: [NodeID], location: SidebarLocation, index: Int)] = []
    switch place {
    case .space(let id):
      space = id
      nodes.removeAll { source.spaceID(containing: $0) == id }
      let pinned = nodes.filter { !isToday(source.section(containing: $0)) }
      let today = nodes.filter { isToday(source.section(containing: $0)) }
      if !pinned.isEmpty { writes.append((pinned, .pinned(id), source.children(of: .pinned(id)).count)) }
      if !today.isEmpty { writes.append((today, .today(id), 0)) }
    case .at(let location, let index):
      guard let id = spaceID(of: location) else { throw SpacesMoveError.invalid }
      space = id
      if let container = location.containerNode {
        guard case .folder? = source.node(container), !nodes.contains(container),
              !isInside(container, any: Set(nodes)) else { throw SpacesMoveError.invalid }
      }
      writes = [(nodes, location, index)]
    }
    guard let target = source.space(space) else { throw SpacesMoveError.invalid }
    guard !nodes.isEmpty else { return nil }
    let homes = Set(nodes.compactMap { source.spaceID(containing: $0) })
    let changing = SidebarShare.tabs(in: nodes, of: source).filter { source.profile(of: $0) != target.profile }
    guard acrossProfiles || homes.allSatisfy({ source.space($0)?.profile == target.profile }) else {
      throw SpacesMoveError.otherProfile
    }
    var move = try perform(writes, to: space, changedSpace: homes != [space])
    move?.changedProfile = changing
    return move
  }

  /// Takes `move` back: each row returns next to its old neighbors, and a tab that was pinned gets its pinned address
  /// again. A row that was closed or moved on since stays as it is, and so does one whose old place has another
  /// profile by now. Returns the move that does it again (nil when no row came back), and whether the sidebar refused a
  /// row that had a place to go to.
  @discardableResult
  public func undo(_ move: SpacesMove) -> (again: SpacesMove?, wasRefused: Bool) {
    var runs: [(nodes: [NodeID], location: SidebarLocation, order: [NodeID], last: Int)] = []
    let rows = returningRows(of: move)
    // Rows that stood together go back together, in one write.
    for row in rows.sorted(by: { $0.at < $1.at }) {
      if let index = runs.firstIndex(where: { $0.location == row.location && $0.order == row.order
        && $0.last == row.at - 1 }) {
        runs[index].nodes.append(row.node)
        runs[index].last = row.at
      } else {
        runs.append((nodes: [row.node], location: row.location, order: row.order, last: row.at))
      }
    }
    guard let space = rows.first.flatMap({ spaceID(of: $0.location) }) else { return (nil, false) }
    // Every run records the orders from before the first one, or the move that does it again would miss the rows that
    // went with an earlier run.
    let locations = Set(move.rows.map(\.to)).union(runs.map(\.location))
    let orders = Dictionary(uniqueKeysWithValues: locations.map { ($0, source.children(of: $0)) })
    var undone: SpacesMove?
    var wasRefused = false
    for run in runs {
      let write = (nodes: run.nodes, location: run.location, index: returnIndex(of: run.nodes, order: run.order,
                                                                                at: run.location))
      let made: SpacesMove?
      do {
        made = try perform([write], to: space, changedSpace: move.changedSpace, recording: orders)
      } catch {
        wasRefused = true
        continue
      }
      guard let part = made else { continue }
      undone = undone.map { sum in
        SpacesMove(rows: sum.rows + part.rows, pinnedURLs: sum.pinnedURLs.merging(part.pinnedURLs) { $1 },
                   space: space, changedSpace: move.changedSpace)
      } ?? part
    }
    for tab in SidebarShare.tabs(in: undone?.nodes ?? [], of: source) {
      if let url = move.pinnedURLs[tab], !isToday(source.section(containing: tab)) {
        source.updateTab(tab, url: url, title: nil)
      }
    }
    undone?.changedProfile = move.changedProfile
    return (undone, wasRefused)
  }

  /// The index, measured before the rows leave, that puts `nodes` next to their neighbors in `order`.
  private func returnIndex(of nodes: [NodeID], order: [NodeID], at location: SidebarLocation) -> Int {
    let all = source.children(of: location)
    let moving = Set(nodes)
    let others = all.filter { !moving.contains($0) }
    var places = ReturnPlaces()
    guard let first = nodes.first,
          let index = places.index(for: first, order: order, at: location, among: others),
          index < others.count else { return all.count }
    return all.firstIndex(of: others[index]) ?? all.count
  }

  // MARK: Writing

  /// `recorded`: the orders the rows' old places are written down with, where they are not the ones of now.
  private func perform(_ writes: [(nodes: [NodeID], location: SidebarLocation, index: Int)], to space: SpaceID,
                       changedSpace: Bool, recording recorded: [SidebarLocation: [NodeID]] = [:]) throws
    -> SpacesMove? {
    let nodes = writes.flatMap(\.nodes)
    var orders: [SidebarLocation: [NodeID]] = [:]
    func order(_ location: SidebarLocation) -> [NodeID] {
      if let known = orders[location] { return known }
      let order = source.children(of: location)
      orders[location] = order
      return order
    }
    var rows: [SpacesMove.Row] = []
    for write in writes {
      _ = order(write.location)
      for node in write.nodes {
        guard let from = source.parent(of: node), let section = source.section(containing: node) else {
          throw SpacesMoveError.invalid
        }
        let now = order(from)
        rows.append(SpacesMove.Row(node: node, from: from, order: recorded[from] ?? now, section: section,
                                   to: write.location))
      }
    }
    var pinnedURLs: [NodeID: URL] = [:]
    var arriving: [NodeID] = []
    for row in rows where !isToday(row.section) && isToday(section(of: row.to)) {
      for tab in SidebarShare.tabs(in: [row.node], of: source) {
        arriving.append(tab)
        if case .tab(_, let url, _)? = source.node(tab) { pinnedURLs[tab] = url }
      }
    }
    let regular = windows().filter { !$0.isPrivateWindow }
    let tabs = Set(SidebarShare.tabs(in: nodes, of: source))
    let showing = regular.compactMap { window -> (ShellWindowController, NodeID, SpaceID?)? in
      guard let node = window.currentNode, tabs.contains(node) else { return nil }
      return (window, node, source.spaceID(containing: node))
    }

    var written: [SpacesMove.Row] = []
    for write in writes {
      do {
        try source.moveNodes(write.nodes, to: write.location, at: write.index)
      } catch {
        // The first section went, the second did not: nothing has moved then.
        for row in written.reversed() {
          try? source.moveNodes([row.node], to: row.from,
                                at: returnIndex(of: [row.node], order: row.order, at: row.from))
        }
        throw error
      }
      written += rows.filter { $0.to == write.location && write.nodes.contains($0.node) }
    }
    guard orders.contains(where: { source.children(of: $0.key) != $0.value }) else { return nil }

    // As `ShellWindowController.didEnterToday` does for its own window: a change there belongs here too.
    for tab in arriving {
      if let live = regular.lazy.compactMap({ $0.liveURL(of: tab) }).first, live != pinnedURLs[tab] {
        source.updateTab(tab, url: live, title: nil)
      }
      restartIdleClock?(tab)
    }
    for (window, node, home) in showing where source.spaceID(containing: node) != home { window.activate(node: node) }
    return SpacesMove(rows: rows, pinnedURLs: pinnedURLs, space: space, changedSpace: changedSpace)
  }

  // MARK: Places

  private func isToday(_ location: SidebarLocation?) -> Bool {
    if case .today? = location { true } else { false }
  }

  private func section(of location: SidebarLocation) -> SidebarLocation? {
    location.containerNode.map { source.section(containing: $0) } ?? location
  }

  private func spaceID(of location: SidebarLocation) -> SpaceID? {
    switch location {
    case .pinned(let space), .today(let space): space
    case .folder(let node), .split(let node): source.spaceID(containing: node)
    case .favorites: nil
    }
  }

  private typealias ReturningRow = (node: NodeID, location: SidebarLocation, order: [NodeID], at: Int)

  /// The rows `undo` takes back, and where each goes.
  private func returningRows(of move: SpacesMove) -> [ReturningRow] {
    let crosses = !move.changedProfile.isEmpty
    return move.rows.compactMap { row in
      guard source.node(row.node) != nil, source.parent(of: row.node) == row.to else { return nil }
      let isFromThere = canReturn(from: row.to, to: row.from, acrossProfiles: crosses)
      let location = isFromThere ? row.from : row.section
      guard isFromThere || canReturn(from: row.to, to: location, acrossProfiles: crosses) else { return nil }
      return (row.node, location, isFromThere ? row.order : [], row.order.firstIndex(of: row.node) ?? 0)
    }
  }

  /// The tabs that get another profile when `move` is taken back: those in its rows now, not those it once moved.
  func tabsChangingProfile(undoing move: SpacesMove) -> [NodeID] {
    returningRows(of: move).flatMap { row in
      let profile = source.profile(at: row.location)
      return SidebarShare.tabs(in: [row.node], of: source).filter { source.profile(of: $0) != profile }
    }
  }

  /// Whether a row at `place` can go to `location`: it is still there, in a Space with the same profile unless the move
  /// changed it.
  private func canReturn(from place: SidebarLocation, to location: SidebarLocation, acrossProfiles: Bool) -> Bool {
    func profile(_ location: SidebarLocation) -> String? { spaceID(of: location).flatMap { source.space($0)?.profile } }
    return exists(location) && (acrossProfiles || profile(location) == profile(place))
  }

  private func exists(_ location: SidebarLocation) -> Bool {
    if let container = location.containerNode { return source.node(container) != nil }
    return spaceID(of: location).map { source.space($0) != nil } ?? false
  }
}

extension ShellWindowController {
  /// The address of the page this window has open for `node`; nil without one.
  func liveURL(of node: NodeID) -> URL? {
    tabsByNode[node].flatMap { engine.snapshot(of: $0)?.url }
  }
}
