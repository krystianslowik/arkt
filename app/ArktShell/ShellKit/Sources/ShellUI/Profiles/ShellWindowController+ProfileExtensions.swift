import EngineAPI

/// The extensions of the profile a window shows (#610): its panel, Cmd-E and the command bar list, run and remove
/// those, and no others.
extension ShellWindowController {
  /// The profile that Manage Extension... shows in Settings: the current Space's.
  public var profileOfExtensions: EngineProfileID { engine.dataProfile(of: profileToSearch) }

  /// Nil while that profile is not open; the window has no page of it then.
  var shownExtensions: (any EngineExtensions)? { engine.extensions(of: profileOfExtensions) }

  /// Observes the extensions the window shows now, once.
  func followShownExtensions() {
    let shown = isClosed ? nil : shownExtensions
    guard shown !== observedExtensions else { return }
    observedExtensions = shown
    commandBarExtensionsCache = nil
    commandBarExtensionsObservation = shown?.observeExtensions { [weak self] event in
      if case .installedExtensionsChanged = event { self?.commandBarExtensionsCache = nil }
    }
  }

  /// The name of Default while there is another profile to tell it from; nil while Arkt shows no profiles.
  var defaultProfileToName: String? { engine.offersProfiles ? sidebar.defaultProfileToName : nil }

  /// The copies kept for Reopen Closed Tab of `profile`'s pages close, so nothing of it is left open: it is about to
  /// be deleted. Their closes stay on the stack and open the address.
  func closeParkedCopies(of profile: EngineProfileID) {
    let copies = parkedTabs.filter { engineProfile(ofTab: $0) == profile }
    copies.forEach { reopenStack.forget(parked: $0) }
    closeParked(Array(copies))
    if !isPrivateWindow, let slot = slots[profile], let window = slot.window,
       !engine.tabIDs.contains(where: { engine.snapshot(of: $0)?.window == window }) {
      slot.isClosingEmpty = true
      engine.closeWindow(window)
    }
  }
}

extension SidebarSource {
  var defaultProfileToName: String? { hasSeveralProfiles ? shownProfileName("default") : nil }
}
