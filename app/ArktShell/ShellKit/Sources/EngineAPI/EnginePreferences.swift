import Foundation

// The engine settings the Settings window edits (#616, #628, #629), as plain values. Every member has a default that
// says "not available", so an engine can add them one at a time; the shell draws a row only for what it offers.

/// The value a preference has now, whoever chose it.
public struct EnginePreference<Value: Equatable & Sendable>: Equatable, Sendable {
  public var value: Value
  /// A policy or an extension decides it: the user's choice has no effect.
  public var isManaged: Bool

  public init(_ value: Value, isManaged: Bool = false) {
    self.value = value
    self.isManaged = isManaged
  }
}

/// What pages get for `prefers-color-scheme`.
public enum PageColorScheme: String, CaseIterable, Sendable {
  case light, dark
  /// Follows the app's appearance, live.
  case automatic
}

/// One set of preferences for every profile, those created later included. The engine keeps the cookie setting and the
/// default permissions, with their defaults: the shell writes one only when the user changes it, and reads it again
/// afterwards. A managed preference ignores a set; a reset still forgets the choice under it, so that it does not come
/// back when the policy goes. What an engine offers does not change while it runs.
@MainActor
public protocol EnginePreferences: AnyObject {
  // MARK: Third-party cookies (#616)

  /// Whether sites may not use cookies inside other sites; on until the user turns it off. Nil: not available.
  var thirdPartyCookieBlocking: EnginePreference<Bool>? { get }
  /// The user's choice, for the requests that follow. Incognito windows always block once they have a profile of their
  /// own (#557); until then, and in Blank windows, the choice counts too.
  func setThirdPartyCookieBlocking(_ isBlocking: Bool)
  /// Forgets the user's choice.
  func resetThirdPartyCookieBlocking()

  // MARK: Default permissions (#629)

  /// What a site without a choice of its own gets. Nil: not available for `kind`.
  func defaultPermission(_ kind: SitePermissionKind) -> EnginePreference<PermissionSetting>?
  /// Returns false, with nothing changed, for a setting the engine does not accept as a default: Allow for location,
  /// camera, microphone and notifications. Sites with a choice of their own keep it.
  @discardableResult func setDefaultPermission(_ kind: SitePermissionKind, to setting: PermissionSetting) -> Bool
  /// Forgets the user's choice for `kind`, a stored Allow included. Sites with a choice of their own keep it.
  func resetDefaultPermission(_ kind: SitePermissionKind)

  // MARK: Light and dark pages (#628)

  /// Whether `setPageColorScheme` works.
  var canSetPageColorScheme: Bool { get }
  /// For every profile and private windows, at once. The engine does not store it: the shell sets it at each start,
  /// before the first window. The value it already has changes nothing.
  func setPageColorScheme(_ scheme: PageColorScheme)
}

extension EnginePreferences {
  public var thirdPartyCookieBlocking: EnginePreference<Bool>? { nil }
  public func setThirdPartyCookieBlocking(_ isBlocking: Bool) {}
  public func resetThirdPartyCookieBlocking() {}
  public func defaultPermission(_ kind: SitePermissionKind) -> EnginePreference<PermissionSetting>? { nil }
  @discardableResult
  public func setDefaultPermission(_ kind: SitePermissionKind, to setting: PermissionSetting) -> Bool { false }
  public func resetDefaultPermission(_ kind: SitePermissionKind) {}
  public var canSetPageColorScheme: Bool { false }
  public func setPageColorScheme(_ scheme: PageColorScheme) {}
}

extension EngineClient {
  public var preferences: (any EnginePreferences)? { nil }
}
