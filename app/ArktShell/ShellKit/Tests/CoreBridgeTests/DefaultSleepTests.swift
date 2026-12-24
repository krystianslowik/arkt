import CoreBridge
import CoreTestSupport
import Foundation
import ShellUI
import SidebarModel
import Testing

/// The app never passes a `sleep`, most tests always do, so nothing here ran the default one until it crashed (#1121).
@MainActor
struct DefaultSleepTests {
  private static let now = Date(timeIntervalSinceReferenceDate: 900_000_000)

  @Test func theArchiveFlushesAgainAndAgain() async throws {
    let source = ModelSidebarSource(now: { Self.now })
    let space = try source.addSpace(title: "Work")
    let tabs = try (0..<100).map {
      try source.addTab(url: URL(string: "https://a.example/\($0)")!, title: "T\($0)", in: .today(space))
    }
    let store = FakeArchiveStore()
    let coordinator = ArchiveCoordinator(
      source: source, store: store, now: { Self.now }, flushTimeout: .seconds(60))
    for tab in tabs {
      coordinator.archive([tab], reason: .manual)
      #expect(await coordinator.flush())
    }
    #expect(await store.stored.count == tabs.count)
  }

  @Test func theOnboardingRecordFlushesAgainAndAgain() async {
    let store = OnboardingRecordStore(record: OnboardingRecord()) { _ in await Task.yield() }
    for round in 0..<100 {
      store.saveProgress(.init(step: "theme", imported: false, importSkipped: round))
      #expect(await store.flush(atMost: .seconds(60)))
    }
    #expect(!store.needsFlush)
  }
}
