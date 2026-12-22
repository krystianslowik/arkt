/// The Archive window's loading state in one value (#886): what is being read, and the generation of the list it is
/// read for. Every search, filter, reload or reopening starts a new generation, so a load that belongs to an earlier
/// list is neither started nor shown. One entry point, `send(_:)`; pairs it does not list are no-ops.
///
/// A refresh (the same list read again) has no phase of its own: it may run beside a load-more, and only carries the
/// generation it was scheduled under. It never runs beside a first page, which it would overtake: a change during that
/// load is recorded, and the load reads again before it ends.
struct ArchiveLoad {
  enum Phase: Equatable {
    case idle
    /// The list is being replaced: its first page is on its way. `changed`: the archive changed since it was asked for.
    case firstPage(changed: Bool)
    /// The page after the shown rows is on its way (the loading row shows).
    case nextPage
    /// The last read failed (#1008). Nothing loads by itself until the user scrolls, selects or presses a navigation key,
    /// or a read succeeds.
    case failed
  }

  enum Event: Equatable {
    /// The list starts over, whatever was loading.
    case startOver
    /// The next page is wanted; only while nothing else loads. Asked for outright, it also starts after a failure.
    case loadMore
    /// The archive changed. Only recorded during a first page; otherwise the window refreshes.
    case changed
    /// The first page came back and the recorded change is being read.
    case readingChange
    /// The page asked for under `generation` came back.
    case landed(generation: Int, failed: Bool)
    /// A refresh came back.
    case refreshed(failed: Bool)
    /// The user scrolled, selected or pressed a navigation key: what failed may be tried again.
    case retry
  }

  private(set) var phase = Phase.idle
  private(set) var generation = 0

  /// Whether a load scheduled under `generation` still belongs to the list on screen.
  func accepts(generation: Int) -> Bool { generation == self.generation }

  mutating func send(_ event: Event) {
    #if DEBUG
    let before = describe()
    #endif
    switch (phase, event) {
    case (_, .startOver):
      generation += 1
      phase = .firstPage(changed: false)
    case (.idle, .loadMore), (.failed, .loadMore):
      phase = .nextPage
    case (.firstPage(changed: false), .changed):
      phase = .firstPage(changed: true)
    case (.firstPage(changed: true), .readingChange):
      phase = .firstPage(changed: false)
    case (.firstPage, .landed(let landed, let failed)) where accepts(generation: landed),
         (.nextPage, .landed(let landed, let failed)) where accepts(generation: landed):
      phase = failed ? .failed : .idle
    case (.idle, .refreshed(failed: true)):
      phase = .failed
    case (.failed, .refreshed(failed: false)), (.failed, .retry):
      phase = .idle
    default:
      return
    }
    #if DEBUG
    log.append("\(before) -> \(describe())")
    if log.count > 32 { log.removeFirst(log.count - 32) }
    #endif
  }

  #if DEBUG
  /// The last 32 transitions, for tests and debugging. Debug builds only.
  private(set) var log: [String] = []

  private func describe() -> String { "\(generation): \(phase)" }
  #endif
}
