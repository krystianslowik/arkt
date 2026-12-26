import AppKit
import EngineAPI

/// Clears browsing data for the whole app (#637). The app keeps one, outside the sheet and the Settings window, so
/// both can close while the engine works; what it is doing and how it ended is read here. One clearing at a time.
/// Quitting does not wait for it: the next launch starts at `idle`, and `finishCutOff` tidies up after it.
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

  /// What a clearing removes. The three stay together: a sheet that joins, counts or tries again uses this start date
  /// and no other.
  struct Request: Equatable {
    var kinds: Set<ClearableData>
    var range: ClearingRange
    /// Where `range` started when it was counted; nil only for all time.
    var since: Date?
  }

  let engine: any EngineDataClearing
  let profileName: String?
  let now: @MainActor () -> Date
  private let note: RunningClearingNote
  private(set) var status = Status.idle { didSet { observers.values.forEach { $0() } } }
  /// The clearing that runs; nil when none does.
  private(set) var running: Request?
  /// After each clearing that removed something, once the engine is done: the kinds removed and the start date (nil:
  /// all time). Here and not on a sheet, so no way in is missed and a joined sheet does not call it twice.
  public var onCleared: (@MainActor (_ removed: Set<ClearableData>, _ since: Date?) -> Void)?
  private var waiting: [@MainActor (Outcome) -> Void] = []
  private var observers: [ObjectIdentifier: @MainActor () -> Void] = [:]

  /// Nil while the engine cannot clear: every way in is hidden then.
  public convenience init?(engine: (any EngineDataClearing)?, profileName: String? = nil,
                           note: RunningClearingNote = .ephemeral()) {
    guard let engine else { return nil }
    self.init(engine, profileName: profileName, note: note)
  }

  init(_ engine: any EngineDataClearing, profileName: String? = nil, note: RunningClearingNote = .ephemeral(),
       now: @escaping @MainActor () -> Date = { Date() }) {
    self.engine = engine
    self.profileName = profileName
    self.now = now
    self.note = note
  }

  /// Opens the Clear browsing data sheet on `window`; nothing happens while that has a sheet.
  public func showSheet(on window: NSWindow) {
    ClearBrowsingDataSheet(model: ClearBrowsingDataModel(clearer: self), profileName: profileName).begin(on: window)
  }

  public var isClearing: Bool { status == .clearing }

  /// Calls `handler` after every change of `status`. One for each owner: a new one takes the old one's place.
  func observe(_ owner: AnyObject, _ handler: @escaping @MainActor () -> Void) {
    observers[ObjectIdentifier(owner)] = handler
  }

  /// For the launch, before any tab is restored: when a quit or a crash cut a clearing off, `forget` gets its kinds and
  /// start date (nil: all time), so what the app itself kept of them goes too. How far the engine came is not known; it
  /// is not started again. `forget` returns whether that is saved: if not, the next launch tries again.
  public func finishCutOff(_ forget: (_ kinds: Set<ClearableData>, _ since: Date?) -> Bool) {
    guard !isClearing, let content = note.content else { return }
    if forget(Set(content.kinds.compactMap(ClearableData.init(rawValue:))), content.since) { note.content = nil }
  }

  /// Starts a clearing, unless one runs; `then` gets how it ended.
  func clear(_ request: Request, then: @escaping @MainActor (Outcome) -> Void) {
    guard !isClearing else { return }
    let kinds = request.kinds
    running = request
    waiting = [then]
    status = .clearing
    note.content = .init(kinds: Set(kinds.map(\.rawValue)), since: request.since)
    Task {
      let failed = await engine.clear(kinds, since: request.since).intersection(kinds)
      let waiting = waiting
      self.waiting = []
      running = nil
      status = failed.isEmpty ? .cleared(at: now()) : .failed(failed)
      let removed = kinds.subtracting(failed)
      if !removed.isEmpty { onCleared?(removed, request.since) }
      note.content = nil                     // after `onCleared`: until then the app's own records still stand
      waiting.forEach { $0(Outcome(removed: removed, failed: failed)) }
    }
  }

  /// Hears how the running clearing ends: a sheet opened while it runs.
  func join(_ then: @escaping @MainActor (Outcome) -> Void) { if isClearing { waiting.append(then) } }
}
