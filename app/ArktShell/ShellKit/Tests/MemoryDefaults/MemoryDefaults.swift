import Foundation
import os

/// User defaults that live in memory, for tests. A test must never open a suite (a `suiteName`): the preferences
/// service writes `~/Library/Preferences/<name>.plist` for it, `removePersistentDomain` leaves that file behind empty,
/// and a file deleted by hand after it is written again (`TestDefaultsLintTests` holds the rule).
///
/// One object is one domain: hand the same object to a second store to play a relaunch. As a suite does, it takes only
/// property list values. Key-value observation of a stored key is not supported; nothing in the app observes one.
public final class MemoryDefaults: UserDefaults, @unchecked Sendable {
  private let values = OSAllocatedUnfairLock<[String: Any]>(uncheckedState: [:])

  /// `nil` opens no suite; every read and write below stays in `values`.
  public init() { super.init(suiteName: nil)! }

  /// Everything that was set, and nothing else.
  public var stored: [String: Any] { values.withLockUnchecked { $0 } }

  // The typed readers and writers (`bool(forKey:)`, `set(_: Bool, forKey:)`, ...) all go through these three.
  public override func object(forKey defaultName: String) -> Any? { values.withLockUnchecked { $0[defaultName] } }

  public override func set(_ value: Any?, forKey defaultName: String) {
    if let value {
      precondition(PropertyListSerialization.propertyList(value, isValidFor: .binary),
                   "\(defaultName) is not a property list value")
    }
    values.withLockUnchecked { $0[defaultName] = value }
  }

  public override func removeObject(forKey defaultName: String) {
    values.withLockUnchecked { $0[defaultName] = nil }
  }

  public override func dictionaryRepresentation() -> [String: Any] { stored }

  /// The stored values whatever the name, since the object has one domain; nil when empty, as for a real domain.
  public override func persistentDomain(forName domainName: String) -> [String: Any]? { stored.isEmpty ? nil : stored }

  public override func synchronize() -> Bool { true }
}
