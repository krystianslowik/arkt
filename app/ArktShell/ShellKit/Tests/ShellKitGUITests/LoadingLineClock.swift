import Foundation
@testable import ShellUI

/// The page loading line's clock, moved by the test; timers fire in order as it passes them.
@MainActor
final class LoadingLineClock {
  private(set) var time: TimeInterval = 1_000
  private var timers: [(id: Int, due: TimeInterval, fire: @MainActor () -> Void)] = []
  private var nextID = 0
  var pendingCount: Int { timers.count }

  func drive(_ presenter: PageLoadingPresenter) {
    presenter.now = { self.time }
    presenter.schedule = { self.schedule($0, $1) }
  }

  func schedule(_ delay: TimeInterval, _ fire: @escaping @MainActor () -> Void) -> @MainActor () -> Void {
    nextID += 1
    let id = nextID
    timers.append((id, time + delay, fire))
    return { [weak self] in self?.timers.removeAll { $0.id == id } }
  }

  func advance(by seconds: TimeInterval) {
    let target = time + seconds
    while let next = timers.filter({ $0.due <= target }).min(by: { $0.due < $1.due }) {
      timers.removeAll { $0.id == next.id }
      time = max(time, next.due)
      next.fire()
    }
    time = target
  }
}
