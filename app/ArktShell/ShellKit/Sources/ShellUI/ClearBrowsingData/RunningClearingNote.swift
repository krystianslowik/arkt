import EngineAPI
import Foundation

/// The clearing that runs in each profile, noted in the user defaults until the engine has finished (#637). Quitting
/// does not wait for a clearing, so a note found at launch says that one was cut off: the engine may have removed what
/// other records of the app still name. Only the profile's id, the kinds and the start date, nothing of what is cleared.
@MainActor
public final class RunningClearingNote {
  public static let defaultsKey = "runningBrowsingDataClearing"

  struct Content: Codable, Equatable {
    var kinds: Set<String>
    /// Nil: all time.
    var since: Date?
  }

  private let defaults: UserDefaults?
  private var contents: [String: Content]

  public convenience init(defaults: UserDefaults) { self.init(store: defaults) }

  private init(store: UserDefaults?) {
    defaults = store
    contents = store?.data(forKey: Self.defaultsKey)
      .flatMap { try? JSONDecoder().decode([String: Content].self, from: $0) } ?? [:]
  }

  /// Never touches user defaults (tests and the smoke).
  public static func ephemeral() -> RunningClearingNote { RunningClearingNote(store: nil) }

  /// Nothing in it: no clearing was cut off, or the value cannot be read.
  var all: [EngineProfileID: Content] {
    Dictionary(uniqueKeysWithValues: contents.map { (EngineProfileID($0.key), $0.value) })
  }

  subscript(profile: EngineProfileID) -> Content? {
    get { contents[profile.rawValue] }
    set {
      contents[profile.rawValue] = newValue
      if !contents.isEmpty, let data = try? JSONEncoder().encode(contents) {
        defaults?.set(data, forKey: Self.defaultsKey)
      } else {
        defaults?.removeObject(forKey: Self.defaultsKey)
      }
    }
  }
}
