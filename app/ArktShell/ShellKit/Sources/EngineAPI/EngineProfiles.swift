import Foundation

// MARK: - Profiles (#101, #610)

extension EngineProfileID {
  /// The profile that always exists and is always open.
  public static let `default` = EngineProfileID("default")
}

/// The answers of an engine with one profile: Default is open, no other can be, and every window is in front.
extension EngineClient {
  /// The engine profile that has the data of the sidebar's `profile`: Default for every one while the engine has no
  /// other (#101).
  public func dataProfile(of profile: EngineProfileID) -> EngineProfileID { offersProfiles ? profile : .default }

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

  public func extensions(of profile: EngineProfileID) -> (any EngineExtensions)? {
    profile == .default ? self as? any EngineExtensions : nil
  }

  public func siteSettings(of profile: EngineProfileID) -> (any EngineSiteSettings)? {
    profile == .default ? siteSettings : nil
  }

  public func canMoveTab(_ id: TabID, to window: EngineWindowID) -> Bool { true }

  public func bringToFront(_ window: EngineWindowID) {}

  public func sendToBack(_ window: EngineWindowID) {}
}
