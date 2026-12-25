import EngineAPI
import Foundation

/// One Clear browsing data sheet's choices and counts (#637). The clearing itself is the `BrowsingDataClearer`'s and
/// goes on without the sheet. A count that belongs to an earlier choice is dropped, so it never shows under another
/// time range.
@MainActor
final class ClearBrowsingDataModel {
  /// After this the sheet says it takes long and can be closed.
  static let longWait = Duration.seconds(10)
  /// A range that started longer ago than this is counted again when the sheet comes back to the front.
  static let staleAfter: TimeInterval = 60

  private(set) var state: ClearBrowsingDataState
  var onChange: (@MainActor () -> Void)?
  var onCleared: (@MainActor (Set<ClearableData>) -> Void)?
  private let clearer: BrowsingDataClearer
  private let calendar: Calendar
  private let sleep: @Sendable (Duration) async throws -> Void
  /// Where the shown range starts, and when that was set: what was counted is what goes.
  private var since: Date?
  private var countedAt = Date.distantPast
  private var countNumber = 0
  private var clearNumber = 0

  init(clearer: BrowsingDataClearer, locale: Locale = .current, calendar: Calendar = .current,
       sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
    self.clearer = clearer
    self.calendar = calendar
    self.sleep = sleep
    state = ClearBrowsingDataState()
    state.locale = locale
  }

  /// Counts, or shows the clearing that runs already: that one is not new, so its sheet can be closed at once.
  func start() {
    guard clearer.isClearing else { return count(restartingRange: true) }
    state.follow(clearer.kinds)
    clearer.join(ending())
    onChange?()
  }

  func choose(_ range: ClearingRange) {
    guard !state.isClearing, range != state.range else { return }
    state.choose(range)
    count(restartingRange: true)
    onChange?()
  }

  func set(_ kind: ClearableData, isOn: Bool) {
    guard !state.isClearing else { return }
    state.set(kind, isOn: isOn)
    onChange?()
  }

  /// "Last hour" means the hour before the user looks at the sheet, not before it was opened.
  func cameToFront() {
    guard state.phase == .choosing, since != nil,
          clearer.now().timeIntervalSince(countedAt) > Self.staleAfter else { return }
    state.estimate = nil
    count(restartingRange: true)
    onChange?()
  }

  func clear() {
    guard state.canClear else { return }
    if clearer.isClearing { return start() }       // another window's sheet was faster
    state.phase = .clearing
    onChange?()
    countNumber += 1                       // a count still on its way is out of date
    clearNumber += 1
    let number = clearNumber
    clearer.clear(state.selection, since: since, then: ending())
    Task { [weak self, sleep] in
      try? await sleep(Self.longWait)
      guard let self, number == clearNumber, state.isClearing else { return }
      state.isLongWait = true
      onChange?()
    }
  }

  /// `onCleared` is told also when the sheet, and this model with it, is gone.
  private func ending() -> @MainActor (BrowsingDataClearer.Outcome) -> Void {
    { [weak self, onCleared] outcome in
      self?.finish(outcome)
      if !outcome.removed.isEmpty { onCleared?(outcome.removed) }
    }
  }

  private func finish(_ outcome: BrowsingDataClearer.Outcome) {
    state.finish(failed: outcome.failed)
    if state.phase != .done { count(restartingRange: false) }
    onChange?()
  }

  private func count(restartingRange: Bool) {
    if restartingRange {
      countedAt = clearer.now()
      since = state.range.start(now: countedAt, calendar: calendar)
    }
    countNumber += 1
    let number = countNumber
    Task { [weak self, engine = clearer.engine, since] in
      let estimate = await engine.estimateClearableData(since: since)
      guard let self, number == countNumber else { return }
      state.estimate = estimate
      onChange?()
    }
  }
}
