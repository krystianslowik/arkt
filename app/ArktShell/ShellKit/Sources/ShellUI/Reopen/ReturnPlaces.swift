/// A closed row an undo brings back from the Archive (`ShellWindowController.onReopenArchived`).
public struct ReturningRow: Equatable, Sendable {
  public var node: NodeID
  /// Where it goes back to when that is Today or a folder. Else, or nil: where a restore puts it, on top of Today.
  public var location: SidebarLocation?
  /// The rows of `location` when it closed, itself included (`ClosedNode.order`).
  public var order: [NodeID]

  public init(node: NodeID, location: SidebarLocation? = nil, order: [NodeID] = []) {
    self.node = node
    self.location = location
    self.order = order
  }
}

/// Where rows that an undo brings back go (#1095, #1109, #1117): next to their old neighbors. An index alone is wrong
/// once other rows came or left in between. Lives for one undo, and builds its lookup once for rows that closed
/// together, as those share one `ClosedNode.order`.
public struct ReturnPlaces {
  private struct Lookup {
    let order: [NodeID]
    let position: [NodeID: Int]
    /// The positions in `order` of the rows that are there, ascending.
    var present: [Int]

    init(order: [NodeID], rows: [NodeID]) {
      self.order = order
      let position = Dictionary(zip(order, order.indices), uniquingKeysWith: { first, _ in first })
      self.position = position
      present = rows.compactMap { position[$0] }.sorted()
    }
  }

  private var lookups: [SidebarLocation: Lookup] = [:]

  public init() {}

  /// The index for `node` among `rows`, the rows of `location` now without `node`: right after the nearest row that
  /// was above it, else right before the nearest one that was below it. With none of them left its old number, or the
  /// end when there are fewer rows. A row that is in another container now is no neighbor. Nil when `order` lacks
  /// `node`. The caller puts `node` there: it is a neighbor for the next one.
  public mutating func index(
    for node: NodeID, order: [NodeID], at location: SidebarLocation, among rows: [NodeID]
  ) -> Int? {
    var lookup = lookups.removeValue(forKey: location).flatMap { $0.order == order ? $0 : nil }
      ?? Lookup(order: order, rows: rows)
    guard let position = lookup.position[node] else { return nil }
    let split = lookup.present.partitioningIndex { $0 >= position }
    let above = Self.firstIndex(of: lookup.present[..<split].reversed(), in: order, among: rows)
    let index = above.map { $0 + 1 } ?? Self.firstIndex(of: lookup.present[split...], in: order, among: rows)
    lookup.present.insert(position, at: split)
    lookups[location] = lookup
    return index ?? min(position, rows.count)
  }

  /// `order` with those of `rows` it lacks, each next to its neighbor in `other` by the same rule as `index`.
  static func order(_ order: [NodeID], adding rows: Set<NodeID>, of other: [NodeID]) -> [NodeID] {
    let known = Set(order)
    var leading: [NodeID] = []
    var firstNeighbor: NodeID?
    var following: [NodeID: [NodeID]] = [:]
    var above: NodeID?
    for row in other {
      if known.contains(row) {
        above = row
        firstNeighbor = firstNeighbor ?? row
      } else if rows.contains(row) {
        if let above { following[above, default: []].append(row) } else { leading.append(row) }
      }
    }
    guard let firstNeighbor else { return order }      // no common neighbor: nothing says where they go
    return order.flatMap { ($0 == firstNeighbor ? leading : []) + [$0] + (following[$0] ?? []) }
  }

  /// The index among `rows` of the first row of `positions` that is there.
  private static func firstIndex(of positions: some Sequence<Int>, in order: [NodeID], among rows: [NodeID]) -> Int? {
    for position in positions {
      if let index = rows.firstIndex(of: order[position]) { return index }
    }
    return nil
  }
}

private extension [Int] {
  /// The first index whose element `belongs` to the second part, in an array where all of those come last.
  func partitioningIndex(where belongs: (Int) -> Bool) -> Int {
    var (low, high) = (startIndex, endIndex)
    while low < high {
      let middle = (low + high) / 2
      if belongs(self[middle]) { high = middle } else { low = middle + 1 }
    }
    return low
  }
}
