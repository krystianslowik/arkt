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
    Task { [weak self, engine, profileMover] in          // the profile is open for all, also when this window is gone
      let didOpen = await engine.openProfile(profile)
      if didOpen { profileMover.didOpen(profile) }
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

// MARK: - Closing with engine windows of several profiles (#101)

/// The shell closes one engine window after the other. The ones that will ask go first, the one in front first in each
/// group: a Stay cannot bring back pages that have closed. The next one is asked when the one before is gone; a Stay
/// ends the close (`.closeCancelled`), and the pages that are gone load again when their rows are selected.
extension ShellWindowController {
  var nextEngineWindowToClose: EngineWindowSlot? {
    func order(_ slot: EngineWindowSlot) -> (Int, Int, String) {
      (pageHoldingClose(in: slot) == nil ? 1 : 0, slot === frontSlot ? 0 : 1, slot.profile.rawValue)
    }
    return slots.values.filter { $0.window != nil && $0.host.onCloseRequested != nil }.min { order($0) < order($1) }
  }

  func closeNextEngineWindow() {
    guard isWindowCloseRequested, let slot = nextEngineWindowToClose else { return }
    // The question lies over its page, so a page at the back comes forward before it is asked.
    if slot !== frontSlot, let tab = pageHoldingClose(in: slot), let node = nodeByTab[tab] { activate(node: node) }
    let pages = tabsByNode.values.filter { self.slot(ofTab: $0) === slot }
    slot.host.onCloseRequested?()
    markHeldCloses(pages)
  }

  /// A page of `slot` whose close would ask.
  private func pageHoldingClose(in slot: EngineWindowSlot) -> TabID? {
    guard let window = slot.window else { return nil }
    let holding = engine.tabIDs.filter {
      guard let snapshot = engine.snapshot(of: $0), snapshot.window == window else { return false }
      return snapshot.mayAskBeforeClosing
    }
    return holding.first { nodeByTab[$0] != nil } ?? holding.first
  }

  /// A leave-site question of a page at the back, as at a quit, where the engine asks in its own order: the page comes
  /// forward, as the question lies over it.
  func showForLeaveSite(_ dialog: JavaScriptDialog, in slot: EngineWindowSlot) {
    guard dialog.kind == .beforeUnload, slot !== frontSlot, let node = nodeByTab[dialog.tab] else { return }
    activate(node: node)
  }
}

// MARK: - Moves to another profile (#101)

extension ShellWindowController {
  /// Runs `write`, which moves `nodes` to `location`: at once when they keep their profile, else after the question.
  func movingAcrossProfiles(_ nodes: [NodeID], to location: SidebarLocation,
                            write: @escaping @MainActor () -> Bool) -> Bool {
    profileMover.move(nodes, to: location, on: window,
                      onError: { [weak self] text in self?.toasts.show(Toast(text: text, kind: .error)) },
                      write: write) ?? write()
  }
}
