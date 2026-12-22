import Testing
@testable import ShellUI

/// The Archive window's loading state (#886): a load belongs to the list generation it was scheduled under.
struct ArchiveLoadTests {
  @Test func firstPageThenNextPage() {
    var load = ArchiveLoad()
    #expect(load.phase == .idle)
    load.send(.startOver)
    #expect(load.phase == .firstPage(changed: false))
    load.send(.landed(generation: 1, failed: false))
    load.send(.loadMore)
    #expect(load.phase == .nextPage)
    load.send(.landed(generation: 1, failed: false))
    #expect(load.phase == .idle)
    #if DEBUG
    #expect(load.log == ["0: idle -> 1: firstPage(changed: false)", "1: firstPage(changed: false) -> 1: idle",
                         "1: idle -> 1: nextPage", "1: nextPage -> 1: idle"])
    #endif
  }

  /// Starting over during a load-more drops it: its page neither counts nor ends the first page's load.
  @Test func aPageOfAnEarlierListIsNotAccepted() {
    var load = ArchiveLoad()
    load.send(.startOver)
    load.send(.landed(generation: 1, failed: false))
    load.send(.loadMore)
    load.send(.startOver)
    #expect(!load.accepts(generation: 1))
    #expect(load.accepts(generation: 2))
    load.send(.landed(generation: 1, failed: false))
    #expect(load.phase == .firstPage(changed: false))
    load.send(.landed(generation: 2, failed: false))
    #expect(load.phase == .idle)
  }

  /// A change is recorded only during a first page, once, and starting over clears it.
  @Test func aChangeIsRecordedDuringTheFirstPage() {
    var load = ArchiveLoad()
    load.send(.changed)
    #expect(load.phase == .idle)
    load.send(.startOver)
    load.send(.readingChange)
    #expect(load.phase == .firstPage(changed: false))
    load.send(.changed)
    #expect(load.phase == .firstPage(changed: true))
    load.send(.readingChange)
    #expect(load.phase == .firstPage(changed: false))
    load.send(.changed)
    load.send(.startOver)
    #expect(load.phase == .firstPage(changed: false), "the new load reads the change")
    load.send(.landed(generation: 2, failed: false))
    load.send(.loadMore)
    load.send(.changed)
    #expect(load.phase == .nextPage)
  }

  @Test func loadMoreOnlyStartsWhileIdle() {
    var load = ArchiveLoad()
    load.send(.startOver)
    load.send(.loadMore)
    #expect(load.phase == .firstPage(changed: false))
    load.send(.landed(generation: 1, failed: false))
    load.send(.landed(generation: 1, failed: false))
    #expect(load.phase == .idle)
    load.send(.loadMore)
    load.send(.loadMore)
    #expect(load.phase == .nextPage)
    #expect(load.generation == 1)
  }

  /// A failure pauses until the user moves the list, a read succeeds, or the next page is asked for outright (#1008).
  @Test func aFailurePausesUntilARetry() {
    var load = ArchiveLoad()
    load.send(.retry)
    #expect(load.phase == .idle)
    load.send(.loadMore)
    load.send(.refreshed(failed: true))
    load.send(.retry)
    #expect(load.phase == .nextPage, "a refresh or a scroll does not end a load-more")
    load.send(.landed(generation: 0, failed: true))
    #expect(load.phase == .failed)
    load.send(.refreshed(failed: true))
    #expect(load.phase == .failed)
    load.send(.retry)
    #expect(load.phase == .idle)
    load.send(.refreshed(failed: true))
    #expect(load.phase == .failed)
    load.send(.refreshed(failed: false))
    #expect(load.phase == .idle)
    load.send(.startOver)
    load.send(.landed(generation: 1, failed: true))
    #expect(load.phase == .failed)
    load.send(.loadMore)
    #expect(load.phase == .nextPage)
  }
}
