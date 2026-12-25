import Archive
import CoreBridge
import Foundation
import ShellUI
import SidebarModel
import Testing

@MainActor
struct ArchiveListModelTests {
  private static let now = Date(timeIntervalSinceReferenceDate: 900_000_000)
  private static let locale = Locale(identifier: "en_US")

  /// A source with one Space ("Work"), a paged store and a list model over them.
  @MainActor
  private final class Harness {
    let source: ModelSidebarSource
    let store: PagedArchiveStore
    let coordinator: ArchiveCoordinator
    let model: ArchiveListModel
    let space: UUID?
    var restored: [(RestoredItem, String)] = []

    init(items: [ArchivedItem] = [], unreadable: Int = 0, withSpace: Bool = true, currentSpace: UUID? = nil) throws {
      let source = ModelSidebarSource(now: { ArchiveListModelTests.now })
      self.source = source
      space = withSpace ? try source.addSpace(title: "Work") : nil
      store = PagedArchiveStore(items: items, unreadable: unreadable)
      coordinator = ArchiveCoordinator(source: source, store: store, now: { ArchiveListModelTests.now })
      model = ArchiveListModel(
        source: source, store: store, coordinator: coordinator,
        now: { ArchiveListModelTests.now }, locale: ArchiveListModelTests.locale)
      model.currentSpaceProvider = { currentSpace }
      model.onRestored = { [unowned self] item, text in self.restored.append((item, text)) }
    }
  }

  private static func tab(
    _ title: String, url: String = "https://news.example.com/a", ago seconds: TimeInterval,
    source: ArchiveSource = .unknown, section: ArchivedSection? = .today, reason: ArchiveReason = .manual
  ) -> ArchivedItem {
    let tab = TabItem(url: URL(string: url)!, title: title)
    return ArchivedItem(
      reason: reason, archivedAt: now.addingTimeInterval(-seconds), source: source, section: section,
      snapshot: NodeSnapshot(kind: .tab(tab), createdAt: now))
  }

  /// `count` tabs, newest first, one second apart.
  private static func tabs(_ count: Int) -> [ArchivedItem] {
    (0..<count).map { tab("Item \($0)", ago: TimeInterval($0 + 1)) }
  }

  // MARK: - Paging

  @Test func firstPageAsksForTwoHundredNewestFirst() async throws {
    let harness = try Harness(items: Self.tabs(450).shuffled(), unreadable: 3)

    let page = await harness.model.loadPage()

    #expect(await harness.store.limits == [200])
    #expect(page.rows.count == 200)
    #expect(page.rows.first?.title == "Item 0")
    #expect(page.rows.last?.title == "Item 199")
    #expect(page.unreadable == 3)
    #expect(page.mayHaveMore)
    #expect(!page.failed)
  }

  @Test func loadMoreGrowsTheLimitUntilNothingIsLeft() async throws {
    let harness = try Harness(items: Self.tabs(450), unreadable: 3)
    _ = await harness.model.loadPage()

    let second = await harness.model.loadMore()
    #expect(second.rows.count == 400)
    #expect(second.mayHaveMore)

    let third = await harness.model.loadMore()
    #expect(await harness.store.limits == [200, 400, 600])
    #expect(third.rows.count == 450)
    #expect(!third.mayHaveMore)
    #expect(third.unreadable == 3)
  }

  @Test func loadPageStartsOverAtTwoHundred() async throws {
    let harness = try Harness(items: Self.tabs(450))
    _ = await harness.model.loadPage()
    _ = await harness.model.loadMore()

    let page = await harness.model.loadPage()

    #expect(await harness.store.limits == [200, 400, 200])
    #expect(page.rows.count == 200)
  }

  @Test func storeFailureKeepsTheRowsAndReportsIt() async throws {
    let harness = try Harness(items: Self.tabs(3))
    _ = await harness.model.loadPage()
    await harness.store.setFails(true)

    let page = await harness.model.loadMore()

    #expect(page.failed)
    #expect(page.rows.count == 3)
  }

