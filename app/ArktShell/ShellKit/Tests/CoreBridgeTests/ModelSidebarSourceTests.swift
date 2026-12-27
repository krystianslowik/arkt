@testable import CoreBridge
import Foundation
import ShellUI
import SidebarModel
import Testing

/// Behavior specific to the adapter over the real `SidebarModel.Sidebar`.
@MainActor
struct ModelSidebarSourceTests {
  private static let url = URL(string: "https://a.example")!

  /// A source plus every change and every `onDidChange` value it reports.
  @MainActor
  private final class Recorder {
    let source: ModelSidebarSource
    var changes: [SidebarChange] = []
    var saved: [SidebarModel.Sidebar] = []
    private var observation: SidebarObservation?

    init(_ source: ModelSidebarSource = ModelSidebarSource()) {
      self.source = source
      observation = source.observe { [unowned self] in self.changes.append($0) }
      source.onDidChange = { [unowned self] in self.saved.append($0) }
    }

    func reset() { changes = []; saved = [] }
  }

  /// A settable `now` for the source under test.
  @MainActor
  private final class Clock {
    var date: Date
    init(_ date: Date) { self.date = date }
  }

  @Test func addTabIntoUnknownSpaceThrowsAndReportsNothing() {
    let recorder = Recorder()
    let unknown = UUID()
    #expect(throws: SidebarError.invalidDestination(.today(unknown))) {
      try recorder.source.addTab(url: Self.url, title: "A", in: .today(unknown))
    }
    #expect(recorder.changes.isEmpty)
    #expect(recorder.saved.isEmpty)
    #expect(recorder.source.sidebar == SidebarModel.Sidebar())
  }

  /// #1152: an observer changes the sidebar while a change is delivered, as the outline does when a row being renamed
  /// moves: the last sidebar handed over has both changes.
  @Test func aChangeMadeWhileOneIsDeliveredIsHandedOver() throws {
    let recorder = Recorder()
    let source = recorder.source
    let space = try source.addSpace(title: "S")
    let tab = try source.addTab(url: Self.url, title: "A", in: .today(space))
    let observation = source.observe { change in
      if change == .structure(.pinned(space)) { source.renameNode(tab, to: "Reading list") }
    }
    try source.moveNode(tab, to: .pinned(space), at: 0)
    observation.cancel()

    #expect(source.node(tab) == .tab(id: tab, url: Self.url, title: "Reading list"))
    #expect(recorder.saved.last == source.sidebar)
  }

  @Test func nestingPastTheLimitThrowsAndLeavesTheSidebarUnchanged() throws {
    let recorder = Recorder()
    let space = try recorder.source.addSpace(title: "S")
    var location = SidebarModel.Location.pinned(space)
    for _ in 0..<SidebarModel.Sidebar.maximumNestingDepth {  // fills depths 1...max
      let folder = try recorder.source.mutate { try $0.addFolder(title: "F", in: location) }
      location = .folder(folder)
    }
    let before = recorder.source.sidebar
    recorder.reset()
    #expect {
      try recorder.source.mutate { try $0.addFolder(title: "Too deep", in: location) }
    } throws: { error in
      if case SidebarError.nestingTooDeep? = error as? SidebarError { true } else { false }
    }
    #expect(recorder.source.sidebar == before)
    #expect(recorder.changes.isEmpty)
    #expect(recorder.saved.isEmpty)
  }

  /// BH-046: the model's `.favoritesFull` crosses the adapter as `SidebarMoveError.favoritesFull`; nothing is
  /// reported for a refused move.
  @Test func moveNodeIntoFullFavoritesThrowsFavoritesFull() throws {
    let recorder = Recorder()
    for index in 0..<SidebarModel.Sidebar.maximumFavorites {
      _ = try recorder.source.addTab(url: Self.url, title: "F\(index)", in: .favorites(profile: "default"))
    }
    let space = try recorder.source.addSpace(title: "S")
    let tab = try recorder.source.addTab(url: Self.url, title: "T", in: .today(space))
    recorder.reset()
    #expect(throws: SidebarMoveError.favoritesFull) {
      try recorder.source.moveNode(tab, to: .favorites(profile: "default"), at: 0)
    }
    #expect(recorder.source.children(of: .today(space)) == [tab])
    #expect(recorder.changes.isEmpty)
    #expect(recorder.saved.isEmpty)
  }

  @Test func moveNodeWithUnknownIDThrowsInvalid() {
    let recorder = Recorder()
    #expect(throws: SidebarMoveError.invalid) {
      try recorder.source.moveNode(UUID(), to: .favorites(profile: "default"), at: 0)
    }
    #expect(recorder.changes.isEmpty)
    #expect(recorder.saved.isEmpty)
  }

  @Test func everySuccessfulMutationReportsTheNewValueOnce() throws {
    let recorder = Recorder()
    let space = try recorder.source.addSpace(title: "S")
    #expect(recorder.saved == [recorder.source.sidebar])
    let tab = try recorder.source.addTab(url: Self.url, title: "A", in: .today(space))
    #expect(recorder.saved.count == 2)
    #expect(recorder.saved.last == recorder.source.sidebar)
    recorder.reset()
    recorder.source.updateTab(tab, url: Self.url, title: "A")
    #expect(recorder.saved.isEmpty)
    #expect(recorder.changes.isEmpty)
  }

  /// Decision on #86: the Space's pinned and Today items are archived and the Space goes, in one mutation that
  /// reports only the Space event (its sections have no rows left to update).
  @Test func removeSpaceArchivesItsItemsInOneMutation() throws {
    let recorder = Recorder()
    let work = try recorder.source.addSpace(title: "Work")
    let other = try recorder.source.addSpace(title: "Other")
    let pinned = try recorder.source.addTab(url: Self.url, title: "P", in: .pinned(work))
    let today = try recorder.source.addTab(url: Self.url, title: "T", in: .today(work))
    recorder.reset()
    let date = Date(timeIntervalSinceReferenceDate: 700_000_000)
    let items = recorder.source.removeSpace(work, at: date)
    #expect(items.map(\.id) == [pinned, today])
    try #require(items.count == 2)
    #expect(items[0].archivedAt == date)
    #expect(items[1].archivedAt > date, "the lower row is the newer entry (#1110)")
    #expect(recorder.source.spaceOrder == [other])
    #expect(recorder.source.node(pinned) == nil)
    #expect(recorder.changes == [.spaceRemoved(work)])
    #expect(recorder.saved.count == 1)
    recorder.reset()
    #expect(recorder.source.removeSpace(work, at: date).isEmpty)
    #expect(recorder.changes.isEmpty)
    #expect(recorder.saved.isEmpty)
  }

  @Test func addTabStampsLastActiveAtWithCreation() throws {
    let stamp = Date(timeIntervalSinceReferenceDate: 1_000)
    let source = ModelSidebarSource(now: { stamp })
    let space = try source.addSpace(title: "S")
    let tab = try source.addTab(url: Self.url, title: "A", in: .today(space))
    let node = try #require(source.sidebar.nodes[tab])
    #expect(node.createdAt == stamp)
    guard case .tab(let item) = node.kind else { Issue.record("not a tab"); return }
    #expect(item.lastActiveAt == stamp)
  }

  @Test func markInactiveStampsWithoutRedrawing() throws {
    let recorder = Recorder()
    let space = try recorder.source.addSpace(title: "S")
    let tab = try recorder.source.addTab(url: Self.url, title: "A", in: .today(space))
    let folder = try recorder.source.mutate { try $0.addFolder(title: "F", in: .pinned(space)) }
    recorder.reset()
    let stamp = Date(timeIntervalSinceReferenceDate: 5_000)
    recorder.source.markInactive([tab, folder, UUID()], at: stamp)
    guard case .tab(let item)? = recorder.source.sidebar.nodes[tab]?.kind else {
      Issue.record("not a tab"); return
    }
    #expect(item.lastActiveAt == stamp)
    #expect(recorder.saved.count == 1)
    #expect(recorder.changes.isEmpty)
  }

  @Test func favoritesAreScopedByProfile() throws {
    let source = ModelSidebarSource()
    source.mutate { $0.addProfile(id: "work", name: "Work") }
    let work = try source.addTab(url: Self.url, title: "W", in: .favorites(profile: "work"))
    let home = try source.addTab(url: Self.url, title: "D", in: .favorites(profile: "default"))
    #expect(source.children(of: .favorites(profile: "default")) == [home])
    #expect(source.children(of: .favorites(profile: "work")) == [work])
    #expect(source.parent(of: work) == .favorites(profile: "work"))
  }

  /// #611: an Undo of an older move, or a late write, must not make a deleted profile again.
  @Test func aDeletedProfilesFavoritesTakeNothing() throws {
    let source = ModelSidebarSource()
    let space = try source.addSpace(title: "S")
    let id = try source.mutate { try $0.addProfile(name: "Old") }
    let row = try source.addTab(url: Self.url, title: "T", in: .today(space))
    try source.mutate { _ = try $0.removeProfile(id) }

    #expect(throws: (any Error).self) { try source.moveNode(row, to: .favorites(profile: id), at: 0) }
    #expect(throws: (any Error).self) { try source.moveNodes([row], to: .favorites(profile: id), at: 0) }
    #expect(throws: (any Error).self) { try source.addTab(url: Self.url, title: "N", in: .favorites(profile: id)) }
    #expect(throws: (any Error).self) { try source.addFolder(title: "F", in: .favorites(profile: id), at: nil) }

    #expect(source.sidebar.profiles.map(\.id) == ["default"])
    #expect(source.children(of: .today(space)) == [row])
  }

  @Test func aSpaceGetsAnotherKnownProfile() throws {
    let source = ModelSidebarSource()
    let space = try source.addSpace(title: "S")
    let id = try source.mutate { try $0.addProfile(name: "Work") }
    #expect(source.setProfile(space, to: id))
    #expect(source.space(space)?.profile == id)
    #expect(!source.setProfile(space, to: "gone"))
    #expect(!source.setProfile(UUID(), to: id))
    #expect(source.space(space)?.profile == id)
  }

  @Test func splitMapsToSplitAndPanesToTabs() throws {
    let source = ModelSidebarSource()
    let space = try source.addSpace(title: "S")
    let split = try source.mutate {
      try $0.addSplit(orientation: .horizontal, widthFactors: [0.5, 0.5], in: .today(space))
    }
    let left = try source.addTab(url: Self.url, title: "L", in: .split(split))
    let right = try source.addTab(url: Self.url, title: "R", in: .split(split))
    #expect(source.node(split) == .split(id: split, layout: SplitLayoutInfo(orientation: .horizontal, widthFactors: [0.5, 0.5])))
    #expect(source.node(left) == .tab(id: left, url: Self.url, title: "L"))
    #expect(source.children(of: .split(split)) == [left, right])
    #expect(source.parent(of: right) == .split(split))
    #expect(source.firstTab(at: split) == left)
  }

  @Test func folderMapsToFolder() throws {
    let source = ModelSidebarSource()
    let space = try source.addSpace(title: "S")
    let folder = try source.mutate { try $0.addFolder(title: "F", in: .pinned(space)) }
    #expect(source.node(folder) == .folder(id: folder, title: "F"))
    #expect(source.node(UUID()) == nil)
    #expect(source.parent(of: UUID()) == nil)
  }

  @Test func spaceMapsTitleProfileAndTheme() throws {
    let colors = [
      SidebarModel.RGBA(red: 1.2, green: 0.5, blue: -0.1, alpha: 1),
      SidebarModel.RGBA(red: 0.1, green: 0.2, blue: 0.3, alpha: 0.5),
    ]
    let overlay = [SidebarModel.RGBA(red: 0, green: 0, blue: 0, alpha: 0.2)]
    var sidebar = SidebarModel.Sidebar()
    let themed = sidebar.addSpace(
      title: "Work", profile: "work",
      theme: SpaceTheme(baseColors: colors, overlayColors: overlay, texture: "grain", isDark: true))
    let source = ModelSidebarSource(sidebar: sidebar)
    let info = try #require(source.space(themed))
    #expect(info.id == themed)
    #expect(info.title == "Work")
    #expect(info.profile == "work")
    #expect(info.theme.isDark)
    #expect(info.theme.texture == "grain")
    #expect(info.theme.baseColors == [
      ShellUI.RGBA(red: 1.2, green: 0.5, blue: -0.1, alpha: 1, space: .sRGB),
      ShellUI.RGBA(red: 0.1, green: 0.2, blue: 0.3, alpha: 0.5, space: .sRGB),
    ])
    #expect(info.theme.overlayColors == [ShellUI.RGBA(red: 0, green: 0, blue: 0, alpha: 0.2, space: .sRGB)])
    #expect(source.space(UUID()) == nil)
  }

  @Test func missingOrEmptyThemeMapsToTheBridgeDefault() throws {
    var sidebar = SidebarModel.Sidebar()
    let plain = sidebar.addSpace(title: "Plain")
    let empty = sidebar.addSpace(title: "Empty", theme: SpaceTheme(baseColors: [], isDark: true))
    let source = ModelSidebarSource(sidebar: sidebar)
    #expect(source.space(plain)?.theme == .bridgeDefault)
    #expect(source.space(empty)?.theme == .bridgeDefault)
  }

  @Test func tabTitlePrefersTheCustomTitle() throws {
    let source = ModelSidebarSource()
    let space = try source.addSpace(title: "S")
    let renamed = try source.mutate {
      try $0.addTab(url: Self.url, title: "Page", customTitle: "Mine", in: .today(space))
    }
    let plain = try source.addTab(url: Self.url, title: "Page", in: .today(space))
    #expect(source.node(renamed) == .tab(id: renamed, url: Self.url, title: "Mine"))
    #expect(source.node(plain) == .tab(id: plain, url: Self.url, title: "Page"))
  }

  // MARK: - Split

  @Test func splitLayoutMapsOrientationAndPassesStoredFactorsThrough() throws {
    let source = ModelSidebarSource()
    let space = try source.addSpace(title: "S")
    // An imported split whose factors do not match its panes: the bridge does not repair it (decision 2).
    let split = try source.mutate {
      try $0.addSplit(orientation: .vertical, widthFactors: [1], in: .today(space))
    }
    _ = try source.addTab(url: Self.url, title: "L", in: .split(split))
    _ = try source.addTab(url: Self.url, title: "R", in: .split(split))
    #expect(source.node(split) == .split(id: split, layout: SplitLayoutInfo(orientation: .vertical, widthFactors: [1])))
  }

  @Test func addToSplitIsOneMutationAndStampsTheNewTab() throws {
    let stamp = Date(timeIntervalSinceReferenceDate: 2_000)
    let recorder = Recorder(ModelSidebarSource(now: { stamp }))
    let space = try recorder.source.addSpace(title: "S")
    let target = try recorder.source.addTab(url: Self.url, title: "A", in: .today(space))
    recorder.reset()
    let (split, pane) = try recorder.source.addToSplit(
      .new(url: Self.url, title: "N"), target: target, at: 1, orientation: .horizontal)
    #expect(recorder.saved == [recorder.source.sidebar])
    let node = try #require(recorder.source.sidebar.nodes[pane])
    #expect(node.createdAt == stamp)
    guard case .tab(let item) = node.kind else { Issue.record("not a tab"); return }
    #expect(item.lastActiveAt == stamp)
    #expect(recorder.source.sidebar.nodes[split]?.createdAt == stamp)
  }

  /// The shell's cap must match the model's (CF-06), or the stub and the menus would allow a pane the model refuses.
  @Test func maximumPanesMirrorsTheModel() {
    #expect(SplitLayoutInfo.maximumPanes == Sidebar.maximumSplitPanes)
  }

  @Test func errorsMapToSplitEditError() throws {
    let recorder = Recorder()
    let space = try recorder.source.addSpace(title: "S")
    let target = try recorder.source.addTab(url: Self.url, title: "A", in: .today(space))
    let folder = try recorder.source.mutate { try $0.addFolder(title: "F", in: .today(space)) }
    let (split, _) = try recorder.source.addToSplit(
      .new(url: Self.url, title: "N"), target: target, at: 1, orientation: .horizontal)
    for _ in 0..<2 {
      _ = try recorder.source.addToSplit(.new(url: Self.url, title: "P"), target: split, at: 9, orientation: .horizontal)
    }
    let before = recorder.source.sidebar
    recorder.reset()
    #expect(throws: SplitEditError.splitFull) {
      try recorder.source.addToSplit(.new(url: Self.url, title: "X"), target: split, at: 0, orientation: .horizontal)
    }
    #expect(throws: SplitEditError.invalid) {
      try recorder.source.addToSplit(.new(url: Self.url, title: "X"), target: folder, at: 0, orientation: .horizontal)
    }
    #expect(throws: SplitEditError.invalid) {
      try recorder.source.addToSplit(.existing(folder), target: split, at: 0, orientation: .horizontal)
    }
    #expect(throws: SplitEditError.invalid) { try recorder.source.setSplitWidthFactors(split, [1]) }
    #expect(throws: SplitEditError.invalid) { try recorder.source.separatePane(folder) }
    #expect(throws: SplitEditError.invalid) { try recorder.source.separateSplit(folder) }
    // Errors that are not about the split pass through unmapped.
    let unknown = UUID()
    #expect(throws: SidebarError.unknownNode(unknown)) { try recorder.source.separatePane(unknown) }
    #expect(recorder.source.sidebar == before)
    #expect(recorder.changes.isEmpty)
    #expect(recorder.saved.isEmpty)
  }

  @Test func duplicateSplitGetsFreshIDsAndStartsItsIdleClockNow() throws {
    let stamp = Date(timeIntervalSinceReferenceDate: 3_000)
    let clock = Clock(Date(timeIntervalSinceReferenceDate: 1_000))
    let source = ModelSidebarSource(now: { clock.date })
    let space = try source.addSpace(title: "S")
    let target = try source.addTab(url: Self.url, title: "A", in: .today(space))
    let (split, _) = try source.addToSplit(.new(url: Self.url, title: "N"), target: target, at: 1, orientation: .vertical)
    clock.date = stamp
    let copy = try source.duplicateSplit(split)
    let original = try #require(source.sidebar.snapshot(of: split))
    let duplicate = try #require(source.sidebar.snapshot(of: copy))
    #expect(duplicate.kind == original.kind)
    #expect(Set(duplicate.allIDs).isDisjoint(with: original.allIDs))
    #expect(duplicate.createdAt == stamp)
    for pane in duplicate.children {
      #expect(pane.createdAt == stamp)
      guard case .tab(let item) = pane.kind else { Issue.record("not a tab"); continue }
      #expect(item.lastActiveAt == stamp)
    }
  }
}
