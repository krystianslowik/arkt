import AppKit
import EngineAPI

/// Shows the loading line on each card whose page is loading (#649, design/page-loading/README.md): the single card,
/// a split's panes, the open Peek's card and a Little Arkt window's (#1173), each with its own. The engine's
/// snapshot says whether a page loads; `PageLoadingModel` decides when the line shows and hides, and this presenter
/// feeds it a clock and wakes it at its next deadline.
///
/// A page that is not on a card shows nothing. A card that gets another page drops the line at once, unless that page
/// is loading too.
///
/// Time is injected: `now` and `schedule` are closures, so a test steps a manual clock and nothing waits.
@MainActor
final class PageLoadingPresenter {
  /// Runs `fire` after `delay` seconds on the main actor; the returned closure cancels it.
  typealias Schedule = @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> @MainActor () -> Void

  /// A card and the tab whose page it shows.
  struct Placement {
    let card: any LoadingEdgeHost
    let tab: TabID
    /// The card is on its way out (a Peek or a Little Arkt window that closes, or whose page moves into a tab): its
    /// line fades with it, and none comes up. If the card comes back, so does the line while the page still loads.
    var isLeaving = false
  }

  private final class Entry {
    let card: any LoadingEdgeHost
    let tab: TabID
    var model = PageLoadingModel()
    var isLeaving = false
    var cancelTimer: (@MainActor () -> Void)?

    init(card: any LoadingEdgeHost, tab: TabID) {
      self.card = card
      self.tab = tab
    }
  }

  private let placements: @MainActor () -> [Placement]
  private let isLoading: @MainActor (TabID) -> Bool
  private var isClosed = false
  private var entries: [Entry] = []
  /// When each loading tab of the window began to load, on screen or not.
  private var loadStarts: [TabID: TimeInterval] = [:]

  /// Seconds on any monotonic clock; the model's deadlines are read against it.
  var now: @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
  var schedule: Schedule = { delay, fire in
    let task = Task { @MainActor in
      try? await Task.sleep(for: .seconds(delay))
      guard !Task.isCancelled else { return }
      fire()
    }
    return { task.cancel() }
  }
  var reduceMotion: @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
  /// Speaks a line that appeared. Tests replace it to count what was said.
  var announce: @MainActor (String) -> Void = { AXAnnouncement.post($0, priority: .medium) }

  /// `placements` returns the cards that show a page now; `isLoading` is the engine's word on a tab.
  init(isLoading: @escaping @MainActor (TabID) -> Bool, placements: @escaping @MainActor () -> [Placement]) {
    self.isLoading = isLoading
    self.placements = placements
  }

  func handle(_ event: EngineEvent) {
    switch event {
    case .loadingChanged(let tab, isLoading: true): loadStarts[tab] = loadStarts[tab] ?? now()
    case .loadingChanged(let tab, isLoading: false), .tabClosed(let tab, _): loadStarts[tab] = nil
    default: return
    }
    refresh()
  }

  /// The window changed what it shows, or a page's loading state changed.
  func refresh() {
    guard !isClosed else { return }
    // A tab that moved to another window while it loaded ends its load there: its old start must not count here.
    loadStarts = loadStarts.filter { isLoading($0.key) }
    let placements = placements()
    let previous = entries
    entries = []
    for placement in placements {
      let kept = previous.first { $0.card === placement.card && $0.tab == placement.tab }
      let entry = kept ?? Entry(card: placement.card, tab: placement.tab)
      entry.isLeaving = placement.isLeaving
      entries.append(entry)
      if placement.isLeaving {
        leave(entry)
      } else if isLoading(placement.tab) {
        entry.model.loading(since: loadStarts[placement.tab] ?? now(), at: now())
      } else {
        entry.model.finished(at: now())
      }
    }
    for entry in previous where !entries.contains(where: { $0 === entry }) {
      entry.cancelTimer?()
      if !entries.contains(where: { $0.card === entry.card }) { entry.card.removeLoadingEdge() }
    }
    for entry in entries where !entry.isLeaving {
      apply(entry, isNew: !previous.contains { $0 === entry })
    }
  }

  /// Takes every line down and stops every timer, as the window goes away; nothing shows after it.
  func closeAll() {
    isClosed = true
    for entry in entries {
      entry.cancelTimer?()
      entry.card.removeLoadingEdge()
    }
    entries = []
    loadStarts = [:]
  }

  /// The card leaves: nothing more is timed for it, and its line, if it has one, fades.
  private func leave(_ entry: Entry) {
    entry.cancelTimer?()
    entry.cancelTimer = nil
    entry.model = PageLoadingModel()
    entry.card.loadingEdge?.fadeOut()
  }

  /// Draws the model's state and arms (or clears) its timer.
  private func apply(_ entry: Entry, isNew: Bool = false) {
    entry.cancelTimer?()
    entry.cancelTimer = nil
    let card = entry.card
    switch entry.model.phase {
    case .shown, .finishing:
      let appears = isNew || card.loadingEdge?.container.isHidden != false
      card.showLoadingEdge(reduceMotion: reduceMotion())
      if appears, !card.isAccessibilitySuppressed { announce(LoadingEdgeView.spoken) }
    case .fading: card.loadingEdge?.fadeOut()
    case .hidden, .waiting: card.removeLoadingEdge()
    }
    guard let deadline = entry.model.deadline else { return }
    entry.cancelTimer = schedule(max(0, deadline - now())) { [weak self, weak entry] in
      guard let self, let entry else { return }
      entry.model.advance(to: now())
      apply(entry)
    }
  }
}
