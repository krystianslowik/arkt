import AppKit
import EngineAPI

/// A row on screen whose profile is not open yet (#101).
struct ProfileWait {
  let node: NodeID
  /// Stands for the page that is not there, so its card shows the loading line (#649).
  let loading = TabID()
  /// The profile did not open: the card says so.
  var hasFailed = false
}

// MARK: - A profile that is not open yet (#101)

/// Default is always open, so nothing here runs with one profile. Another profile opens when its first page is shown:
/// until then the card is blank with the loading line, then the row is shown again if it is still the current one. When
/// it does not open, a notice offers to try again. The page never opens in another profile: it would have the wrong
/// sign-ins.
extension ShellWindowController {
  /// True when `node`'s profile is not open: the card waits for it, and nothing else is to be shown.
  func waitForProfile(of node: NodeID) -> Bool {
    let profile = engineProfile(of: node)
    guard !isOpen(profile) else {
      profileWait = nil
      return false
    }
    beginPageChange()
    defer { endPageChange() }
    showEmptySpace()
    profileWait = ProfileWait(node: node)
    pageLoading.refresh()
    guard openingProfiles.insert(profile).inserted else { return true }      // its answer shows this row too
    Task { [weak self, engine] in
      let didOpen = await engine.openProfile(profile)
      self?.profileAnswered(profile, didOpen: didOpen)
    }
    return true
  }

  private func profileAnswered(_ profile: EngineProfileID, didOpen: Bool) {
    openingProfiles.remove(profile)
    guard !isClosed, let wait = profileWait, engineProfile(of: wait.node) == profile,
          sidebarController.current == wait.node else { return }
    if didOpen, isOpen(profile) {
      activate(node: wait.node)
      return
    }
    profileWait?.hasFailed = true
    pageLoading.refresh()
    refreshEmptyPage()
    AXAnnouncement.post(PageNoticeView.title(of: profileFailure(of: wait)), priority: .medium)
  }

  func profileFailure(of wait: ProfileWait) -> PageNoticeView.Kind {
    .profileFailed(name: sidebar.shownProfileName(engineProfile(of: wait.node).rawValue))
  }

  /// The row that waits is gone.
  func dropProfileWaitOfRemovedRow() {
    guard let wait = profileWait, sidebar.node(wait.node) == nil else { return }
    profileWait = nil
    pageLoading.refresh()
    refreshEmptyPage()
  }
}
