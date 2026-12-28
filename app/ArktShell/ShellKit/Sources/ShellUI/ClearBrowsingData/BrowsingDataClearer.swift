import AppKit
import EngineAPI

/// Clears one profile's browsing data (#637). The app keeps it (`BrowsingDataClearers`), outside the sheet and the
/// Settings window, so both can close while the engine works; what it is doing and how it ended is read here. One
/// clearing at a time; another one asked for meanwhile follows it. Quitting waits for neither: the next launch starts
/// at `idle`, `BrowsingDataClearers.finishCutOff` tidies up after the one that ran, and one that waited never runs.
@MainActor
public final class BrowsingDataClearer {
  enum Status: Equatable {
    case idle
    case clearing
    case cleared(at: Date)
    /// These could not be removed, by this clearing or by one it followed at once, and still stand. Until the next try.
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
  let profile: EngineProfileID
  let now: @MainActor () -> Date
  private let note: RunningClearingNote
  private(set) var status = Status.idle { didSet { observers.values.forEach { $0() } } }
  /// The clearing that runs; nil when none does.
  private(set) var running: Request?
  /// After each clearing that removed something, once the engine is done: the kinds removed and the start date (nil:
  /// all time). Here and not on a sheet, so no way in is missed and a joined sheet does not call it twice. A kind that
  /// failed is not among them, though part of it may be gone: a saved list then names at most pages Arkt has just said
  /// it could not remove, and the list of a closed tab could not be brought back.
  public var onCleared: (@MainActor (_ removed: Set<ClearableData>, _ since: Date?) -> Void)?
  private var waiting: [@MainActor (Outcome) -> Void] = []
  /// Asked for while another one runs, in order: each removes what its own sheet said.
  private var queued: [(request: Request, then: @MainActor (Outcome) -> Void)] = []
  /// What the clearings that ran since the last pause could not remove, each with its start date (all time: the
  /// distant past). A later one that removes the kind from there on, or from earlier, takes it out.
  private var unresolved: [ClearableData: Date] = [:]
  private var observers: [ObjectIdentifier: @MainActor () -> Void] = [:]

  /// Nil while the engine cannot clear: every way in is hidden then.
  public convenience init?(engine: (any EngineDataClearing)?) {
    guard let engine else { return nil }
    self.init(engine)
  }

  init(_ engine: any EngineDataClearing, profile: EngineProfileID = .default,
       note: RunningClearingNote = .ephemeral(), now: @escaping @MainActor () -> Date = { Date() }) {
    self.engine = engine
    self.profile = profile
    self.now = now
    self.note = note
  }

  /// Opens the Clear browsing data sheet on `window`; nothing happens while that has a sheet. `profileName`: what the
  /// sheet calls the profile; nil while there is one, which nothing names.
  public func showSheet(on window: NSWindow, profileName: String? = nil) {
    ClearBrowsingDataSheet(model: ClearBrowsingDataModel(clearer: self), profileName: profileName).begin(on: window)
  }

  public var isClearing: Bool { status == .clearing }

  /// Calls `handler` after every change of `status`. One for each owner: a new one takes the old one's place.
  func observe(_ owner: AnyObject, _ handler: @escaping @MainActor () -> Void) {
    observers[ObjectIdentifier(owner)] = handler
  }

  /// Starts a clearing, or has it follow those that run or wait, also when its sheet closes; `then` gets how it ended.
  func clear(_ request: Request, then: @escaping @MainActor (Outcome) -> Void) {
    guard !isClearing else { return queued.append((request, then)) }
    unresolved = [:]
    run(request, then)
  }

  private func run(_ request: Request, _ then: @escaping @MainActor (Outcome) -> Void) {
    let kinds = request.kinds
    running = request
    waiting = [then]
    status = .clearing
    note[profile] = .init(kinds: Set(kinds.map(\.rawValue)), since: request.since)
    Task {
      let failed = await engine.clear(kinds, since: request.since).intersection(kinds)
      let waiting = waiting
      self.waiting = []
      running = nil
      let removed = kinds.subtracting(failed)
      let start = request.since ?? .distantPast
      for kind in failed { unresolved[kind] = min(start, unresolved[kind] ?? start) }
      unresolved = unresolved.filter { !removed.contains($0.key) || $0.value < start }
      status = unresolved.isEmpty ? .cleared(at: now()) : .failed(Set(unresolved.keys))
      if !removed.isEmpty { onCleared?(removed, request.since) }
      note[profile] = nil                     // after `onCleared`: until then the app's own records still stand
      waiting.forEach { $0(Outcome(removed: removed, failed: failed)) }
      guard !isClearing, !queued.isEmpty else { return }
      let next = queued.removeFirst()
      run(next.request, next.then)
    }
  }

  /// Hears how the running clearing ends: a sheet opened while it runs.
  func join(_ then: @escaping @MainActor (Outcome) -> Void) { if isClearing { waiting.append(then) } }
}
