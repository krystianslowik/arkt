import AppKit
import EngineAPI

/// What the profiles in Settings ask the windows for (#611).
extension ShellWindowSet {
  /// The profiles that a Little Arkt window shows a page of.
  public var littleArktProfiles: Set<String> { Set(littleArkts.map(\.profile.rawValue)) }

  /// Opens `profile`, then runs `body`; an error toast when it does not open.
  func openProfile(_ profile: EngineProfileID, then body: @escaping @MainActor () -> Void) {
    let name = sidebar.shownProfileName(profile.rawValue)
    profileMover.open(profile, onFailure: { [weak self] in
      self?.primaryRegular?.toasts.show(Toast(text: ProfileMover.failure(of: name), kind: .error))
    }, then: body)
  }

  /// Before the page of `little` goes to `space` (nil: the one Open in names): when that Space has another profile, the
  /// page opens again there, so the same question as for a move in the sidebar comes first, and the profile opens.
  func prepareOpenIn(_ space: SpaceID?, from little: LittleArktWindowController, go: @escaping @MainActor () -> Void) {
    let target: @MainActor () -> SidebarSpaceInfo? = { [weak self] in
      space.flatMap { self?.sidebar.space($0) } ?? self?.primaryRegular?.littleArktTargetSpace
    }
    guard let asked = target(), asked.profile != little.profile.rawValue else { return go() }
    profileMover.movePage(to: asked.title, profile: asked.profile, on: little.window) {
      guard let now = target(), now.id == asked.id, now.profile == asked.profile else { return false }
      go()
      return true
    }
  }

  /// Gives `space` another profile, after the question on `window` when it has something to ask. `done` is called once,
  /// with the text of a failure.
  public func changeProfile(of space: SpaceID, to profile: String, on window: NSWindow?,
                            done: @escaping @MainActor (_ failure: String?) -> Void) {
    profileMover.changeProfile(of: space, to: profile, on: window) { change in
      if case .failed(let text) = change { done(text) } else { done(nil) }
    }
  }
}