  /// Overlapping loads: an older load that returns after a newer one leaves the model's rows and restorable items
  /// as the newer load set them, and reports that state too.
  @Test func anOlderLoadFinishingLastDoesNotOverwriteANewerOne() async throws {
    let harness = try Harness(items: Self.tabs(2))
    await harness.store.holdReads()
    let older = Task { await harness.model.loadPage() }
    await eventually { await harness.store.heldReadCount == 1 }
    await harness.store.seed([Self.tab("Newest", ago: 0.5)])
    let newer = Task { await harness.model.loadPage() }
    await eventually { await harness.store.heldReadCount == 2 }

    await harness.store.releaseLastRead()
    let newerPage = await newer.value
    await harness.store.releaseReads()
    let olderPage = await older.value

    let expected = ["Newest", "Item 0", "Item 1"]
    #expect(newerPage.rows.map(\.title) == expected)
    #expect(olderPage.rows.map(\.title) == expected)
    #expect(harness.model.rows.map(\.title) == expected)
    #expect(harness.model.restore(newerPage.rows[0].id))
  }

  /// #91: a "Load More" that returns after a reload started later leaves the limit at the reload's first page, so the
  /// next "Load More" asks for the second page, not the third.
  @Test func aLoadMoreLandingAfterAReloadKeepsTheLimitInStep() async throws {
    let harness = try Harness(items: Self.tabs(450))
    _ = await harness.model.loadPage()
    await harness.store.holdReads()
    let more = Task { await harness.model.loadMore() }
    await eventually { await harness.store.heldReadCount == 1 }
    let reload = Task { await harness.model.loadPage() }
    await eventually { await harness.store.heldReadCount == 2 }

    await harness.store.releaseLastRead()
    let reloadPage = await reload.value
    await harness.store.releaseReads()
    let morePage = await more.value
    let next = await harness.model.loadMore()

    #expect(reloadPage.rows.count == 200)
    #expect(morePage.rows.count == 200)
    #expect(await harness.store.limits == [200, 400, 200, 400])
    #expect(next.rows.count == 400)
  }

  @Test func refreshReloadsAtTheLoadedDepth() async throws {
    let harness = try Harness(items: Self.tabs(450))
    _ = await harness.model.loadPage()
    _ = await harness.model.loadMore()

    let page = await harness.model.refresh()

    #expect(await harness.store.limits == [200, 400, 400])
    #expect(page.rows.count == 400)
    #expect(page.mayHaveMore)
  }

  @Test func refreshBeforeAnyLoadAsksForTheFirstPage() async throws {
    let harness = try Harness(items: Self.tabs(3))

    _ = await harness.model.refresh()

    #expect(await harness.store.limits == [200])
  }

  // MARK: - Outbox entries (#88)

  /// Entries not yet written are listed with the store page, newest first.
  @Test func pendingEntriesAreListedWithTheStorePageNewestFirst() async throws {
    let harness = try Harness(items: [Self.tab("Stored", ago: 60)])
    let space = try #require(harness.space)
    let tab = try harness.source.addTab(url: URL(string: "https://p.example/x")!, title: "Pending", in: .today(space))
    await harness.store.holdAdds()
    harness.coordinator.archive([tab], reason: .manual)
    await eventually { await harness.store.heldAddCount == 1 }

    let page = await harness.model.loadPage()

    #expect(page.rows.map(\.title) == ["Pending", "Stored"])
    #expect(page.rows.first?.detail.hasPrefix("p.example - Work -") == true)
    #expect(!page.mayHaveMore)
    await harness.store.releaseAdds()
  }

  /// When the write lands, the entry comes from the store and is listed once.
  @Test func aPendingEntryIsListedOnceWhenItsWriteLands() async throws {
    let harness = try Harness()
    let space = try #require(harness.space)
    let tab = try harness.source.addTab(url: URL(string: "https://p.example/x")!, title: "Pending", in: .today(space))
    await harness.store.holdAdds()
    harness.coordinator.archive([tab], reason: .manual)
    await eventually { await harness.store.heldAddCount == 1 }
    #expect(await harness.model.loadPage().rows.map(\.id) == [tab])

    await harness.store.releaseAdds()
    await eventually { !harness.coordinator.hasPendingWrites }

    #expect(await harness.model.refresh().rows.map(\.id) == [tab])
  }

