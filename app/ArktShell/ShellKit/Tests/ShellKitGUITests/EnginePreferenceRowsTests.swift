import AppKit
import EngineAPI
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// The Settings rows the engine keeps or applies (#616, #628, #629): hidden until the engine offers them, written only
/// when the user changes them, always showing what the engine reads back, and covered by Reset all settings.
@MainActor
final class EnginePreferenceRowsTests: XCTestCase {
  private var controllers: [SettingsWindowController] = []

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  override func tearDown() async throws {
    for controller in controllers {
      controller.resetSheet?.dismiss()
      controller.window?.close()
    }
    controllers = []
  }

  private func make(_ preferences: InMemoryPreferences?, settings: AppSettings = .ephemeral(),
                    pane: SettingsPane = .privacy) -> SettingsWindowController {
    var services = SettingsServices()
    services.enginePreferences = preferences
    let controller = SettingsWindowController(settings: settings, services: services)
    controllers.append(controller)
    controller.show(pane: pane)
    return controller
  }

  private func shown<T: NSView>(_ pane: String, _ setting: String, in controller: SettingsWindowController,
                                as type: T.Type = T.self) -> T? {
    func find(_ view: NSView) -> NSView? {
      if view.accessibilityIdentifier() == AXID.Settings.control(pane, setting) { return view }
      return view.subviews.lazy.compactMap(find).first
    }
    return controller.window?.contentView.flatMap(find) as? T
  }

  private func cookies(_ controller: SettingsWindowController) throws -> SettingsSwitch {
    try XCTUnwrap(shown("privacy", "blockThirdPartyCookies", in: controller))
  }

  private func permission(_ kind: SitePermissionKind, _ controller: SettingsWindowController) throws
    -> SettingsPopUpButton {
    try XCTUnwrap(shown("privacy", "permission.\(kind.rawValue)", in: controller), kind.rawValue)
  }

  private func comingLater(_ controller: SettingsWindowController, _ pane: SettingsPane) -> String? {
    controller.builtPane(pane)?.blocks.compactMap { ($0 as? SettingsComingLaterView)?.label.stringValue }.first
  }

  private func sections(_ controller: SettingsWindowController) -> [String] {
    let titles: Set<String> = ["Tracking", "Site permissions", "Crash reports", "Websites", "Toolbar", "Sidebar"]
    return controller.visibleTexts().filter(titles.contains)
  }

  // MARK: Hidden until offered

  func testNoRowShowsWithoutTheEngine() {
    let controller = make(nil)
    XCTAssertEqual(sections(controller), ["Crash reports"])
    XCTAssertEqual(comingLater(controller, .privacy), "Coming later: tracking protection, Safe Browsing, default site "
                     + "permissions and clearing browsing data.")
    controller.show(pane: .appearance)
    XCTAssertEqual(sections(controller), ["Toolbar", "Sidebar"])
    XCTAssertEqual(comingLater(controller, .appearance), "Coming later: light or dark websites, and sound effects.")
  }

  func testEachRowComesOnItsOwnAndTakesItsWordsOffTheLastLine() {
    let preferences = InMemoryPreferences()
    preferences.offeredPermissions = []
    preferences.canSetPageColorScheme = false
    var controller = make(preferences)
    XCTAssertEqual(sections(controller), ["Tracking", "Crash reports"])
    XCTAssertEqual(comingLater(controller, .privacy),
                   "Coming later: Safe Browsing, default site permissions and clearing browsing data.")
    controller.show(pane: .appearance)
    XCTAssertEqual(sections(controller), ["Toolbar", "Sidebar"])

    preferences.offersCookieBlocking = false
    preferences.offeredPermissions = [.camera]
    preferences.canSetPageColorScheme = true
    controller = make(preferences)
    XCTAssertEqual(sections(controller), ["Site permissions", "Crash reports"])
    XCTAssertNil(shown("privacy", "permission.location", in: controller) as NSView?)
    XCTAssertEqual(comingLater(controller, .privacy),
                   "Coming later: tracking protection, Safe Browsing and clearing browsing data.")
    controller.show(pane: .appearance)
    XCTAssertEqual(sections(controller), ["Websites", "Toolbar", "Sidebar"])
    XCTAssertEqual(comingLater(controller, .appearance), "Coming later: sound effects.")
  }

  func testWithEverythingTheGroupsFollowTheDesign() {
    let controller = make(InMemoryPreferences())
    XCTAssertEqual(sections(controller), ["Tracking", "Site permissions", "Crash reports"])
    XCTAssertEqual(comingLater(controller, .privacy), "Coming later: Safe Browsing and clearing browsing data.")
  }

