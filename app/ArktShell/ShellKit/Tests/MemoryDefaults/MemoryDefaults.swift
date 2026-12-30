import Foundation
import os

/// User defaults that live in memory, for tests. A test must never open a suite (a `suiteName`): the preferences
/// service writes `~/Library/Preferences/<name>.plist` for it, `removePersistentDomain` leaves that file behind empty,
/// and a file deleted by hand after it is written again (`TestDefaultsLintTests` holds the rule).
///
/// One object is one domain: hand the same object to a second store to play a relaunch. As a suite does, it takes only
/// property list values and copies them when they are set, so a mutable array changed later stays as it was here.
///
/// Not as in a suite: key-value observation of a stored key does not work and `didChangeNotification` is never posted
/// (nothing in the app uses either), and the global domain (`Apple...`, `NS...` keys) is not read.
public final class MemoryDefaults: UserDefaults, @unchecked Sendable {
  private struct Values {
    var stored: [String: Any] = [:]
    var registered: [String: Any] = [:]
  }

  private let domain: String?
  private let values = OSAllocatedUnfairLock(uncheckedState: Values())

  /// `domain` is the only name `persistentDomain(forName:)` answers for. `suiteName: nil` opens no suite.
  public init(domain: String? = nil) {
    self.domain = domain
    super.init(suiteName: nil)!
  }

  /// Everything that was set, without the registered defaults.
  public var stored: [String: Any] { values.withLockUnchecked { $0.stored } }

  // The other typed readers and writers (`string(forKey:)`, `set(_: Bool, forKey:)`, ...) go through these three.
  public override func object(forKey defaultName: String) -> Any? {
    values.withLockUnchecked { $0.stored[defaultName] ?? $0.registered[defaultName] }
  }

  public override func set(_ value: Any?, forKey defaultName: String) {
    let copy = value.map { Self.copy($0, defaultName) }
    values.withLockUnchecked { $0.stored[defaultName] = copy }
  }

  public override func removeObject(forKey defaultName: String) {
    values.withLockUnchecked { $0.stored[defaultName] = nil }
  }

  /// A suite reads text more strictly than the inherited method: only "1", "true" and "yes", in any case, are true.
  public override func bool(forKey defaultName: String) -> Bool {
    guard let text = object(forKey: defaultName) as? String else { return super.bool(forKey: defaultName) }
    return ["1", "true", "yes"].contains(text.lowercased())
  }

  /// Text is a number for a suite only when it ends with it ("2.5", "12abc" and "12 " are 0), within 32 bits.
  public override func integer(forKey defaultName: String) -> Int {
    guard let text = object(forKey: defaultName) as? String else { return super.integer(forKey: defaultName) }
    let scanner = Scanner(string: text)
    guard let number = scanner.scanInt32(), scanner.currentIndex == text.endIndex else { return 0 }
    return Int(number)
  }

  /// Kept in this object; the inherited method would write into the registration domain of the whole process.
  public override func register(defaults registrationDictionary: [String: Any]) {
    let copies = registrationDictionary.map { ($0.key, Self.copy($0.value, $0.key)) }
    values.withLockUnchecked { state in for (key, value) in copies { state.registered[key] = value } }
  }

  public override func dictionaryRepresentation() -> [String: Any] {
    values.withLockUnchecked { $0.registered.merging($0.stored) { $1 } }
  }

  /// The stored values for this object's own domain, nil when empty; nil for every other name.
  public override func persistentDomain(forName domainName: String) -> [String: Any]? {
    guard domainName == domain else { return nil }
    let stored = stored
    return stored.isEmpty ? nil : stored
  }

  public override func synchronize() -> Bool { true }

  // These would reach the preferences service.
  public override func setPersistentDomain(_ domain: [String: Any], forName domainName: String) { unsupported() }
  public override func removePersistentDomain(forName domainName: String) { unsupported() }
  public override func addSuite(named suiteName: String) { unsupported() }

  private func unsupported(_ function: String = #function) -> Never {
    preconditionFailure("MemoryDefaults does not support \(function)")
  }

  private static func copy(_ value: Any, _ key: String) -> Any {
    guard let copy = CFPropertyListCreateDeepCopy(nil, value as CFPropertyList, 0) else {
      preconditionFailure("\(key) is not a property list value")
    }
    return copy
  }
}