  /// A pending re-archive of an id the store still holds shows once, with the newer entry.
  @Test func aPendingEntryReplacesAnOlderStoredEntryOfTheSameId() async throws {
    let harness = try Harness()
    let space = try #require(harness.space)
    let tab = try harness.source.addTab(url: URL(string: "https://p.example/x")!, title: "Again", in: .today(space))
    let snapshot = try #require(harness.source.sidebar.snapshot(of: tab))
    let old = ArchivedItem(
      reason: .auto, archivedAt: Self.now.addingTimeInterval(-86_400), source: .space(space), section: .today,
      snapshot: snapshot)
    await harness.store.seed([old, Self.tab("Other", ago: 3600)])
    await harness.store.holdAdds()
    harness.coordinator.archive([tab], reason: .manual)
    await eventually { await harness.store.heldAddCount == 1 }

    let rows = await harness.model.loadPage().rows

    #expect(rows.map(\.title) == ["Again", "Other"])
    #expect(rows.first?.reason == "Closed")
    await harness.store.releaseAdds()
  }

  /// Restoring a pending row goes through the coordinator: back in the sidebar, out of the outbox, no store remove
  /// when its add was never sent.
  @Test func restoringAPendingRowDropsItFromTheOutbox() async throws {
    let harness = try Harness()
    let space = try #require(harness.space)
    let sent = try harness.source.addTab(url: URL(string: "https://p.example/1")!, title: "Sent", in: .today(space))
    let queued = try harness.source.addTab(url: URL(string: "https://p.example/2")!, title: "Queued", in: .today(space))
    await harness.store.holdAdds()
    harness.coordinator.archive([sent], reason: .manual)
    await eventually { await harness.store.heldAddCount == 1 }
    harness.coordinator.archive([queued], reason: .manual)
    _ = await harness.model.loadPage()

    #expect(harness.model.restore(queued))

    #expect(harness.source.children(of: .today(space)) == [queued])
    #expect(harness.coordinator.pendingItems.map(\.id) == [sent])
    #expect(harness.model.rows.map(\.id) == [sent])
    #expect(harness.restored.first?.1 == "Tab restored to Work")
    await harness.store.releaseAdds()
    await eventually { !harness.coordinator.hasPendingWrites }
    #expect(await harness.store.removed.isEmpty)
    #expect(await harness.model.refresh().rows.map(\.id) == [sent])
  }

  /// A pending entry restored while a load reads the store is not listed by that load.
  @Test func aPendingEntryRestoredDuringALoadIsNotListed() async throws {
    let harness = try Harness()
    let space = try #require(harness.space)
    let tab = try harness.source.addTab(url: URL(string: "https://p.example/x")!, title: "Pending", in: .today(space))
    await harness.store.holdAdds()
    harness.coordinator.archive([tab], reason: .manual)
    await eventually { await harness.store.heldAddCount == 1 }
    _ = await harness.model.loadPage()
    await harness.store.holdReads()
    let load = Task { await harness.model.refresh() }
    await eventually { await harness.store.heldReadCount == 1 }

    #expect(harness.model.restore(tab))
    await harness.store.releaseReads()

    #expect(await load.value.rows.isEmpty)
    await harness.store.releaseAdds()
  }

  /// A failing store (the usual reason entries sit in the outbox) still lists them, with the last rows read.
  @Test func pendingEntriesAreListedWhenTheStoreCannotBeRead() async throws {
    let harness = try Harness(items: [Self.tab("Stored", ago: 60)])
    let space = try #require(harness.space)
    let tab = try harness.source.addTab(url: URL(string: "https://p.example/x")!, title: "Pending", in: .today(space))
    _ = await harness.model.loadPage()
    await harness.store.setFails(true)
    await harness.store.holdAdds()
    harness.coordinator.archive([tab], reason: .manual)
    await eventually { await harness.store.heldAddCount == 1 }

    let page = await harness.model.refresh()

    #expect(page.failed)
    #expect(page.rows.map(\.title) == ["Pending", "Stored"])
    #expect(harness.model.restore(tab))
    #expect(harness.model.rows.map(\.title) == ["Stored"])
    await harness.store.releaseAdds()
  }

  /// Every change of the outbox's entries is passed on, so the window can refresh.
  @Test func outboxChangesAreReported() async throws {
    let harness = try Harness()
    let space = try #require(harness.space)
    let tab = try harness.source.addTab(url: URL(string: "https://p.example/x")!, title: "Pending", in: .today(space))
    var changes = 0
    harness.model.onChange = { changes += 1 }
    await harness.store.holdAdds()

    harness.coordinator.archive([tab], reason: .manual)
    #expect(changes == 1)
    await harness.store.releaseAdds()
    await eventually { !harness.coordinator.hasPendingWrites }
    #expect(changes == 2)
  }

