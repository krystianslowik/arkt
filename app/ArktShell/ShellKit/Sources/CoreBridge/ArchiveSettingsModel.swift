import Archive
import Foundation
import ShellUI
import SidebarModel
import os

/// The archive thresholds the app runs with (#448): "Archive Today tabs after" for the Default profile and "Archive
/// Little Arkt windows after". Settings changes them here; `onChange` hears each change at once (the auto-archive
/// timer applies it from its next tick) and the change is stored in the background, one field per write, so the two
/// rows never overwrite each other. A failed write is tried again until it lands (#1069). Until `load()` finishes the
/// values are the defaults (12 hours, 6 hours).
///
/// The Archive group's row is the Default profile's. Each profile's own time is in its block (#611), where Settings
/// asks whether a change is for all of them (BH-083).
@MainActor
public final class ArchiveSettingsModel {
  /// The settings in effect: the stored ones once loaded, with every change made here.
  public private(set) var settings = ArchiveSettings()
  /// Hears every change made here and the loaded settings, on the main actor.
  public var onChange: (@MainActor (ArchiveSettings) -> Void)?

  private let state: any ArchiveStateStoring
  private let profiles: @MainActor () -> [ProfileID]
  private let now: @MainActor () -> Date
  /// Changes made since the model was created; a load or store answer older than the latest change is not applied.
  private var generation = 0
  /// The one write loop, while a change waits.
  private var writer: Task<Void, Never>?
  private typealias Edit = @Sendable (inout ArchiveSettings) -> Void
  /// Changes not stored yet, oldest first. A load that starts while there is one is not applied: it may read the row
  /// before the write.
  private var pendingEdits: [Edit] = []
  /// The last store call submitted; the next one waits for it.
  private var storeCall: Task<ArchiveSettings?, Never>?
  /// Counts every write that started or finished. A load is applied only when none did while it ran.
  private var saveEvents = 0
  /// Failed attempts since the last write that landed.
  private var consecutiveFailures = 0 {
    didSet {
      if isFailing != (oldValue > 1) { onFailingChange?(isFailing) }
    }
  }
  /// Saving keeps failing (#1069): the attempt after a failed one failed too.
  public var isFailing: Bool { consecutiveFailures > 1 }
  /// Hears `isFailing` change, on the main actor.
  public var onFailingChange: (@MainActor (Bool) -> Void)?
  /// A change is not stored yet.
  public var hasUnsavedChanges: Bool { !pendingEdits.isEmpty }
  /// A change is not stored because the last attempt failed.
  public var hasFailedSave: Bool { consecutiveFailures > 0 && hasUnsavedChanges }
  private let retryDelays: [Duration]
  private let sleep: ArchiveCoordinator.Sleep
  /// The wait between two attempts; cancelled to try at once.
  private var backoff: Task<Void, Never>?
  /// Those waiting in `flush()` for the running attempt.
  private var attemptWaiters: [CheckedContinuation<Void, Never>] = []
  nonisolated private static let log = Logger(subsystem: ShellSignposts.subsystem, category: "archive-settings")

  /// `profiles`: the ids of all profiles there are now, so that a change to Default leaves the others alone (#611).
  /// `sleep`: nil waits in real time; tests pass their own.
  public init(state: any ArchiveStateStoring, profiles: @escaping @MainActor () -> [ProfileID],
              retryDelays: [Duration] = [.seconds(1), .seconds(5), .seconds(30)],
              sleep: ArchiveCoordinator.Sleep? = nil, now: @escaping @MainActor () -> Date = { Date() }) {
    precondition(!retryDelays.isEmpty, "retryDelays must not be empty")
    self.state = state
    self.profiles = profiles
    self.retryDelays = retryDelays
    self.sleep = sleep ?? Self.realSleep
    self.now = now
  }

  /// "Archive Today tabs after": the Default profile's threshold (BH-080, BH-083).
  public var tabThreshold: AutoArchiveThreshold { settings.tabThreshold(forProfile: ArchiveSettings.defaultProfile) }

