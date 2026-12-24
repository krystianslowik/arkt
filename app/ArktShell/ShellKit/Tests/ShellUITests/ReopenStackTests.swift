import CoreGraphics
import EngineAPI
import Foundation
import Testing
@testable import ShellUI

/// The window's reopen stack (#346, #110: BH-074, BH-150, KB-010, KB-011): one list for closed tabs and closed Peeks,
/// most recent first, holding the parked copies that keep each page's history.
struct ReopenStackTests {
  private static let url = URL(string: "https://atlas.example/lisbon")!

  private static func node(_ id: NodeID = UUID(), parked: [NodeID: TabID] = [:], archived: Bool = true) -> ClosedNode {
    ClosedNode(node: id, isArchived: archived, location: .today(UUID()), order: [id], parked: parked)
  }

  private static func peek(parked: TabID? = TabID(), source: NodeID? = UUID()) -> ClosedPeek {
    ClosedPeek(parked: parked, sourceNode: source, url: url, linkOffset: CGVector(dx: 10, dy: -4))
  }

  @Test func `the most recent close comes back first and repeating walks back`() {
    var stack = ReopenStack()
    let first = Self.node()
    let second = Self.peek()
    #expect(stack.push(.node(first)).isEmpty)
    #expect(stack.push(.peek(second)).isEmpty)
    #expect(stack.pop() == .peek(second))
    #expect(stack.pop() == .node(first))
    #expect(stack.pop() == nil)
    #expect(stack.isEmpty)
  }

  @Test func `a full stack drops its oldest item and hands back that item's parked tabs`() {
    var stack = ReopenStack(capacity: 2)
    let oldTab = TabID()
    let oldPeekTab = TabID()
    var oldest = Self.node(parked: [UUID(): oldTab])
    oldest.peek = Self.peek(parked: oldPeekTab)
    _ = stack.push(.node(oldest))
    _ = stack.push(.peek(Self.peek()))
    let evicted = stack.push(.peek(Self.peek()))
    #expect(Set(evicted) == [oldTab, oldPeekTab])
    #expect(stack.items.count == 2)
    #expect(!stack.items.contains(.node(oldest)))
  }

  @Test func `every parked tab is listed and a closed one is forgotten`() {
    var stack = ReopenStack()
    let pane = UUID()
    let paneTab = TabID()
    let peekTab = TabID()
    _ = stack.push(.node(Self.node(parked: [pane: paneTab])))
    _ = stack.push(.peek(Self.peek(parked: peekTab)))
    #expect(stack.parkedTabs == [paneTab, peekTab])
    #expect(stack.isParked(peekTab))

    stack.forget(parked: peekTab)
    stack.forget(parked: paneTab)
    #expect(stack.parkedTabs.isEmpty)
    #expect(stack.items.count == 2, "the items stay: they reopen without history")
    guard case .peek(let peek)? = stack.items.last else { Issue.record("the Peek is still on top"); return }
    #expect(peek.parked == nil)
  }

  /// A close the user cancelled at a leave-site prompt never happened: its item goes, with its parked copies.
  @Test func `a cancelled close takes its item off the stack`() {
    var stack = ReopenStack()
    let kept = Self.node()
    let cancelledTab = TabID()
    let cancelled = Self.node(parked: [UUID(): cancelledTab])
    _ = stack.push(.node(kept))
    _ = stack.push(.node(cancelled))
    #expect(stack.remove(node: cancelled.node) == [cancelledTab])
    #expect(stack.items == [.node(kept)])
    #expect(stack.remove(node: UUID()).isEmpty)
  }

  /// Closing the source tab closes its Peek; both come back together.
  @Test func `a Peek closed with its source rides on the source's item`() {
    var stack = ReopenStack()
    let source = Self.node()
    _ = stack.push(.node(source))
    _ = stack.push(.node(Self.node()))
    let peek = Self.peek(source: source.node)
    let attached = stack.attach(peek, to: source.node)
    #expect(attached)
    #expect(stack.items.count == 2)
    guard case .node(let carrier)? = stack.items.first else { Issue.record("the source item stays in place"); return }
    #expect(carrier.peek == peek)
    let stray = stack.attach(peek, to: UUID())
    #expect(!stray, "no item for that row")
  }

