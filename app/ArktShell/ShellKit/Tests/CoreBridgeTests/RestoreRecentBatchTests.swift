import Archive
import CoreBridge
import CoreTestSupport
import Foundation
import ShellUI
import SidebarModel
import Testing

/// Many rows back in one sidebar change (#1105), with their entries as safe as one row's (#1071, #1079).
@MainActor
struct RestoreRecentBatchTests {
  private static let now = Date(timeIntervalSinceReferenceDate: 900_000_000)

  @MainActor
  private final class World {
    let source = ModelSidebarSource(now: { RestoreRecentBatchTests.now })
    let store = FakeArchiveStore()
    let coordinator: ArchiveCoordinator
    let space: UUID
    let today: [UUID]

    init() throws {
      let source = source
      let space = try source.addSpace(title: "Work")
      self.space = space
      today = try (0..<5).map { try source.addTab(url: Self.url, title: "T\($0)", in: .today(space)) }
      coordinator = ArchiveCoordinator(source: source, store: store, now: { RestoreRecentBatchTests.now })
    }

    static let url = URL(string: "https://a.example")!
    var rows: [UUID] { source.children(of: .today(space)) }

    func row(_ index: Int) -> ReturningRow {
      ReturningRow(node: today[index], location: .today(space), order: today)
    }

    func drain() async { while coordinator.hasPendingWrites { await Task.yield() } }
    var stored: Set<UUID> { get async { Set(await store.stored.keys) } }
  }

  @Test func rowsComeBackInPlaceInOneChange() throws {
    let world = try World()
    world.coordinator.archive([world.today[1], world.today[2], world.today[4]], reason: .manual)
    var (changes, updates) = (0, 0)
    world.source.onDidChange = { _ in changes += 1 }
    world.coordinator.onPendingItemsChange = { updates += 1 }

    let restored = world.coordinator.restoreRecent([4, 2, 1].map(world.row), fallbackSpace: nil)

    #expect(world.rows == world.today)
    #expect(Set(restored.keys) == [world.today[1], world.today[2], world.today[4]])
    #expect(restored.allSatisfy { $0.key == $0.value.nodeID && $0.value.space == world.space })
    #expect(changes == 1)
    #expect(updates == 1, "the Archive window's list")
  }

  /// A crash before the save finds the rows in the store; one after it finds them in the sidebar, and the save names
  /// them.
  @Test func theEntriesLeaveTheStoreOnlyAfterASaveThatHasTheRows() async throws {
    let world = try World()
    let gone = Set([world.today[0], world.today[3]])
    world.coordinator.archive([world.today[0], world.today[3]], reason: .manual)
    await world.drain()
    world.coordinator.sidebarSaveStarted(1)                                   // has neither row

    world.coordinator.restoreRecent([3, 0].map(world.row), fallbackSpace: nil)
    #expect(world.coordinator.restoredInStore == gone)
    world.coordinator.sidebarSaveSucceeded(1)
    await world.drain()
    #expect(await world.stored == gone, "that save began before the undo")

    world.coordinator.sidebarSaveStarted(2)
    await world.drain()
    #expect(await world.stored == gone, "not on disk yet")
    #expect(world.coordinator.restoredInStore == gone)
    world.coordinator.sidebarSaveSucceeded(2)
    await world.drain()
    #expect(await world.stored == [])
    #expect(world.coordinator.restoredInStore == [])
  }

  /// Rows that cannot come back do not stop the others, and their entries stay.
  @Test func aRowThatCannotComeBackKeepsItsEntryAndDoesNotStopTheOthers() async throws {
    let world = try World()
    let items = world.coordinator.archive([0, 1, 2, 3].map { world.today[$0] }, reason: .manual)
    await world.drain()
    // Row 1 is back already. The sidebar has row 2 once more, so its entry is not used.
    #expect(try world.coordinator.restore(items[1], fallbackSpace: nil) != nil)
    _ = try world.source.restore(items[2], fallbackSpace: world.space)
    let unknown = ReturningRow(node: UUID(), location: .today(world.space), order: world.today)

    let restored = world.coordinator.restoreRecent(
      [world.row(3), unknown, world.row(2), world.row(1), world.row(0), world.row(0)], fallbackSpace: nil)

    #expect(Set(restored.keys) == [world.today[0], world.today[3]])
    #expect(world.coordinator.restoredInStore == [world.today[0], world.today[1], world.today[3]])
    world.coordinator.sidebarSaveStarted(1)
    world.coordinator.sidebarSaveSucceeded(1)
    await world.drain()
    #expect(await world.stored == [world.today[2]])
  }

