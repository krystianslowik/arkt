import EngineAPI
import EngineAPITestSupport
import Testing

/// The engine settings (#616, #628, #629): an engine offers none unless it is given them,
/// each preference can be missing on its own, and the test double refuses what a real engine must refuse.
@MainActor
struct EnginePreferencesTests {
  /// Implements nothing: what the protocol's defaults answer.
  private final class Bare: EnginePreferences {}

  @Test func anEngineHasNoneByItself() {
    #expect(InMemoryEngine().preferences == nil)
  }

  @Test func everyPreferenceIsNotAvailableByDefault() {
    let bare = Bare()
    #expect(bare.thirdPartyCookieBlocking == nil)
    #expect(bare.safeBrowsing == nil && bare.safeBrowsingLevels.isEmpty)
    #expect(!bare.setSafeBrowsing(.standard))
    #expect(SitePermissionKind.allCases.allSatisfy { bare.defaultPermission($0) == nil })
    #expect(!bare.setDefaultPermission(.camera, to: .block))
    #expect(!bare.canSetPageColorScheme)
  }

  // MARK: Third-party cookies

  @Test func cookiesAreBlockedUntilTheUserAllowsThemAndResetForgetsTheChoice() {
    let preferences = InMemoryPreferences()
    #expect(preferences.thirdPartyCookieBlocking == EnginePreference(true))
    preferences.setThirdPartyCookieBlocking(false)
    #expect(preferences.thirdPartyCookieBlocking == EnginePreference(false))
    preferences.resetThirdPartyCookieBlocking()
    #expect(preferences.thirdPartyCookieBlocking == EnginePreference(true))
    #expect(preferences.chosenCookieBlocking == nil, "forgotten, not set to the default")
  }

  /// Else the choice would come back when the policy goes, long after the user reset everything.
  @Test func aManagedCookieSettingIgnoresASetAndAResetForgetsTheChoiceUnderIt() {
    let preferences = InMemoryPreferences()
    preferences.setThirdPartyCookieBlocking(false)
    preferences.managedCookieBlocking = true
    preferences.setThirdPartyCookieBlocking(true)
    #expect(preferences.chosenCookieBlocking == false)
    preferences.resetThirdPartyCookieBlocking()
    #expect(preferences.thirdPartyCookieBlocking == EnginePreference(true, isManaged: true))
    preferences.managedCookieBlocking = nil
    #expect(preferences.chosenCookieBlocking == nil)
    #expect(preferences.thirdPartyCookieBlocking == EnginePreference(true))
  }

  // MARK: Safe Browsing

  @Test func safeBrowsingTakesOnlyTheLevelsThatWork() {
    let preferences = InMemoryPreferences()
    preferences.safeBrowsingLevels = [.standard, .none]
    #expect(preferences.safeBrowsing == EnginePreference(.standard))
    #expect(!preferences.setSafeBrowsing(.enhanced))
    #expect(preferences.setSafeBrowsing(.none))
    #expect(preferences.safeBrowsing == EnginePreference(.none))
    preferences.managedSafeBrowsing = .standard
    #expect(!preferences.setSafeBrowsing(.none))
    preferences.resetSafeBrowsing()
    preferences.managedSafeBrowsing = nil
    #expect(preferences.safeBrowsing == EnginePreference(.standard), "the choice under the policy is gone")
    preferences.safeBrowsingLevels = []
    #expect(preferences.safeBrowsing == nil)
  }

  // MARK: Default permissions

  @Test(arguments: [SitePermissionKind.location, .camera, .microphone, .notifications])
  func allowIsRefusedAsADefault(_ kind: SitePermissionKind) {
    let preferences = InMemoryPreferences()
    #expect(preferences.defaultPermission(kind) == EnginePreference(.ask))
    #expect(!preferences.setDefaultPermission(kind, to: .allow))
    #expect(preferences.defaultPermission(kind) == EnginePreference(.ask))
    #expect(preferences.setDefaultPermission(kind, to: .block))
    #expect(preferences.defaultPermission(kind) == EnginePreference(.block))
  }

  @Test func popUpsAreBlockedByDefaultAndOfferAllow() {
    let preferences = InMemoryPreferences()
    #expect(preferences.defaultPermission(.popups) == EnginePreference(.block))
    #expect(preferences.setDefaultPermission(.popups, to: .allow))
    #expect(!preferences.setDefaultPermission(.popups, to: .ask))
    #expect(preferences.defaultPermission(.popups) == EnginePreference(.allow))
  }

  @Test func aStoredAllowIsReportedAndResetForgetsIt() {
    let preferences = InMemoryPreferences()
    preferences.chosenPermissions[.notifications] = .allow
    #expect(preferences.defaultPermission(.notifications) == EnginePreference(.allow))
    preferences.resetDefaultPermission(.notifications)
    #expect(preferences.defaultPermission(.notifications) == EnginePreference(.ask))
  }

  @Test func aManagedPermissionIgnoresASetAndAResetForgetsTheChoiceUnderIt() {
    let preferences = InMemoryPreferences()
    preferences.chosenPermissions[.camera] = .allow
    preferences.managedPermissions[.camera] = .block
    #expect(!preferences.setDefaultPermission(.camera, to: .ask))
    preferences.resetDefaultPermission(.camera)
    #expect(preferences.defaultPermission(.camera) == EnginePreference(.block, isManaged: true))
    preferences.managedPermissions = [:]
    #expect(preferences.defaultPermission(.camera) == EnginePreference(.ask))
  }
}
