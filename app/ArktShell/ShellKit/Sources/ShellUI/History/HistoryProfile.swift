import EngineAPI

/// A profile whose history the Library can show (#101).
public struct HistoryProfile: Equatable, Sendable, Identifiable {
  public var id: EngineProfileID
  public var name: String

  public init(id: EngineProfileID, name: String) {
    self.id = id; self.name = name
  }
}

/// Where the History section gets the profiles from.
@MainActor
public struct HistoryProfiles {
  /// The profiles in the order of Settings, Default first. With less than two there is nothing to choose.
  public var all: () -> [HistoryProfile]
  /// The profile of the Space in front.
  public var front: () -> EngineProfileID
  /// The history of a profile, which is opened for it; nil when it could not be.
  public var history: (EngineProfileID) async -> (any EngineBrowsingHistory)?
  /// Calls the handler after `all` may have changed.
  public var observe: (@escaping @MainActor () -> Void) -> SidebarObservation

  public init(all: @escaping () -> [HistoryProfile], front: @escaping () -> EngineProfileID,
              history: @escaping (EngineProfileID) async -> (any EngineBrowsingHistory)?,
              observe: @escaping (@escaping @MainActor () -> Void) -> SidebarObservation) {
    self.all = all; self.front = front; self.history = history; self.observe = observe
  }
}