  @Test func withoutASpaceNothingComesBackAndEveryEntryStays() async throws {
    let world = try World()
    world.coordinator.archive([world.today[0], world.today[1]], reason: .manual)
    let all = Set(world.coordinator.removeSpace(world.space).map(\.id)).union([world.today[0], world.today[1]])
    await world.drain()
    #expect(world.coordinator.restoreRecent([1, 0].map(world.row), fallbackSpace: world.space).isEmpty)
    #expect(world.coordinator.restoredInStore.isEmpty)
    #expect(await world.stored == all)
  }

  // MARK: - Places

  @Test func rowsGoIntoTheirFolderAndOnTopOfTodayWithoutIt() throws {
    for removed in [false, true] {
      let world = try World()
      let folder = try world.source.addFolder(title: "F", in: .today(world.space), at: 0)
      let tabs = try ["a", "b", "c"].map {
        try world.source.addTab(url: World.url, title: $0, in: .folder(folder), at: nil)
      }
      world.coordinator.archive([tabs[0], tabs[2]], reason: .manual)
      if removed { world.source.removeNode(folder) }

      let restored = world.coordinator.restoreRecent([tabs[2], tabs[0]].map {
        ReturningRow(node: $0, location: .folder(folder), order: tabs)
      }, fallbackSpace: nil)

      #expect(world.source.children(of: .folder(folder)) == (removed ? [] : tabs))
      #expect(world.rows == (removed ? [tabs[0], tabs[2]] : [folder]) + world.today)
      #expect(restored[tabs[0]]?.location == (removed ? .today(world.space) : .folder(folder)))
      #expect(restored[tabs[0]]?.space == world.space)
    }
  }

  /// The folder sits so deep now that the closed one no longer fits: it lands where a restore puts it.
  @Test func aRowItsFolderRefusesLandsWhereARestorePutsIt() throws {
    let world = try World()
    let outer = try world.source.addFolder(title: "Outer", in: .today(world.space), at: 0)
    let inner = try world.source.addFolder(title: "Inner", in: .folder(outer), at: nil)
    _ = try world.source.addTab(url: World.url, title: "deep", in: .folder(inner), at: nil)
    world.coordinator.archive([inner, world.today[0]], reason: .manual)
    var deepest = try world.source.addFolder(title: "0", in: .today(world.space), at: nil)
    for depth in 1..<(SidebarModel.Sidebar.maximumNestingDepth - 1) {
      deepest = try world.source.addFolder(title: "\(depth)", in: .folder(deepest), at: nil)
    }
    try world.source.moveNode(outer, to: .folder(deepest), at: 0)

    let restored = world.coordinator.restoreRecent(
      [world.row(0), ReturningRow(node: inner, location: .folder(outer), order: [inner])], fallbackSpace: nil)

    #expect(restored[inner]?.location == .today(world.space))
    #expect(world.rows.first == inner)
    #expect(world.rows.filter(world.today.contains) == world.today, "the other row is in place")
  }

  /// A split comes back under a new id when one of its panes is in the sidebar again.
  @Test func aRowWithATakenIdComesBackInPlaceUnderANewOne() throws {
    let world = try World()
    let split = try world.source.addToSplit(
      .existing(world.today[2]), target: world.today[1], at: 1, orientation: .horizontal).split
    let order = world.rows
    let item = try #require(world.coordinator.archive([split], reason: .manual).first)
    guard case .split = item.snapshot.kind, let pane = item.snapshot.children.first else {
      Issue.record("fixture: a split with panes")
      return
    }
    try world.source.mutate { try $0.insert(pane, in: .today(world.space)) }

    let restored = world.coordinator.restoreRecent(
      [ReturningRow(node: split, location: .today(world.space), order: order)], fallbackSpace: nil)

    let node = try #require(restored[split]?.nodeID)
    #expect(node != split)
    #expect(world.rows == [world.today[0], node, world.today[3], world.today[4], pane.id])
  }

  // MARK: - Profiles (#610)

