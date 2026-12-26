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

  /// The slot whose pages are on screen. Default's is made with the window.
  var frontSlot: EngineWindowSlot { slot(of: frontProfile) }

  /// The engine window this shell window shows; nil before its first page and after the engine closed it.
  public var engineWindow: EngineWindowID? { frontSlot.window }

  var tabObservation: EngineObservation? {
    get { frontSlot.tabObservation }
    set { frontSlot.tabObservation = newValue }
  }

  var engineActiveTab: TabID? {
    get { frontSlot.activeTab }
    set { frontSlot.activeTab = newValue }
  }
}
