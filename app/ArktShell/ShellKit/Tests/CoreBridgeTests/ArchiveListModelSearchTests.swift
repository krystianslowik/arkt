import Archive
import CoreBridge
import CoreTestSupport
import Foundation
import ShellUI
import SidebarModel
import Testing

/// #111: the Archive window's search, filters, counts, row presentation, Clear Archive and the education banner, as
/// `ArchiveListModel` provides them.
@MainActor
struct ArchiveListModelSearchTests {
  private static let now = Date(timeIntervalSinceReferenceDate: 900_000_000)   // Monday 9 July 2029, 16:00 GMT
  private static let locale = Locale(identifier: "en_US")

  @MainActor
  private final class Harness {
    let source: ModelSidebarSource
    let store: PagedArchiveStore
    let state: FakeArchiveState
    let coordinator: ArchiveCoordinator
    let model: ArchiveListModel
    let work: UUID
    /// Never resumed: the coordinator's flush deadline cannot fire, so a flush waits for the write chain itself.
    let sleeper = ManualSleeper()

    init(items: [ArchivedItem] = [], work: UUID? = nil) throws {
      let source = ModelSidebarSource(now: { ArchiveListModelSearchTests.now })
      self.source = source
      self.work = try source.addSpace(title: "Work")
      store = PagedArchiveStore(items: items)
      state = FakeArchiveState()
      coordinator = ArchiveCoordinator(source: source, store: store, now: { ArchiveListModelSearchTests.now },
                                       sleep: sleeper.sleep)
      model = ArchiveListModel(
        source: source, store: store, coordinator: coordinator, banner: state, archiveState: state,
        now: { ArchiveListModelSearchTests.now }, locale: ArchiveListModelSearchTests.locale)
    }
  }

  private static func tab(
    _ title: String, url: String = "https://news.example.com/a", ago seconds: TimeInterval,
    source: ArchiveSource = .unknown, reason: ArchiveReason = .manual, id: UUID = UUID()
  ) -> ArchivedItem {
    ArchivedItem(
      reason: reason, archivedAt: now.addingTimeInterval(-seconds), source: source, section: .today,
      snapshot: NodeSnapshot(id: id, kind: .tab(TabItem(url: URL(string: url)!, title: title)), createdAt: now))
  }

  private static func folder(_ title: String, ago seconds: TimeInterval, source: ArchiveSource = .unknown,
                             children: [NodeSnapshot]) -> ArchivedItem {
    ArchivedItem(
      reason: .manual, archivedAt: now.addingTimeInterval(-seconds), source: source, section: .today,
      snapshot: NodeSnapshot(kind: .folder(FolderItem(title: title)), createdAt: now, children: children))
  }

  private static func child(_ title: String, _ url: String) -> NodeSnapshot {
    NodeSnapshot(kind: .tab(TabItem(url: URL(string: url)!, title: title)), createdAt: now)
  }

  // MARK: - Query and counts

  @Test func queryBecomesTheStoreFilter() async throws {
    let harness = try Harness()
    harness.model.setQuery(ArchiveQuery(text: "Report", space: .space(harness.work), closeType: .autoArchived))
    _ = await harness.model.loadPage()
    harness.model.setQuery(ArchiveQuery(space: .littleArkt, closeType: .closed))
    _ = await harness.model.loadPage()

    let filters = await harness.store.filters
    #expect(filters.first == ArchiveFilter(source: .space(harness.work), reason: .auto, text: "Report"))
    #expect(filters.last == ArchiveFilter(source: .littleArc, reason: .manual, text: nil))
  }

  @Test func pageCarriesTheTotalAndTheMatchingCount() async throws {
    let harness = try Harness(items: [
      Self.tab("Quarterly report", ago: 10), Self.tab("Expense report", ago: 20), Self.tab("Lichens", ago: 30),
    ])
    let all = await harness.model.loadPage()
    #expect(all.total == 3)
    #expect(all.matching == 3)

    harness.model.setQuery(ArchiveQuery(text: "REPORT"))
    let searched = await harness.model.loadPage()
    #expect(searched.rows.map(\.title) == ["Quarterly report", "Expense report"])
    #expect(searched.total == 3)
    #expect(searched.matching == 2)
  }

