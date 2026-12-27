import EngineAPI

// MARK: - Rule 32 (#616, #629): engine settings

extension EngineContract {
  public static func cookieBlockingIsReadBackAndResetForgetsTheChoice(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    guard let preferences = engine.preferences, preferences.thirdPartyCookieBlocking != nil else {
      throw ContractNotApplicable(driver: "thirdPartyCookieBlocking")
    }
    defer { preferences.resetThirdPartyCookieBlocking() }
    preferences.resetThirdPartyCookieBlocking()
    try require(preferences.thirdPartyCookieBlocking == EnginePreference(true), "blocked until the user allows them")
    for isBlocking in [false, true, false] {
      preferences.setThirdPartyCookieBlocking(isBlocking)
      try require(preferences.thirdPartyCookieBlocking == EnginePreference(isBlocking), "\(isBlocking) is read back")
    }
    preferences.resetThirdPartyCookieBlocking()
    try require(preferences.thirdPartyCookieBlocking == EnginePreference(true), "reset forgets the choice")
  }

  public static func safeBrowsingIsReadBackAndResetForgetsTheChoice(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    guard let preferences = engine.preferences, preferences.safeBrowsing != nil else {
      throw ContractNotApplicable(driver: "safeBrowsing")
    }
    defer { preferences.resetSafeBrowsing() }
    preferences.resetSafeBrowsing()
    try require(preferences.safeBrowsing == EnginePreference(.standard), "standard until the user chooses")
    let levels = preferences.safeBrowsingLevels
    try require(levels.contains(.standard), "the default can be chosen")
    for level in SafeBrowsingLevel.allCases {
      let before = preferences.safeBrowsing
      try require(preferences.setSafeBrowsing(level) == levels.contains(level), "\(level) is taken only when offered")
      let after = levels.contains(level) ? EnginePreference(level) : before
      try require(preferences.safeBrowsing == after, "\(level) is read back")
    }
    preferences.resetSafeBrowsing()
    try require(preferences.safeBrowsing == EnginePreference(.standard), "reset forgets the choice")
  }

  public static func defaultPermissionsAreReadBackAndRefuseAllow(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    guard let preferences = engine.preferences else { throw ContractNotApplicable(driver: "preferences") }
    let kinds: [SitePermissionKind] = [.location, .camera, .microphone, .notifications, .popups]
    let offered = kinds.filter { preferences.defaultPermission($0) != nil }
    guard !offered.isEmpty else { throw ContractNotApplicable(driver: "defaultPermission") }
    defer { offered.forEach(preferences.resetDefaultPermission) }
    for kind in offered {
      let start: PermissionSetting = kind == .popups ? .block : .ask
      let other: PermissionSetting = kind == .popups ? .allow : .block
      let refused: PermissionSetting = kind == .popups ? .ask : .allow
      preferences.resetDefaultPermission(kind)
      try require(preferences.defaultPermission(kind) == EnginePreference(start), "\(kind) starts as \(start)")
      try require(!preferences.setDefaultPermission(kind, to: refused), "\(kind) refuses \(refused)")
      try require(preferences.defaultPermission(kind) == EnginePreference(start), "refused, \(kind) is unchanged")
      try require(preferences.setDefaultPermission(kind, to: other), "\(kind) takes \(other)")
      try require(preferences.defaultPermission(kind) == EnginePreference(other), "\(kind) reads \(other) back")
      preferences.resetDefaultPermission(kind)
      try require(preferences.defaultPermission(kind) == EnginePreference(start), "reset forgets it for \(kind)")
    }
  }
}
