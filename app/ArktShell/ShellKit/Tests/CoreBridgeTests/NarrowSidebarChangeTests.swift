import Archive
import Foundation
import ShellUI
import SidebarModel
import Testing
@testable import CoreBridge

/// The narrow changes of `ModelSidebarSource` (a tab's fields, a tab that comes or goes) against the full comparison,
/// which copies and compares the whole sidebar. Random changes of every kind, each checked on its own.
@MainActor
struct NarrowSidebarChangeTests {
  private struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
      state &+= 0x9E37_79B9_7F4A_7C15
      var z = state
      z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
      z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
      return z ^ (z >> 31)
    }
  }

  @MainActor private final class Log {
    var changes: [SidebarChange] = [], second: [SidebarChange] = []
    var saved: [SidebarModel.Sidebar] = []
    var structures = 0, profiles = 0
    /// Every call in order.
    var calls: [String] = []
  }

  private static func url(_ n: Int) -> URL { URL(string: "https://site\(n).example/")! }

  @Test(arguments: 0..<40) func everyChangeReportsWhatTheFullComparisonFinds(seed: Int) throws {
    var random = Seeded(state: UInt64(seed) &* 7919 &+ 11)
    let clock = Date(timeIntervalSince1970: 1_000_000)
    let source = ModelSidebarSource(now: { clock })
    let log = Log()
    let observations = [
      source.observe { log.changes.append($0); log.calls.append("change") }, source.observe { log.second.append($0) },
    ]
    let profiles = source.observeProfiles { log.profiles += 1 }
    defer { observations.forEach { $0.cancel() }; profiles.cancel() }
    source.onStructureChange = { log.structures += 1; log.calls.append("structure") }
    source.onDidChange = { log.saved.append($0); log.calls.append("saved") }

    for n in 0..<3 { _ = try source.addSpace(title: "Space \(n)") }
    var archived: [ArchivedItem] = []
    var counts: [Int: Int] = [:]
    for step in 0..<250 {
      (log.changes, log.second, log.saved, log.calls) = ([], [], [], [])
      (log.structures, log.profiles) = (0, 0)
      let old = source.sidebar
      let op = Int.random(in: 0..<30, using: &random)
      let expected = run(op, on: source, step: step, archived: &archived, random: &random)
      let new = source.sidebar
      let context = Comment(rawValue: "seed \(seed) step \(step) op \(op)")

      #expect(log.changes == SidebarDiff.changes(from: old, to: new), context)
      #expect(log.second == log.changes, context)
      #expect(log.saved == (old == new ? [] : [new]), context)
      #expect(log.profiles == (old.profiles == new.profiles ? 0 : 1), context)
      if let expected { #expect(new == expected, context) }
      if old != new {
        counts[op, default: 0] += 1
        #expect(log.calls.last == "saved", context)
        let last = log.structures == 0 ? ["saved"] : ["structure", "saved"]
        #expect(log.calls.filter { $0 != "change" } == last, context)
      }
      if log.structures == 0 {
        #expect(old.childOrder == new.childOrder && old.spaces == new.spaces && old.profiles == new.profiles, context)
        #expect(old.nodes.mapValues(\.parent) == new.nodes.mapValues(\.parent), context)
      }
    }
    #expect(counts.keys.filter { $0 < 10 }.count >= 8, "the narrow changes ran")
  }

  /// Not sorted by id: ids are random, and a seed must always do the same.
  private static func nodesInOrder(of sidebar: SidebarModel.Sidebar) -> [UUID] {
    let sections = sidebar.profiles.map { SidebarModel.Location.favorites(profile: $0.id) }
      + sidebar.spaceOrder.flatMap { [.pinned($0), .today($0)] }
    return sections.flatMap { sidebar.children(of: $0) }.flatMap { sidebar.snapshot(of: $0)?.allIDs ?? [] }
  }

  /// One random change. Returns what the model makes of the same change for those that are made in place, nil for the
  /// others.
  private func run(
    _ op: Int, on source: ModelSidebarSource, step: Int, archived: inout [ArchivedItem], random: inout Seeded
  ) -> SidebarModel.Sidebar? {
    let sidebar = source.sidebar
    let nodes = Self.nodesInOrder(of: sidebar)
    let node = nodes.randomElement(using: &random) ?? UUID()
    let other = nodes.randomElement(using: &random) ?? UUID()
    let space = sidebar.spaceOrder.randomElement(using: &random) ?? UUID()
    let profile = sidebar.profiles.randomElement(using: &random)?.id ?? "default"
    let folders = nodes.filter { if case .folder = sidebar.nodes[$0]?.kind { true } else { false } }
    let splits = nodes.filter { if case .split = sidebar.nodes[$0]?.kind { true } else { false } }
    let tabs = nodes.filter { if case .tab = sidebar.nodes[$0]?.kind { true } else { false } }
    var places: [SidebarLocation] = [.today(space), .today(space), .pinned(space), .favorites(profile: profile)]
    if let folder = folders.randomElement(using: &random) { places.append(.folder(folder)) }
    if let split = splits.randomElement(using: &random) { places.append(.split(split)) }
    places.append(.today(UUID()))                           // refused
    places.append(.favorites(profile: "new\(step)"))        // refused: there is no such profile
    let place = places.randomElement(using: &random)!
    let index = Int.random(in: -1...6, using: &random)
    var expected = sidebar
    let date = Date(timeIntervalSince1970: 2_000_000 + Double(step / 3))

    switch op {
    case 0, 1, 2:
      let at: Int? = Bool.random(using: &random) ? index : nil
      if let id = try? source.addTab(url: Self.url(step), title: "Tab \(step)", in: place, at: at),
         let snapshot = source.sidebar.snapshot(of: id) {
        try? expected.insert(snapshot, in: BridgeMapping.location(place), at: at)
        #expect(source.sidebar.nodes[id]?.parent == BridgeMapping.location(place))
      }
      return expected
    case 3:
      source.updateTab(node, url: nil, title: "Title \(step % 4)")
      try? expected.updateTab(node, title: "Title \(step % 4)")
      return expected
    case 4:
      source.updateTab(node, url: Self.url(step % 5), title: nil)
      try? expected.updateTab(node, url: Self.url(step % 5))
      return expected
    case 5:
      source.updateTab(node, url: Self.url(step % 5), title: "Title \(step % 4)")
      try? expected.updateTab(node, url: Self.url(step % 5), title: "Title \(step % 4)")
      return expected
    case 6:
      source.markInactive([node, other, node, UUID()], at: date)
      for id in [node, other] { try? expected.updateTab(id, lastActiveAt: date) }
      return expected
    case 7:
      source.removeNode(node)
      expected.removePane(node)
      return expected
    case 8:
      archived += source.archive([node], reason: .manual, at: date)
      _ = try? Archiver.archive(node, from: &expected, reason: .manual, at: date)
      return expected
    case 9:
      let ids = Array(tabs.shuffled(using: &random).prefix(3)) + [UUID()]
      archived += source.archive(ids, reason: .manual, at: date)
      for id in ids { _ = try? Archiver.archive(id, from: &expected, reason: .manual, at: date) }
      return expected
    case 10: _ = try? source.addFolder(title: "Folder \(step)", in: place, at: index)
    case 11, 12: try? source.moveNode(node, to: place, at: index)
    case 13: try? source.moveNodes([node, other], to: place, at: index)
    case 14: source.renameNode(node, to: ["Name", "", nil].randomElement(using: &random)!)
    case 15: source.setNodeIcon(node, to: Bool.random(using: &random) ? .symbol("star") : nil)
    case 16: _ = try? source.duplicateNode(node)
    case 17, 18:
      _ = try? source.addToSplit(.new(url: Self.url(step), title: "Pane"), target: node, at: index,
                                 orientation: .horizontal)
    case 19: _ = try? source.addToSplit(.existing(other), target: node, at: index, orientation: .vertical)
    case 20: try? source.separatePane(node)
    case 21: _ = try? source.separateSplit(splits.randomElement(using: &random) ?? node)
    case 22: try? source.movePane(node, to: index)
    case 23: _ = try? source.addSpace(title: "More", after: space)
    case 24: source.moveSpace(space, to: index)
    case 25: source.renameSpace(space, to: "Space \(step % 3)")
    case 26: if sidebar.spaceOrder.count > 2 { archived += source.removeSpace(space, at: date) }
    case 27: source.mutate { _ = try? $0.addProfile(name: "Profile \(step)") }
    case 28: source.setProfile(space, to: profile)
    default:                                                // an undo
      if let item = archived.popLast() { _ = try? source.restore(item, fallbackSpace: space) }
    }
    return nil
  }

  /// Only what comes by itself may be saved later: a title and when a tab was last used.
  @Test func onlyTitlesAndTimesCanWait() throws {
    let source = ModelSidebarSource(now: { Date(timeIntervalSince1970: 1) })
    let space = try source.addSpace(title: "S")
    let tab = try source.addTab(url: Self.url(1), title: "A", in: .today(space))
    var (waiting, urgent) = (0, 0)
    source.onPassingChange = { waiting += 1 }
    source.onDidChange = { _ in urgent += 1 }
    source.updateTab(tab, url: nil, title: "B")
    source.markInactive([tab], at: Date(timeIntervalSince1970: 2))
    source.updateTab(tab, url: nil, title: "B")
    #expect((waiting, urgent) == (2, 0))
    source.updateTab(tab, url: Self.url(2), title: "C")
    source.renameNode(tab, to: "Mine")
    source.removeNode(tab)
    #expect((waiting, urgent) == (2, 3))
  }

  /// A kept copy of the sidebar, as a save under way has, stays as it was.
  @Test func aKeptCopyDoesNotChange() throws {
    let source = ModelSidebarSource()
    let space = try source.addSpace(title: "S")
    let tab = try source.addTab(url: Self.url(1), title: "A", in: .today(space))
    let kept = source.sidebar
    source.updateTab(tab, url: Self.url(2), title: "B")
    _ = try source.addTab(url: Self.url(3), title: "C", in: .today(space))
    source.removeNode(tab)
    #expect(kept.children(of: .today(space)) == [tab])
    guard case .tab(let item)? = kept.nodes[tab]?.kind else { return #expect(Bool(false)) }
    #expect(item.title == "A" && item.url == Self.url(1))
  }
}
