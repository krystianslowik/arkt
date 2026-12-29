import Archive
import CoreTestSupport
import Foundation
import SidebarModel
import Testing

@testable import CoreBridge

/// The phases of the archive outbox's writer (#877), without a store.
@MainActor
struct OutboxWriterTests {
  /// A task that is only there to be held and cancelled.
  private func task() -> Task<Void, Never> { Task {} }

  private func writer(in phase: OutboxWriter.Phase) -> OutboxWriter {
    var writer = OutboxWriter()
    switch phase {
    case .idle: break
    case .writing: writer.send(.started(task(), backingOff: false))
    case .backingOff: writer.send(.started(task(), backingOff: true))
    case .stopping:
      writer.send(.started(task(), backingOff: false))
      writer.send(.stopRequested)
    }
    #expect(writer.phase == phase)
    return writer
  }

  @Test func aWriterThatStartsWithABackoffCanBeStoppedBeforeItRan() {
    let task = task()
    var writer = OutboxWriter()
    writer.send(.started(task, backingOff: true))
    #expect(writer.phase == .backingOff)
    writer.send(.stopRequested)
    #expect(writer.phase == .stopping)
    #expect(task.isCancelled)
  }

  @Test func aWriteInFlightIsNeverCancelled() {
    let task = task()
    var writer = OutboxWriter()
    writer.send(.started(task, backingOff: false))
    writer.send(.stopRequested)
    #expect(writer.phase == .stopping)
    writer.send(.attemptFailed)
    #expect(writer.phase == .stopping, "no backoff once a flush waits")
    #expect(!task.isCancelled)
  }

  @Test func aFailedAttemptBacksOffAndTheNextOneWrites() {
    var writer = writer(in: .writing)
    writer.send(.attemptFailed)
    #expect(writer.phase == .backingOff)
    writer.send(.backoffEnded)
    #expect(writer.phase == .writing)
    writer.send(.ended)
    #expect(writer.phase == .idle)
    #expect(writer.task == nil)
  }

  @Test func theOtherPairsChangeNothing() {
    let ignored: [(OutboxWriter.Phase, [OutboxWriter.Event])] = [
      (.idle, [.backoffEnded, .attemptFailed, .stopRequested, .ended]),
      (.writing, [.started(task(), backingOff: true), .backoffEnded]),
      (.backingOff, [.started(task(), backingOff: false), .attemptFailed]),
      (.stopping, [.started(task(), backingOff: true), .backoffEnded, .attemptFailed, .stopRequested]),
    ]
    for (phase, events) in ignored {
      for event in events {
        var writer = writer(in: phase)
        let held = writer.task
        writer.send(event)
        #expect(writer.phase == phase)
        #expect(writer.task == held)
      }
    }
  }

  #if DEBUG
  /// The coordinator's own sequence: a failed write, a flush that ends the wait, and the flush's attempt.
  @Test func aFlushDuringABackoffGoesThroughStopping() async throws {
    let source = ModelSidebarSource()
    let space = try source.addSpace(title: "Work")
    let url = try #require(URL(string: "https://a.example"))
    let tab = try source.addTab(url: url, title: "T", in: .today(space))
    let (store, sleeper) = (FakeArchiveStore(), ManualSleeper())
    let coordinator = ArchiveCoordinator(source: source, store: store, sleep: sleeper.sleep)
    await store.failNextAdd()
    coordinator.archive([tab], reason: .manual)
    while sleeper.parkedDurations != [.seconds(1)] { await Task.yield() }

    #expect(await coordinator.flush())
    #expect(coordinator.writer.log == [
      "idle -> writing", "writing -> backingOff", "backingOff -> stopping", "stopping -> idle", "idle -> writing",
      "writing -> idle",
    ])
  }
  #endif
}