  // MARK: Third-party cookies

  /// On by default, and a stored Off stays: opening and leaving the pane writes nothing.
  func testShowingTheRowsNeverWrites() throws {
    let preferences = InMemoryPreferences()
    XCTAssertTrue(try cookies(make(preferences)).isOn)
    preferences.chosenCookieBlocking = false
    preferences.chosenPermissions[.location] = .allow
    let controller = make(preferences)
    XCTAssertFalse(try cookies(controller).isOn)
    controller.show(pane: .appearance)
    controller.show(pane: .privacy)
    controller.refreshLiveRows()
    XCTAssertEqual(preferences.calls, [])
    XCTAssertEqual(preferences.chosenCookieBlocking, false)
  }

  func testAClickOnTheSwitchWritesTheUsersChoice() throws {
    let preferences = InMemoryPreferences()
    let toggle = try cookies(make(preferences))
    XCTAssertEqual(toggle.accessibilityLabel(), "Block third-party cookies")
    toggle.performClick(nil)
    XCTAssertEqual(preferences.calls, [.setCookieBlocking(false)])
    XCTAssertFalse(toggle.isOn)
    toggle.performClick(nil)
    XCTAssertEqual(preferences.chosenCookieBlocking, true)
  }

  func testAManagedSettingIsLockedAndSaysWhyUntilItIsFreeAgain() throws {
    let preferences = InMemoryPreferences()
    preferences.managedCookieBlocking = false
    preferences.managedPermissions[.camera] = .block
    let controller = make(preferences)
    let toggle = try cookies(controller)
    let camera = try permission(.camera, controller)
    XCTAssertFalse(toggle.isOn)
    XCTAssertFalse(toggle.isEnabled)
    XCTAssertEqual(toggle.enclosingSettingsRow?.captionText, "Set by a policy or an extension")
    XCTAssertEqual(camera.selectedTitle, "Block")
    XCTAssertFalse(camera.isEnabled)
    XCTAssertEqual(camera.enclosingSettingsRow?.captionText, "Set by a policy or an extension")
    XCTAssertTrue(try permission(.location, controller).isEnabled)
    let height = try XCTUnwrap(controller.window).frame.height

    preferences.managedCookieBlocking = nil
    preferences.managedPermissions = [:]
    controller.refreshLiveRows()                     // the window comes forward
    XCTAssertTrue(toggle.isOn)
    XCTAssertTrue(toggle.isEnabled)
    XCTAssertEqual(toggle.enclosingSettingsRow?.captionText, "Some sign-ins and embedded content may stop working.")
    XCTAssertEqual(camera.selectedTitle, "Ask")
    XCTAssertTrue(camera.isEnabled)
    XCTAssertEqual(camera.enclosingSettingsRow?.captionText, "")
    XCTAssertLessThan(try XCTUnwrap(controller.window).frame.height, height, "the window follows the shorter pane")
  }

  /// A policy that arrives while the pane shows wins over the click, and the switch does not claim otherwise.
  func testARefusedChoiceGoesBackToWhatTheEngineHas() throws {
    let preferences = InMemoryPreferences()
    let controller = make(preferences)
    let toggle = try cookies(controller)
    let camera = try permission(.camera, controller)
    preferences.managedCookieBlocking = true
    preferences.managedPermissions[.camera] = .ask
    toggle.performClick(nil)
    camera.select("Block")
    XCTAssertTrue(toggle.isOn)
    XCTAssertEqual(camera.selectedTitle, "Ask")
    XCTAssertFalse(camera.isEnabled)
  }

  // MARK: Default permissions

  func testAllowIsOfferedOnlyForPopUps() throws {
    let preferences = InMemoryPreferences()
    let controller = make(preferences)
    for kind in [SitePermissionKind.location, .camera, .microphone, .notifications] {
      let popUp = try permission(kind, controller)
      XCTAssertEqual(popUp.items, ["Ask", "Block"], kind.rawValue)
      XCTAssertEqual(popUp.selectedTitle, "Ask", kind.rawValue)
      popUp.select("Block")
      XCTAssertEqual(preferences.chosenPermissions[kind], .block, kind.rawValue)
    }
    let popUps = try permission(.popups, controller)
    XCTAssertEqual(popUps.items, ["Allow", "Block"])
    XCTAssertEqual(popUps.selectedTitle, "Block")
    XCTAssertEqual(popUps.accessibilityLabel(), "Pop-ups and redirects")
    popUps.select("Allow")
    XCTAssertEqual(preferences.chosenPermissions[.popups], .allow)
  }

