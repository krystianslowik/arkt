import Archive
import Foundation
import ShellUI
import SidebarModel

/// `SidebarSource` over Arkt's value-type `Sidebar`. The value is the single source of truth; every change goes
/// through `mutate` or, for the small frequent ones, through `changeTabs` and `changeRows`. Each emits the exact
/// `SidebarChange`s (diffed) and then reports the new value through `onDidChange` (the app wires it to
/// `SidebarAutosaver.scheduleSave`). Errors from the model are rethrown and leave the value, the observers and
/// `onDidChange` untouched.
@MainActor
public final class ModelSidebarSource: SidebarSource {
  public private(set) var sidebar: SidebarModel.Sidebar
  /// Called before `onDidChange` when more changed than the fields of tabs: a row came, went or moved, or a Space, a
  /// profile or a name changed.
  public var onStructureChange: (@MainActor () -> Void)?
  /// Called once per mutation that changed the value, after the changes were emitted.
  public var onDidChange: (@MainActor (SidebarModel.Sidebar) -> Void)?
  /// Called instead of `onDidChange` when only titles or the times tabs were last used changed, which come by
  /// themselves and often. Nil: `onDidChange` gets these too.
  public var onPassingChange: (@MainActor () -> Void)?
  /// The profile `addSpace(title:)` creates Spaces in.
  public let defaultProfile: String
  private let hub = SidebarChangeHub()
  private let archiving = SidebarHub<[UUID]>()
  private let profileChanges = SidebarHub<Void>()
  private let now: @MainActor () -> Date

  public init(
    sidebar: SidebarModel.Sidebar = .init(), defaultProfile: String = "default",
    now: @escaping @MainActor () -> Date = { Date() }
  ) {
    self.sidebar = sidebar
    self.defaultProfile = defaultProfile
    self.now = now
  }

  // MARK: - SidebarSource (reads)

  public var spaceOrder: [UUID] { sidebar.spaceOrder }

  public func space(_ id: UUID) -> SidebarSpaceInfo? { sidebar.spaces[id].map(BridgeMapping.spaceInfo) }
  public func profileName(_ id: String) -> String? { sidebar.profile(id)?.name }
  public var profileIDs: [String] { sidebar.profiles.map(\.id) }

  public func children(of location: SidebarLocation) -> [UUID] {
    sidebar.children(of: BridgeMapping.location(location))
  }

  public func node(_ id: UUID) -> SidebarNodeInfo? { sidebar.nodes[id].map(BridgeMapping.nodeInfo) }
  public func contains(_ id: UUID) -> Bool { sidebar.nodes.index(forKey: id) != nil }   // copies no node

  public func nodeIcon(_ id: UUID) -> SpaceIconInfo? { BridgeMapping.icon(sidebar.nodes[id]?.customIcon) }

  public func parent(of id: UUID) -> SidebarLocation? { sidebar.nodes[id].map { BridgeMapping.location($0.parent) } }

  public func splitTitle(_ id: UUID) -> String? { sidebar.nodes[id].flatMap(BridgeMapping.splitTitle) }

  public func observe(_ handler: @escaping @MainActor (SidebarChange) -> Void) -> SidebarObservation {
    hub.observe(handler)
  }

  public func observeArchiving(_ handler: @escaping @MainActor ([UUID]) -> Void) -> SidebarObservation {
    archiving.observe(handler)
  }

  /// A profile was added, renamed or deleted. No `SidebarChange` says so: no Space or tab need have changed.
  func observeProfiles(_ handler: @escaping @MainActor () -> Void) -> SidebarObservation {
    profileChanges.observe { _ in handler() }
  }

  // MARK: - SidebarSource (writes)

  /// A new tab whose idle clock starts now (`lastActiveAt == createdAt`). Throws the model's `SidebarError`.
  /// `index` is the position in the location's child order, clamped; nil appends.
  @discardableResult
  public func addTab(url: URL, title: String, in location: SidebarLocation, at index: Int? = nil) throws -> UUID {
    let (createdAt, place) = try (now(), self.place(location))
    return try changeRows(of: [place]) {                     // makes no profile: `place(_:)` refuses an unknown one
      try $0.addTab(
        url: url, title: title, lastActiveAt: createdAt, in: place, at: index,
        createdAt: createdAt)
    }
  }

