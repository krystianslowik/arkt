import AppKit
import EngineAPI

/// Clears browsing data for the whole app (#637). The app keeps one, outside the sheet and the Settings window, so
/// both can close while the engine works; what it is doing and how it ended is read here. One clearing at a time.
/// Quitting does not wait for it, and nothing of it is stored: the next launch starts at `idle`.
@MainActor
public final class BrowsingDataClearer {
  enum Status: Equatable {
    case idle
    case clearing
    case cleared(at: Date)
    /// These could not be removed. Until the next try.
    case failed(Set<ClearableData>)
  }

  /// How a clearing ended: `removed` and `failed` are the kinds it was asked for.
  struct Outcome: Equatable {
    var removed: Set<ClearableData>
    var failed: Set<ClearableData>
  }

  let engine: any EngineDataClearing
  let profileName: String?
  let now: @MainActor () -> Date
  private(set) var status = Status.idle { didSet { observers.forEach { $0() } } }
  /// What the running clearing was asked to remove.
  private(set) var kinds: Set<ClearableData> = []
  private var waiting: [@MainActor (Outcome) -> Void] = []
  private var observers: [@MainActor () -> Void] = []

  /// Nil while the engine cannot clear: every way in is hidden then.
  public convenience init?(engine: (any EngineDataClearing)?, profileName: String? = nil) {
    guard let engine else { return nil }
    self.init(engine, profileName: profileName)
  }

  init(_ engine: any EngineDataClearing, profileName: String? = nil,
       now: @escaping @MainActor () -> Date = { Date() }) {
    self.engine = engine
    self.profileName = profileName
    self.now = now
  }

  /// Opens the Clear browsing data sheet on `window`; nothing happens while that has a sheet. `onCleared` comes after
  /// each clearing that removed something, with the kinds removed, also when the sheet is closed by then.
  public func showSheet(on window: NSWindow, onCleared: @escaping @MainActor (Set<ClearableData>) -> Void = { _ in }) {
    let model = ClearBrowsingDataModel(clearer: self)
    model.onCleared = onCleared
    ClearBrowsingDataSheet(model: model, profileName: profileName).begin(on: window)
  }

  public var isClearing: Bool { status == .clearing }

  /// Calls `handler` after every change of `status`, for as long as the app runs.
  func observe(_ handler: @escaping @MainActor () -> Void) { observers.append(handler) }

  /// Starts a clearing, unless one runs; `then` gets how it ended.
  func clear(_ kinds: Set<ClearableData>, since: Date?, then: @escaping @MainActor (Outcome) -> Void) {
    guard !isClearing else { return }
    self.kinds = kinds
    waiting = [then]
    status = .clearing
    Task {
      let failed = await engine.clear(kinds, since: since).intersection(kinds)
      let waiting = waiting
      self.waiting = []
      status = failed.isEmpty ? .cleared(at: now()) : .failed(failed)
      waiting.forEach { $0(Outcome(removed: kinds.subtracting(failed), failed: failed)) }
    }
  }

  /// Hears how the running clearing ends: a sheet opened while it runs.
  func join(_ then: @escaping @MainActor (Outcome) -> Void) { if isClearing { waiting.append(then) } }
}
