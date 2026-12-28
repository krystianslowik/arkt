import EngineAPI
import Foundation

// MARK: - Profiles (#101)

/// Profiles other than Default open when `openProfile` asks for them: at once, or, for one in `heldProfiles`, when the
/// test calls `finishOpening`. Engine windows whose hosts name the same `NSWindow` take turns at its front.
extension InMemoryEngine {
  /// A call to `bringToFront` or `sendToBack`, in order (`frontCalls`).
  public enum FrontCall: Equatable, Sendable {
    case front(EngineWindowID)
    case back(EngineWindowID)
  }

  /// A call `onClientCall` is told of.
  public enum ClientCall: Equatable, Sendable {
    case createWindow(EngineProfileID)
    case closeWindow(EngineWindowID)
    case createTab(URL?, in: EngineWindowID?)
    case duplicateTab(TabID)
    case moveTab(TabID, to: EngineWindowID)
    case activateTab(TabID)
    case closeTab(TabID, CloseMode)
    case openProfile(EngineProfileID)
    case bringToFront(EngineWindowID)
    case sendToBack(EngineWindowID)
  }

  public func isProfileOpen(_ profile: EngineProfileID) -> Bool { openProfiles.contains(profile) }

  public func openProfile(_ profile: EngineProfileID) async -> Bool {
    onClientCall?(.openProfile(profile))
    profileRequests.append(profile)
    if openProfiles.contains(profile) { return true }
    if heldProfiles.contains(profile) {
      return await withCheckedContinuation { waitingProfiles[profile, default: []].append($0) }
    }
    guard !failingProfiles.contains(profile) else { return false }
    openProfiles.insert(profile)
    return true
  }

  public func deleteProfile(_ profile: EngineProfileID) async -> Bool {
    guard profile != .default, !keepsProfiles, !windowProfiles.values.contains(profile) else { return false }
    openProfiles.remove(profile)
    profileHistories[profile] = nil
    profileData[profile] = nil
    profileObjects[profile] = nil
    deletedProfiles.append(profile)
    return true
  }

  /// Test driver: answers every waiting `openProfile` of a held profile, which is not held any more.
  public func finishOpening(_ profile: EngineProfileID, succeeds: Bool = true) {
    heldProfiles.remove(profile)
    if succeeds { openProfiles.insert(profile) }
    for waiting in waitingProfiles.removeValue(forKey: profile) ?? [] { waiting.resume(returning: succeeds) }
  }

  /// How many `openProfile` calls of `profile` wait for `finishOpening`.
  public func waitingOpens(of profile: EngineProfileID) -> Int { waitingProfiles[profile]?.count ?? 0 }

  public func createWindow(host: any EngineWindowHosting, profile: EngineProfileID) -> EngineWindowID? {
    onClientCall?(.createWindow(profile))
    return openProfiles.contains(profile) ? insertWindow(host: host, profile: profile) : nil
  }

  /// The history the pages of `profile` are recorded in; nil while it is not open. A test may seed it.
  public func pageHistory(of profile: EngineProfileID) -> MemoryBrowsingHistory? {
    guard profile != .default else { return pageHistory }
    guard openProfiles.contains(profile) else { return nil }
    if let history = profileHistories[profile] { return history }
    let history = MemoryBrowsingHistory()
    profileHistories[profile] = history
    return history
  }

  public func browsingHistory(of profile: EngineProfileID) -> (any EngineBrowsingHistory)? {
    offersBrowsingHistory ? pageHistory(of: profile) : nil
  }

  public func profile(of window: EngineWindowID) -> EngineProfileID { windowProfiles[window] ?? .default }

  /// False for a tab or window the engine does not list, and for a window of another profile: a page keeps its own.
  public func canMoveTab(_ id: TabID, to window: EngineWindowID) -> Bool {
    guard let source = snapshots[id]?.window, windowIDs.contains(window) else { return false }
    return profile(of: source) == profile(of: window)
  }

  public func bringToFront(_ window: EngineWindowID) {
    onClientCall?(.bringToFront(window))
    guard windowIDs.contains(window) else { return }
    frontCalls.append(.front(window))
    backWindows.formUnion(windowsSharing(with: window))
    backWindows.remove(window)
  }

  public func sendToBack(_ window: EngineWindowID) {
    onClientCall?(.sendToBack(window))
    guard windowIDs.contains(window) else { return }
    frontCalls.append(.back(window))
    backWindows.insert(window)
  }

  /// Whether the engine window uses its host's real window; false for one at the back or gone.
  public func isInFront(_ window: EngineWindowID) -> Bool {
    windowIDs.contains(window) && !backWindows.contains(window)
  }

  /// The other engine windows of the same `NSWindow`. Only windows of different profiles share one, so with one profile
  /// no host is asked for its window: a stub host makes its window when it is first read.
  func windowsSharing(with window: EngineWindowID) -> Set<EngineWindowID> {
    guard windowProfiles.values.contains(where: { $0 != .default }), let mine = host(of: window) else { return [] }
    return Set(windowIDs.filter { $0 != window && host(of: $0)?.window === mine.window })
  }
}
