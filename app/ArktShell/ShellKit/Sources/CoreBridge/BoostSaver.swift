import Boosts
import Foundation
import ShellUI
import SidebarModel
import os

/// Stores the changes `BoostsCenter` reports (#645): the latest state of each changed site, in the background, one
/// write after another, half a second after the first change, as the code pane reports every key. A failed write is
/// tried again until it lands; a site changed meanwhile is written in its new state only.
@MainActor
public final class BoostSaver {
  private struct Change: Sendable {
    /// Nil: the Boost is deleted.
    let boost: Boost?
    let number: Int
  }

  private let store: any BoostStoring
  private let delay: Duration
  private let retryDelays: [Duration]
  private let sleep: ArchiveCoordinator.Sleep
  private let now: @MainActor () -> Date
  /// What is not stored yet, by site.
  private var waiting: [String: Change] = [:]
  private var changes = 0
  private var writer: Task<Void, Never>?
  /// The wait before the next write; cancelled to write at once.
  private var pause: Task<Void, Never>?
  /// The last store call; the next one waits for it.
  private var storeCall: Task<Set<String>, Never>?
  private var attemptWaiters: [CheckedContinuation<Void, Never>] = []
  private var consecutiveFailures = 0 {
    didSet { if isFailing != (oldValue > 1) { onFailingChange?(isFailing) } }
  }
  /// The attempt after a failed one failed too.
  public var isFailing: Bool { consecutiveFailures > 1 }
  public var onFailingChange: (@MainActor (Bool) -> Void)?
  public var hasUnsavedChanges: Bool { !waiting.isEmpty }
  /// A change is not stored because the last attempt failed.
  public var hasFailedSave: Bool { consecutiveFailures > 0 && hasUnsavedChanges }
  nonisolated private static let log = Logger(subsystem: ShellSignposts.subsystem, category: "boosts")

  /// `sleep`: nil waits in real time; tests pass their own.
  public init(store: any BoostStoring, delay: Duration = .milliseconds(500),
              retryDelays: [Duration] = [.seconds(1), .seconds(5), .seconds(30)],
              sleep: ArchiveCoordinator.Sleep? = nil, now: @escaping @MainActor () -> Date = { Date() }) {
    precondition(!retryDelays.isEmpty, "retryDelays must not be empty")
    self.store = store
    self.delay = delay
    self.retryDelays = retryDelays
    self.sleep = sleep ?? { try await Task.sleep(for: $0) }
    self.now = now
  }

  /// The Boosts to start with; nil when they could not be read. Then the app offers none, as a new one could take the
  /// place of one that is there.
  @concurrent
  public static func load(from store: any BoostStoring) async -> [SiteBoost]? {
    do {
      return try await store.loadBoosts().map(SiteBoost.init)
    } catch {
      log.error("boosts not loaded \(String(describing: type(of: error)), privacy: .public)")
      return nil
    }
  }

  /// Nil: the Boost of `site` was deleted.
  public func changed(_ site: String, to boost: SiteBoost?) {
    changes += 1
    waiting[site] = Change(boost: boost.map(Boost.init), number: changes)
    if writer == nil { writer = Task { [weak self] in await self?.writeLoop() } }
  }

  /// Tries to store every change now. False when an attempt failed; the retries go on.
  @discardableResult
  public func flush() async -> Bool {
    while hasUnsavedChanges {
      pause?.cancel()
      let failures = consecutiveFailures
      await withCheckedContinuation { attemptWaiters.append($0) }
      if consecutiveFailures > failures { return false }
    }
    return true
  }

  /// `flush()` for a quit: false too when `timeout` passed first.
  public func flush(atMost timeout: Duration) async -> Bool {
    await FlushRace.run(timeout: timeout, sleep: sleep, attempt: Task { await self.flush() })
  }

  /// `flush()` for a quit whose main thread never runs a main-actor job again (SIGTERM, #298): blocks the calling
  /// thread until everything is written or `timeout` passed.
  public func flushBlocking(atMost timeout: Duration?) -> Bool {
    guard let call = startFlush() else { return true }
    return BlockingFlush.run(timeout: timeout) { await call.value } ?? false
  }

  /// Starts the write of `flushBlocking` and does not wait; nil when nothing is unsaved.
  func startFlush() -> Task<Bool, Never>? {
    guard hasUnsavedChanges else { return nil }
    let sites = Set(waiting.keys), call = submit(waiting, at: now())
    return Task.detached { await call.value == sites }
  }

  private func writeLoop() async {
    await wait(for: delay)
    while hasUnsavedChanges {
      let batch = waiting
      let stored = await submit(batch, at: now()).value
      for site in stored where waiting[site]?.number == batch[site]?.number { waiting[site] = nil }
      let failed = stored.count < batch.count
      consecutiveFailures = failed ? consecutiveFailures + 1 : 0
      let waiters = attemptWaiters
      attemptWaiters = []
      // Before the waiters run: a flush that goes on ends this pause.
      let next = failed ? retryDelays[min(consecutiveFailures, retryDelays.count) - 1] : delay
      if hasUnsavedChanges { startPause(next) }
      for waiter in waiters { waiter.resume() }
      if hasUnsavedChanges { await pause?.value }
    }
    writer = nil
  }

  private func startPause(_ duration: Duration) {
    pause = Task { [sleep] in try? await sleep(duration) }
  }

  private func wait(for duration: Duration) async {
    // A flush that came before this first turn waits already.
    guard attemptWaiters.isEmpty else { return }
    startPause(duration)
    await pause?.value
  }

  /// Writes `batch` off the main actor and after the previous store call; the sites that were stored. Detached: it must
  /// run while the main thread is blocked in `flushBlocking`.
  private func submit(_ batch: [String: Change], at date: Date) -> Task<Set<String>, Never> {
    let (store, previous) = (store, storeCall)
    let call = Task.detached { () -> Set<String> in
      _ = await previous?.value
      var stored: Set<String> = []
      for (site, change) in batch.sorted(by: { $0.value.number < $1.value.number }) {
        do {
          if let boost = change.boost {
            try await store.save(boost, at: date)
          } else {
            try await store.removeBoost(of: site)
          }
          stored.insert(site)
        } catch {
          Self.log.error("boost not saved \(String(describing: type(of: error)), privacy: .public)")
        }
      }
      return stored
    }
    storeCall = call
    return call
  }
}

extension SiteBoost {
  init(_ stored: Boost) {
    self.init(site: stored.site)
    isOn = stored.isOn
    pageColorName = stored.pageColor
    fontName = stored.font
    hidden = stored.hidden.map { Hidden(selector: $0.selector, name: $0.name) }
    css = stored.css
    script = stored.script
    scriptSchemes = Set(stored.scriptSchemes)
    scriptDraft = stored.scriptDraft
  }
}

extension Boost {
  init(_ shown: SiteBoost) {
    self.init(site: shown.site, isOn: shown.isOn, pageColor: shown.pageColorName, font: shown.fontName,
              hidden: shown.hidden.map { Hidden(selector: $0.selector, name: $0.name) }, css: shown.css,
              script: shown.script, scriptSchemes: shown.scriptSchemes.sorted(),
              scriptDraft: shown.scriptDraft)
  }
}