  /// A Space change is passed on too (#89): a Space added while the window is open makes Restore possible, and the
  /// rows name their Space. Tab changes are not passed on.
  @Test func spaceChangesAreReported() async throws {
    let harness = try Harness(items: [Self.tab("Lonely", ago: 10)], withSpace: false)
    var changes = 0
    harness.model.onChange = { changes += 1 }
    #expect(!harness.model.canRestore)

    let space = try harness.source.addSpace(title: "Work")
    #expect(changes == 1)
    #expect(harness.model.canRestore)

    try harness.source.addTab(url: URL(string: "https://t.example/x")!, title: "Tab", in: .today(space))
    #expect(changes == 1)
  }

  // MARK: - Row text

  @Test func rowTextForTabsFoldersSplitsAndSources() async throws {
    let source = ModelSidebarSource(now: { Self.now })
    let work = try source.addSpace(title: "Work")
    let folder = ArchivedItem(
      reason: .auto, archivedAt: Self.now.addingTimeInterval(-7200), source: .space(work), section: .pinned,
      snapshot: NodeSnapshot(kind: .folder(FolderItem(title: "Reading")), createdAt: Self.now))
    let split = ArchivedItem(
      reason: .manual, archivedAt: Self.now.addingTimeInterval(-60), source: .littleArc, section: nil,
      snapshot: NodeSnapshot(
        kind: .split(SplitItem(orientation: .horizontal, widthFactors: [0.5, 0.5])), createdAt: Self.now,
        children: [
          NodeSnapshot(kind: .tab(TabItem(url: URL(string: "https://a.example")!, title: "A")), createdAt: Self.now),
          NodeSnapshot(kind: .tab(TabItem(url: URL(string: "https://b.example")!, title: "B")), createdAt: Self.now),
        ]))
    let store = PagedArchiveStore(items: [
      Self.tab("Weekend", ago: 30, source: .space(work)),
      folder,
      split,
      Self.tab("Lost", url: "https://lost.example/x", ago: 86_400 * 3, source: .space(UUID())),
      Self.tab("Fav", url: "https://mail.example", ago: 90, section: .favorites(profile: "default")),
      Self.tab("Old", url: "https://old.example", ago: 86_400 * 10, section: nil),
    ])
    let model = ArchiveListModel(
      source: source, store: store, coordinator: ArchiveCoordinator(source: source, store: store),
      now: { Self.now }, locale: Self.locale)

    let rows = await model.loadPage().rows
    let byTitle = Dictionary(uniqueKeysWithValues: rows.map { ($0.title, $0) })

    #expect(byTitle["Weekend"]?.detail == "news.example.com - Work - 30 seconds ago")
    #expect(byTitle["Weekend"]?.reason == "Closed")
    #expect(byTitle["Reading"]?.detail == "Folder - Work - 2 hours ago")
    #expect(byTitle["Reading"]?.reason == "Auto archived")
    #expect(byTitle["A | B"]?.detail == "Split View - Little Arkt - 1 minute ago")
    #expect(byTitle["Lost"]?.detail == "lost.example - Unknown Space - 3 days ago")
    #expect(byTitle["Fav"]?.detail == "mail.example - Favorites - 1 minute ago")
    #expect(byTitle["Old"]?.detail == "old.example - Unknown Space - 1 week ago")
  }

  // MARK: - Restore

  @Test func restoreGoesThroughTheCoordinatorAndDropsTheRow() async throws {
    let harness = try Harness()
    let space = try #require(harness.space)
    let items = [
      Self.tab("First", ago: 10, source: .space(space)),
      Self.tab("Second", ago: 20, source: .space(space)),
    ]
    await harness.store.seed(items)
    _ = await harness.model.loadPage()
    #expect(harness.model.canRestore)

    harness.model.restore(items[1].id)

    #expect(harness.source.children(of: .today(space)) == [items[1].id])
    #expect(harness.model.rows.map(\.id) == [items[0].id])
    #expect(harness.restored.count == 1)
    #expect(harness.restored.first?.0.nodeID == items[1].id)
    #expect(harness.restored.first?.1 == "Tab restored to Work")
    harness.coordinator.sidebarSaveStarted(1)
    harness.coordinator.sidebarSaveSucceeded(1)       // the entry goes once the sidebar is saved (#1071)
    await eventually { await harness.store.removed == [[items[1].id]] }
  }

