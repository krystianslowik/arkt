import AppKit

/// The last step of a restart: the installer hears that it may go on, and answers by asking Arkt to quit. Arkt is
/// quitting already, so that request is only the receipt, and nothing else may act on it.
@MainActor
struct QuitHandover {
  /// The engine waits 5 s in all for Arkt's last work. Without a receipt the update still installs.
  static let limit = Duration.seconds(1)

  /// Takes the app's quit requests from here on.
  var takeQuitRequests: @MainActor (@escaping @MainActor () -> Void) -> Void
  var sleep: @MainActor (Duration) async -> Void

  static let app = QuitHandover(takeQuitRequests: { QuitRequests.shared.take($0) },
                                sleep: { try? await Task.sleep(for: $0) })

  func run(_ tell: @MainActor () -> Void) async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let receipt = Receipt(continuation)
      takeQuitRequests { receipt.arrive() }
      tell()
      Task { @MainActor in
        await sleep(Self.limit)
        receipt.arrive()
      }
    }
  }

  @MainActor
  private final class Receipt {
    private var continuation: CheckedContinuation<Void, Never>?
    init(_ continuation: CheckedContinuation<Void, Never>) { self.continuation = continuation }
    func arrive() {
      continuation?.resume()
      continuation = nil
    }
  }
}

/// Replaces AppKit's handler of the quit Apple event until the process ends.
@MainActor
private final class QuitRequests: NSObject {
  static let shared = QuitRequests()
  private var onRequest: @MainActor () -> Void = {}

  func take(_ onRequest: @escaping @MainActor () -> Void) {
    self.onRequest = onRequest
    NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(quitRequested(_:reply:)),
                                                 forEventClass: AEEventClass(kCoreEventClass),
                                                 andEventID: AEEventID(kAEQuitApplication))
  }

  @objc private func quitRequested(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) { onRequest() }
}
