import Foundation
import Testing
@testable import ShellUI

/// Rows that an undo brings back go next to their old neighbors (#1095, #1109, #1117).
struct ReturnPlacesTests {
  private static let ids = (0..<6).map { _ in NodeID() }
  private static let today = SidebarLocation.today(UUID())

  private static func index(of node: Int, among rows: [NodeID]) -> Int? {
    var places = ReturnPlaces()
    return places.index(for: ids[node], order: ids, at: today, among: rows)
  }

  @Test func `a row goes after the nearest row that was above it`() {
    let (ids, new) = (Self.ids, NodeID())
    #expect(Self.index(of: 3, among: [new, ids[0], ids[2], ids[4]]) == 3)
    #expect(Self.index(of: 3, among: [new, ids[0], new, ids[4]]) == 2)
  }

  @Test func `without a row from above it goes before the nearest one from below`() {
    let new = NodeID()
    #expect(Self.index(of: 1, among: [new, Self.ids[3], Self.ids[4]]) == 1)
  }

  @Test func `without any old neighbor it takes its old number or the end`() {
    #expect(Self.index(of: 1, among: [NodeID(), NodeID(), NodeID()]) == 1)
    #expect(Self.index(of: 4, among: [NodeID(), NodeID()]) == 2)
    #expect(Self.index(of: 4, among: []) == 0)
  }

  @Test func `a row that its order does not name has no place`() {
    var places = ReturnPlaces()
    #expect(places.index(for: NodeID(), order: Self.ids, at: Self.today, among: Self.ids) == nil)
  }

  /// The order in which the rows come back does not matter, and other rows keep theirs.
  @Test func `rows that share one order come back right in any order`() throws {
    let (ids, new) = (Self.ids, NodeID())
    for closed in [[0, 1, 3, 5], [5, 3, 1, 0], [3, 0, 5, 1], [0, 1, 2, 3, 4, 5]] {
      var places = ReturnPlaces()
      var rows = [new] + ids.indices.filter { !closed.contains($0) }.map { ids[$0] }
      for node in closed {
        let index = places.index(for: ids[node], order: ids, at: Self.today, among: rows)
        rows.insert(ids[node], at: try #require(index))
      }
      #expect(rows.filter { $0 != new } == ids)
    }
  }

  /// A large Clear reads the sidebar's rows once, not once per row.
  @Test func `a batch reads the rows of a container once`() {
    var stack = ReopenStack()
    var reads = 0
    func rows() -> [NodeID] {
      reads += 1
      return Self.ids
    }
    _ = stack.beginBatch()
    for node in Self.ids { _ = stack.order(closing: node, at: Self.today, rows: rows()) }
    _ = stack.endBatch()
    #expect(reads == 1)
  }

  @Test func `closes of one batch share the rows from before the first one`() {
    var stack = ReopenStack()
    let (ids, today) = (Self.ids, Self.today)
    #expect(stack.order(closing: ids[1], at: today, rows: ids) == ids)
    #expect(stack.order(closing: ids[2], at: today, rows: [ids[2]]) == [ids[2]], "no batch is open")

    _ = stack.beginBatch()
    #expect(stack.order(closing: ids[1], at: today, rows: ids) == ids)
    #expect(stack.order(closing: ids[2], at: today, rows: [ids[2]]) == ids)
    let split = SidebarLocation.split(UUID())
    #expect(stack.order(closing: ids[1], at: split, rows: ids) == ids)
    #expect(stack.order(closing: ids[2], at: split, rows: [ids[2]]) == [ids[2]], "a pane has its index of now")
    let new = NodeID()
    #expect(stack.order(closing: new, at: today, rows: [new]) == [new], "a row the shared list does not have")
    _ = stack.endBatch()

    _ = stack.beginBatch()
    #expect(stack.order(closing: new, at: today, rows: [ids[2], new]) == [ids[2], new], "the next batch starts anew")
    _ = stack.endBatch()
  }
}