  /// #1071: a row brought back with Cmd-Shift-T or Undo is in the store until the sidebar is saved, and for as long as
  /// saves fail. The list and its counts leave it out.
  @Test func aRowBroughtBackElsewhereIsNotListed() async throws {
    let harness = try Harness()
    let space = try #require(harness.space)
    await harness.store.seed([Self.tab("Kept", ago: 50, source: .space(space)), Self.tab("Kept too", ago: 60)])
    let id = try harness.source.addTab(url: URL(string: "https://a.example")!, title: "Back", in: .today(space))
    harness.coordinator.archive([id], reason: .manual)
    await eventually { !harness.coordinator.hasPendingWrites }
    #expect(await harness.model.loadPage().total == 3)

    #expect(harness.coordinator.restoreRecent(id, fallbackSpace: nil) != nil)
    for save in 1...3 {
      let page = await harness.model.loadPage()
      #expect(page.rows.map(\.title) == ["Kept", "Kept too"])
      #expect(page.total == 2)
      harness.model.setQuery(ArchiveQuery(text: "Back"))
      let search = await harness.model.loadPage()
      #expect(search.rows.isEmpty)
      #expect(search.matching == 0)
      #expect(search.total == 2)
      harness.model.setQuery(ArchiveQuery())
      harness.coordinator.sidebarSaveStarted(save)          // and fails
    }
    #expect(await harness.store.removed.isEmpty, "fixture: the store still has it")

    harness.coordinator.sidebarSaveSucceeded(3)
    await eventually { !harness.coordinator.hasPendingWrites }
    #expect(await harness.model.loadPage().total == 2)
  }

  /// The window on screen hears of a row brought back with Cmd-Shift-T or Undo, and again when its entry leaves the
  /// store, as a count read just before that is one too high.
  @Test func aRowBroughtBackElsewhereIsReported() async throws {
    let harness = try Harness()
    let space = try #require(harness.space)
    let id = try harness.source.addTab(url: URL(string: "https://a.example")!, title: "Back", in: .today(space))
    harness.coordinator.archive([id], reason: .manual)
    await eventually { !harness.coordinator.hasPendingWrites }
    #expect(await harness.model.loadPage().rows.map(\.id) == [id])
    var changes = 0
    harness.model.onChange = { changes += 1 }

    #expect(harness.coordinator.restoreRecent(id, fallbackSpace: nil) != nil)
    #expect(changes == 1)
    #expect(await harness.model.refresh().rows.isEmpty)

    harness.coordinator.sidebarSaveStarted(1)
    harness.coordinator.sidebarSaveSucceeded(1)
    await eventually { !harness.coordinator.hasPendingWrites }
    #expect(changes == 2)
  }

  /// Archived again before the save: a row and a count like any other.
  @Test func aRowBroughtBackAndArchivedAgainIsListed() async throws {
    let harness = try Harness()
    let space = try #require(harness.space)
    let id = try harness.source.addTab(url: URL(string: "https://a.example")!, title: "Back", in: .today(space))
    harness.coordinator.archive([id], reason: .manual)
    await eventually { !harness.coordinator.hasPendingWrites }
    #expect(harness.coordinator.restoreRecent(id, fallbackSpace: nil) != nil)
    harness.coordinator.archive([id], reason: .manual)
    await eventually { !harness.coordinator.hasPendingWrites }

    let page = await harness.model.loadPage()
    #expect(page.rows.map(\.id) == [id])
    #expect(page.total == 1)
  }

  /// #1088: an undo brings back more rows than a page holds, and the store has all of them until the sidebar is saved.
  /// They use up no places in the page: the older entries are listed, and Load More goes on to the end.
  @Test func rowsBroughtBackElsewhereUseUpNoPlacesInAPage() async throws {
    let entries = Self.tabs(460)
    let harness = try Harness(items: entries)
    for item in entries.prefix(250) { try harness.coordinator.restore(item, fallbackSpace: harness.space) }

    let first = await harness.model.loadPage()
    #expect(first.rows.map(\.id) == entries[250..<450].map(\.id))
    #expect(first.mayHaveMore)
    #expect(first.total == 210)

    let second = await harness.model.loadMore()
    #expect(second.rows.map(\.id) == entries[250...].map(\.id))
    #expect(!second.mayHaveMore)
    #expect(await harness.store.limits == [450, 650])

    harness.coordinator.sidebarSaveStarted(1)
    harness.coordinator.sidebarSaveSucceeded(1)
    await eventually { !harness.coordinator.hasPendingWrites }
    #expect(await harness.model.loadPage().rows.map(\.id) == entries[250..<450].map(\.id))
    #expect(await harness.store.limits.last == 200, "the store has none of them any more")
  }

