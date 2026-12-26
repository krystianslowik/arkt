import AppKit
import Carbon.HIToolbox
import XCTest

/// The system-wide Opt-Cmd-N with another app in front (#416, BH-130, KB-045). TextEdit is that app; a test
/// skips when it already runs, so a document someone has open stays untouched.
final class LittleArktHotKeyTests: ArktUITestCase {
  private static let otherBundleID = "com.apple.TextEdit"

  private func lookupField(_ app: XCUIApplication) -> XCUIElement { app.textFields[AXID.LittleArktLookup.field] }

  /// Launches Arkt and turns on Settings > Links > "Open Little Arkt when I press Opt-Cmd-N".
  private func launchWithHotKey() throws -> (XCUIApplication, settings: XCUIElement) {
    let app = try launch(try Sandbox())
    app.activate()
    XCTAssertTrue(waitFor(app, .runningForeground), "the app is frontmost before any key")
    try createFirstSpace(in: app)
    app.typeKey(",", modifierFlags: .command)
    let settings = app.windows[AXID.Settings.window]
    XCTAssertTrue(waitFor(settings))
    let hotKey = settings.descendants(matching: .any)[AXID.Settings.control("general", "littleArktHotKey")]
    XCTAssertTrue(waitFor(hotKey))
    if !hotKey.isHittable { settings.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: -2_000) }
    XCTAssertTrue(Waits.until("the switch can be clicked") { hotKey.isHittable })
    hotKey.click()
    return (app, settings)
  }

  /// TextEdit with an empty document, frontmost.
  private func launchOtherApp() throws -> XCUIApplication {
    let other = XCUIApplication(bundleIdentifier: Self.otherBundleID)
    try XCTSkipIf(other.state != .notRunning, "TextEdit is already running")
    addTeardownBlock { @MainActor in other.terminate() }
    other.launchArguments = ["-ApplePersistenceIgnoreState", "YES",
                             "-NSShowAppCentricOpenPanelInsteadOfUntitledFile", "NO"]
    other.launch()
    XCTAssertTrue(waitFor(other.windows.firstMatch))
    XCTAssertTrue(waitFor(other, .runningForeground))
    return other
  }

  /// The app that owns the frontmost ordinary window. Panels above the windows, such as the bar, do not count.
  private func ownerOfFrontWindow() -> String? {
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
    let front = (windows as? [[String: Any]])?.first { $0[kCGWindowLayer as String] as? Int == 0 }
    guard let process = front?[kCGWindowOwnerPID as String] as? pid_t else { return nil }
    return NSRunningApplication(processIdentifier: process)?.bundleIdentifier
  }

  /// The bar takes the keyboard, no Arkt window comes in front of the other app's, and Esc goes back to that app.
  func test_BH130_KB045_theKeyOpensTheBarOverAnotherAppAndEscGoesBack() throws {
    let (app, _) = try launchWithHotKey()
    let other = try launchOtherApp()
    XCTAssertTrue(Waits.until("TextEdit's window in front") { self.ownerOfFrontWindow() == Self.otherBundleID })

    other.typeKey("n", modifierFlags: [.option, .command])
    XCTAssertTrue(waitFor(lookupField(app)), "the bar opens")
    XCTAssertTrue(Shell.element(app, AXID.LittleArktLookup.tag).exists, "with the Little Arkt tag")
    app.typeText("atlas")                                        // no click: the field already has the keyboard
    XCTAssertTrue(waitFor(lookupField(app), value: "atlas"))
    XCTAssertEqual(ownerOfFrontWindow(), Self.otherBundleID, "Arkt's own windows stay where they were")

    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(waitUntilGone(lookupField(app)))
    XCTAssertTrue(waitFor(other, .runningForeground), "the other app is in front again")
    XCTAssertEqual(ownerOfFrontWindow(), Self.otherBundleID)
  }

  /// Over a full-screen app the bar shows on that app's desktop; Return opens the page in Little Arkt.
  func test_BH130_KB045_theBarOpensOverAFullScreenApp() async throws {
    let server = try await fixtureServer()
    let (app, _) = try launchWithHotKey()
    let other = try launchOtherApp()
    let screen = try XCTUnwrap(NSScreen.main).frame.size
    other.typeKey("f", modifierFlags: [.control, .command])
    XCTAssertTrue(Waits.until("TextEdit fills the screen") { other.windows.firstMatch.frame.size == screen })

    other.typeKey("n", modifierFlags: [.option, .command])
    let field = lookupField(app)
    XCTAssertTrue(Waits.until("the bar over the full-screen window") { field.exists && field.isHittable })
    XCTAssertEqual(ownerOfFrontWindow(), Self.otherBundleID, "the full-screen window is still on screen")

    app.typeText(server.page("alpha"))
    app.typeKey(.return, modifierFlags: [])
    let little = app.windows[AXID.LittleArkt.window]
    XCTAssertTrue(waitFor(little))
    XCTAssertTrue(waitUntilGone(field), "the bar is gone")
    XCTAssertTrue(Waits.until("the Little Arkt window can be used") { little.isHittable })
  }

  /// Another app holds the combination: Settings says so, and the menu item still opens the bar.
  func test_KB045_aTakenKeyIsNamedInSettingsAndTheMenuStillWorks() throws {
    var held: EventHotKeyRef?
    let status = RegisterEventHotKey(UInt32(kVK_ANSI_N), UInt32(cmdKey | optionKey), EventHotKeyID(signature: 1, id: 1),
                                     GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &held)
    XCTAssertEqual(status, noErr, "the test holds the combination")
    defer { UnregisterEventHotKey(held) }

    let (app, settings) = try launchWithHotKey()
    let notice = settings.staticTexts.matching(
      NSPredicate(format: "value == %@", "\u{2325}\u{2318}N is used by another app.")).firstMatch
    XCTAssertTrue(waitFor(notice))

    app.menuBars.menuBarItems["File"].click()
    let item = app.menuBars.menuItems["New Little Arkt Window"]
    XCTAssertTrue(Waits.until("the menu item can be clicked") { item.isHittable })
    item.click()
    XCTAssertTrue(waitFor(lookupField(app)))
  }
}
