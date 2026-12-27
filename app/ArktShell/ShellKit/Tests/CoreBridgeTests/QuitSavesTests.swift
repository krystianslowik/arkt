import Archive
import Boosts
import EngineAPI
import Foundation
import ShellUI
import SidebarModel
import Synchronization
import Testing

@testable import CoreBridge

/// The four small saves of a quit whose main thread never runs again (`QuitSaves`). The tests block the main actor, as
/// that quit does.
@MainActor
struct QuitSavesTests {
  enum Save: CaseIterable, Sendable { case thresholds, boosts, onboarding, tabLists }
  private struct Failed: Error {}

  /// Stands in for all four stores. The first write of `slow` returns only after the other three have landed.
  private final class Stores: ArchiveStateStoring, BoostStoring, TabHistorySaving {
    private let slow: Save?, failing: Save?
    private let saved = Mutex<[Save]>([])
    private let others = AsyncStream.makeStream(of: Void.self)

    init(slow: Save? = nil, failing: Save? = nil) { (self.slow, self.failing) = (slow, failing) }

    var landed: [Save] { saved.withLock { $0 } }

    func write(_ save: Save) async throws {
      if save == failing { throw Failed() }
      if save == slow, !landed.contains(save) {
        var arrivals = others.stream.makeAsyncIterator()
        for _ in 1..<Save.allCases.count { _ = await arrivals.next() }
      }
      let isFirst = saved.withLock { landed in
        defer { if !landed.contains(save) { landed.append(save) } }
        return !landed.contains(save)
      }
      if isFirst, save != slow { others.continuation.yield() }
    }

    func resolveAutoArchiveStart(now: Date) async throws -> Date { now }
    func resetAutoArchiveStart(to date: Date) async throws {}
    func loadArchiveSettings() async throws -> ArchiveSettings { ArchiveSettings() }
    func updateArchiveSettings(
      at date: Date, _ change: @escaping @Sendable (inout ArchiveSettings) -> Void
    ) async throws -> ArchiveSettings {
      try await write(.thresholds)
      var settings = ArchiveSettings()
      change(&settings)
      return settings
    }
    func loadBoosts() async throws -> [Boost] { [] }
    func save(_ boost: Boost, at date: Date) async throws { try await write(.boosts) }
    func removeBoost(of site: String) async throws { try await write(.boosts) }
    func save(_ changes: [NodeID: SavedTabHistory?]) async throws { try await write(.tabLists) }
  }

  /// One unsaved change in each. No retry and no delay wakes by itself.
  private func unsaved(_ stores: Stores) throws -> QuitSaves {
    let never: @Sendable (Duration) async throws -> Void = { _ in try await Task.sleep(for: .seconds(3_600)) }
    let thresholds = ArchiveSettingsModel(state: stores, profiles: { [] }, sleep: never)
    let boosts = BoostSaver(store: stores, sleep: never)
    let onboarding = OnboardingRecordStore(record: OnboardingRecord(), sleep: never) { _ in
      try await stores.write(.onboarding)
    }
    var sidebar = Sidebar()
    let first = try #require(URL(string: "https://fieldguide.example/"))
    let url = try #require(URL(string: "https://fieldguide.example/birds"))
    let node = try sidebar.addTab(url: url, title: "Page", in: .today(sidebar.addSpace(title: "Work")))
    let model = sidebar
    let tabLists = TabHistoryKeeper(lists: [:], saving: stores, sidebar: { model }, sleep: never)

    thresholds.setLittleArktThreshold(.never)
    boosts.changed("fieldguide.example", to: SiteBoost(site: "fieldguide.example"))
    onboarding.markCompleted()
    let entries = [HistoryEntry(url: first, title: "Start"), HistoryEntry(url: url, title: "Page")]
    tabLists.listChanged(TabHistoryList(entries: entries, current: 1), of: node)     // one page alone is not saved
    // Required: with one of them saved already, a slow save would hold the main actor until the bound.
    try #require(thresholds.hasUnsavedChanges)
    try #require(boosts.hasUnsavedChanges)
    try #require(onboarding.needsFlush)
    try #require(tabLists.needsFlush)
    return QuitSaves(thresholds: thresholds, boosts: boosts, onboarding: onboarding, tabLists: tabLists)
  }

  /// Written one after another, the slow one would wait for saves that have not started, until the bound.
  @Test(arguments: Save.allCases)
  func aSlowSaveDoesNotKeepTheOthersFromLanding(_ slow: Save) throws {
    let stores = Stores(slow: slow)
    let saves = try unsaved(stores)
    #expect(saves.flushBlocking(atMost: .seconds(10)))
    #expect(Set(stores.landed) == Set(Save.allCases))
    #expect(stores.landed.last == slow)
  }

  /// The tabs' lists are not part of the result (#612).
  @Test(arguments: Save.allCases)
  func aSaveThatFailsCountsExceptTheTabLists(_ failing: Save) throws {
    let stores = Stores(failing: failing)
    let saves = try unsaved(stores)
    #expect(saves.flushBlocking(atMost: .seconds(10)) == (failing == .tabLists))
    #expect(Set(stores.landed) == Set(Save.allCases).subtracting([failing]))
  }

  @Test func withNothingUnsavedNothingIsWritten() throws {
    let stores = Stores()
    let saves = QuitSaves(
      thresholds: ArchiveSettingsModel(state: stores, profiles: { [] }), boosts: BoostSaver(store: stores),
      onboarding: OnboardingRecordStore(record: OnboardingRecord()) { _ in try await stores.write(.onboarding) },
      tabLists: nil)
    #expect(saves.flushBlocking(atMost: .zero))
    #expect(stores.landed.isEmpty)
  }
}