  @discardableResult
  public func addSpace(title: String) throws -> UUID {
    mutate { $0.addSpace(title: title, profile: defaultProfile) }
  }

  /// One mutation: the Space is appended, then moved right after `space`, so observers see `.spaceAdded` only.
  @discardableResult
  public func addSpace(title: String, after space: UUID?) throws -> UUID {
    mutate { sidebar in
      let id = sidebar.addSpace(title: title, profile: defaultProfile)
      if let space, let index = sidebar.spaceOrder.firstIndex(of: space) { sidebar.moveSpace(id, to: index + 1) }
      return id
    }
  }

  public func renameSpace(_ id: UUID, to title: String) {
    mutate { $0.renameSpace(id, to: title) }
  }

  public func moveSpace(_ id: UUID, to index: Int) {
    mutate { $0.moveSpace(id, to: index) }
  }

  public func setIcon(_ id: UUID, to icon: SpaceIconInfo?) {
    mutate { $0.setIcon(id, to: BridgeMapping.modelIcon(icon)) }
  }

  public func setNodeIcon(_ id: UUID, to icon: SpaceIconInfo?) {
    mutate { $0.setNodeIcon(id, to: BridgeMapping.modelIcon(icon)) }
  }

  public func setTheme(_ id: UUID, to theme: SpaceThemeInfo?, keeping kept: SpaceThemeInfo?) {
    mutate {
      $0.setTheme(id, to: theme.map(BridgeMapping.modelTheme), keeping: kept.map(BridgeMapping.modelTheme))
    }
  }

  @discardableResult
  public func setProfile(_ id: UUID, to profile: String) -> Bool {
    guard sidebar.spaces[id] != nil else { return false }
    return (try? mutate { try $0.setProfile(id, to: profile) }) != nil
  }

  /// The model's place for `location`. The Favorites of a deleted profile are gone (#611): the model alone would make a
  /// profile of that id again, for an Undo of an older move or a late write. They are refused instead.
  private func place(_ location: SidebarLocation) throws -> SidebarModel.Location {
    if case .favorites(let profile) = location, !sidebar.hasProfile(profile) {
      throw SidebarError.invalidDestination(.favorites(profile: profile))
    }
    return BridgeMapping.location(location)
  }

  /// Engine-driven title / URL changes. Unknown or non-tab ids are ignored, like `StubSidebar`.
  public func updateTab(_ id: UUID, url: URL?, title: String?) {
    changeTabs([id]) { try? $0.updateTab(id, url: url, title: title) }
  }

  /// Rename (BH-026, #787): the model's `rename`. Unknown ids are ignored, like `StubSidebar`.
  public func renameNode(_ id: UUID, to title: String?) {
    _ = try? mutate { try $0.rename(id, to: title) }
  }

  /// Duplicate (BH-027, BH-095): the subtree with fresh ids right after the original. The copy is new, so it and
  /// its tabs are stamped now (as `duplicateSplit` does) and auto-archive does not take it for an old node.
  @discardableResult
  public func duplicateNode(_ id: UUID) throws -> UUID {
    let stamp = now()
    return try mutate { sidebar in
      guard let node = sidebar.nodes[id], let snapshot = sidebar.snapshot(of: id) else {
        throw SidebarError.unknownNode(id)
      }
      let copy = Self.restamped(snapshot.withFreshIDs(), at: stamp)
      let position = sidebar.children(of: node.parent).firstIndex(of: id) ?? 0
      try sidebar.insert(copy, in: node.parent, at: position + 1)
      return copy.id
    }
  }

  /// New Folder (KB-040, BH-094), created now.
  @discardableResult
  public func addFolder(title: String, in location: SidebarLocation, at index: Int?) throws -> UUID {
    let (createdAt, place) = try (now(), self.place(location))
    return try mutate {
      try $0.addFolder(title: title, in: place, at: index, createdAt: createdAt)
    }
  }

