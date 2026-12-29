/// The one writer of `ArchiveCoordinator`'s outbox in one value (#877): the write loop or a flush's attempt, and
/// whether it sends, waits for a retry or was asked to stop. The task lives in the phase, so a writer that starts with
/// a backoff is backing off from the moment it exists, also before its task has run. One entry point, `send(_:)`; pairs
/// it does not list are no-ops.
@MainActor
struct OutboxWriter {
  enum Phase: Equatable { case idle, writing, backingOff, stopping }

  enum Event {
    /// Only while idle: the callers check, as a second writer would send the outbox twice.
    case started(Task<Void, Never>, backingOff: Bool)
    case backoffEnded
    /// The operation it sent failed and is still queued.
    case attemptFailed
    /// A flush waits for the slot and makes the next attempt itself: a retry wait ends now, a write in flight does not.
    case stopRequested
    /// Sent by the task itself as its last step, so the slot never holds a finished one.
    case ended
  }

  private enum State {
    case idle
    case writing(Task<Void, Never>)
    /// Waits before its next attempt. The only phase in which its task may be cancelled.
    case backingOff(Task<Void, Never>)
    /// Ends without another wait.
    case stopping(Task<Void, Never>)
  }

  private var state = State.idle

  var phase: Phase {
    switch state {
    case .idle: .idle
    case .writing: .writing
    case .backingOff: .backingOff
    case .stopping: .stopping
    }
  }

  /// What a flush waits for; nil while idle.
  var task: Task<Void, Never>? {
    switch state {
    case .idle: nil
    case .writing(let task), .backingOff(let task), .stopping(let task): task
    }
  }

  mutating func send(_ event: Event) {
    #if DEBUG
    let before = phase
    defer { record(from: before) }
    #endif
    switch (state, event) {
    case (.idle, .started(let task, let backingOff)):
      state = backingOff ? .backingOff(task) : .writing(task)
    case (.backingOff(let task), .backoffEnded):
      state = .writing(task)
    case (.writing(let task), .attemptFailed):
      state = .backingOff(task)
    case (.writing(let task), .stopRequested):
      state = .stopping(task)
    case (.backingOff(let task), .stopRequested):
      task.cancel()
      state = .stopping(task)
    case (_, .ended):
      state = .idle
    default:
      return
    }
  }

  #if DEBUG
  /// The last 32 phase changes, for tests and debugging. Debug builds only.
  private(set) var log: [String] = []

  private mutating func record(from before: Phase) {
    guard phase != before else { return }
    log.append("\(before) -> \(phase)")
    if log.count > 32 { log.removeFirst(log.count - 32) }
  }
  #endif
}
