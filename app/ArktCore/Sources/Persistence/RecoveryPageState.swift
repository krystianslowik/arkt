import Foundation
import SidebarModel

/// A shell-owned page whose source, when present, is a persisted sidebar node UUID.
public struct RecoveryPageRecord: Codable, Equatable, Sendable {
  public enum Kind: String, Codable, Sendable { case littleArkt, peek }
  public var title: String
  public var url: URL
  public var kind: Kind
  public var sourceNode: UUID?
  /// The Archive entry a quit made of this page (#1070). While the Archive has it, the page is not offered too.
  public var archiveEntry: UUID?
  /// The profile of a Little Arkt page (#101); nil is Default, as in every list from before profiles. A Peek has its
  /// row's.
  public var profile: ProfileID?

  public init(title: String, url: URL, kind: Kind, sourceNode: UUID? = nil, archiveEntry: UUID? = nil,
              profile: ProfileID? = nil) {
    self.title = title
    self.url = url.storedAddress                           // a record is what is written (#612)
    self.kind = kind
    self.sourceNode = sourceNode
    self.archiveEntry = archiveEntry
    self.profile = profile == Profile.defaultID ? nil : profile
  }
}

public struct RecoveryPageState: SettingsGroup, Equatable {
  public static let storageKey = "recovery.pages"
  public static var defaultValue: Self { Self(pages: []) }
  public var pages: [RecoveryPageRecord]
  public init(pages: [RecoveryPageRecord] = []) { self.pages = pages }
}

/// Serializes submissions even when a blocking quit flush races an earlier write.
public protocol RecoveryPageSaving: Sendable {
  func saveRecoveryPages(_ state: RecoveryPageState) async throws
}

extension SettingsStore: RecoveryPageSaving {
  public func saveRecoveryPages(_ state: RecoveryPageState) async throws {
    try await save(state, at: .now)
  }
}

/// Writes the crash recovery list in the background, one write at a time and always the newest list. A failed write is
/// tried again after `retryDelays` (the last one repeats) until one lands (#1137), so a page that stays open as it is
/// is still offered after a crash. Only a list passed to `schedule` is ever written.
@MainActor
public final class RecoveryPageWriter {
  private let store: any RecoveryPageSaving
  private let timeout: Duration
  private let retryDelays: [Duration]
  private let sleep: AutosaveSleep
  private var current: RecoveryPageState
  /// Counts the changes of `current`; `savedGeneration` is the newest one a write stored.
  private var generation = 0
  private var savedGeneration = 0
  /// The last write submitted, and the generation it writes; the next one waits for it.
  private var lastCall: (call: Task<Bool, Never>, generation: Int)?
  /// Counts the writes submitted: only the last one decides about a retry.
  private var submission = 0
  /// Failed writes since the last one that landed.
  private var failedAttempts = 0
  /// The wait before the next attempt, after a failed one.
  private var retry: Task<Void, Never>?
  public var onFailure: (@MainActor () -> Void)?
  public private(set) var lastWriteFailed = false
  public var needsFlush: Bool { savedGeneration < generation }

  /// `sleep`: nil waits in real time before a retry; tests pass their own.
  public init(store: any RecoveryPageSaving, initial: RecoveryPageState, timeout: Duration = .seconds(1),
              retryDelays: [Duration] = [.seconds(1), .seconds(5), .seconds(30)], sleep: AutosaveSleep? = nil) {
    precondition(!retryDelays.isEmpty, "retryDelays must not be empty")
    self.store = store
    self.current = initial
    self.timeout = timeout
    self.retryDelays = retryDelays
    self.sleep = sleep ?? { try await Task.sleep(for: $0) }
  }

  public func schedule(_ state: RecoveryPageState) {
    guard state != current else { return }
    current = state
    generation += 1
    attempt()
  }

  /// Tries once more to store an unsaved list, after the write in flight. False when that attempt failed or `timeout`
  /// passed first; the write and the retries then go on.
  public func flush() async -> Bool {
    guard needsFlush else { return true }
    let success = await FlushRace.run(timeout: timeout, sleep: { try await Task.sleep(for: $0) }, attempt: attempt())
    return success && !needsFlush
  }

  /// `flush()` for a quit whose main thread never runs a main-actor job again (SIGTERM, #298).
  public func flushBlocking() -> Bool {
    guard needsFlush else { return true }
    let write = submit()
    let success = BlockingFlush.run(timeout: timeout) { await write.call.value } ?? false
    complete(write.number, generation: write.generation, success: success)
    return success
  }

  /// Writes the newest list now, instead of after the wait. True when it landed.
  @discardableResult
  private func attempt() -> Task<Bool, Never> {
    let write = submit()
    return Task { [weak self] in
      let success = await write.call.value
      self?.complete(write.number, generation: write.generation, success: success)
      return success
    }
  }

  /// Starts a write of the newest list after the previous one returned, so an older list never lands last. When the
  /// previous one stored this same list, nothing is written again. Takes the place of a waiting retry.
  /// Detached: it must run while the main thread is blocked in `flushBlocking`.
  private func submit() -> (call: Task<Bool, Never>, number: Int, generation: Int) {
    retry?.cancel()
    retry = nil
    submission += 1
    let (state, store, previous, generation) = (current, store, lastCall, generation)
    let call = Task.detached { () -> Bool in
      if let previous, await previous.call.value, previous.generation == generation { return true }
      do { try await store.saveRecoveryPages(state); return true } catch { return false }
    }
    lastCall = (call, generation)
    return (call, submission, generation)
  }

  private func complete(_ number: Int, generation written: Int, success: Bool) {
    if success {
      savedGeneration = max(savedGeneration, written)
      failedAttempts = 0
    }
    guard number == submission else { return } // A newer write is on its way.
    lastWriteFailed = !success
    guard !success else { return }
    failedAttempts += 1
    onFailure?()
    let delay = retryDelays[min(failedAttempts, retryDelays.count) - 1]
    retry = Task { [weak self, sleep] in
      try? await sleep(delay)
      guard !Task.isCancelled else { return }
      self?.attempt()
    }
  }
}
