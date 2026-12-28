import ShellUI
import SidebarModel
import os

/// The first run's saved state, with the profile's data (onboarding spec, section 13): the version of the flow the
/// user finished (written on Start browsing and on a confirmed Skip setup, Help > Welcome to Arkt included) and the
/// step reached so far.
public struct OnboardingRecord: Codable, Equatable, Sendable {
  /// The flow's version; a record below it shows the first run on a profile with no Space.
  public static let currentVersion = 1

  public var onboardingCompletedVersion = 0
  /// The step reached, saved as the user moves on; nil once finished.
  public var progress: OnboardingFlow.Snapshot?

  public init() {}

  public var isCompleted: Bool { onboardingCompletedVersion >= Self.currentVersion }

  /// Shown automatically only when the flow was never finished and the profile has no Space, or a run was left
  /// mid-flow, Welcome included (an import or a link may have added Spaces since).
  public func showsAutomatically(profileHasSpaces: Bool) -> Bool {
    !isCompleted && (!profileHasSpaces || progress != nil)
  }
}

/// Writes the onboarding record in the background, one write at a time and always the newest value. A failed write is
/// tried again until one lands (#1136), so a finished first run does not come back at the next launch. The write
/// closure owns the persistence boundary; this type stays independent of the database.
@MainActor
public final class OnboardingRecordStore {
  public typealias Write = @Sendable (OnboardingRecord) async throws -> Void
  public typealias Sleep = @Sendable (Duration) async throws -> Void

  public private(set) var record: OnboardingRecord
  /// True until the newest record is stored, also after a failed write.
  public var needsFlush: Bool { savedRevision < revision }

  private let write: Write
  private let retryDelays: [Duration]
  private let sleep: Sleep
  /// Counts the changes of `record`; `savedRevision` is the newest one a write stored.
  private var revision = 0
  private var savedRevision = 0
  /// The last write submitted, and the revision it writes; the next one waits for it.
  private var lastWrite: (call: Task<Bool, Never>, revision: Int)?
  /// Failed attempts since the last write that landed.
  private(set) var failedAttempts = 0
  /// The wait before the next attempt, after a failed one.
  private var retry: Task<Void, Never>?
  nonisolated private static let log = Logger(subsystem: ShellSignposts.subsystem, category: "onboarding")

  /// `sleep`: nil waits in real time; tests pass their own.
  public init(record: OnboardingRecord, retryDelays: [Duration] = [.seconds(1), .seconds(5), .seconds(30)],
              sleep: Sleep? = nil, write: @escaping Write) {
    precondition(!retryDelays.isEmpty, "retryDelays must not be empty")
    self.record = record
    self.retryDelays = retryDelays
    self.sleep = sleep ?? { try await Task.sleep(for: $0) }
    self.write = write
  }

  public func saveProgress(_ snapshot: OnboardingFlow.Snapshot) {
    guard !record.isCompleted else { return }
    record.progress = snapshot
    save()
  }

  public func markCompleted() {
    record.onboardingCompletedVersion = OnboardingRecord.currentVersion
    record.progress = nil
    save()
  }

  /// Tries once more to store an unsaved record, after the write in flight. False when that attempt failed or the
  /// deadline passed first; the write and the retries then go on, so termination is never held indefinitely.
  public func flush(atMost timeout: Duration, sleep: Sleep? = nil) async -> Bool {
    guard needsFlush else { return true }
    return await FlushRace.run(timeout: timeout, sleep: sleep ?? self.sleep, attempt: attempt())
  }

  /// `flush()` for a quit whose main thread never runs a main-actor job again (SIGTERM, #298): blocks the calling
  /// thread until the write is done or `timeout` passed. A nil `timeout` has no bound, for tests.
  public func flushBlocking(atMost timeout: Duration?) -> Bool {
    let number = revision
    guard let call = startFlush() else { return true }
    guard BlockingFlush.run(timeout: timeout, { await call.value }) == true else { return false }
    savedRevision = number
    return true
  }

  /// Starts the write of `flushBlocking` and does not wait; nil when nothing is unsaved. After a cancelled quit the
  /// main actor hears that it landed.
  func startFlush() -> Task<Bool, Never>? {
    guard needsFlush else { return nil }
    let (call, number) = (submit(), revision)
    Task { [weak self] in
      guard await call.value, let self else { return }
      self.savedRevision = max(self.savedRevision, number)
    }
    return call
  }

  private func save() {
    revision += 1
    attempt()
  }

  /// Writes the newest record now, instead of after the wait. True when it landed.
  @discardableResult
  private func attempt() -> Task<Bool, Never> {
    retry?.cancel()
    retry = nil
    let (call, number) = (submit(), revision)
    return Task { [weak self] in
      let landed = await call.value
      self?.attemptEnded(number, landed: landed)
      return landed
    }
  }

  private func attemptEnded(_ number: Int, landed: Bool) {
    if landed {
      savedRevision = max(savedRevision, number)
      failedAttempts = 0
      return
    }
    failedAttempts += 1
    guard needsFlush, retry == nil else { return }
    let delay = retryDelays[min(failedAttempts, retryDelays.count) - 1]
    retry = Task { [weak self, sleep] in
      try? await sleep(delay)
      guard !Task.isCancelled, let self else { return }
      self.retry = nil
      self.attempt()
    }
  }

  /// Starts a write of the newest record after the previous one returned, so an older value never lands last. When the
  /// previous one stored this same record, nothing is written again.
  /// Detached: it must run while the main thread is blocked in `flushBlocking`.
  private func submit() -> Task<Bool, Never> {
    let (value, write, previous, revision) = (record, write, lastWrite, revision)
    let call = Task.detached {
      if let previous, await previous.call.value, previous.revision == revision { return true }
      do {
        try await write(value)
        return true
      } catch {
        Self.log.error("onboarding record not saved \(String(describing: type(of: error)), privacy: .public)")
        return false
      }
    }
    lastWrite = (call, revision)
    return call
  }
}
