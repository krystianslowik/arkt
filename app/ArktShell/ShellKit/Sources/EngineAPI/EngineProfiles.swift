import Foundation

// MARK: - Profiles (#101, #610)

extension EngineProfileID {
  /// The profile that always exists and is always open.
  public static let `default` = EngineProfileID("default")
}

/// The answers of an engine with one profile: Default is open, no other can be, and every window is in front.
extension EngineClient {
  public func isProfileOpen(_ profile: EngineProfileID) -> Bool { profile == .default }

  public func openProfile(_ profile: EngineProfileID) async -> Bool { isProfileOpen(profile) }

  public func createWindow(host: any EngineWindowHosting, profile: EngineProfileID) -> EngineWindowID? {
    profile == .default ? createWindow(host: host) : nil
  }

  public var offersProfiles: Bool { false }

  public func deleteProfile(_ profile: EngineProfileID) async -> Bool { false }

  public func profile(of window: EngineWindowID) -> EngineProfileID { .default }

  public func browsingHistory(of profile: EngineProfileID) -> (any EngineBrowsingHistory)? {
    profile == .default ? browsingHistory : nil
  }

  public func canMoveTab(_ id: TabID, to window: EngineWindowID) -> Bool { true }

  public func bringToFront(_ window: EngineWindowID) {}

  public func sendToBack(_ window: EngineWindowID) {}
}