  /// Only entries the query finds use up places in its page.
  @Test func rowsBroughtBackThatTheFilterLeavesOutDoNotWidenThePage() async throws {
    let auto = Self.tab("Auto", ago: 1, reason: .auto)
    let manual = Self.tabs(3)
    let harness = try Harness(items: [auto] + manual)
    for item in [auto] + manual { try harness.coordinator.restore(item, fallbackSpace: harness.space) }

    harness.model.setQuery(ArchiveQuery(closeType: .autoArchived))
    _ = await harness.model.loadPage()

    #expect(await harness.store.limits == [201])
  }

  @Test func restoredRowStaysHiddenUntilTheStoreRemoveLands() async throws {
    let harness = try Harness()
    let space = try #require(harness.space)
    let items = [Self.tab("First", ago: 10, source: .space(space))]
    await harness.store.seed(items)
    await harness.store.holdRemoves()
    _ = await harness.model.loadPage()

    harness.model.restore(items[0].id)
    let page = await harness.model.loadPage()

    #expect(page.rows.isEmpty)
    await harness.store.releaseRemoves()
  }

  @Test func restoreUsesTheCurrentSpaceWhenTheSourceSpaceIsGone() async throws {
    let source = ModelSidebarSource(now: { Self.now })
    let first = try source.addSpace(title: "First")
    let current = try source.addSpace(title: "Current")
    let item = Self.tab("Orphan", ago: 10, source: .space(UUID()))
    let store = PagedArchiveStore(items: [item])
    let model = ArchiveListModel(
      source: source, store: store, coordinator: ArchiveCoordinator(source: source, store: store),
      now: { Self.now }, locale: Self.locale)
    model.currentSpaceProvider = { current }
    var texts: [String] = []
    model.onRestored = { _, text in texts.append(text) }
    _ = await model.loadPage()

    model.restore(item.id)

    #expect(source.children(of: .today(current)) == [item.id])
    #expect(source.children(of: .today(first)).isEmpty)
    #expect(texts == ["Tab restored to Current"])
  }

  @Test func withoutASpaceNothingIsRestored() async throws {
    let harness = try Harness(items: [Self.tab("Lonely", ago: 10)], withSpace: false)
    _ = await harness.model.loadPage()

    #expect(!harness.model.canRestore)
    harness.model.restore(harness.model.rows[0].id)

    #expect(harness.restored.isEmpty)
    #expect(harness.model.rows.count == 1)
    #expect(harness.source.sidebar.nodes.isEmpty)
  }

  /// #91: a restore the sidebar model refuses (folders nested deeper than `Sidebar.maximumNestingDepth`) keeps the
  /// row and reports the failure toast instead of failing silently.
  @Test func aRestoreTheModelRefusesIsReported() async throws {
    let harness = try Harness()
    let space = try #require(harness.space)
    let tooDeep = (0..<Sidebar.maximumNestingDepth).reduce(
      NodeSnapshot(kind: .folder(FolderItem(title: "Deepest")), createdAt: Self.now)
    ) { inner, _ in NodeSnapshot(kind: .folder(FolderItem(title: "Outer")), createdAt: Self.now, children: [inner]) }
    let item = ArchivedItem(
      reason: .manual, archivedAt: Self.now.addingTimeInterval(-10), source: .space(space), section: .pinned,
      snapshot: tooDeep)
    let id = item.id
    await harness.store.seed([item])
    _ = await harness.model.loadPage()
    var failures: [String] = []
    harness.model.onRestoreFailed = { failures.append($0) }

    #expect(!harness.model.restore(id))

    #expect(failures == ["Couldn't restore from the Archive."])
    #expect(harness.restored.isEmpty)
    #expect(harness.model.rows.map(\.id) == [id])
  }

  // MARK: Several at once (#1199)

