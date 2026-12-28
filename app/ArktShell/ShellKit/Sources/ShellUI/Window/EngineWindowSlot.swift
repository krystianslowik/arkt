import EngineAPI

/// One engine window of a shell window, for the pages of one profile (#101). A window has a slot per profile it has
/// shown; the slot in front is the one whose pages are on screen. The host is made with the slot and stays: an engine
/// window made later, after the first one closed, gets the same one.
@MainActor
final class EngineWindowSlot {
  let profile: EngineProfileID
  /// What the engine sees of the shell window. One per slot, as the engine sets its command and close seams on it.
  let host: ShellEngineHost
  /// Created on the slot's first page or adopted from a host provider; nil again once the engine reports it closed.
  var window: EngineWindowID?
  /// The last requested or accepted engine selection, also captured when an empty Space supersedes queued events.
  var activeTab: TabID?
  /// Events of the engine window's tabs (`observe(window:)`) and of the engine window itself.
  var tabObservation: EngineObservation?
  var windowObservation: EngineObservation?
  /// The site that has the screen or the pointer in this engine window (#613, #626); shown while the slot is in front.
  var exclusiveAccess: ExclusiveAccess?

  /// The shell closes this engine window because nothing is in it: the browser window stays.
  var isClosingEmpty = false

  init(profile: EngineProfileID, host: ShellEngineHost) {
    self.profile = profile
    self.host = host
  }

  /// The engine window is gone; the host stays for the next one.
  func engineWindowClosed() {
    window = nil
    activeTab = nil
    tabObservation = nil
    windowObservation = nil
    exclusiveAccess = nil
    isClosingEmpty = false
  }
}

extension ShellWindowController {
  /// The slot of `profile`, made on first use.
  func slot(of profile: EngineProfileID) -> EngineWindowSlot {
    if let slot = slots[profile] { return slot }
    let host = ShellEngineHost(window: engineHost.window, cardView: engineHost.cardView)
    host.controller = self
    let slot = EngineWindowSlot(profile: profile, host: host)
    slots[profile] = slot
    return slot
  }

  /// The current Space has another profile (#101): that profile's engine window comes to the front before its page is
  /// shown, so commands, extensions and Escape reach it and not the old one. Without one yet the old one goes back;
  /// the one its first page makes is then in front by itself.
  func followProfile() {
    let profile = EngineProfileID(sidebarController.profile)
    guard profile != frontProfile else { return }
    extensionsPanel?.endCycle()
    extensionsPanel?.closeRemoveSheet()
    extensionsPanel?.hide(keyboard: false)
    let old = frontSlot.window, access = frontSlot.exclusiveAccess
    frontProfile = profile
    if frontSlot.exclusiveAccess != access { fullScreen.accessChanged(frontSlot.exclusiveAccess) }
    (window as? ShellWindow)?.commandHost = frontSlot.host
    if let window = frontSlot.window {
      engine.bringToFront(window)
    } else if let old {
      engine.sendToBack(old)
    }
    refreshExtensions()
    commandBar.searchOtherBookmarks()
  }

  /// The slot whose pages are on screen. Default's is made with the window.
  var frontSlot: EngineWindowSlot { slot(of: frontProfile) }

  /// The engine window this shell window shows; nil before its first page and after the engine closed it.
  public var engineWindow: EngineWindowID? { frontSlot.window }

  /// Every engine window of this window, the one in front first.
  var engineWindows: [EngineWindowID] {
    ([frontSlot] + slots.values.filter { $0 !== frontSlot }).compactMap(\.window)
  }

  /// The slot whose engine window has `tab`; for a page that is still in another window (Little Arkt's Open in), its
  /// row's.
  func slot(ofTab tab: TabID) -> EngineWindowSlot {
    guard slots.count > 1 else { return frontSlot }
    let window = engine.snapshot(of: tab)?.window
    if let window, let slot = slots.values.first(where: { $0.window == window }) { return slot }
    return nodeByTab[tab].map { slot(of: engineProfile(of: $0)) } ?? frontSlot
  }

  /// Whether a row of this window has its page in `slot`.
  func hasPages(in slot: EngineWindowSlot) -> Bool { tabsByNode.values.contains { self.slot(ofTab: $0) === slot } }

  /// The slot whose host is `host`.
  func slot(with host: any EngineWindowHosting) -> EngineWindowSlot? { slots.values.first { $0.host === host } }

  /// The profile whose pages `node` opens: its Space's, or its Favorites'.
  func engineProfile(of node: NodeID) -> EngineProfileID {
    sidebar.profile(of: node).map { EngineProfileID($0) } ?? .default
  }

  /// Whether `tab`, the page of `node`, is in the profile of its row; true when the engine does not say, so that no
  /// good page is given up. Not asked while the window has only Default.
  func hasPageOfItsProfile(_ node: NodeID, _ tab: TabID) -> Bool {
    let profile = engineProfile(of: node)
    if isPrivateWindow || profile == .default && slots.count < 2 { return true }
    return engineProfile(ofTab: tab).map { $0 == profile } ?? true
  }

  /// Whether `profile` can have pages now. Default always can.
  func isOpen(_ profile: EngineProfileID) -> Bool { profile == .default || engine.isProfileOpen(profile) }

  /// The profile whose engine window has `tab`, in any window; nil when the engine names no window for it.
  func engineProfile(ofTab tab: TabID) -> EngineProfileID? {
    engine.snapshot(of: tab)?.window.map { engine.profile(of: $0) }
  }

  var tabObservation: EngineObservation? {
    get { frontSlot.tabObservation }
    set { frontSlot.tabObservation = newValue }
  }

  var engineActiveTab: TabID? {
    get { frontSlot.activeTab }
    set { frontSlot.activeTab = newValue }
  }
}
