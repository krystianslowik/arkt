import EngineAPI

/// Full screen without a screen (#613, #626): records what it is asked. Tests give it to an engine's `fullScreen`; no
/// engine has one by itself. Made with an engine it also leaves, a turn later as Chromium does; without one it stands
/// for an engine that does not answer.
@MainActor
public final class InMemoryFullScreen: EngineFullScreen {
  /// The windows `exitFullScreen(in:)` was called for.
  public private(set) var exits: [EngineWindowID] = []
  /// A broken engine, for the contract's own test.
  var leavesInsideTheCall = false
  private weak var engine: InMemoryEngine?
  private var held: Set<EngineWindowID> = []

  public init(of engine: InMemoryEngine? = nil) { self.engine = engine }

  /// Test driver: the page of `tab` takes the screen.
  public func enter(_ tab: TabID) {
    guard let engine, let snapshot = engine.snapshot(of: tab), let window = snapshot.window else { return }
    held.insert(window)
    engine.setExclusiveAccess(ExclusiveAccess(.page, tab: tab, host: snapshot.url?.host()), in: window)
  }

  public func exitFullScreen(in window: EngineWindowID) {
    exits.append(window)
    guard held.remove(window) != nil else { return }
    if leavesInsideTheCall {
      engine?.setExclusiveAccess(nil, in: window)
    } else {
      Task { @MainActor [weak engine] in engine?.setExclusiveAccess(nil, in: window) }
    }
  }
}

extension InMemoryEngine {
  /// Test driver: what holds the screen or the pointer in `window`; nil when nothing does. Repeats are reported too,
  /// as Chromium does while Esc is held.
  public func setExclusiveAccess(_ access: ExclusiveAccess?, in window: EngineWindowID) {
    hub.emit(.exclusiveAccessChanged(window, access))
  }
}