  /// Each goes to its own Space and section, those that share a list in the Archive's order; one sidebar change and one
  /// toast for all.
  @Test func severalRowsComeBackTogetherEachToItsPlace() async throws {
    let harness = try Harness()
    let work = try #require(harness.space)
    let home = try harness.source.addSpace(title: "Home")
    let items = [
      Self.tab("A", ago: 10, source: .space(work)), Self.tab("B", ago: 20, source: .space(home)),
      Self.tab("Pin 1", ago: 30, source: .space(work), section: .pinned), Self.tab("C", ago: 40, source: .space(work)),
      Self.tab("Pin 2", ago: 50, source: .space(work), section: .pinned), Self.tab("Stays", ago: 60),
    ]
    await harness.store.seed(items)
    _ = await harness.model.loadPage()
    var changes = 0
    harness.source.onDidChange = { _ in changes += 1 }
    var toasts: [(Int, String?)] = []
    harness.model.onRestoredSeveral = { toasts.append(($0.count, $1)) }
    let ids = items.dropLast().map(\.id)

    #expect(harness.model.restore(ids) == Set(ids))

    #expect(harness.source.children(of: .today(work)) == [items[0].id, items[3].id])
    #expect(harness.source.children(of: .today(home)) == [items[1].id])
    #expect(harness.source.children(of: .pinned(work)) == [items[2].id, items[4].id])
    #expect(changes == 1)
    #expect(toasts.map(\.0) == [5])
    #expect(toasts.map(\.1) == ["5 items restored"])
    #expect(harness.restored.isEmpty, "no toast of its own for any of them")
    #expect(harness.model.rows.map(\.title) == ["Stays"])
    #expect(await harness.model.count() == 1)
  }

  @Test func rowsTheModelRefusesStayAndAreCounted() async throws {
    let harness = try Harness()
    let space = try #require(harness.space)
    let tooDeep = (0..<Sidebar.maximumNestingDepth).reduce(
      NodeSnapshot(kind: .folder(FolderItem(title: "Deepest")), createdAt: Self.now)
    ) { inner, _ in NodeSnapshot(kind: .folder(FolderItem(title: "Outer")), createdAt: Self.now, children: [inner]) }
    let refused = ArchivedItem(reason: .manual, archivedAt: Self.now.addingTimeInterval(-10), source: .space(space),
                               section: .pinned, snapshot: tooDeep)
    let fine = [Self.tab("A", ago: 20), Self.tab("B", ago: 30)]
    await harness.store.seed([refused] + fine)
    _ = await harness.model.loadPage()
    var failures: [String] = []
    harness.model.onRestoreFailed = { failures.append($0) }
    var restored: [(Int, String?)] = []
    harness.model.onRestoredSeveral = { restored.append(($0.count, $1)) }

    #expect(harness.model.restore([refused.id] + fine.map(\.id)) == Set(fine.map(\.id)))

    #expect(restored.map(\.0) == [2])
    #expect(restored.map(\.1) == [nil], "one toast, which says both")

    #expect(failures == ["Restored 2 items. 1 couldn't be restored."])
    #expect(harness.model.rows.map(\.id) == [refused.id])
    #expect(ToastText.restoreFailed(count: 2, restored: 1) == "Restored 1 item. 2 couldn't be restored.")
    #expect(harness.model.restore([refused.id]).isEmpty)
    #expect(failures.last == "Couldn't restore from the Archive.")
  }

  /// An id the sidebar has again comes back under a fresh one, as from a single restore.
  @Test func severalRowsWithATakenIdComeBackToo() async throws {
    let harness = try Harness()
    let space = try #require(harness.space)
    let items = [Self.tab("A", ago: 10, source: .space(space)), Self.tab("B", ago: 20, source: .space(space))]
    try harness.source.mutate { try $0.insert(items[0].snapshot, in: .today(space)) }
    await harness.store.seed(items)
    _ = await harness.model.loadPage()

    #expect(harness.model.restore(items.map(\.id)) == Set(items.map(\.id)))

    #expect(harness.source.children(of: .today(space)).count == 3)
    #expect(harness.model.rows.isEmpty)
  }

  /// The rail's count: the stored entries and the ones on their way, less the restored ones.
  @Test func theCountKnowsWhatIsNotWrittenYet() async throws {
    let harness = try Harness()
    let space = try #require(harness.space)
    await harness.store.seed(Self.tabs(3))
    #expect(await harness.model.count() == 3)
    await harness.store.setFails(true)
    #expect(await harness.model.count() == nil)
    await harness.store.setFails(false)
    let tab = try harness.source.addTab(url: try #require(URL(string: "https://a.example")), title: "New",
                                        in: .today(space))
    harness.coordinator.archive([tab], reason: .manual)
    #expect(await harness.model.count() == 4)
  }