  /// Another settings page can have stored Allow: the row says so, and offers only Ask and Block to change it.
  func testAStoredAllowIsShownAndCanOnlyBeLeft() throws {
    let preferences = InMemoryPreferences()
    preferences.chosenPermissions[.location] = .allow
    let controller = make(preferences)
    let popUp = try permission(.location, controller)
    XCTAssertEqual(popUp.selectedTitle, "Allow")
    XCTAssertEqual(popUp.items, ["Ask", "Block"])
    popUp.select("Allow")
    XCTAssertEqual(preferences.calls, [])
    popUp.select("Ask")
    XCTAssertEqual(preferences.calls, [.setPermission(.location, .ask)])
    XCTAssertEqual(popUp.selectedTitle, "Ask")
    preferences.chosenPermissions[.location] = .allow
    controller.refreshLiveRows()
    XCTAssertEqual(popUp.selectedTitle, "Allow", "a value from elsewhere shows too")
  }

  /// The picker is as wide as its title and stays at the row's end.
  func testThePickerKeepsItsPlaceWhenItsTitleChanges() throws {
    let controller = make(InMemoryPreferences())
    let popUp = try permission(.camera, controller)
    let row = try XCTUnwrap(popUp.enclosingSettingsRow)
    let end = popUp.frame.maxX
    popUp.select("Block")
    row.layoutSubtreeIfNeeded()
    XCTAssertEqual(popUp.frame.maxX, end)
    XCTAssertEqual(popUp.frame.width, popUp.intrinsicContentSize.width)
  }

  // MARK: Websites use

  func testWebsitesUseStoresTheChoice() throws {
    let settings = AppSettings.ephemeral()
    let controller = make(InMemoryPreferences(), settings: settings, pane: .appearance)
    let control: SettingsSegmentedControl = try XCTUnwrap(shown("appearance", "websiteColorScheme", in: controller))
    XCTAssertEqual(control.segments, ["Light", "Dark", "Automatic"])
    XCTAssertEqual(control.selectedIndex, 2)
    control.onChange?(1)
    XCTAssertEqual(settings.websiteColorScheme, .dark)
    XCTAssertEqual(control.selectedIndex, 1)
    settings.websiteColorScheme = .light
    XCTAssertEqual(control.selectedIndex, 0, "a change from elsewhere shows")
  }

  // MARK: Reset all settings

  /// The engine forgets what the user chose; it is not told a default, which would count as a choice.
  func testResetForgetsTheChoicesAndTheRowsFollow() throws {
    let preferences = InMemoryPreferences()
    preferences.chosenCookieBlocking = false
    preferences.chosenPermissions = [.location: .allow, .camera: .block, .microphone: .allow,
                                     .popups: .allow]
    preferences.managedPermissions[.microphone] = .block
    let settings = AppSettings.ephemeral()
    settings.websiteColorScheme = .dark
    let controller = make(preferences, settings: settings)
    let toggle = try cookies(controller)

    controller.show(pane: .advanced)
    controller.askToResetSettings()
    try XCTUnwrap(controller.resetSheet).view.primaryButton.performClick(nil)

    XCTAssertEqual(preferences.calls, [
      .resetCookieBlocking, .resetPermission(.location), .resetPermission(.camera), .resetPermission(.microphone),
      .resetPermission(.notifications), .resetPermission(.popups),
    ])
    XCTAssertNil(preferences.chosenCookieBlocking)
    XCTAssertEqual(preferences.chosenPermissions, [:])
    XCTAssertEqual(settings.websiteColorScheme, .automatic)
    controller.show(pane: .privacy)
    XCTAssertTrue(toggle.isOn)
    XCTAssertEqual(try permission(.location, controller).selectedTitle, "Ask")
    XCTAssertEqual(try permission(.camera, controller).selectedTitle, "Ask")
    XCTAssertEqual(try permission(.popups, controller).selectedTitle, "Block")
    XCTAssertEqual(try permission(.microphone, controller).selectedTitle, "Block", "a managed value stays")
    preferences.managedPermissions = [:]
    controller.refreshLiveRows()
    XCTAssertEqual(try permission(.microphone, controller).selectedTitle, "Ask", "the choice under it is gone")
  }

  func testCancellingTheResetLeavesTheEngineAlone() throws {
    let preferences = InMemoryPreferences()
    preferences.chosenCookieBlocking = false
    let controller = make(preferences, pane: .advanced)
    controller.askToResetSettings()
    try XCTUnwrap(controller.resetSheet?.view.cancelButton).performClick(nil)
    XCTAssertEqual(preferences.calls, [])
  }
}
