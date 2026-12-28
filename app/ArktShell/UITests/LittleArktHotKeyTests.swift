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

  /// Whether `window` of Arkt is the frontmost ordinary window on the desktop that shows. The system's list has only
  /// what is on screen, so a window on another desktop does not count, although the test tool may still find it.
  private func isInFront(_ window: XCUIElement, of process: pid_t) -> Bool {
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
    guard let front = (windows as? [[String: Any]])?.first(where: { $0[kCGWindowLayer as String] as? Int == 0 }),
          front[kCGWindowOwnerPID as String] as? pid_t == process,
          let bounds = front[kCGWindowBounds as String] as? NSDictionary,
          let frame = CGRect(dictionaryRepresentation: bounds) else { return false }
    return frame == window.frame
  }

  /// The process of the Arkt under test.
  private func arktProcess() throws -> NSRunningApplication {
    let id = try XCTUnwrap(Bundle(url: Self.appURL())?.bundleIdentifier)
    return try XCTUnwrap(NSRunningApplication.runningApplications(withBundleIdentifier: id).first)
  }

  /// Every key goes through the other app's element, as it does for a user: Arkt is never told to come forward.
  private func openBar(of app: XCUIApplication, over other: XCUIApplication) {
    other.typeKey("n", modifierFlags: [.option, .command])
    XCTAssertTrue(waitFor(lookupField(app)), "the bar opens")
  }

  /// Puts `text` into the bar with one key. The test tool waits about ten seconds for the other app to take each key
  /// that goes to the bar, so typing letter by letter runs into its time limit.
  private func paste(_ text: String, over other: XCUIApplication) {
    NSPasteboard.general.clearContents()
    XCTAssertTrue(NSPasteboard.general.setString(text, forType: .string))
    other.typeKey("v", modifierFlags: .command)
  }

  /// Whether the window server shows a visible window of `process` above the ordinary ones: the bar. While Arkt is
  /// hidden the test tool does not find the bar's elements.
  private func isBarOnScreen(of process: pid_t) -> Bool {
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
    return (windows as? [[String: Any]] ?? []).contains {
      $0[kCGWindowOwnerPID as String] as? pid_t == process
        && $0[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.statusWindow))
        && ($0[kCGWindowAlpha as String] as? Double ?? 0) > 0
    }
  }

  private func assertOnlyTheBarIsInFront(_ app: XCUIApplication, line: UInt = #line) {
    Waits.stays("Arkt behind the other app", line: line) {
      app.state == .runningBackground && self.ownerOfFrontWindow() == Self.otherBundleID
    }
    XCTAssertEqual(app.state, .runningBackground, "Arkt is not the active app", line: line)
    XCTAssertEqual(ownerOfFrontWindow(), Self.otherBundleID, "Arkt's own windows stay where they were", line: line)
  }

  /// The bar takes the keyboard, no Arkt window comes in front of the other app's, and Esc goes back to that app.
  func test_BH130_KB045_theKeyOpensTheBarOverAnotherAppAndEscGoesBack() throws {
    let (app, _) = try launchWithHotKey()
    let other = try launchOtherApp()
    XCTAssertTrue(Waits.until("TextEdit's window in front") { self.ownerOfFrontWindow() == Self.otherBundleID })

    openBar(of: app, over: other)
    XCTAssertTrue(Shell.element(app, AXID.LittleArktLookup.tag).exists, "with the Little Arkt tag")
    paste("atlas", over: other)                                  // no click: the field already has the keyboard
    XCTAssertTrue(waitFor(lookupField(app), value: "atlas"))
    assertOnlyTheBarIsInFront(app)

    other.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(waitUntilGone(lookupField(app)))
    assertOnlyTheBarIsInFront(app)
    let text = other.textViews.firstMatch
    XCTAssertEqual(text.value as? String, "", "nothing was typed into the document")
    other.typeText("back")
    XCTAssertTrue(waitFor(text, value: "back"), "the other app has the keyboard again")
  }

  /// Paste works in the bar, and a click into the other app closes it.
  func test_BH130_pasteWorksAndAClickInTheOtherAppClosesTheBar() throws {
    let (app, _) = try launchWithHotKey()
    let other = try launchOtherApp()

    openBar(of: app, over: other)
    paste("pasted words", over: other)
    XCTAssertTrue(waitFor(lookupField(app), value: "pasted words"))
    other.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)).click()
    XCTAssertTrue(waitUntilGone(lookupField(app)))
    assertOnlyTheBarIsInFront(app)
  }

  /// Arkt hidden with Cmd-H: only the bar shows. Cmd-Q in the bar closes it and quits neither app; Return opens the
  /// page in front of the other app.
  func test_BH130_theBarOpensWhileArktIsHiddenAndCommandQQuitsNothing() async throws {
    let server = try await fixtureServer()
    let (app, _) = try launchWithHotKey()
    let other = try launchOtherApp()
    app.activate()
    XCTAssertTrue(waitFor(app, .runningForeground))
    app.typeKey("h", modifierFlags: .command)
    XCTAssertTrue(waitFor(app, .runningBackground))
    other.activate()
    XCTAssertTrue(waitFor(other, .runningForeground))
    let arkt = try arktProcess()
    XCTAssertTrue(arkt.isHidden)

    let process = arkt.processIdentifier
    XCTAssertFalse(isBarOnScreen(of: process))
    other.typeKey("n", modifierFlags: [.option, .command])
    XCTAssertTrue(Waits.until("the bar opens") { self.isBarOnScreen(of: process) })
    XCTAssertTrue(arkt.isHidden, "Arkt's windows stay hidden")
    assertOnlyTheBarIsInFront(app)
    other.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(Waits.until("Cmd-Q closes the bar") { !self.isBarOnScreen(of: process) })
    XCTAssertFalse(arkt.isTerminated, "Cmd-Q did not quit Arkt")
    XCTAssertEqual(other.state, .runningForeground, "Cmd-Q did not quit the other app")
    assertOnlyTheBarIsInFront(app)

    other.typeKey("n", modifierFlags: [.option, .command])
    XCTAssertTrue(Waits.until("the bar opens again") { self.isBarOnScreen(of: process) })
    paste(server.page("alpha"), over: other)
    other.typeKey(.return, modifierFlags: [])
    let little = app.windows[AXID.LittleArkt.window]
    XCTAssertTrue(waitFor(little))
    XCTAssertTrue(waitFor(app, .runningForeground), "Arkt comes forward for the page")
    XCTAssertTrue(Waits.until("the Little Arkt window can be used") { little.isHittable })
    XCTAssertFalse(arkt.isHidden)
    XCTAssertTrue(Waits.until("in front of the other app's window") { self.isInFront(little, of: process) })
  }

  /// Over a full-screen app the bar shows on that app's desktop; Return opens the page in Little Arkt, in front.
  func test_BH130_KB045_theBarOpensOverAFullScreenApp() async throws {
    let server = try await fixtureServer()
    let (app, _) = try launchWithHotKey()
    let other = try launchOtherApp()
    let screen = try XCTUnwrap(NSScreen.main).frame.size
    other.typeKey("f", modifierFlags: [.control, .command])
    XCTAssertTrue(Waits.until("TextEdit fills the screen") { other.windows.firstMatch.frame.size == screen })

    openBar(of: app, over: other)
    let field = lookupField(app)
    XCTAssertTrue(Waits.until("the bar over the full-screen window") { field.isHittable })
    assertOnlyTheBarIsInFront(app)

    paste(server.page("alpha"), over: other)
    XCTAssertTrue(waitFor(field, value: server.page("alpha")))
    other.typeKey(.return, modifierFlags: [])
    let little = app.windows[AXID.LittleArkt.window]
    XCTAssertTrue(waitFor(little))
    XCTAssertTrue(waitUntilGone(field), "the bar is gone")
    XCTAssertTrue(waitFor(app, .runningForeground), "Arkt comes forward for the page")
    XCTAssertTrue(Waits.until("the Little Arkt window can be used") { little.isHittable })
    let process = try arktProcess().processIdentifier
    XCTAssertTrue(Waits.until("in front on the desktop that shows") { self.isInFront(little, of: process) })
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
