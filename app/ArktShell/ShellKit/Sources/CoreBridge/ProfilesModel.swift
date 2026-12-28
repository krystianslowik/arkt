import AppKit
import Archive
import EngineAPI
import ShellUI
import SidebarModel

/// The profiles of Settings > Spaces and Profiles (#611): the sidebar has their names and Spaces, the archive settings
/// their times, the engine their data. Nothing shows while the engine offers only Default (#101).
@MainActor
public final class ProfilesModel: SettingsProfiles {
  private let source: ModelSidebarSource
  private let archive: ArchiveCoordinator
  private let times: ArchiveSettingsModel
  private let engine: any EngineClient
  private let windows: ShellWindowSet

  public init(source: ModelSidebarSource, archive: ArchiveCoordinator, times: ArchiveSettingsModel,
              engine: any EngineClient, windows: ShellWindowSet) {
    self.source = source
    self.archive = archive
    self.times = times
    self.engine = engine
    self.windows = windows
    archive.keepsProfilesApart = { [weak engine] in engine?.offersProfiles ?? false }
    times.resetsEveryProfile = { [weak engine] in engine?.offersProfiles ?? false }
  }

  public var isOffered: Bool { engine.offersProfiles }

  public var profiles: [SettingsProfile] {
    let inLittleArkt = windows.littleArktProfiles
    let downloading = Set(downloads?.downloads.filter(\.state.isActive).map(\.profile.rawValue) ?? [])
    let leaving = windows.profilesBeingDeleted                  // no Space can take them any more
    let known = source.sidebar.profiles.filter { !leaving.contains($0.id) }
    return (known.filter { $0.id == Profile.defaultID } + known.filter { $0.id != Profile.defaultID }).map {
      SettingsProfile(id: $0.id, name: $0.name, color: $0.color,
                      archiveAfter: times.settings.tabThreshold(forProfile: $0.id).settingsTitle,
                      favorites: source.children(of: .favorites(profile: $0.id)).count,
                      isInLittleArkt: inLittleArkt.contains($0.id), isDownloading: downloading.contains($0.id))
    }
  }

  /// The profiles for the Library's History (#631); none to choose while the engine offers only Default. What is
  /// deleted there leaves the profile's back and forward lists in `lists` too (#612).
  public func forHistory(lists: TabHistoryKeeper? = nil) -> HistoryProfiles {
    HistoryProfiles(
      all: { [weak self] in
        guard let self, self.isOffered else { return [] }
        return self.profiles.map { HistoryProfile(id: EngineProfileID($0.id), name: $0.name) }
      },
      front: { [weak windows] in windows?.profileInFront ?? .default },
      history: { [engine, weak windows] profile in
        guard await windows?.openProfile(profile) == true,
              let history = engine.browsingHistory(of: profile) else { return nil }
        return lists.map { ListForgettingHistory(history, keeper: $0, profile: profile.rawValue) } ?? history
      },
      observe: { [source] handler in source.observeProfiles(handler) })
  }

  /// The profiles for Settings > Extensions, its shortcuts and Sites (#610); none to choose while the engine offers
  /// only Default.
  public func forSettings() -> SettingsDataProfiles {
    let lists = forHistory()
    return SettingsDataProfiles(
      all: lists.all, front: lists.front,
      isOpen: { [engine] in $0 == .default || engine.isProfileOpen($0) },
      open: { [weak windows] in await windows?.openProfile($0) ?? false },
      extensions: { [engine] in engine.extensions(of: $0) },
      siteSettings: { [engine] in engine.siteSettings(of: $0) },
      hasSpace: { [source] profile in
        source.spaceOrder.contains { source.space($0)?.profile == profile.rawValue }
      },
      openPage: { [weak windows] in windows?.openInBrowserTab($0, of: $1) },
      showSpace: { [weak windows] in windows?.showSpace(of: $0) }, observe: lists.observe)
  }

  private var downloads: (any EngineDownloads)? { engine as? any EngineDownloads }

  /// Asks the sidebar itself, on a copy, so there is one rule.
  public func nameProblem(_ name: String, for id: String?) -> ProfileNameProblem? {
    var copy = source.sidebar
    do {
      if let id { try copy.renameProfile(id, to: name) } else { try copy.addProfile(name: name) }
      return nil
    } catch ProfileError.nameTaken(let holder) {
      return .taken(copy.profile(holder)?.name ?? name)
    } catch {
      return .empty
    }
  }

  public func add(name: String) -> String? { try? source.mutate { try $0.addProfile(name: name) } }

  public func rename(_ id: String, to name: String) { _ = try? source.mutate { try $0.renameProfile(id, to: name) } }

  public func setArchiveAfter(_ title: String, of id: String, everyProfile: Bool) {
    guard let time = AutoArchiveThreshold(settingsTitle: title) else { return }
    times.setTabThreshold(time, of: id, scope: everyProfile ? .allProfiles : .thisProfile)
  }

  public func setProfile(of space: SpaceID, to id: String, on window: NSWindow?,
                         done: @escaping @MainActor (_ failure: String?) -> Void) {
    windows.changeProfile(of: space, to: id, on: window, done: done)
  }

  /// The engine first: when it fails, the profile and its data are as before. Only Reopen Closed Tab has let go of the
  /// pages it kept for it by then, so those tabs come back without their back and forward lists: such a page keeps a
  /// window of the profile open, and the engine deletes none that has one. After it the profile is empty, so a quit in between loses
  /// nothing more. False at once while a change waits for the profile to open.
  public func delete(_ id: String) -> Task<Bool, Never> {
    guard (try? source.sidebar.checkRemovable(id)) != nil, windows.beginDeleting(id) else { return Task { false } }
    return Task { [self] in
      defer { windows.endDeleting(id) }
      guard await engine.deleteProfile(EngineProfileID(id)) else { return false }
      windows.profileDeleted(id)
      guard (try? archive.removeProfile(id)) != nil else { return false }
      times.removeProfile(id)
      return true
    }
  }

  public func observe(_ handler: @escaping @MainActor () -> Void) -> SidebarObservation {
    let changes = source.observe { _ in handler() }
    let loads = downloads?.observeDownloads { _ in handler() }
    return SidebarObservation {
      changes.cancel()
      loads?.cancel()
    }
  }
}