  @Test func `the default capacity is twenty`() {
    #expect(ReopenStack.defaultCapacity == 20)
  }

  // MARK: Batches (alerts design, decision 3: one Undo for a bulk archive)

  @Test func `closes pushed since a mark become one batch that comes back in one pop`() {
    var stack = ReopenStack()
    let before = Self.peek()
    _ = stack.push(.peek(before))
    let mark = stack.items.count
    let (a, b) = (Self.node(), Self.node())
    _ = stack.push(.node(a))
    _ = stack.push(.node(b))
    let id = UUID()
    let changed = stack.collapse(since: mark, into: id)
    #expect(changed)
    #expect(stack.items.count == 2)
    #expect(stack.pop() == .batch(ClosedBatch(id: id, nodes: [a, b])))
    #expect(stack.pop() == .peek(before))
  }

  @Test func `no close makes no batch, and one close makes a batch of one`() {
    var stack = ReopenStack()
    let peek = Self.peek()
    _ = stack.push(.peek(peek))
    let unchanged = stack.collapse(since: 1, into: UUID())
    #expect(!unchanged)
    #expect(stack.items == [.peek(peek)])
    let a = Self.node()
    _ = stack.push(.node(a))
    let id = UUID()
    let changed = stack.collapse(since: 1, into: id)
    #expect(changed)
    #expect(stack.items == [.peek(peek), .batch(ClosedBatch(id: id, nodes: [a]))])
  }

  @Test func `a batch is taken by its id even below a later close`() {
    var stack = ReopenStack()
    let (a, b, later) = (Self.node(), Self.node(), Self.node())
    _ = stack.push(.node(a))
    _ = stack.push(.node(b))
    let id = UUID()
    _ = stack.collapse(since: 0, into: id)
    _ = stack.push(.node(later))
    #expect(stack.remove(batch: id) == ClosedBatch(id: id, nodes: [a, b]))
    #expect(stack.items == [.node(later)])
    #expect(stack.remove(batch: id) == nil)
    #expect(stack.contains(batch: UUID()) == false)
  }

  /// #1119: the rows of an older batch that comes back first join the orders of the closes above it.
  @Test func `an older batch taken first adds its rows to the orders above it`() {
    let (today, folder) = (SidebarLocation.today(UUID()), SidebarLocation.folder(UUID()))
    let ids = (0..<8).map { _ in NodeID() }
    let new = NodeID()
    func close(_ row: Int, _ order: [NodeID], at location: SidebarLocation) -> ClosedNode {
      ClosedNode(node: ids[row], isArchived: true, location: location, order: order, parked: [:])
    }
    let first = ClosedBatch(id: UUID(), nodes: [0, 3, 4].map { close($0, ids, at: today) })
    let below = close(6, Array(ids[1...]), at: today)               // the row 0 opened after it
    let newer = [new, ids[1], ids[2], ids[5], ids[7]]
    let batch = ClosedBatch(id: UUID(), nodes: [close(1, newer, at: today), close(5, newer, at: today)])
    let single = close(2, [new, ids[2], ids[7]], at: today)
    let elsewhere = close(7, newer, at: folder)
    var stack = ReopenStack()
    for item in [.node(below), .batch(first), .batch(batch), .node(single), .node(elsewhere)] as [ClosedItem] {
      _ = stack.push(item)
    }

    #expect(stack.remove(batch: first.id) == first)
    #expect(stack.items.first == .node(below), "an older close keeps its order")
    #expect(stack.items.last == .node(elsewhere), "another container keeps its order")
    guard case .batch(let above) = stack.items[1], case .node(let one) = stack.items[2] else {
      Issue.record("the items keep their places")
      return
    }
    let expected = [new, ids[0], ids[1], ids[2], ids[3], ids[4], ids[5], ids[7]]
    #expect(above.nodes.map(\.order) == [expected, expected])
    #expect(one.order == [new, ids[0], ids[2], ids[3], ids[4], ids[7]])
  }

  @Test func `without a common neighbor an order stays as it is`() {
    let (today, other) = (SidebarLocation.today(UUID()), [NodeID(), NodeID()])
    let old = NodeID()
    let first = ClosedBatch(id: UUID(), nodes: [
      ClosedNode(node: old, isArchived: true, location: today, order: [old], parked: [:]),
    ])
    let newer = ClosedNode(node: other[0], isArchived: true, location: today, order: other, parked: [:])
    var stack = ReopenStack()
    _ = stack.push(.batch(first))
    _ = stack.push(.node(newer))
    #expect(stack.remove(batch: first.id) == first)
    #expect(stack.items == [.node(newer)])
  }

