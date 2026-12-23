import AppKit

/// What a hover resync reads from AppKit and the window server. Tests inject their own, so they depend neither on
/// the real pointer nor on which window is key or on screen.
@MainActor
struct HoverPointerLookup {
  /// Whether the window is on screen at all.
  var isVisible: (NSWindow) -> Bool
  /// The pointer in screen coordinates.
  var mouseLocation: () -> NSPoint
  /// The number of the frontmost window a click at a screen point would hit (a window-server query).
  var windowNumber: (NSPoint) -> Int

  static var system: HoverPointerLookup {
    HoverPointerLookup(isVisible: { $0.isVisible },
                       mouseLocation: { NSEvent.mouseLocation },
                       windowNumber: { NSWindow.windowNumber(at: $0, belowWindowWithWindowNumber: 0) })
  }

  /// The pointer in `window` coordinates; nil when another window (a child panel such as the command bar, or another
  /// app's window) is frontmost under it.
  func pointer(in window: NSWindow) -> NSPoint? {
    let screen = mouseLocation()
    guard windowNumber(screen) == window.windowNumber else { return nil }
    return window.convertPoint(fromScreen: screen)
  }
}

/// A view that hosts hover rows or tiles (the sidebar outline, the Favorites grid) and resyncs all of them from one
/// pointer lookup.
@MainActor
protocol HoverResyncHost: AnyObject {
  func setNeedsHoverResync()
}

extension NSView {
  /// A row or tile scrolled, shifted or reused under a still pointer gets no enter or exit event. Tracking areas are
  /// updated after all of those, so the row then asks the host it sits in to read the pointer again.
  func setNeedsHoverResyncInHost() {
    var view = superview
    while let current = view {
      if let host = current as? HoverResyncHost {
        host.setNeedsHoverResync()
        return
      }
      view = current.superview
    }
  }
}

/// Coalesces the resync requests of one host (every row asks on a scroll) into one pointer lookup on the next
/// main-queue turn. Tracking areas are active always, so hover shows in background windows too: the resync runs in
/// any visible window, key or not, and treats a pointer under another window as outside.
@MainActor
final class HoverResyncScheduler {
  var lookup = HoverPointerLookup.system
  /// Runs a coalesced resync on the next main-queue turn; tests run it by hand. Replacing it drops a turn the old
  /// one still holds, so the next request goes through the new one.
  var enqueue: @MainActor (@escaping @MainActor () -> Void) -> Void = HoverResyncScheduler.nextMainQueueTurn {
    didSet {
      generation += 1
      isScheduled = false
    }
  }
  /// How long the host's layout must have been still before `setNeededOnceStill` reads the pointer.
  static let stillness: TimeInterval = 0.1
  /// Runs work once `stillness` has passed; tests run it by hand. Replacing it drops a wait the old one still holds.
  var enqueueWhenStill: @MainActor (@escaping @MainActor () -> Void) -> Void = HoverResyncScheduler.afterStillness {
    didSet { stopWaitingForStillness() }
  }
  /// The host is moving: its rows' own requests can wait for the read that follows.
  private(set) var isWaitingForStillness = false
  private var stillnessGeneration = 0
  private weak var view: NSView?
  private let sync: (NSPoint?) -> Void
  private var isScheduled = false
  private var generation = 0
  private weak var requestedWindow: NSWindow?

  /// `sync` receives the pointer in window coordinates (nil: the pointer is not over this window) and updates every
  /// hover row or tile of the host.
  init(view: NSView, sync: @escaping (NSPoint?) -> Void) {
    self.view = view
    self.sync = sync
  }

  func setNeeded() {
    guard let window = view?.window else { return }
    requestedWindow = window
    if deferDuringPaging() { return }
    guard !isScheduled else { return }
    isScheduled = true
    let generation = generation
    enqueue { [weak self] in
      guard let self, generation == self.generation else { return }
      self.isScheduled = false
      guard self.view?.window === self.requestedWindow else { return }
      self.resyncNow()
    }
  }

  /// For what can repeat every frame (a scroll, a live resize): one read after the last request, not one per frame.
  /// The window-server query in a read can take most of a 120 Hz frame (#1015).
  func setNeededOnceStill() {
    guard view?.window != nil else { return }
    isWaitingForStillness = true
    stillnessGeneration += 1
    let generation = stillnessGeneration
    enqueueWhenStill { [weak self] in
      guard let self, generation == self.stillnessGeneration else { return }
      self.isWaitingForStillness = false
      self.setNeeded()
    }
  }

  private func stopWaitingForStillness() {
    stillnessGeneration += 1
    isWaitingForStillness = false
  }

  private static func afterStillness(_ work: @escaping @MainActor () -> Void) {
    DispatchQueue.main.asyncAfter(deadline: .now() + stillness) { work() }
  }

  private static func nextMainQueueTurn(_ work: @escaping @MainActor () -> Void) {
    DispatchQueue.main.async { work() }
  }

  /// A pending request belongs to its original window and sidebar, not a later attachment.
  func cancel() {
    generation += 1
    isScheduled = false
    requestedWindow = nil
    stopWaitingForStillness()
  }

  func flushDeferred(in pager: SpacePagerView) {
    guard let window = requestedWindow, view?.window === window else { return }
    var ancestor = view?.superview
    while let current = ancestor {
      if let sidebar = current as? SidebarContainerView {
        if sidebar.pager === pager { setNeeded() }
        return
      }
      ancestor = current.superview
    }
  }

  private func deferDuringPaging() -> Bool {
    var ancestor = view?.superview
    while let current = ancestor {
      if let sidebar = current as? SidebarContainerView {
        return sidebar.pager.deferHoverResync(self)
      }
      ancestor = current.superview
    }
    return false
  }

  /// Reads the pointer once and syncs the host; does nothing when the host is not in a visible window. A hidden host
  /// (a Space page beside the shown one) has the pointer over none of its rows, wherever its frame lies: they are
  /// cleared without a query, and it asks again when it is shown.
  func resyncNow() {
    guard let window = view?.window, lookup.isVisible(window) else { return }
    requestedWindow = window
    if deferDuringPaging() { return }
    sync(view?.isHiddenOrHasHiddenAncestor == true ? nil : lookup.pointer(in: window))
  }
}
