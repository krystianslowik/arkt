import Foundation

/// Links other apps open with Arkt while it starts (#1040; FakeEngine builds, the Chromium engine queues its own).
/// macOS delivers the links that start the app before there is a session, so they wait here for the launch window.
@MainActor
public final class LaunchLinks {
  /// The links that wait, in order; nil once the launch window took them.
  private var waiting: [URL]? = []

  public init() {}

  /// Keeps `urls` until the launch window takes them; from then on passes them to `open` at once.
  public func receive(_ urls: [URL], open: ([URL]) -> Void) {
    if waiting == nil { open(urls) } else { waiting?.append(contentsOf: urls) }
  }

  /// The links that waited, for the launch window that opens now.
  public func takeForLaunch() -> [URL] {
    defer { waiting = nil }
    return waiting ?? []
  }
}