  /// D4b contract: stamps tabs that stopped being visible. Non-tabs and unknown ids are skipped.
  public func markInactive(_ ids: some Sequence<UUID>, at date: Date) {
    let ids = Set(ids)
    changeTabs(ids) { sidebar in
      for id in ids { try? sidebar.updateTab(id, lastActiveAt: date) }
    }
  }

  /// BH-046 and BH-047 surface the refusal: `.favoritesFull` crosses as `SidebarMoveError.favoritesFull`; every
  /// other model refusal is `.invalid`.
  /// A pane moved anywhere but into a split leaves its split through `moveNodes`, which shrinks the split, so a drag
  /// never leaves a one-pane split behind (#104).
  public func moveNode(_ id: UUID, to location: SidebarLocation, at index: Int) throws {
    try mapMoveErrors {
      let place = try self.place(location)
      if case .split = location {
        try mutate { try $0.move(id, to: place, at: index) }
      } else {
        try mutate { try $0.moveNodes([id], to: place, at: index) }
      }
    }
  }

  /// The model's `moveNodes` (#104) as one mutation: one diff, one `onDidChange`.
  public func moveNodes(_ ids: [UUID], to location: SidebarLocation, at index: Int) throws {
    try mapMoveErrors {
      let place = try self.place(location)
      try mutate { try $0.moveNodes(ids, to: place, at: index) }
    }
  }

  private func mapMoveErrors(_ body: () throws -> Void) throws {
    do {
      try body()
    } catch SidebarError.favoritesFull {
      throw SidebarMoveError.favoritesFull
    } catch {
      throw SidebarMoveError.invalid
    }
  }

  // MARK: - Split writes

  /// One mutation: a new tab is created next to the target (or next to the split, never inside it, so the pane cap
  /// is checked when it moves in) and then joins the split, so a refused edit leaves no orphan tab. The new tab's
  /// idle clock starts now, as in `addTab`.
  @discardableResult
  public func addToSplit(_ pane: SplitPaneSource, target: UUID, at index: Int, orientation: SplitOrientation)
    throws -> (split: UUID, pane: UUID)
  {
    let stamp = now()
    return try mapSplitErrors {
      try mutate { sidebar in
        let (existingSplit, newTabLocation) = try Self.splitTarget(target, in: sidebar)
        let paneID: UUID
        switch pane {
        case .existing(let id): paneID = id
        case .new(let url, let title):
          paneID = try sidebar.addTab(
            url: url, title: title, lastActiveAt: stamp, in: newTabLocation, createdAt: stamp)
        }
        if let existingSplit {
          try sidebar.addPane(paneID, to: existingSplit, at: index)
          return (existingSplit, paneID)
        }
        let split = try sidebar.createSplit(
          of: [target, paneID], orientation: BridgeMapping.orientation(orientation), createdAt: stamp)
        if index <= 0 { try sidebar.movePane(paneID, to: 0) }
        return (split, paneID)
      }
    }
  }

  public func separatePane(_ pane: UUID) throws {
    try mapSplitErrors { try mutate { try $0.separatePane(pane) } }
  }

  @discardableResult
  public func separateSplit(_ split: UUID) throws -> [UUID] {
    try mapSplitErrors { try mutate { try $0.separateSplit(split) } }
  }

  public func expandPane(_ pane: UUID) throws {
    try mapSplitErrors { try mutate { try $0.expandPane(pane) } }
  }

  public func movePane(_ pane: UUID, to index: Int) throws {
    try mapSplitErrors { try mutate { try $0.movePane(pane, to: index) } }
  }

  public func setSplitWidthFactors(_ split: UUID, _ factors: [Double]) throws {
    try mapSplitErrors { try mutate { try $0.setSplitWidthFactors(split, factors) } }
  }

  public func setSplitOrientation(_ split: UUID, _ orientation: SplitOrientation) throws {
    try mapSplitErrors { try mutate { try $0.setSplitOrientation(split, BridgeMapping.orientation(orientation)) } }
  }