  @Test func `a cancelled close inside a batch leaves the rest of the batch`() {
    var stack = ReopenStack()
    let tab = TabID()
    let (a, b) = (Self.node(parked: [UUID(): tab]), Self.node())
    _ = stack.push(.node(a))
    _ = stack.push(.node(b))
    let id = UUID()
    _ = stack.collapse(since: 0, into: id)
    #expect(stack.remove(node: a.node) == [tab])
    #expect(stack.items == [.batch(ClosedBatch(id: id, nodes: [b]))])
    #expect(stack.remove(node: b.node).isEmpty)
    #expect(stack.isEmpty, "an emptied batch goes away")
  }

  @Test func `a peek attaches to its source inside a batch and parked tabs are seen there`() {
    var stack = ReopenStack()
    let tab = TabID()
    let (a, b) = (Self.node(parked: [UUID(): tab]), Self.node())
    _ = stack.push(.node(a))
    _ = stack.push(.node(b))
    _ = stack.collapse(since: 0, into: UUID())
    let peek = Self.peek(source: b.node)
    let changed = stack.attach(peek, to: b.node)
    #expect(changed)
    #expect(stack.isParked(tab))
    #expect(Set(stack.parkedTabs) == Set([tab, peek.parked!]))
    stack.forget(parked: tab)
    #expect(!stack.isParked(tab))
  }

  @Test func `nothing falls off the bottom while a batch is open`() {
    var stack = ReopenStack(capacity: 1)
    let oldTab = TabID()
    _ = stack.push(.node(Self.node(parked: [UUID(): oldTab])))
    let mark = stack.beginBatch()
    let batch = (0..<3).map { _ in Self.node() }
    for node in batch { #expect(stack.push(.node(node)).isEmpty) }
    let id = UUID()
    let changed = stack.collapse(since: mark, into: id)
    #expect(changed)
    #expect(stack.endBatch() == [oldTab])
    #expect(stack.items == [.batch(ClosedBatch(id: id, nodes: batch))])
  }

  // MARK: Private pages (#746)

  @Test func `a cancelled private page close comes off with its parked copy and other closes stay`() {
    var stack = ReopenStack()
    let (page, other) = (TabID(), TabID())
    let (parked, otherParked) = (TabID(), TabID())
    _ = stack.push(.privatePage(ClosedPrivatePage(tab: page, parked: parked, url: Self.url)))
    _ = stack.push(.privatePage(ClosedPrivatePage(tab: other, parked: otherParked, url: Self.url)))
    let again = TabID()
    _ = stack.push(.privatePage(ClosedPrivatePage(tab: page, parked: again, url: Self.url)))
    #expect(stack.isParked(parked))
    #expect(stack.remove(privatePage: page) == [parked, again])
    #expect(stack.remove(privatePage: page).isEmpty)
    #expect(stack.items == [.privatePage(ClosedPrivatePage(tab: other, parked: otherParked, url: Self.url))])
  }

  @Test func `a private page whose parked copy closed reopens without history`() {
    var stack = ReopenStack()
    let (page, parked) = (TabID(), TabID())
    _ = stack.push(.privatePage(ClosedPrivatePage(tab: page, parked: parked, url: Self.url)))
    stack.forget(parked: parked)
    #expect(stack.parkedTabs.isEmpty)
    #expect(stack.pop() == .privatePage(ClosedPrivatePage(tab: page, parked: nil, url: Self.url)))
  }

  /// #789: the row a private page closed from stays on its entry when its parked copy goes.
  @Test func `a private page keeps its row when its parked copy closes`() {
    var stack = ReopenStack()
    let (page, parked) = (TabID(), TabID())
    _ = stack.push(.privatePage(ClosedPrivatePage(tab: page, parked: parked, url: Self.url, row: 2)))
    stack.forget(parked: parked)
    #expect(stack.pop() == .privatePage(ClosedPrivatePage(tab: page, parked: nil, url: Self.url, row: 2)))
  }
}
