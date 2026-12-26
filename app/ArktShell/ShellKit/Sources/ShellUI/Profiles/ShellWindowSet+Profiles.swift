import AppKit

/// What the profiles in Settings ask the windows for (#611).
extension ShellWindowSet {
  /// The profiles that a Little Arkt window shows a page of.
  public var littleArktProfiles: Set<String> { Set(littleArkts.map(\.profile.rawValue)) }

  /// Gives `space` another profile, after the question on `window` when it has something to ask. `done` is called once,
  /// with the text of a failure.
  public func changeProfile(of space: SpaceID, to profile: String, on window: NSWindow?,
                            done: @escaping @MainActor (_ failure: String?) -> Void) {
    profileMover.changeProfile(of: space, to: profile, on: window) { change in
      if case .failed(let text) = change { done(text) } else { done(nil) }
    }
  }
}
