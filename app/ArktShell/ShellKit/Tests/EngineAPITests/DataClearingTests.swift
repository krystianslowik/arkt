import EngineAPI
import EngineAPITestSupport
import Foundation
import Testing

/// Rule 30 (#637) on InMemoryEngine with made-up data, and that an engine offers no clearing unless it is given one.
@MainActor
struct DataClearingTests {
  private static let now = Date(timeIntervalSince1970: 1_700_000_000)

  private static func sample() -> InMemoryDataClearing {
    InMemoryDataClearing([
      .init(.history, at: now), .init(.history, at: now.addingTimeInterval(-7_200), isImported: true),
      .init(.cookies, at: now), .init(.cache, at: now, bytes: 400), .init(.downloads, at: now),
    ])
  }

  @Test func clearingRemovesOnlyTheKindsAsked() async throws {
    try await EngineContract.clearingRemovesOnlyTheKindsAsked(.inMemory { $0.dataClearing = Self.sample() })
  }

  @Test func anEngineWithoutClearingIsNotApplicable() async throws {
    #expect(InMemoryEngine().dataClearing == nil)
    await #expect(throws: ContractNotApplicable.self) {
      try await EngineContract.clearingRemovesOnlyTheKindsAsked(.inMemory())
    }
  }

  @Test func theStartDateLimitsWhatIsCountedAndWhatGoes() async {
    let data = Self.sample()
    let hourAgo = Self.now.addingTimeInterval(-3_600)
    #expect(await data.estimateClearableData(since: hourAgo)
              == ClearableDataEstimate(pages: 1, sites: 1, cacheBytes: 400, downloads: 1))
    #expect(await data.clear([.history], since: hourAgo).isEmpty)
    #expect(await data.estimateClearableData(since: nil)
              == ClearableDataEstimate(pages: 1, includesImportedPages: true, sites: 1, cacheBytes: 400, downloads: 1))
  }

  @Test func aRunningDownloadIsNotCountedAndStays() async {
    let data = InMemoryDataClearing([.init(.downloads, at: Self.now), .init(.downloads, at: Self.now, isActive: true)])
    #expect(await data.estimateClearableData(since: nil).downloads == 1)
    #expect(await data.clear([.downloads], since: nil).isEmpty)
    #expect(data.entries.map(\.isActive) == [true])
  }

  @Test func whatFailsStaysAndIsNamed() async {
    let data = Self.sample()
    data.failing = [.cookies]
    #expect(await data.clear([.cookies, .cache], since: nil) == [.cookies])
    #expect(data.entries.contains { $0.kind == .cookies })
    #expect(!data.entries.contains { $0.kind == .cache })
  }
}
