import EngineAPI
import Foundation

/// FakeEngine's crashed session (#580): a file that exists while the app runs. One that is there at the start means the
/// previous run did not quit cleanly. As in the Chromium engine, an offer nobody answered is made again after a clean
/// quit.
@MainActor
public final class FakeSessionRecovery: EngineSessionRecovery {
  public private(set) var lastSessionCrashed: Bool
  private let marker: URL

  public init(marker: URL) {
    self.marker = marker
    lastSessionCrashed = FileManager.default.fileExists(atPath: marker.path)
    FileManager.default.createFile(atPath: marker.path, contents: nil)
  }

  public func dismissLastSession() { lastSessionCrashed = false }

  /// The app quits cleanly.
  public func endSession() {
    if !lastSessionCrashed { try? FileManager.default.removeItem(at: marker) }
  }
}