  /// The copy is new: fresh ids, and it and its panes are created now with their idle clocks starting now [I], so
  /// auto-archive does not take it for an old split.
  @discardableResult
  public func duplicateSplit(_ split: UUID) throws -> UUID {
    let stamp = now()
    return try mapSplitErrors {
      try mutate { sidebar in
        guard let node = sidebar.nodes[split], let snapshot = sidebar.snapshot(of: split) else {
          throw SidebarError.unknownNode(split)
        }
        guard case .split = node.kind else { throw SidebarError.invalidSplit(split) }
        let copy = Self.restamped(snapshot.withFreshIDs(), at: stamp)
        let position = sidebar.children(of: node.parent).firstIndex(of: split) ?? 0
        try sidebar.insert(copy, in: node.parent, at: position + 1)
        return copy.id
      }
    }
  }

  /// The split that `target` adds to (itself, or the split holding it) and where a new tab is created first: the
  /// location holding that split, or the target tab's own location when a new split is made. Throws
  /// `SplitEditError.invalid` for unknown ids and folders.
  private static func splitTarget(_ target: UUID, in sidebar: SidebarModel.Sidebar) throws
    -> (split: UUID?, newTabLocation: SidebarModel.Location)
  {
    guard let node = sidebar.nodes[target] else { throw SplitEditError.invalid }
    switch (node.kind, node.parent) {
    case (.split, _): return (target, node.parent)
    case (.tab, .split(let split)):
      guard let splitParent = sidebar.nodes[split]?.parent else { throw SplitEditError.invalid }
      return (split, splitParent)
    case (.tab, _): return (nil, node.parent)
    case (.folder, _): throw SplitEditError.invalid
    }
  }

  /// `snapshot` with every node created at `date` and every tab's idle clock starting then. A split's children are
  /// tabs, so the recursion is one level deep for the snapshots this is used on.
  private static func restamped(_ snapshot: NodeSnapshot, at date: Date) -> NodeSnapshot {
    var kind = snapshot.kind
    if case .tab(var tab) = kind {
      tab.lastActiveAt = date
      kind = .tab(tab)
    }
    return NodeSnapshot(
      id: snapshot.id, kind: kind, createdAt: date, children: snapshot.children.map { restamped($0, at: date) },
      customIcon: snapshot.customIcon)
  }

  /// BH-116 and the plan's error surface (decision 13): `.splitFull` becomes `SplitEditError.splitFull`,
  /// `.invalidSplit` becomes `.invalid`; every other error passes through unchanged.
  private func mapSplitErrors<T>(_ body: () throws -> T) throws -> T {
    do {
      return try body()
    } catch SidebarError.splitFull {
      throw SplitEditError.splitFull
    } catch SidebarError.invalidSplit {
      throw SplitEditError.invalid
    }
  }

  /// Removes the node without an Archive entry (`Sidebar.removePane`, which is `remove` for a node outside a split).
  public func removeNode(_ id: UUID) {
    guard let places = placesOfTabs([id]) else { return mutate { $0.removePane(id) } }
    changeRows(of: places) { $0.removePane(id) }
  }

  // MARK: - Archive

  /// Archives nodes through `Archiver` and returns the entries in the order of `ids`; all of them leave the value in
  /// one mutation (one `onDidChange`). The first entry is dated `date` and each next one `Archiver.dateStep` later, so
  /// the Archive, newest first, lists them as if each was archived on its own (#1085). Unknown ids are skipped. Which
  /// nodes may be archived is the caller's decision.
  /// Production callers go through `ArchiveCoordinator.archive(_:reason:)` so the entries are queued to the archive
  /// outbox before the sidebar save (#213).
  public func archive(_ ids: [UUID], reason: ArchiveReason, at date: Date) -> [ArchivedItem] {
    archive(ids, reason: reason, at: date, beforeDidChange: { _ in })
  }

  func archive(
    _ ids: [UUID], reason: ArchiveReason, at date: Date, beforeDidChange: ([ArchivedItem]) -> Void
  ) -> [ArchivedItem] {
    archiving.emit(ids)                            // a name still being typed is saved first, as a change of its own
    let archive = { (sidebar: inout SidebarModel.Sidebar) in
      ids.enumerated().compactMap { offset, id in
        let entryDate = date.addingTimeInterval(Double(offset) * Archiver.dateStep)
        return try? Archiver.archive(id, from: &sidebar, reason: reason, at: entryDate)
      }
    }
    guard let places = placesOfTabs(ids) else { return mutate(archive, beforeDidChange: beforeDidChange) }
    return changeRows(of: places, archive, beforeDidChange: beforeDidChange)
  }