  /// Entries still in the outbox follow the query too, so a search never shows an unrelated pending entry.
  @Test func pendingEntriesFollowTheQuery() async throws {
    let harness = try Harness()
    let one = try harness.source.addTab(url: URL(string: "https://a.example")!, title: "Café notes",
                                        in: .today(harness.work))
    let two = try harness.source.addTab(url: URL(string: "https://b.example")!, title: "Budget",
                                        in: .today(harness.work))
    await harness.store.holdAdds()
    harness.coordinator.archive([one, two], reason: .manual)

    harness.model.setQuery(ArchiveQuery(text: "cafe"))
    let page = await harness.model.loadPage()

    #expect(page.rows.map(\.title) == ["Café notes"])
    await harness.store.releaseAdds()
  }

  /// A folder that matched only through tabs inside lists them, to be shown under the opened folder; a folder whose
  /// own title matches does not.
  @Test func folderMatchedThroughAChildListsTheMatchingTabs() async throws {
    let research = Self.folder("Research", ago: 100, children: [
      Self.child("Q3 report outline", "https://docs.example/q3"), Self.child("Budget", "https://sheets.example"),
    ])
    let reports = Self.folder("Reports", ago: 200, children: [Self.child("Old report", "https://x.example")])
    let harness = try Harness(items: [research, reports])

    harness.model.setQuery(ArchiveQuery(text: "report"))
    let rows = await harness.model.loadPage().rows

    #expect(rows.map(\.title) == ["Research", "Reports"])
    #expect(rows[0].matchedChildren.map(\.title) == ["Q3 report outline"])
    #expect(rows[0].matchedChildren.first?.url == URL(string: "https://docs.example/q3"))
    #expect(rows[1].matchedChildren.isEmpty)
    #expect(rows[0].kind == .folder(tabCount: 2))
  }

  // MARK: - Row presentation