  @Test func unknownRowIsIgnored() async throws {
    let harness = try Harness(items: [Self.tab("One", ago: 10)])
    _ = await harness.model.loadPage()

    harness.model.restore(UUID())

    #expect(harness.restored.isEmpty)
    #expect(harness.model.rows.count == 1)
  }
}

// MARK: - Helpers

/// An `ArchiveStoring` with a fixed list (sorted newest first on read), a fixed unreadable count, and a record of
/// every limit asked for.
actor PagedArchiveStore: ArchiveStoring {
  private var items: [ArchivedItem]
  private let unreadable: Int
  private var fails = false
  private var holdsRemoves = false
  private var heldRemoves: [CheckedContinuation<Void, Never>] = []
  private var holdsReads = false
  private var heldReads: [CheckedContinuation<Void, Never>] = []
  private(set) var limits: [Int?] = []
  private(set) var removed: [[NodeID]] = []
  private(set) var filters: [ArchiveFilter] = []
  private(set) var removeAllCount = 0

  init(items: [ArchivedItem] = [], unreadable: Int = 0) {
    self.items = items
    self.unreadable = unreadable
  }

  func seed(_ items: [ArchivedItem]) { self.items += items }

  private var holdsAdds = false
  private var heldAdds: [CheckedContinuation<Void, Never>] = []
  /// While true, `add` parks before writing until `releaseAdds()`.
  func holdAdds() { holdsAdds = true }
  var heldAddCount: Int { heldAdds.count }

  func releaseAdds() {
    holdsAdds = false
    for held in heldAdds { held.resume() }
    heldAdds = []
  }
  func setFails(_ fails: Bool) { self.fails = fails }
  func holdRemoves() { holdsRemoves = true }

  func releaseRemoves() {
    holdsRemoves = false
    for held in heldRemoves { held.resume() }
    heldRemoves = []
  }

  func add(_ items: [ArchivedItem], onConflict policy: ArchiveConflictPolicy) async throws -> Int {
    if holdsAdds { await withCheckedContinuation { heldAdds.append($0) } }
    let ids = Set(items.map(\.id))
    self.items = self.items.filter { !ids.contains($0.id) } + items
    return items.count
  }

  /// Reads after this answer from the items at call time but wait to return until released.
  func holdReads() { holdsReads = true }
  var heldReadCount: Int { heldReads.count }
  /// Lets the read that started last return.
  func releaseLastRead() { heldReads.removeLast().resume() }

  func releaseReads() {
    holdsReads = false
    for held in heldReads { held.resume() }
    heldReads = []
  }

  func items(matching filter: ArchiveFilter, limit: Int?) async throws -> ArchivePage {
    limits.append(limit)
    filters.append(filter)
    if fails { throw FakeStoreError() }
    let sorted = items.filter(filter.matches).sorted { $0.archivedAt > $1.archivedAt }
    let page = ArchivePage(items: limit.map { Array(sorted.prefix($0)) } ?? sorted, unreadable: unreadable)
    if holdsReads { await withCheckedContinuation { heldReads.append($0) } }
    return page
  }

  func remove(_ ids: [NodeID]) async throws {
    if holdsRemoves { await withCheckedContinuation { heldRemoves.append($0) } }
    removed.append(ids)
    let gone = Set(ids)
    items.removeAll { gone.contains($0.id) }
  }

  func count(matching filter: ArchiveFilter) async throws -> Int {
    if fails { throw FakeStoreError() }
    return items.filter(filter.matches).count + (filter == ArchiveFilter() ? unreadable : 0)
  }

  func removeAll() async throws {
    if fails { throw FakeStoreError() }
    removeAllCount += 1
    items = []
  }
}

/// Yields until `condition` holds; records an issue if it never does.
@MainActor
private func eventually(
  _ condition: @MainActor () async -> Bool, sourceLocation: SourceLocation = #_sourceLocation
) async {
  for _ in 0..<20_000 {
    if await condition() { return }
    await Task.yield()
  }
  Issue.record("condition never became true", sourceLocation: sourceLocation)
}
