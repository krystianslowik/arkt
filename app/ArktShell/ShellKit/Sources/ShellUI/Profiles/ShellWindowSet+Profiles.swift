import AppKit
import EngineAPI

/// What the profiles in Settings ask the windows for (#611).
extension ShellWindowSet {
  /// The profiles that a Little Arkt window shows a page of.
  public var littleArktProfiles: Set<String> { Set(littleArkts.map(\.profile.rawValue)) }

  /// The same for a page that opens, where nothing was to move.
  func openProfile(_ profile: EngineProfileID, onFailure: @escaping @MainActor () -> Void,
                   then body: @escaping @MainActor () -> Void) {
    let name = sidebar.toastProfileName(profile.rawValue)
    profileMover.open(profile, onFailure: { [weak self] in
      self?.primaryRegular?.toasts.show(Toast(text: "The \(name) profile didn't open", kind: .error))
      onFailure()
    }, then: body)
  }

  /// Opens `profile`, then runs `body`; an error toast when it does not open, so nothing moved.
  func openProfile(_ profile: EngineProfileID, then body: @escaping @MainActor () -> Void) {
    let name = sidebar.toastProfileName(profile.rawValue)
    profileMover.open(profile, onFailure: { [weak self] in
      self?.primaryRegular?.toasts.show(Toast(text: ProfileMover.failure(of: name), kind: .error))
    }, then: body)
  }

  /// Before the page of `little` goes to `space` (nil: the one Open in names): when that Space has another profile, the
  /// page opens again there, so the same question as for a move in the sidebar comes first, and the profile opens. The
  /// page then goes to the Space it was asked about, whatever a window shows by then. With one profile the page finds
  /// its Space when it lands, as ever.
  func prepareOpenIn(_ space: SpaceID?, from little: LittleArktWindowController,
                     go: @escaping @MainActor (SpaceID?) -> Void) {
    guard let target = space.flatMap({ sidebar.space($0) }) ?? openInSpace() else { return go(space) }
    guard target.profile != little.profile.rawValue else { return go(engine.offersProfiles ? target.id : space) }
    profileMover.movePage(to: target, on: little.window) { go(target.id) }
  }

  /// Opens `profile` to read its data, as the Library's History does (#631). It is not deleted meanwhile; false when it
  /// does not open, is being deleted or is gone.
  public func openProfile(_ profile: EngineProfileID) async -> Bool { await profileMover.open(profile) }

  // MARK: Deleting a profile

  /// The profiles the engine is deleting now.
  public var profilesBeingDeleted: Set<String> { Set(profileMover.leaving.map(\.rawValue)) }

  /// Until `endDeleting`, nothing opens `profile` or takes it for a Space. False while something waits for it to open,
  /// or while it is being deleted already.
  public func beginDeleting(_ profile: String) -> Bool {
    let id = EngineProfileID(profile)
    guard profileMover.beginDeleting(id) else { return false }
    for controller in controllers { controller.closeParkedCopies(of: id) }
    return true
  }

  public func endDeleting(_ profile: String) { profileMover.endDeleting(EngineProfileID(profile)) }

  /// Gives `space` another profile, after the question on `window` when it has something to ask. `done` is called once,
  /// with the text of a failure.
  public func changeProfile(of space: SpaceID, to profile: String, on window: NSWindow?,
                            done: @escaping @MainActor (_ failure: String?) -> Void) {
    profileMover.changeProfile(of: space, to: profile, on: window) { change in
      if case .failed(let text) = change { done(text) } else { done(nil) }
    }
  }
}
