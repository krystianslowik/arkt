import SidebarModel

/// The small saves of a quit whose main thread never runs again (#298): the archive thresholds (#1069), the Boosts
/// (#645), the onboarding record (#1136) and the tabs' back and forward lists (#612). None needs another one's result,
/// so all are started before the wait and share its one bound: a slow one does not take the time of the others.
///
/// The first three write to the same database, which takes one write at a time: there, one that is stuck inside the
/// database still holds up the two behind it. The lists have a file of their own.
@MainActor
public struct QuitSaves {
  let thresholds: ArchiveSettingsModel
  let boosts: BoostSaver
  let onboarding: OnboardingRecordStore
  /// Nil when the lists are not kept.
  let tabLists: TabHistoryKeeper?

  public init(thresholds: ArchiveSettingsModel, boosts: BoostSaver, onboarding: OnboardingRecordStore,
              tabLists: TabHistoryKeeper?) {
    self.thresholds = thresholds
    self.boosts = boosts
    self.onboarding = onboarding
    self.tabLists = tabLists
  }

  /// Blocks the calling thread until all are written or `timeout` passed. False when one failed or was late; the lists
  /// do not count (#612). A nil `timeout` has no bound, for tests.
  public func flushBlocking(atMost timeout: Duration?) -> Bool {
    let lists = tabLists?.startFlush()
    let counted = [thresholds.startFlush(), boosts.startFlush(), onboarding.startFlush()]
    return !BlockingFlush.wait(for: counted + [lists], atMost: timeout).prefix(counted.count).contains(false)
  }
}
