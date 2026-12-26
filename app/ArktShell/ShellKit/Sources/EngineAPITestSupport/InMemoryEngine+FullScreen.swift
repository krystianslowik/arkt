import EngineAPI

/// Full screen without a screen (#613, #626): records what it is asked. Tests give it to an engine's `fullScreen`; no
/// engine has one by itself.
@MainActor
public final class InMemoryFullScreen: EngineFullScreen {
  /// The windows `exitFullScreen(in:)` was called for.
  public private(set) var exits: [EngineWindowID] = []
  public init() {}
  public func exitFullScreen(in window: EngineWindowID) { exits.append(window) }
}

extension InMemoryEngine {
  /// Test driver: what holds the screen or the pointer in `window`; nil when nothing does. Repeats are reported too,
  /// as Chromium does while Esc is held.
  public func setExclusiveAccess(_ access: ExclusiveAccess?, in window: EngineWindowID) {
    hub.emit(.exclusiveAccessChanged(window, access))
  }
}