  /// "Archive Little Arkt windows after" (BH-137): 6 hours unless changed.
  public var littleArktThreshold: AutoArchiveThreshold { settings.littleArcThreshold }

  /// Reads the stored settings. A failed read keeps the defaults. The answer is dropped when a write ran during the
  /// read or a change was made meanwhile: the write's own answer brings the stored settings with the change.
  public func load() async {
    guard pendingEdits.isEmpty else { return }     // the running write's answer brings the stored settings
    let (started, events) = (generation, saveEvents)
    do {
      let loaded = try await state.loadArchiveSettings()
      guard generation == started, saveEvents == events, pendingEdits.isEmpty else { return }
      adopt(loaded)
    } catch {
      Self.log.error("archive settings not loaded \(String(describing: type(of: error)), privacy: .public)")
    }
  }

  public func setTabThreshold(_ threshold: AutoArchiveThreshold) {
    setTabThreshold(threshold, of: ArchiveSettings.defaultProfile, scope: .thisProfile)
  }

  /// One profile's time (#611, BH-083). `.thisProfile` changes no other one, also when `profile` is Default.
  public func setTabThreshold(_ threshold: AutoArchiveThreshold, of profile: ProfileID,
                              scope: ArchiveSettings.Scope) {
    guard scope == .allProfiles || threshold != settings.tabThreshold(forProfile: profile) else { return }
    let known = profiles()
    change { $0.setTabThreshold(threshold, forProfile: profile, scope: scope, knownProfiles: known) }
  }

  /// Forgets the time of a deleted profile.
  public func removeProfile(_ profile: ProfileID) {
    guard settings.tabThresholdsByProfile[profile] != nil else { return }
    change { $0.removeProfile(profile) }
  }

  /// Settings shows a time for every profile, so Reset all settings is for all of them (#611).
  public var resetsEveryProfile: @MainActor () -> Bool = { false }

  public func setLittleArktThreshold(_ threshold: AutoArchiveThreshold) {
    guard threshold != littleArktThreshold else { return }
    change { $0.littleArcThreshold = threshold }
  }

  /// Reset all settings (#617): both rows Settings edits back to their defaults (12 hours, 6 hours) in one stored
  /// change. Another profile's own tab threshold stays while it is not in Settings (`resetsEveryProfile`).
  public func resetToDefaults() {
    let known = profiles()
    let scope: ArchiveSettings.Scope = resetsEveryProfile() ? .allProfiles : .thisProfile
    let changesOthers = scope == .allProfiles
      && known.contains { settings.tabThreshold(forProfile: $0) != .tabsDefault }
    guard tabThreshold != .tabsDefault || littleArktThreshold != .littleArcDefault || changesOthers else { return }
    change {
      $0.setTabThreshold(
        .tabsDefault, forProfile: ArchiveSettings.defaultProfile, scope: scope, knownProfiles: known)
      $0.littleArcThreshold = .littleArcDefault
    }
  }