  /// The printed second line; VoiceOver's `detail` keeps its own words.
  @Test func rowsPrintWhereTheyCameFrom() async throws {
    let harness = try Harness()
    let plain = try harness.source.addSpace(title: "Plain")
    harness.source.setTheme(plain, to: nil)
    let inside = (0..<2).map { index in
      NodeSnapshot(kind: .tab(TabItem(url: URL(string: "https://docs.example/\(index)")!, title: "Q\(index)")),
                   createdAt: Self.now)
    }
    await harness.store.seed([
      Self.tab("In Work", ago: 10, source: .space(harness.work)),
      Self.tab("Little", url: "https://little.example", ago: 30, source: .littleArc),
      Self.tab("Lost", ago: 40, source: .unknown),
      Self.tab("By itself", ago: 50, source: .space(plain), reason: .auto),
      Self.folder("Two", ago: 60, source: .space(plain), children: inside),
      Self.folder("One", ago: 70, source: .space(UUID()), children: [inside[0]]),
    ])

    let rows = await harness.model.loadPage().rows

    #expect(rows.map(\.origin) == ["news.example.com, from Work", "little.example, from Little Arkt",
                                   "news.example.com", "news.example.com, from Plain", "2 tabs, from Plain", "1 tab"])
    #expect(rows.map(\.isAutoArchived) == [false, false, false, true, false, false])
    #expect(rows.map(\.archivedAt) == [10, 30, 40, 50, 60, 70].map { Self.now.addingTimeInterval(-$0) })
    #expect(rows[1].kind == .tab(URL(string: "https://little.example")))
    #expect(harness.model.spaceOptions.map(\.title) == ["Work", "Plain"])
    #expect(harness.model.spaceOptions.last?.color == nil)
  }

  // MARK: - Clear Archive

  @Test func clearArchiveEmptiesTheStoreAndTheList() async throws {
    let harness = try Harness(items: [Self.tab("One", ago: 10), Self.tab("Two", ago: 20)])
    _ = await harness.model.loadPage()

    #expect(await harness.model.clearArchive())

    #expect(await harness.store.removeAllCount == 1)
    #expect(harness.model.rows.isEmpty)
    let page = await harness.model.loadPage()
    #expect(page.rows.isEmpty)
    #expect(page.total == 0)
  }

  /// An archive write still in the outbox lands before the clear, so it cannot reappear afterwards.
  @Test func clearArchiveWaitsForPendingWrites() async throws {
    let harness = try Harness()
    let tab = try harness.source.addTab(url: URL(string: "https://a.example")!, title: "Late",
                                        in: .today(harness.work))
    await harness.store.holdAdds()
    harness.coordinator.archive([tab], reason: .manual)
    await eventuallyTrue { await harness.store.heldAddCount == 1 }           // the write is in flight, not landed

    let clearing = Task { await harness.model.clearArchive() }
    await eventuallyTrue { harness.sleeper.parkedCount == 1 }                // the flush waits on that write
    #expect(await harness.store.removeAllCount == 0, "the clear has not run past the pending write")
    await harness.store.releaseAdds()
    #expect(await clearing.value)

    #expect(await harness.model.loadPage().rows.isEmpty)
    #expect(harness.coordinator.pendingItems.isEmpty)
    #expect(harness.coordinator.restoreRecent(tab, fallbackSpace: nil) == nil, "no reopen of a cleared tab")
  }

  /// A restored item whose sidebar is not saved yet is only in the store (#1071): the clear saves the sidebar first, and
  /// does not run when that fails.
  @Test func clearArchiveSavesARestoredItemFirst() async throws {
    let item = Self.tab("Back", ago: 10)
    let harness = try Harness(items: [item])
    _ = await harness.model.loadPage()
    #expect(harness.model.restore(item.id))
    var saves = 0
    harness.coordinator.saveSidebar = { saves += 1; return false }

    #expect(await harness.model.clearArchive() == false)
    #expect(saves == 1)
    #expect(await harness.store.removeAllCount == 0)

    harness.coordinator.saveSidebar = { [unowned coordinator = harness.coordinator] in
      saves += 1
      coordinator.sidebarSaveStarted(1)
      coordinator.sidebarSaveSucceeded(1)
      return true
    }
    #expect(await harness.model.clearArchive())
    #expect(saves == 2)
    #expect(await harness.store.removeAllCount == 1)

    #expect(await harness.model.clearArchive())
    #expect(saves == 2, "nothing restored waits: no save")
  }

  @Test func clearArchiveReportsAStoreFailure() async throws {
    let harness = try Harness(items: [Self.tab("One", ago: 10)])
    await harness.store.setFails(true)
    #expect(await harness.model.clearArchive() == false)
  }

  /// A clear also clears what was kept about the cleared pages, such as the command bar's thumbnails (#370).
  @Test func clearArchiveRunsTheClearedHookOnce() async throws {
    let harness = try Harness(items: [Self.tab("One", ago: 10)])
    var cleared = 0
    harness.model.onCleared = { cleared += 1 }
    #expect(await harness.model.clearArchive())
    #expect(cleared == 1)
  }

  @Test func failedClearSkipsTheClearedHook() async throws {
    let harness = try Harness(items: [Self.tab("One", ago: 10)])
    await harness.store.setFails(true)
    var cleared = 0
    harness.model.onCleared = { cleared += 1 }
    #expect(await harness.model.clearArchive() == false)
    #expect(cleared == 0)
  }

  // MARK: - Kept copies (#1087)

  private actor FakeKeptCopies: KeptCopyStoring {
    var copies: [KeptCopy]
    var fails = false
    private(set) var deleted: [[KeptCopy]] = []

    init(_ copies: [KeptCopy]) { self.copies = copies }

    func setFails(_ fails: Bool) { self.fails = fails }
    func add(_ copy: KeptCopy) { copies.append(copy) }
    func keptCopies() throws -> [KeptCopy] {
      if fails { throw CancellationError() }
      return copies
    }
    func deleteKeptCopies(_ copies: [KeptCopy]) throws {
      if fails { throw CancellationError() }
      deleted.append(copies)
      self.copies.removeAll(where: copies.contains)
    }
  }

  /// A page names the kept copies; deleting takes exactly those it is given, also after a refresh that found another,
  /// and clearing the archive alone takes none.
  @Test func keptCopiesAreNamedAndOnlyThoseGivenAreDeleted() async throws {
    let base = try Harness(items: [Self.tab("One", ago: 10)])
    let named = KeptCopy(name: "a", date: Self.now)
    let kept = FakeKeptCopies([named])
    let model = ArchiveListModel(source: base.source, store: base.store, coordinator: base.coordinator,
                                 keptCopies: kept)
    let shown = try #require(await model.loadPage().keptCopies)
    #expect(shown == [ArchiveKeptCopy(id: "a", date: Self.now)])

    #expect(await model.clearArchive())
    #expect(await kept.deleted.isEmpty)
    await kept.add(KeptCopy(name: "b", date: Self.now))
    #expect(await model.refresh().keptCopies?.count == 2)
    await kept.setFails(true)
    #expect(await model.deleteKeptCopies(shown) == false)
    #expect(await model.refresh().keptCopies == nil, "could not be listed, which is not none")
    await kept.setFails(false)
    #expect(await model.deleteKeptCopies(shown))
    #expect(await kept.deleted == [[named]])
    #expect(await model.loadPage().keptCopies?.map(\.id) == ["b"])
  }

  /// Lists only when told to.
  private actor HeldKeptCopies: KeptCopyStoring {
    private var held: [CheckedContinuation<Void, Never>] = []
    /// One element for each call that waits.
    let calls: AsyncStream<Void>
    private let called: AsyncStream<Void>.Continuation

    init() { (calls, called) = AsyncStream.makeStream() }

    func keptCopies() async -> [KeptCopy] {
      await withCheckedContinuation {
        held.append($0)
        called.yield()
      }
      return [KeptCopy(name: "a", date: Date(timeIntervalSinceReferenceDate: 0))]
    }
    func deleteKeptCopies(_ copies: [KeptCopy]) {}
    func releaseFirst() { if !held.isEmpty { held.removeFirst().resume() } }
  }

  /// A first load that a second one overtakes knows nothing about the copies yet, which is not that there are none.
  @Test(.timeLimit(.minutes(1))) func anOvertakenFirstLoadDoesNotSayThereAreNoCopies() async throws {
    let base = try Harness(items: [Self.tab("One", ago: 10)])
    let kept = HeldKeptCopies()
    let model = ArchiveListModel(source: base.source, store: base.store, coordinator: base.coordinator,
                                 keptCopies: kept)
    var calls = kept.calls.makeAsyncIterator()
    let first = Task { await model.loadPage() }
    await calls.next()
    let second = Task { await model.refresh() }
    await calls.next()
    await kept.releaseFirst()
    let overtaken = await first.value
    #expect(overtaken.keptCopies == nil)
    #expect(overtaken.total == nil)
    await kept.releaseFirst()
    #expect(await second.value.keptCopies?.count == 1)
  }

  @Test func withoutAStoreThereAreNoKeptCopies() async throws {
    let harness = try Harness()
    #expect(await harness.model.loadPage().keptCopies == [])
  }

  // MARK: - Education banner (BH-089)

  @Test func bannerWaitsForAnAutoArchivedItem() async throws {
    let harness = try Harness(items: [Self.tab("Closed by hand", ago: 10)])
    #expect(await harness.model.educationBanner() == nil)

    await harness.store.seed([Self.tab("Idle", ago: 20, reason: .auto)])
    let banner = try #require(await harness.model.educationBanner())
    #expect(banner.headline == "Arkt archives Today tabs you haven\u{2019}t used in the past 12 hours.")
    #expect(banner.detail == "Restored tabs return to their Space. Change this in Settings > Spaces.")
  }

  @Test func bannerFollowsTheArchiveThreshold() async throws {
    let harness = try Harness(items: [Self.tab("Idle", ago: 20, reason: .auto)])
    var settings = ArchiveSettings()
    settings.setTabThreshold(
      .sevenDays, forProfile: ArchiveSettings.defaultProfile, scope: .thisProfile, knownProfiles: [])
    await harness.state.setSettings(settings)
    #expect(await harness.model.educationBanner()?.headline
      == "Arkt archives Today tabs you haven\u{2019}t used in the past 7 days.")
  }

  @Test func dismissedBannerNeverShowsAgain() async throws {
    let harness = try Harness(items: [Self.tab("Idle", ago: 20, reason: .auto)])
    #expect(await harness.model.educationBanner() != nil)

    harness.model.dismissEducationBanner()

    #expect(await harness.model.educationBanner() == nil, "at once, before the write lands")
    await eventuallyTrue { await harness.state.educationBannerDismissed }
  }

  @Test func bannerStaysHiddenWhenDismissedEarlier() async throws {
    let harness = try Harness(items: [Self.tab("Idle", ago: 20, reason: .auto)])
    try await harness.state.dismissEducationBanner(at: Self.now)
    #expect(await harness.model.educationBanner() == nil)
  }

  // MARK: - Favicons

  @Test func faviconsComeFromTheLoader() async throws {
    let harness = try Harness()
    let id = UUID()
    harness.model.faviconLoader = { ids in ids.contains(id) ? [id: Data([1, 2, 3])] : [:] }
    #expect(await harness.model.favicons(for: [id, UUID()]) == [id: Data([1, 2, 3])])
  }
}

/// Yields until `condition` holds; records an issue if it never does.
@MainActor
private func eventuallyTrue(
  _ condition: @MainActor () async -> Bool, sourceLocation: SourceLocation = #_sourceLocation
) async {
  for _ in 0..<20_000 {
    if await condition() { return }
    await Task.yield()
  }
  Issue.record("condition never became true", sourceLocation: sourceLocation)
}