  /// Removes Space `id` through `Archiver.removeSpace` (its pinned and Today items are archived) in one mutation, which
  /// reports `.spaceRemoved` only. Returns the entries; an unknown id changes nothing. Asking first is the caller's job.
  /// Internal so production callers go through `ArchiveCoordinator.removeSpace(_:)`, which queues the entries to the
  /// archive outbox before the sidebar save (#213).
  func removeSpace(
    _ id: UUID, at date: Date, beforeDidChange: ([ArchivedItem]) -> Void = { _ in }
  ) -> [ArchivedItem] {
    archiving.emit(sidebar.children(of: .pinned(id)) + sidebar.children(of: .today(id)))
    return mutate({ Archiver.removeSpace(id, from: &$0, at: date) }, beforeDidChange: beforeDidChange)
  }

  /// Deletes profile `id` through `Archiver.removeProfile` in one mutation: its Favorites are archived. Returns the
  /// entries. Throws `ProfileError` for Default and for a profile that a Space uses. Internal, as `removeSpace` is.
  func removeProfile(
    _ id: ProfileID, at date: Date, beforeDidChange: ([ArchivedItem]) -> Void = { _ in }
  ) throws -> [ArchivedItem] {
    try sidebar.checkRemovable(id)
    archiving.emit(sidebar.children(of: .favorites(profile: id)))
    return try mutate({ try Archiver.removeProfile(id, from: &$0, at: date) }, beforeDidChange: beforeDidChange)
  }

  /// Puts `item` back through `Archiver.restore` (its placement rules and fresh ids when an id is taken). Throws the
  /// model's `SidebarError` and leaves the value untouched on throw.
  public func restore(_ item: ArchivedItem, fallbackSpace: UUID) throws -> RestoredItem {
    try mutate { try Archiver.restore(item, into: &$0, fallbackSpace: fallbackSpace) }
  }

  /// Puts the rows an undo brings back in place, in the order of `rows` and in one mutation (#1105): each between its
  /// old neighbors (`ReturnPlaces`), in its folder too when that still exists, else where `Archiver.restore` puts it.
  /// `items`: their entries by id. A row without an entry, one the sidebar already has and one the model refuses are
  /// left out, and do not stop the others. Returns what came back, by the row's old id.
  public func restore(
    _ rows: [ReturningRow], from items: [NodeID: ArchivedItem], fallbackSpace: UUID
  ) -> [NodeID: RestoredItem] {
    mutate { sidebar in
      var places = ReturnPlaces()
      var restored: [NodeID: RestoredItem] = [:]
      for row in rows where restored[row.node] == nil && sidebar.nodes[row.node] == nil {
        guard let item = items[row.node] else { continue }
        if let place = Self.place(of: row, item, in: sidebar, fallbackSpace: fallbackSpace, places: &places) {
          restored[row.node] = try? Archiver.restore(item, into: &sidebar, fallbackSpace: fallbackSpace, at: place)
        }
        if restored[row.node] == nil {                                       // no place, or refused there
          restored[row.node] = try? Archiver.restore(item, into: &sidebar, fallbackSpace: fallbackSpace)
        }
      }
      return restored
    }
  }

  /// The old place of `row` in Today or a folder; nil when that folder or Space is gone.
  private static func place(
    of row: ReturningRow, _ item: ArchivedItem, in sidebar: SidebarModel.Sidebar, fallbackSpace: UUID,
    places: inout ReturnPlaces
  ) -> (location: SidebarModel.Location, index: Int)? {
    guard let old = row.location else { return nil }
    let location = BridgeMapping.location(old)
    switch location {
    case .today:
      let destination = Archiver.destination(of: item, in: sidebar, fallbackSpace: fallbackSpace)
      guard destination.location == location else { return nil }
    case .folder(let folder):
      guard case .folder? = sidebar.nodes[folder]?.kind else { return nil }
    case .pinned, .favorites, .split:
      return nil
    }
    return places.index(for: row.node, order: row.order, at: old, among: sidebar.children(of: location))
      .map { (location, $0) }
  }