  /// Tries to store every change now, without waiting for the next retry. True when nothing is left unstored; false
  /// when an attempt failed, the one already running included (the retries go on).
  @discardableResult
  public func flush() async -> Bool {
    while hasUnsavedChanges {
      backoff?.cancel()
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

  /// `flush()` for a quit whose main thread never runs a main-actor job again (SIGTERM, #298): every change in one
  /// write, after the store call in flight; blocks the calling thread until it is done or `timeout` passed. The changes
  /// stay queued: after a cancelled quit they are written once more, which leaves the stored values as they are.
  public func flushBlocking(atMost timeout: Duration) -> Bool {
    guard let call = startFlush() else { return true }
    return BlockingFlush.run(timeout: timeout) { await call.value } ?? false
  }

  /// Starts the write of `flushBlocking` and does not wait; nil when nothing is unsaved.
  func startFlush() -> Task<Bool, Never>? {
    guard hasUnsavedChanges else { return nil }
    let call = submit(pendingEdits, at: now())
    return Task.detached { await call.value != nil }
  }

  nonisolated private static func realSleep(_ duration: Duration) async throws { try await Task.sleep(for: duration) }

  /// The Settings window's Archive rows, as pop-up titles.
  public var settingsRows: SettingsArchiveRows {
    SettingsArchiveRows(
      tabsAfter: { [weak self] in (self?.tabThreshold ?? .tabsDefault).settingsTitle },
      setTabsAfter: { [weak self] title in
        AutoArchiveThreshold(settingsTitle: title).map { self?.setTabThreshold($0) }
      },
      littleArktAfter: { [weak self] in (self?.littleArktThreshold ?? .littleArcDefault).settingsTitle },
      setLittleArktAfter: { [weak self] title in
        AutoArchiveThreshold(settingsTitle: title).map { self?.setLittleArktThreshold($0) }
      },
      reset: { [weak self] in self?.resetToDefaults() })
  }

  private func change(_ edit: @escaping Edit) {
    generation += 1
    var updated = settings
    edit(&updated)
    adopt(updated)
    pendingEdits.append(edit)
    saveEvents += 1
    backoff?.cancel()                             // a new change does not wait behind the retry of an older one
    if writer == nil { writer = Task { [weak self] in await self?.writeLoop() } }
  }

  /// Writes every waiting change in one store call, until none is left. Always all of them, in the order they were
  /// made: a repeated write never puts an older value of a row back.
  private func writeLoop() async {
    while hasUnsavedChanges {
      let (edits, current) = (pendingEdits, generation)
      var stored = await submit(edits, at: now()).value
      let isStored = stored != nil
      // Keep the changes in effect for this run, over the stored value of every other field.
      if !isStored, var reloaded = try? await state.loadArchiveSettings() {
        for edit in edits { edit(&reloaded) }
        stored = reloaded
      }
      // The stored value carries fields this model had not loaded yet; a newer change keeps its own.
      if let stored, generation == current { adopt(stored) }
      await attemptEnded(stored: isStored ? edits.count : nil)?.value
    }
    writer = nil
  }

  /// Starts one write of `edits`, off the main actor and after the previous store call returned; nil: it failed.
  /// Detached: it must run while the main thread is blocked in `flushBlocking`.
  private func submit(_ edits: [Edit], at date: Date) -> Task<ArchiveSettings?, Never> {
    let (state, previous) = (state, storeCall)
    let call = Task.detached { () -> ArchiveSettings? in
      _ = await previous?.value
      do {
        return try await state.updateArchiveSettings(at: date) { settings in
          for edit in edits { edit(&settings) }
        }
      } catch {
        Self.log.error("archive settings not saved \(String(describing: type(of: error)), privacy: .public)")
        return nil
      }
    }
    storeCall = call
    return call
  }

  /// Counts an attempt that stored the first `stored` changes; nil: it failed, and the wait before the next returns.
  private func attemptEnded(stored: Int?) -> Task<Void, Never>? {
    var wait: Task<Void, Never>?
    if let stored {
      pendingEdits.removeFirst(stored)
      saveEvents += 1
      consecutiveFailures = 0
    } else {
      consecutiveFailures += 1
      let delay = retryDelays[min(consecutiveFailures, retryDelays.count) - 1]
      wait = Task { [sleep] in try? await sleep(delay) }
    }
    backoff = wait
    let waiters = attemptWaiters
    attemptWaiters = []
    for waiter in waiters { waiter.resume() }
    return wait
  }

  private func adopt(_ new: ArchiveSettings) {
    guard new != settings else { return }
    settings = new
    onChange?(new)
  }
}

extension AutoArchiveThreshold {
  /// The Settings pop-up's title ("1 hour" to "30 days", "Never"; `SettingsWindowController.archiveAfterTitles`).
  public var settingsTitle: String {
    switch self {
    case .oneHour: "1 hour"
    case .sixHours: "6 hours"
    case .twelveHours: "12 hours"
    case .twentyFourHours: "24 hours"
    case .sevenDays: "7 days"
    case .thirtyDays: "30 days"
    case .never: "Never"
    }
  }

  public init?(settingsTitle: String) {
    guard let match = Self.allCases.first(where: { $0.settingsTitle == settingsTitle }) else { return nil }
    self = match
  }
}
