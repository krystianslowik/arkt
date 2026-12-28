import EngineAPI
import Foundation

/// The profiles that Settings > Extensions, its shortcuts and Sites can show (#610), with what each of them has.
@MainActor
public struct SettingsDataProfiles {
  /// The profiles in the order of Spaces and Profiles, Default first. With less than two there is nothing to choose.
  public var all: () -> [HistoryProfile]
  /// The profile of the Space in front.
  public var front: () -> EngineProfileID
  public var isOpen: (EngineProfileID) -> Bool
  /// False when it does not open.
  public var open: (EngineProfileID) async -> Bool
  public var extensions: (EngineProfileID) -> (any EngineExtensions)?
  public var siteSettings: (EngineProfileID) -> (any EngineSiteSettings)?
  /// Whether a Space has the profile: only there a page of it can open.
  public var hasSpace: (EngineProfileID) -> Bool
  /// Opens a page in a Space of the profile.
  public var openPage: (URL, EngineProfileID) -> Void
  /// Brings a Space of the profile to the front, for a page the engine opens itself in its last active window. The
  /// engine window there; nil when the Space has none yet.
  public var showSpace: (EngineProfileID) -> EngineWindowID?
  /// Calls the handler after `all` may have changed.
  public var observe: (@escaping @MainActor () -> Void) -> SidebarObservation

  public init(all: @escaping () -> [HistoryProfile], front: @escaping () -> EngineProfileID,
              isOpen: @escaping (EngineProfileID) -> Bool, open: @escaping (EngineProfileID) async -> Bool,
              extensions: @escaping (EngineProfileID) -> (any EngineExtensions)?,
              siteSettings: @escaping (EngineProfileID) -> (any EngineSiteSettings)?,
              hasSpace: @escaping (EngineProfileID) -> Bool, openPage: @escaping (URL, EngineProfileID) -> Void,
              showSpace: @escaping (EngineProfileID) -> EngineWindowID?,
              observe: @escaping (@escaping @MainActor () -> Void) -> SidebarObservation) {
    self.all = all; self.front = front; self.isOpen = isOpen; self.open = open; self.extensions = extensions
    self.siteSettings = siteSettings; self.hasSpace = hasSpace; self.openPage = openPage; self.showSpace = showSpace
    self.observe = observe
  }
}

/// The profile chosen in Settings: one for the three places, from the time the window opens until it closes.
struct SettingsProfileChoice {
  /// The profiles to choose from as they were drawn; empty while there is nothing to choose.
  var profiles: [HistoryProfile] = []
  var chosen = EngineProfileID.default
  /// The opening under way; another choice forgets it.
  var opening: UUID?
  var observation: SidebarObservation?

  var name: String { profiles.first { $0.id == chosen }?.name ?? "" }
}
