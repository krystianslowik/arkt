import AppKit
import EngineAPI

/// The app's clearing of browsing data (#637): one `BrowsingDataClearer` for each profile, so each clears on its own
/// and says of itself how it ended.
@MainActor
public final class BrowsingDataClearers {
  public static let defaultProfile = EngineProfileID("default")

  /// What was cleared, or was being cleared when the app quit.
  public struct Cleared: Equatable {
    public var profile: EngineProfileID
    public var kinds: Set<ClearableData>
    /// Nil: all time.
    public var since: Date?
  }

  /// After each clearing that removed something, once the engine is done.
  public var onCleared: (@MainActor (Cleared) -> Void)?
  private let engine: any EngineClient
  private let note: RunningClearingNote
  private var clearers: [EngineProfileID: BrowsingDataClearer] = [:]

  public init(engine: any EngineClient, note: RunningClearingNote = .ephemeral()) {
    self.engine = engine
    self.note = note
  }

  /// The clearer of `profile`, the same each time; nil while the engine cannot clear it: every way in is hidden then.
  public func clearer(of profile: EngineProfileID = defaultProfile) -> BrowsingDataClearer? {
    guard let clearing = engine.dataClearing(of: profile) else { return nil }
    if let known = clearers[profile], known.isClearing || known.engine === clearing { return known }
    let clearer = BrowsingDataClearer(clearing, profile: profile, note: note)
    clearer.onCleared = { [weak self] in self?.onCleared?(Cleared(profile: profile, kinds: $0, since: $1)) }
    clearers[profile] = clearer
    return clearer
  }

  /// The engine profile that holds the data of `profile`: Default for one the engine does not keep apart.
  public func owner(of profile: EngineProfileID) -> EngineProfileID {
    engine.dataClearing(of: profile) == nil ? Self.defaultProfile : profile
  }

  /// For the launch, before any tab is restored: when a quit or a crash cut a clearing off, `forget` gets it, so what
  /// the app itself kept of it goes too. How far the engine came is not known; it is not started again. `forget`
  /// returns whether that is saved: if not, the next launch tries again.
  public func finishCutOff(_ forget: (Cleared) -> Bool) {
    for (profile, content) in note.all where clearers[profile]?.isClearing != true {
      let kinds = Set(content.kinds.compactMap(ClearableData.init(rawValue:)))
      if forget(Cleared(profile: profile, kinds: kinds, since: content.since)) { note[profile] = nil }
    }
  }
}

extension HistorySectionController {
  /// The link clears the profile shown; it stays hidden while the engine cannot clear.
  public func clearBrowsingData(with clearers: BrowsingDataClearers) {
    guard clearers.clearer() != nil else { return }
    clearBrowsingData = { window, profile in
      let id = profile.map { EngineProfileID($0.id) } ?? BrowsingDataClearers.defaultProfile
      clearers.clearer(of: id)?.showSheet(on: window, profileName: profile?.name)
    }
  }
}
