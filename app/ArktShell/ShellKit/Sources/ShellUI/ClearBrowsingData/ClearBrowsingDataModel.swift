import AppKit
import EngineAPI

/// Opens the Clear browsing data sheet on `window`; nothing happens while it has a sheet. `onCleared` comes after each
/// clearing that removed something, with the kinds removed. Nil where this is a property: the engine cannot clear, and
/// the way in is hidden.
public typealias ClearBrowsingDataAction = @MainActor (
  _ window: NSWindow, _ onCleared: @escaping @MainActor (Set<ClearableData>) -> Void) -> Void

/// The Clear browsing data sheet's state against the engine (#637). An answer that belongs to an earlier choice is
/// dropped, so a count never shows under another time range.
@MainActor
final class ClearBrowsingDataModel {
  private(set) var state: ClearBrowsingDataState
  var onChange: (@MainActor () -> Void)?
  var onCleared: (@MainActor (Set<ClearableData>) -> Void)?
  private let clearing: any EngineDataClearing
  private let now: @MainActor () -> Date
  private let calendar: Calendar
  /// Where the shown range starts, set when it is chosen: what was counted is what goes.
  private var since: Date?
  private var countNumber = 0

  init(clearing: any EngineDataClearing, locale: Locale = .current, calendar: Calendar = .current,
       now: @escaping @MainActor () -> Date = { Date() }) {
    self.clearing = clearing
    self.calendar = calendar
    self.now = now
    state = ClearBrowsingDataState()
    state.locale = locale
  }

  func start() { count(restartingRange: true) }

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

  func clear() {
    guard state.canClear else { return }
    let kinds = state.selection
    state.phase = .clearing
    onChange?()
    countNumber += 1                       // a count still on its way is out of date
    Task { [clearing, since] in
      let failed = await clearing.clear(kinds, since: since)
      finish(kinds, failed: failed)
    }
  }

  private func finish(_ kinds: Set<ClearableData>, failed: Set<ClearableData>) {
    state.finish(failed: failed)
    let removed = kinds.subtracting(failed)
    if state.phase != .done { count(restartingRange: false) }
    onChange?()
    if !removed.isEmpty { onCleared?(removed) }
  }

  private func count(restartingRange: Bool) {
    if restartingRange { since = state.range.start(now: now(), calendar: calendar) }
    countNumber += 1
    let number = countNumber
    Task { [weak self, clearing, since] in
      let estimate = await clearing.estimateClearableData(since: since)
      guard let self, number == countNumber else { return }
      state.estimate = estimate
      onChange?()
    }
  }
}
