import EngineAPI
import Foundation

/// The clearing that runs, noted in the user defaults until the engine has finished (#637). Quitting does not wait for
/// a clearing, so a note found at launch says that one was cut off: the engine may have removed what other records of
/// the app still name. Only the kinds and the start date, nothing of what is cleared.
@MainActor
public final class RunningClearingNote {
  public static let defaultsKey = "runningBrowsingDataClearing"

  struct Content: Codable, Equatable {
    var kinds: Set<String>
    /// Nil: all time.
    var since: Date?
  }

  private let defaults: UserDefaults?
  private var data: Data?

  public convenience init(defaults: UserDefaults) { self.init(store: defaults) }

  private init(store: UserDefaults?) {
    defaults = store
    data = store?.data(forKey: Self.defaultsKey)
  }

  /// Never touches user defaults (tests and the smoke).
  public static func ephemeral() -> RunningClearingNote { RunningClearingNote(store: nil) }

  /// Nil when no clearing was cut off, or the value cannot be read.
  var content: Content? {
    get { data.flatMap { try? JSONDecoder().decode(Content.self, from: $0) } }
    set {
      data = newValue.flatMap { try? JSONEncoder().encode($0) }
      if let data { defaults?.set(data, forKey: Self.defaultsKey) } else {
        defaults?.removeObject(forKey: Self.defaultsKey)
      }
    }
  }
}
