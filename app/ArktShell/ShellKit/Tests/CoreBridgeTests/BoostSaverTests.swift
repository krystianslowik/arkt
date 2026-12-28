import Boosts
import CoreBridge
import Foundation
import ShellUI
import Synchronization
import Testing

/// Remembers what is stored; can fail the next writes.
private final class FakeBoostStore: BoostStoring, Sendable {
  struct Failure: Error {}
  private struct State {
    var boosts: [String: Boost] = [:]
    var writes = 0
    var failures = 0
  }
  private let state = Mutex(State())

  init(_ boosts: [Boost] = [], failures: Int = 0) {
    state.withLock {
      for boost in boosts { $0.boosts[boost.site] = boost }
      $0.failures = failures
    }
  }

  var boosts: [String: Boost] { state.withLock { $0.boosts } }
  var writes: Int { state.withLock { $0.writes } }

  func loadBoosts() async throws -> [Boost] {
    try attempt()
    return boosts.values.sorted { $0.site < $1.site }
  }

  func save(_ boost: Boost, at date: Date) async throws {
    try attempt()
    state.withLock { $0.boosts[boost.site] = boost }
  }

  func removeBoost(of site: String) async throws {
    try attempt()
    state.withLock { $0.boosts[site] = nil }
  }

  private func attempt() throws {
    try state.withLock {
      $0.writes += 1
      guard $0.failures > 0 else { return }
      $0.failures -= 1
      throw Failure()
    }
  }
}

@MainActor
struct BoostSaverTests {
  /// Never wakes by itself: only `flush` ends a pause, so no test waits on the clock.
  private func saver(_ store: FakeBoostStore) -> BoostSaver {
    BoostSaver(store: store, sleep: { _ in try await Task.sleep(for: .seconds(3_600)) })
  }

  private func boost(_ site: String, css: String) -> SiteBoost {
    var boost = SiteBoost(site: site)
    boost.css = css
    return boost
  }

  @Test func everyFieldGoesToTheStoreAndBack() async throws {
    let store = FakeBoostStore(), saver = saver(store)
    var full = SiteBoost(site: "a.example")
    full.isOn = false
    full.pageColorName = "paper"
    full.fontName = "serif"
    full.hidden = [.init(selector: "div.signup", name: "Newsletter banner")]
    full.css = "p {}"
    full.script = "run()"
    full.scriptSchemes = ["https", "http"]
    full.scriptDraft = "run(1)"
    saver.changed(full.site, to: full)
    #expect(saver.hasUnsavedChanges)
    #expect(await saver.flush())
    #expect(!saver.hasUnsavedChanges)
    #expect(await BoostSaver.load(from: store) == [full])
  }

  @Test func onlyTheLatestStateIsWritten() async {
    let store = FakeBoostStore(), saver = saver(store)
    for css in ["p", "p {", "p {}"] { saver.changed("a.example", to: boost("a.example", css: css)) }
    #expect(await saver.flush())
    #expect(store.writes == 1)
    #expect(store.boosts["a.example"]?.css == "p {}")
  }

  @Test func aDeletedBoostLeavesTheStore() async {
    let store = FakeBoostStore([Boost(site: "a.example", css: "p {}")]), saver = saver(store)
    saver.changed("a.example", to: nil)
    #expect(await saver.flush())
    #expect(store.boosts.isEmpty)
  }

  @Test func aFailedWriteIsKeptAndTriedAgain() async {
    let store = FakeBoostStore(failures: 2), saver = saver(store)
    var failing: [Bool] = []
    saver.onFailingChange = { failing.append($0) }
    saver.changed("a.example", to: boost("a.example", css: "p {}"))
    #expect(await !saver.flush())
    #expect(saver.hasFailedSave && !saver.isFailing)
    #expect(await !saver.flush())
    #expect(saver.isFailing)
    #expect(await saver.flush())
    #expect(store.boosts["a.example"]?.css == "p {}")
    #expect(failing == [true, false])
  }

  @Test func oneFailedSiteDoesNotHoldBackAnother() async {
    let store = FakeBoostStore(failures: 1), saver = saver(store)
    saver.changed("a.example", to: boost("a.example", css: "a {}"))
    saver.changed("b.example", to: boost("b.example", css: "b {}"))
    #expect(await !saver.flush())
    #expect(store.boosts.keys.sorted() == ["b.example"])
    #expect(await saver.flush())
    #expect(store.writes == 3)
  }

  @Test func aQuitWithoutARunLoopWritesEverything() {
    let store = FakeBoostStore(), saver = saver(store)
    saver.changed("a.example", to: boost("a.example", css: "a {}"))
    #expect(saver.flushBlocking(atMost: nil))
    #expect(store.boosts["a.example"]?.css == "a {}")
  }

  @Test func unreadableStoreGivesNothingToStartWith() async {
    #expect(await BoostSaver.load(from: FakeBoostStore(failures: 1)) == nil)
    #expect(await BoostSaver.load(from: FakeBoostStore())?.isEmpty == true)
  }
}
