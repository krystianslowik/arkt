import Dispatch
import Synchronization

/// Runs a flush for a quit the main thread does not come back from (#298). On SIGTERM (logout, shutdown, an update)
/// Chromium's `chrome::SessionEnding()` calls the quit-start seam on the main thread, then blocks that thread in
/// `EndSession()` and exits the process without running the run loop again, so no main-actor job ever runs after the
/// seam returns. Shared by `SidebarAutosaver`, `RecoveryPageWriter`, `ArchiveCoordinator`, `ArchiveSettingsModel` and
/// `OnboardingRecordStore`, and by `QuitSaves` for several at once.
public enum BlockingFlush {
  /// Runs `operation` on the global concurrent executor and blocks the calling thread until it returns or `timeout`
  /// passes. Returns the operation's result, or nil at the timeout (the operation then finishes in the background, if
  /// the process lives that long). A nil `timeout` waits until the operation returns: for tests, whose success path
  /// must not race a wall-clock deadline against a busy runner (the product always passes a bound). `operation` must not need the calling thread's actor: on the main thread a
  /// main-actor hop inside it waits for the timeout.
  ///
  /// Deliberately synchronous: the caller is about to lose its thread for good, so waiting on a semaphore here is the
  /// only way to keep the write. Never call it from an `async` context that could suspend instead.
  public static func run<T: Sendable>(timeout: Duration?, _ operation: @escaping @Sendable () async -> T) -> T? {
    let outcome = Outcome<T>()
    let done = DispatchSemaphore(value: 0)
    // Detached on purpose: a task created on the main actor would inherit it and never start while the caller waits.
    // A semaphore wait donates no priority, so the task asks for it; awaiting a store call escalates that call too.
    Task.detached(priority: .high) {
      let result = await operation()
      outcome.value.withLock { $0 = result }
      done.signal()
    }
    guard done.wait(timeout: deadline(timeout)) == .success else { return nil }
    return outcome.value.withLock { $0 }
  }

  /// Blocks the calling thread until each of `calls`, which run already, is done or `timeout` passes, one bound for all
  /// of them. The answers in their order: true for one that succeeded in time and for nil, which had nothing to write.
  /// One that is late does not hide that the others landed. A nil `timeout`, and what a call must not need: as in
  /// `run`.
  public static func wait(for calls: [Task<Bool, Never>?], atMost timeout: Duration?) -> [Bool] {
    let landed = Outcome<[Bool]>(calls.map { $0 == nil })
    let done = DispatchGroup()
    for (index, call) in calls.enumerated() {
      guard let call else { continue }
      done.enter()
      Task.detached(priority: .high) {                                          // as in `run`
        let result = await call.value
        landed.value.withLock { $0?[index] = result }
        done.leave()
      }
    }
    _ = done.wait(timeout: deadline(timeout))
    return landed.value.withLock { $0 } ?? []
  }

  private static func deadline(_ timeout: Duration?) -> DispatchTime {
    guard let timeout else { return .distantFuture }
    let (seconds, attoseconds) = timeout.components
    return .now() + .nanoseconds(Int(seconds) * 1_000_000_000 + Int(attoseconds / 1_000_000_000))
  }

  private final class Outcome<T: Sendable>: Sendable {
    let value: Mutex<T?>
    init(_ start: T? = nil) { value = Mutex(start) }
  }
}