  // MARK: - Narrow changes

  // `mutate` copies and compares every node, which with 2,000 tabs takes longer than all the rest of a tab switch or
  // a title. The changes that come with every page and every switch say what they touch instead and are made in place.
  // They report what `mutate` would (`NarrowSidebarChangeTests` compares the two). Everything else uses `mutate`.
  // Unlike in `mutate`, `body` has `sidebar` itself: it must not read `self.sidebar`.

  /// Changes fields of the tabs `ids` and nothing else.
  private func changeTabs(_ ids: Set<UUID>, _ body: (inout SidebarModel.Sidebar) -> Void) {
    let old = ids.compactMap { sidebar.nodes[$0] }
    body(&sidebar)
    let changed = old.compactMap { before in
      sidebar.nodes[before.id].flatMap { $0 == before ? nil : (before, $0) }
    }
    guard !changed.isEmpty else { return }
    for change in SidebarDiff.nodeChanges(changed) { hub.emit(change) }
    let isPassing = changed.allSatisfy { before, node in
      if case .tab(let old) = before.kind, case .tab(let new) = node.kind { old.url == new.url } else { false }
    }
    if isPassing, let onPassingChange { onPassingChange() } else { onDidChange?(sidebar) }
  }

  /// Adds or removes tabs without children in `places` and changes nothing else. `body` leaves the value as it was when
  /// it throws, as all of the model's changes do.
  private func changeRows<T>(
    of places: Set<SidebarModel.Location>, _ body: (inout SidebarModel.Sidebar) throws -> T,
    beforeDidChange: (T) -> Void = { _ in }
  ) rethrows -> T {
    let old = places.map { ($0, sidebar.childOrder[$0]) }
    let result = try body(&sidebar)
    let changed = old.filter { sidebar.childOrder[$0] != $1 }.map(\.0)
    guard !changed.isEmpty else { return result }
    for change in SidebarDiff.structureChanges(of: changed, in: sidebar) { hub.emit(change) }
    beforeDidChange(result)
    onStructureChange?()
    onDidChange?(sidebar)
    return result
  }

  /// Where the tabs `ids` are; nil when removing them can change more than these places: a folder takes what is in it
  /// along, and a split shrinks or goes when a pane leaves. Unknown ids are left out.
  private func placesOfTabs(_ ids: [UUID]) -> Set<SidebarModel.Location>? {
    var places: Set<SidebarModel.Location> = []
    for id in ids {
      guard let node = sidebar.nodes[id] else { continue }
      guard case .tab = node.kind else { return nil }
      if case .split = node.parent { return nil }
      places.insert(node.parent)
    }
    return places
  }

  // MARK: - Mutation

  /// Runs `body` on a copy; when it returns and the value changed, stores it, emits the diffed changes and calls
  /// `onDidChange` once. A throw leaves everything untouched. Observers and `onDidChange` must not call `mutate`
  /// synchronously while a change is being delivered (the remaining changes would describe a stale value); defer it.
  /// One exception: a row that moves while it is being renamed ends the rename inside the delivery, so `onDidChange`
  /// passes the current value (#1152).
  @discardableResult
  public func mutate<T>(_ body: (inout SidebarModel.Sidebar) throws -> T) rethrows -> T {
    try mutate(body, beforeDidChange: { _ in })
  }

  @discardableResult
  func mutate<T>(
    _ body: (inout SidebarModel.Sidebar) throws -> T, beforeDidChange: (T) -> Void
  ) rethrows -> T {
    var copy = sidebar
    let result = try body(&copy)
    guard copy != sidebar else { return result }
    let old = sidebar
    sidebar = copy
    for change in SidebarDiff.changes(from: old, to: copy) { hub.emit(change) }
    if old.profiles != copy.profiles { profileChanges.emit(()) }
    beforeDidChange(result)
    onStructureChange?()
    onDidChange?(sidebar)                          // not `copy`: an observer may have changed it since (#1152)
    return result
  }
}
