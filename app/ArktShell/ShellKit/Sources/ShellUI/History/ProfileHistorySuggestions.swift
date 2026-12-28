import EngineAPI

/// The History group's pages for each profile (#101, contract rule 42): one `HistorySuggestions` per open profile, made
/// when a command bar first asks for it. What a deleted profile had is dropped at the next question.
@MainActor
public final class ProfileHistorySuggestions {
  private let engine: any EngineClient
  private(set) var byProfile: [EngineProfileID: HistorySuggestions] = [:]

  /// Nil for an engine without a history to read (#631). Default's is read at once, so the first bar has it.
  public init?(engine: any EngineClient) {
    guard engine.browsingHistory != nil else { return nil }
    self.engine = engine
    _ = current(in: .default)
  }

  /// The pages of `profile`, best first; none while it is not open.
  public func current(in profile: EngineProfileID) -> [CommandBarResults.HistoryVisit] {
    byProfile = byProfile.filter { engine.browsingHistory(of: $0.key) === $0.value.history }
    if byProfile[profile] == nil, let history = engine.browsingHistory(of: profile) {
      byProfile[profile] = HistorySuggestions(history: history)
    }
    return byProfile[profile]?.current() ?? []
  }
}

extension ShellWindowSet {
  /// The profile of the Space in front: the most recent regular window's.
  public var profileInFront: EngineProfileID { primaryRegular?.frontProfile ?? .default }
}

extension ShellWindowController {
  /// The command bar suggests pages from the history of this window's profile (#993).
  public func suggestHistory(from suggestions: ProfileHistorySuggestions) {
    commandBar.historyProvider = { [weak self] in self.map { suggestions.current(in: $0.profileToSearch) } ?? [] }
  }

  /// The profile whose history and bookmarks the command bar searches: the current Space's. The engine is asked about
  /// an Incognito window: one it opened itself keeps Default's slot.
  var profileToSearch: EngineProfileID {
    guard sidebarController.presentation == .incognito, let engineWindow else { return frontProfile }
    return engine.profile(of: engineWindow)
  }
}