  /// A Space of a second profile is deleted: Undo and a restore from the Archive put its tab in the same Space.
  @Test func undoAndRestoreFindTheProfileByOneRule() throws {
    for isUndo in [true, false] {
      for (another, engineHasProfiles) in [(true, true), (true, false), (false, true)] {
        let world = try World()
        let profile = try world.source.mutate { try $0.addProfile(name: "Client") }
        let old = world.source.mutate { $0.addSpace(title: "Old", profile: profile) }
        let late = another ? world.source.mutate { $0.addSpace(title: "Late", profile: profile) } : nil
        let tab = try world.source.addTab(url: World.url, title: "C", in: .today(old), at: nil)
        world.coordinator.keepsProfilesApart = { engineHasProfiles }
        let entry = try #require(world.coordinator.removeSpace(old).first)
        let back = isUndo
          ? world.coordinator.restoreRecent([ReturningRow(node: tab)], fallbackSpace: world.space)[tab]
          : try world.coordinator.restore(entry, fallbackSpace: world.space)
        // Undo leaves it in the Archive when no Space has the profile. The Archive's own button always brings it back,
        // and while the engine has one profile it uses the Space in front, as ever.
        let expected = isUndo ? late : engineHasProfiles ? late ?? world.space : world.space
        #expect(back?.space == expected, "undo \(isUndo), another \(another), profiles \(engineHasProfiles)")
      }
    }
  }

  /// Undo never crosses into another profile, not even Default; the Archive's own button takes Default then.
  @Test func theRowsOfADeletedProfileComeBackOnlyFromTheArchive() throws {
    let world = try World()
    let profile = try world.source.mutate { try $0.addProfile(name: "Client") }
    let old = world.source.mutate { $0.addSpace(title: "Old", profile: profile) }
    let other = try world.source.mutate { try $0.addProfile(name: "Other") }
    let front = world.source.mutate { $0.addSpace(title: "Front", profile: other) }
    let tab = try world.source.addTab(url: World.url, title: "C", in: .today(old), at: nil)
    world.coordinator.keepsProfilesApart = { true }
    let entry = try #require(world.coordinator.removeSpace(old).first)
    try world.coordinator.removeProfile(profile)
    #expect(world.coordinator.restoreRecent([ReturningRow(node: tab)], fallbackSpace: front).isEmpty)
    #expect(try world.coordinator.restore(entry, fallbackSpace: front)?.space == world.space)
  }

  /// Another coordinator on the same store, as after a restart: it saw no Space go.
  @Test func afterARestartTheRowsOfADeletedSpaceStillFindTheirProfile() async throws {
    for engineHasProfiles in [true, false] {
      let world = try World()
      let profile = try world.source.mutate { try $0.addProfile(name: "Client") }
      let old = world.source.mutate { $0.addSpace(title: "Old", profile: profile) }
      let late = world.source.mutate { $0.addSpace(title: "Late", profile: profile) }
      let before = try world.source.addTab(url: World.url, title: "Before", in: .today(old), at: nil)
      let with = try world.source.addTab(url: World.url, title: "With", in: .today(old), at: nil)
      world.coordinator.archive([before], reason: .manual)
      world.coordinator.removeSpace(old)
      await world.drain()
      let next = ArchiveCoordinator(source: world.source, store: world.store, now: { Self.now })
      next.keepsProfilesApart = { engineHasProfiles }
      let expected = engineHasProfiles ? late : world.space
      let first = try #require(await world.store.stored[before]), second = try #require(await world.store.stored[with])
      #expect(try next.restore(first, fallbackSpace: world.space)?.space == expected)
      #expect(next.restore([second], fallbackSpace: world.space).restored.map(\.space) == [expected])
    }
  }

  /// A row from before profiles: the Space's as long as it was deleted in this run.
  @Test func aRowWithoutAProfileHasTheOneOfItsSpaceUntilTheRestart() throws {
    for restarts in [false, true] {
      let world = try World()
      let profile = try world.source.mutate { try $0.addProfile(name: "Client") }
      let old = world.source.mutate { $0.addSpace(title: "Old", profile: profile) }
      let late = world.source.mutate { $0.addSpace(title: "Late", profile: profile) }
      let row = ArchivedItem(reason: .manual, archivedAt: Self.now, source: .space(old), section: .today,
                             snapshot: NodeSnapshot(kind: .tab(TabItem(url: World.url, title: "A")), createdAt: Self.now))
      world.coordinator.removeSpace(old)
      let next = restarts ? ArchiveCoordinator(source: world.source, store: world.store) : world.coordinator
      next.keepsProfilesApart = { true }
      #expect(try next.restore(row, fallbackSpace: world.space)?.space == (restarts ? world.space : late))
    }
  }
}
