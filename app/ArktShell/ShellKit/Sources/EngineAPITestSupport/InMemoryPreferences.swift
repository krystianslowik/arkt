import EngineAPI

/// Engine preferences that exist only in this object (#616, #628, #629). Tests give it to an engine's `preferences`; no
/// engine has one by itself. The defaults are the ones Arkt's engine has.
@MainActor
public final class InMemoryPreferences: EnginePreferences {
  public enum Call: Equatable, Sendable {
    case setCookieBlocking(Bool)
    case resetCookieBlocking
    case setPermission(SitePermissionKind, PermissionSetting)
    case resetPermission(SitePermissionKind)
    case setColorScheme(PageColorScheme)
  }

  /// What this engine offers; a test takes some away.
  public var offersCookieBlocking = true
  public var offeredPermissions: Set<SitePermissionKind> = [.location, .camera, .microphone, .notifications, .popups]
  public var canSetPageColorScheme = true

  /// What the user chose; nil: never chose. A test may store what the calls refuse, as another browser version could.
  public var chosenCookieBlocking: Bool?
  public var chosenPermissions: [SitePermissionKind: PermissionSetting] = [:]
  /// What a policy or an extension sets.
  public var managedCookieBlocking: Bool?
  public var managedPermissions: [SitePermissionKind: PermissionSetting] = [:]
  public private(set) var pageColorScheme = PageColorScheme.automatic
  /// Every call that writes, in order.
  public private(set) var calls: [Call] = []

  public init() {}

  public var thirdPartyCookieBlocking: EnginePreference<Bool>? {
    guard offersCookieBlocking else { return nil }
    if let managedCookieBlocking { return EnginePreference(managedCookieBlocking, isManaged: true) }
    return EnginePreference(chosenCookieBlocking ?? true)
  }

  public func setThirdPartyCookieBlocking(_ isBlocking: Bool) {
    calls.append(.setCookieBlocking(isBlocking))
    guard offersCookieBlocking, managedCookieBlocking == nil else { return }
    chosenCookieBlocking = isBlocking
  }

  public func resetThirdPartyCookieBlocking() {
    calls.append(.resetCookieBlocking)
    guard managedCookieBlocking == nil else { return }
    chosenCookieBlocking = nil
  }

  public func defaultPermission(_ kind: SitePermissionKind) -> EnginePreference<PermissionSetting>? {
    guard offeredPermissions.contains(kind) else { return nil }
    if let managed = managedPermissions[kind] { return EnginePreference(managed, isManaged: true) }
    return EnginePreference(chosenPermissions[kind] ?? InMemoryEngine.defaultSetting(kind))
  }

  @discardableResult
  public func setDefaultPermission(_ kind: SitePermissionKind, to setting: PermissionSetting) -> Bool {
    calls.append(.setPermission(kind, setting))
    let accepted: [PermissionSetting] = kind == .popups ? [.allow, .block] : [.ask, .block]
    guard offeredPermissions.contains(kind), managedPermissions[kind] == nil, accepted.contains(setting) else {
      return false
    }
    chosenPermissions[kind] = setting
    return true
  }

  public func resetDefaultPermission(_ kind: SitePermissionKind) {
    calls.append(.resetPermission(kind))
    guard managedPermissions[kind] == nil else { return }
    chosenPermissions[kind] = nil
  }

  public func setPageColorScheme(_ scheme: PageColorScheme) {
    calls.append(.setColorScheme(scheme))
    guard canSetPageColorScheme else { return }
    pageColorScheme = scheme
  }
}
