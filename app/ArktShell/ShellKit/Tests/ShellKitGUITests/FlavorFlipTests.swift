import AppKit
import CoreBridge
import EngineAPITestSupport
@testable import Motion
import XCTest
@_spi(Smoke) @testable import ShellUI

/// The light/dark flip of the sidebar chrome during a Space switch (#275): the colors change in the frame that
/// crosses halfway, and everything that does not show then waits, so that frame stays short. The frame's cost is
/// measured in `SpaceSwipeHitchTests`.
@MainActor
final class FlavorFlipTests: XCTestCase {
  private var controller: ShellWindowController!
  private var sidebar: StubSidebar!
  private var container: SidebarContainerView { controller.sidebarController.view }
  /// The work the container put off until after rest; run by hand, so no test waits on a clock.
  private var afterRest: [@MainActor () -> Void] = []
  /// What the app runs instead: the container's own delay.
  private var realAfterRest: (@MainActor (@escaping @MainActor () -> Void) -> Void)?

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    sidebar = StubSidebar.sample()
    controller = ShellWindowController(engine: InMemoryEngine(), sidebar: sidebar)
    controller.window?.animationBehavior = .none
    controller.showWindow(nil)
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    realAfterRest = container.afterRest
    container.afterRest = { [weak self] in self?.afterRest.append($0) }
    container.mouseButtonsDown = { false }
    controller.pager.jump(to: 1)
    XCTAssertEqual(container.flavor, .light)
    XCTAssertEqual(container.appearance?.name, .aqua)
  }

  override func tearDown() async throws {
    controller.close()
    controller = nil
    sidebar = nil
    afterRest = []
    realAfterRest = nil
  }

  private func runAfterRest() {
    let work = afterRest
    afterRest = []
    work.forEach { $0() }
  }

  /// Drags from the light Space 1 to `fraction` of the way to the dark Space 2.
  private func drag(to fraction: CGFloat) {
    let pager = controller.pager
    if !pager.isTracking { pager.beginTracking() }
    pager.track(delta: -(fraction * pager.bounds.width) - (pager.offset + pager.bounds.width), at: 0.01)
  }

  /// A keyboard switch, its settle stepped by hand 1/120 s a frame.
  private func switchByHand(to index: Int) {
    let pager = controller.pager
    var clock = 0.0
    pager.reduceMotionForTesting = false
    pager.driver.drivesDisplayLink = false
    pager.nowForTesting = { clock }
    pager.go(to: index)
    for _ in 0..<360 where pager.isSettling {
      clock += 1.0 / 120
      pager.driver.tick(at: clock)
    }
    XCTAssertFalse(pager.isSettling)
  }

  private var tiles: [FavoriteTileView] {
    container.favorites.collectionView.visibleItems().compactMap { $0.view as? FavoriteTileView }
  }

  func testTheColorsFlipInTheFrameThatCrossesHalfwayAndTheAppearanceAfterRest() throws {
    XCTAssertFalse(tiles.isEmpty)
    drag(to: 0.4)
    XCTAssertEqual(container.flavor, .light)
    drag(to: 0.6)
    XCTAssertEqual(container.flavor, .dark)
    XCTAssertEqual(container.spaceDots.flavor, .dark)
    XCTAssertEqual(container.urlBar.flavor, .dark)
    for tile in tiles {
      XCTAssertEqual(tile.fillLayer.backgroundColor, tile.displayedFill.cgColor, "colored without a display pass")
      XCTAssertEqual(tile.flavor, .dark)
    }
    XCTAssertEqual(container.appearance?.name, .aqua, "not inside the swipe's frame")

    controller.pager.jump(to: 2)
    XCTAssertEqual(container.appearance?.name, .aqua, "not in the pass that ends the swipe")
    XCTAssertEqual(afterRest.count, 1)
    runAfterRest()
    XCTAssertEqual(container.appearance?.name, .darkAqua)
  }

  /// With the delay the app uses, nothing run by hand.
  func testTheAppearanceFollowsByItselfAfterRest() async throws {
    container.afterRest = try XCTUnwrap(realAfterRest)
    let applied = expectation(description: "the appearance is applied")
    let observation = container.observe(\.appearance, options: .new) { _, _ in applied.fulfill() }
    drag(to: 0.6)
    controller.pager.jump(to: 2)
    XCTAssertEqual(container.appearance?.name, .aqua)
    await fulfillment(of: [applied], timeout: 10)
    XCTAssertEqual(container.appearance?.name, .darkAqua)
    withExtendedLifetime(observation) {}
  }

  /// The Library button and an open Extensions button color themselves, and flip with the chrome around them.
  func testTheBottomBarsOwnColorsFlipInTheSameFrame() throws {
    let library = LibraryButton()
    container.libraryButton = library
    let extensions = try XCTUnwrap(container.extensionsButton ?? {
      container.extensionsButton = ExtensionsButton()
      return container.extensionsButton
    }())
    extensions.isOpen = true
    let scale = library.shellBackingScale
    func glyph(_ flavor: ThemeFlavor) -> NSImage {
      SymbolImageCache.shared.symbol(library.glyphName, box: DownloadsMetrics.glyphSize, weight: .regular,
                                     color: ShellTokens.sidebarForeground.resolve(flavor), scale: scale)
    }
    XCTAssertTrue(library.image === glyph(.light))
    drag(to: 0.6)
    XCTAssertTrue(library.image === glyph(.dark))
    XCTAssertEqual(extensions.fillColor, ShellTokens.sidebarItemHovered.resolve(.dark).cgColor)
    XCTAssertEqual(container.appearance?.name, .aqua)
  }

  func testASwipeBegunBeforeTheAppearanceKeepsItWaitingForItsOwnRest() throws {
    drag(to: 0.6)
    controller.pager.jump(to: 2)
    controller.pager.beginTracking()
    runAfterRest()
    XCTAssertEqual(container.appearance?.name, .aqua)
    controller.pager.jump(to: 2)
    runAfterRest()
    XCTAssertEqual(container.appearance?.name, .darkAqua)
  }

  /// A Split View divider grabbed right after the switch: the step's long frame would land in that drag.
  func testTheAppearanceWaitsForADragToEnd() {
    var isDown = true
    container.mouseButtonsDown = { isDown }
    drag(to: 0.6)
    controller.pager.jump(to: 2)
    for _ in 0..<3 {
      runAfterRest()
      XCTAssertEqual(container.appearance?.name, .aqua, "not inside the drag")
      XCTAssertEqual(afterRest.count, 1, "asks again later")
    }
    isDown = false
    runAfterRest()
    XCTAssertEqual(container.appearance?.name, .darkAqua)
    XCTAssertTrue(afterRest.isEmpty)
  }

  /// Every rest asks for the appearance, such as a shortcut for the Space already shown.
  func testRepeatedRestsInTheWaitScheduleOneStep() {
    container.mouseButtonsDown = { true }
    drag(to: 0.6)
    controller.pager.jump(to: 2)
    controller.pager.go(to: 2)
    controller.pager.go(to: 2)
    XCTAssertEqual(afterRest.count, 1)
    runAfterRest()
    controller.pager.go(to: 2)
    XCTAssertEqual(afterRest.count, 1, "nor while a drag holds it")
    container.mouseButtonsDown = { false }
    runAfterRest()
    XCTAssertEqual(container.appearance?.name, .darkAqua)
  }

  func testASwipeThatComesBackLeavesNothingToApply() throws {
    drag(to: 0.6)
    drag(to: 0.1)
    XCTAssertEqual(container.flavor, .light)
    controller.pager.jump(to: 1)
    XCTAssertTrue(afterRest.isEmpty)
    XCTAssertEqual(container.appearance?.name, .aqua)
  }

  /// The pager stopped mid-swipe (its view left the window) never settles; the appearance still follows.
  func testASwipeStoppedMidwayStillAppliesTheAppearance() {
    drag(to: 0.6)
    controller.pager.stopInteraction()
    runAfterRest()
    XCTAssertEqual(container.appearance?.name, .darkAqua)
  }

  private var menuAppearance: NSAppearance.Name?

  /// Opens `menu` on `view` for real; what it looked like as it opened. AppKit's notice that the menu opens reads the
  /// look and closes the menu on the next turn of its event loop, so no clock is involved. Returns once the menu's
  /// windows are gone.
  private func appearanceOnScreen(of menu: NSMenu, on view: NSView) -> NSAppearance.Name? {
    menuAppearance = nil
    let center = NotificationCenter.default
    center.addObserver(self, selector: #selector(menuOpens), name: NSMenu.didBeginTrackingNotification, object: menu)
    untilMenuWindowsGo { _ = menu.popUp(positioning: nil, at: .zero, in: view) }
    center.removeObserver(self, name: NSMenu.didBeginTrackingNotification, object: menu)
    return menuAppearance
  }

  /// Runs `open`, which opens and closes a menu, and returns once the menu's windows are gone (#1162): AppKit
  /// autoreleases them, and now and then its own work on the main thread holds them for a few more turns. Not for an
  /// `async` test, which would keep that work from running (#873).
  private func untilMenuWindowsGo(_ open: () -> Void) {
    let before = autoreleasepool { Set(NSApp.windows.map(ObjectIdentifier.init)) }
    autoreleasepool { open() }
    waitUntil("the menu's windows to go") {
      autoreleasepool { WindowLeakGuard.leftOpen(before: before, after: NSApp.windows).isEmpty }
    }
  }

  @objc private func menuOpens(_ notice: Notification) {
    guard let menu = notice.object as? NSMenu else { return }
    menuAppearance = menu.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
    perform(#selector(close(menu:)), with: menu, afterDelay: 0, inModes: [.eventTracking])
  }

  @objc private func close(menu: NSMenu) { menu.cancelTrackingWithoutAnimation() }

  private func rightClick(on view: NSView) throws -> NSEvent {
    let center = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
    return try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: center, modifierFlags: [], timestamp: 0,
                                            windowNumber: controller.window?.windowNumber ?? 0, context: nil,
                                            eventNumber: 0, clickCount: 1, pressure: 1))
  }

  /// Every menu of the chrome, opened in the wait after a switch, looks like the chrome it opens from. The click that
  /// opens it holds a mouse button down.
  func testAMenuOpenedBeforeTheAppearanceIsAppliedTakesTheNewOne() throws {
    let tile = try XCTUnwrap(tiles.first)
    let owners: [(String, NSView, NSView)] = [
      ("URL bar", container.urlBar, container.urlBar),
      ("Favorite", container.favorites.collectionView, tile),
      ("Archive", container.archiveButton, container.archiveButton),
      ("New Tab", container.newTabButton, container.newTabButton),
    ]
    for (name, owner, target) in owners {
      container.mouseButtonsDown = { false }
      controller.pager.jump(to: 1)
      runAfterRest()
      XCTAssertEqual(container.appearance?.name, .aqua, name)
      container.mouseButtonsDown = { true }
      drag(to: 0.6)
      controller.pager.jump(to: 2)
      XCTAssertEqual(container.appearance?.name, .aqua, "\(name): still waiting")
      let menu = try XCTUnwrap(owner.menu(for: rightClick(on: target)), name)
      XCTAssertEqual(appearanceOnScreen(of: menu, on: target), .darkAqua, name)
      runAfterRest()
      XCTAssertEqual(container.appearance?.name, .darkAqua, name)
    }
  }

  func testAMenuOpenedDuringTheSwipeTakesTheNewAppearance() throws {
    drag(to: 0.6)
    let menu = try XCTUnwrap(container.urlBar.menu(for: rightClick(on: container.urlBar)))
    XCTAssertEqual(appearanceOnScreen(of: menu, on: container.urlBar), .darkAqua)
    drag(to: 0.1)
    controller.pager.jump(to: 1)
    runAfterRest()
    XCTAssertEqual(container.appearance?.name, .aqua, "the swipe came back")
  }

  /// The Favorites drop highlight reads its color from the appearance as it shows.
  func testADropHighlightInTheWaitTakesTheNewAppearance() throws {
    drag(to: 0.6)
    controller.pager.jump(to: 2)
    let overlay = FavoritesDropOverlayView()
    overlay.frame = container.favorites.frame
    container.addSubview(overlay)
    overlay.onTarget = { _, _, _, _ in .favorites(profile: "default") }
    overlay.begin(node: NodeID(), band: overlay.bounds)
    overlay.preview(at: NSPoint(x: 10, y: 10))
    XCTAssertFalse(overlay.highlightLayer.isHidden)
    XCTAssertEqual(overlay.highlightLayer.backgroundColor, ShellTokens.dragHint.resolve(.dark).cgColor)
  }

  func testTheBottomButtonsFlipWithoutADisplayPass() throws {
    container.libraryButton = LibraryButton()
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    controller.window?.displayIfNeeded()
    let buttons = [container.archiveButton, container.newTabButton, try XCTUnwrap(container.extensionsButton),
                   try XCTUnwrap(container.libraryButton)]
    let before = buttons.map(\.image)
    drag(to: 0.6)
    for (button, old) in zip(buttons, before) {
      XCTAssertFalse(button.image === old)
      XCTAssertFalse(button.needsDisplay)
      XCTAssertFalse(button.needsLayout)
    }
  }

  /// The image views in `view`, which AppKit adds to a button it draws itself.
  private func imageViews(in view: NSView) -> [String] {
    view.subviews.flatMap { child in
      (child is NSImageView || child.className.contains("ImageView") ? [child.className] : []) + imageViews(in: child)
    }
  }

  /// The bottom buttons draw their glyph on a layer (#1049). An image view of AppKit's in one would draw it a second
  /// time, or keep the old color after a switch.
  func testTheBottomButtonsGetNoImageViewInASwitch() throws {
    container.libraryButton = LibraryButton()
    let buttons = [("Archive", container.archiveButton), ("New Tab", container.newTabButton),
                   ("Extensions", try XCTUnwrap(container.extensionsButton)),
                   ("Library", try XCTUnwrap(container.libraryButton))]
    func check(_ moment: String) {
      controller.window?.contentView?.layoutSubtreeIfNeeded()
      controller.window?.displayIfNeeded()
      for (name, button) in buttons {
        XCTAssertFalse(button.isHiddenOrHasHiddenAncestor, "\(name), \(moment): fixture, it shows")
        XCTAssertNotNil(button.image, "\(name), \(moment): fixture, it has a glyph")
        XCTAssertEqual(imageViews(in: button), [], "\(name), \(moment)")
      }
    }
    check("before")
    for toDark in [true, false] {
      let way = toDark ? "to dark" : "to light"
      waitAfterAFlip(toDark: toDark)
      check("\(way), colors flipped")
      runAfterRest()
      XCTAssertEqual(container.appearance?.name, toDark ? .darkAqua : .aqua, "the switch is done")
      check("\(way), done")
    }
  }

  /// AppKit draws the pressed look, from the appearance; the new image reaches it too.
  func testAButtonPressedInTheWaitTakesTheNewAppearance() throws {
    let button = container.archiveButton
    let light = try XCTUnwrap(button.image)
    container.mouseButtonsDown = { true }
    drag(to: 0.6)
    controller.pager.jump(to: 2)
    XCTAssertFalse(button.image === light)
    XCTAssertEqual(container.appearance?.name, .aqua)
    button.performClick(nil)
    XCTAssertEqual(container.appearance?.name, .darkAqua)
    button.highlight(true)
    button.display()
    let cell = try XCTUnwrap(button.cell as? NSButtonCell)
    XCTAssertTrue(cell.image === button.image, "drawn pressed in the new color")
    button.highlight(false)
  }

  /// Switches from the light Space to the dark one (or back) and stops in the wait.
  private func waitAfterAFlip(toDark: Bool = true) {
    controller.pager.jump(to: toDark ? 1 : 2)
    runAfterRest()
    drag(to: toDark ? 0.6 : 0.4)
    controller.pager.jump(to: toDark ? 2 : 1)
    XCTAssertEqual(container.appearance?.name, toDark ? .aqua : .darkAqua, "still waiting")
  }

  /// What the menu that `show` opens looked like as it opened, now or a turn later. Returns once its windows are gone.
  private func appearanceOfMenu(shownBy show: () -> Void) -> NSAppearance.Name? {
    menuAppearance = nil
    let center = NotificationCenter.default
    center.addObserver(self, selector: #selector(menuOpens), name: NSMenu.didBeginTrackingNotification, object: nil)
    let closed = XCTNSNotificationExpectation(name: NSMenu.didEndTrackingNotification)
    untilMenuWindowsGo {
      show()
      wait(for: [closed], timeout: 10)
    }
    center.removeObserver(self, name: NSMenu.didBeginTrackingNotification, object: nil)
    return menuAppearance
  }

  /// The app in one look whatever the system is set to: a menu that takes the app's look shows.
  private func withApp(_ name: NSAppearance.Name, _ body: () throws -> Void) rethrows {
    let before = NSApp.appearance
    NSApp.appearance = NSAppearance(named: name)
    defer { NSApp.appearance = before }
    try body()
  }

  /// VoiceOver acts on the button's accessibility element, its cell. Its Show Menu opens the menu a turn later, in the
  /// app's look unless the menu has its own.
  func testVoiceOversActionsOnABottomButtonTakeTheNewAppearance() throws {
    container.libraryButton = LibraryButton()
    let buttons = [container.archiveButton, try XCTUnwrap(container.extensionsButton),
                   try XCTUnwrap(container.libraryButton), container.newTabButton]
    for button in buttons {
      let name = button.accessibilityLabel() ?? ""
      let element = try XCTUnwrap(NSAccessibility.unignoredDescendant(of: button) as? NSAccessibilityProtocol)
      XCTAssertTrue(element === button.cell, name)
      let menu = button.menu
      button.target = nil                                        // the click's own work is not under test
      button.action = nil
      button.menu = nil
      waitAfterAFlip()
      _ = element.accessibilityPerformPress()
      XCTAssertEqual(container.appearance?.name, .darkAqua, "\(name): press")

      guard let menu else { continue }
      button.menu = menu
      withApp(.aqua) {
        waitAfterAFlip()
        let dark = appearanceOfMenu { _ = element.accessibilityPerformShowMenu() }
        XCTAssertEqual(dark, .darkAqua, "\(name): show menu")
      }
      withApp(.darkAqua) {
        waitAfterAFlip(toDark: false)
        let light = appearanceOfMenu { _ = element.accessibilityPerformShowMenu() }
        XCTAssertEqual(light, .aqua, "\(name): the same menu after the switch back")
      }
    }
  }

  func testVoiceOversMenusOfTheAddressAndAFavoriteTakeTheNewAppearance() throws {
    let tile = try XCTUnwrap(tiles.first)
    for (name, view) in [("URL bar", container.urlBar as NSView), ("Favorite", tile)] {
      withApp(.aqua) {
        waitAfterAFlip()
        let look = appearanceOfMenu { _ = view.accessibilityPerformShowMenu() }
        XCTAssertEqual(look, .darkAqua, name)
      }
    }
  }

  func testAFlipUnderAPressedButtonAppliesTheAppearanceAtOnce() {
    container.archiveButton.highlight(true)
    drag(to: 0.6)
    XCTAssertEqual(container.appearance?.name, .darkAqua)
    container.archiveButton.highlight(false)
  }

  func testASecondSwitchInTheWaitAppliesOnlyTheLastAppearance() {
    var applied: [NSAppearance.Name?] = []
    let observation = container.observe(\.appearance, options: .new) { _, change in
      let name = change.newValue??.name
      MainActor.assumeIsolated { applied.append(name) }
    }
    drag(to: 0.6)
    controller.pager.jump(to: 2)
    drag(to: 0.1)                        // back to the light Space before the first wait ran out
    controller.pager.jump(to: 1)
    runAfterRest()
    XCTAssertEqual(container.appearance?.name, .aqua)
    XCTAssertEqual(applied, [], "the dark one was never applied")
    withExtendedLifetime(observation) {}
  }

  func testAWindowClosedInTheWaitIsLeftAlone() {
    drag(to: 0.6)
    controller.pager.jump(to: 2)
    weak var closed = controller
    controller.close()
    runAfterRest()
    XCTAssertNotNil(closed)
  }

  /// The wait holds neither the window nor its sidebar.
  func testTheWaitDoesNotKeepTheSidebarAlive() {
    var work: [@MainActor () -> Void] = []
    weak var gone: SidebarContainerView?
    autoreleasepool {
      let view = SidebarContainerView(source: StubSidebar.sample())
      view.afterRest = { work.append($0) }
      view.setFlavor(.light)
      view.appearance = NSAppearance(named: .darkAqua)
      view.pager.onRest?()
      gone = view
    }
    XCTAssertEqual(work.count, 1)
    XCTAssertNil(gone)
    work.forEach { $0() }
  }

  /// A pale Space follows the system: the system turning light in the wait restyles the sidebar at once, and the wait
  /// then has nothing older to apply.
  func testASystemAppearanceChangeInTheWaitWins() {
    let space = sidebar.spaceOrder[2]
    sidebar.setTheme(space, to: SpaceThemeInfo(baseColors: [.srgb(hex: 0x888888)], opacity: 0.02, isDark: false))
    controller.sidebarController.themeContext = ThemeContext(appearance: .dark)
    switchByHand(to: 2)
    XCTAssertEqual(controller.sidebarController.currentSpace, space)
    XCTAssertEqual(container.flavor, .dark)
    XCTAssertEqual(container.appearance?.name, .aqua)
    controller.sidebarController.themeContext = ThemeContext(appearance: .light)
    XCTAssertEqual(container.flavor, .light)
    XCTAssertEqual(container.appearance?.name, .aqua)
    runAfterRest()
    XCTAssertEqual(container.appearance?.name, .aqua)
    controller.sidebarController.themeContext = ThemeContext(appearance: .dark)
    XCTAssertEqual(container.appearance?.name, .darkAqua, "at rest, at once")
  }

  func testReduceMotionAppliesTheAppearanceToo() {
    controller.pager.reduceMotionForTesting = true
    controller.pager.go(to: 2)
    XCTAssertEqual(container.flavor, .dark)
    runAfterRest()
    XCTAssertFalse(controller.pager.isInteracting)
    XCTAssertEqual(container.appearance?.name, .darkAqua)
  }

  /// A test process may never become active, so its windows do not turn key by themselves; a focus ring shows only in
  /// a key window.
  private final class KeyWindow: NSWindow {
    override var isKeyWindow: Bool { true }
  }

  /// The focus rings that can show in the sidebar's chrome, on focused controls: a flip draws them in the new tone
  /// while the appearance is still the old one.
  func testAFocusedControlsRingFlipsWithTheChrome() throws {
    let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled],
                           backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.appearance = NSAppearance(named: .aqua)
    let tile = FavoriteTileView(frame: NSRect(x: 10, y: 10, width: 60, height: 44))
    let banner = SidebarBannerView(frame: NSRect(x: 10, y: 80, width: 240, height: 50))
    banner.setNotice(.update(version: "1.4.2"))
    banner.isHidden = false
    let announcement = SidebarBannerView(frame: NSRect(x: 10, y: 140, width: 240, height: 50))
    announcement.setNotice(.announcement(id: "a", title: "News", body: "Text"))
    announcement.isHidden = false
    for view in [tile, banner, announcement] { window.contentView?.addSubview(view) }

    func check(_ name: String, _ ring: KeyboardFocusRingView, flip: (ThemeFlavor) -> Void) {
      XCTAssertFalse(ring.isHidden, "\(name): shown")
      for flavor in [ThemeFlavor.dark, .light, .dark] {
        flip(flavor)
        ring.displayIfNeeded()
        XCTAssertEqual(ring.ring.strokeColor, ShellTokens.focusRing.resolve(flavor).cgColor, name)
      }
      XCTAssertEqual(ring.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), .aqua, name)
    }
    tile.isKeyboardFocused = true
    check("Favorite", tile.keyboardFocusRing) { tile.flavor = $0 }
    // Buttons take first responder only with Full Keyboard Access on; otherwise the responder call is made directly.
    let pill = banner.restartButton, close = banner.closeButton, row = announcement.row
    XCTAssertTrue(window.makeFirstResponder(pill) || pill.becomeFirstResponder())
    check("Restart", pill.keyboardFocusRing) { banner.flavor = $0 }
    XCTAssertEqual(pill.displayedFill, BrandTokens.accent.resolve(.dark), "the pill's own colors too")
    XCTAssertTrue(window.makeFirstResponder(close) || close.becomeFirstResponder())
    check("Dismiss", close.keyboardFocusRing) { banner.flavor = $0 }
    XCTAssertTrue(window.makeFirstResponder(row))
    check("Announcement", row.keyboardFocusRing) { announcement.flavor = $0 }
    XCTAssertTrue(window.makeFirstResponder(nil))
    banner.flavor = .light
    XCTAssertTrue(window.makeFirstResponder(pill) || pill.becomeFirstResponder())
    pill.keyboardFocusRing.displayIfNeeded()
    XCTAssertEqual(pill.keyboardFocusRing.ring.strokeColor, ShellTokens.focusRing.resolve(.light).cgColor,
                   "focused after the flip")
  }

  /// The Archive window's pill is the same control without a flavor: it and its ring follow the appearance.
  func testAPillWithoutAFlavorFollowsItsAppearance() {
    let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled],
                           backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let pill = ArchivePillButton(style: .neutral, title: "Got It")
    pill.frame = NSRect(x: 20, y: 20, width: 80, height: 32)
    window.contentView?.addSubview(pill)
    XCTAssertTrue(window.makeFirstResponder(pill) || pill.becomeFirstResponder())
    for flavor in [ThemeFlavor.dark, .light] {
      window.appearance = NSAppearance(named: flavor == .dark ? .darkAqua : .aqua)
      pill.keyboardFocusRing.displayIfNeeded()
      XCTAssertEqual(pill.keyboardFocusRing.ring.strokeColor, ShellTokens.focusRing.resolve(flavor).cgColor)
      XCTAssertEqual(pill.displayedFill, ShellTokens.sidebarItemHovered.resolve(flavor))
      XCTAssertEqual(pill.drawnTitleColor, ShellTokens.primaryText.resolve(flavor).nsColor())
    }
  }

  /// #1038: a pill skips the restyle only while its colors stay the same.
  func testAPillWithOtherColorsRestylesForANewFlavor() {
    let pill = ArchivePillButton(style: .neutral, title: "Got It")
    for flavor in [ThemeFlavor.light, .dark, .light] {
      pill.flavor = flavor
      XCTAssertEqual(pill.drawnTitleColor, ShellTokens.primaryText.resolve(flavor).nsColor())
    }
  }

  func testAFlipAtRestAppliesTheAppearanceAtOnce() {
    container.setFlavor(.dark)
    XCTAssertEqual(container.appearance?.name, .darkAqua)
    XCTAssertTrue(afterRest.isEmpty)
  }

  /// The address is drawn once per flavor and a flip swaps which one shows.
  func testTheAddressTextShowsInTheFlippedFlavor() throws {
    let bar = container.urlBar
    bar.url = URL(string: "https://example.com/page")
    bar.layoutSubtreeIfNeeded()
    let labels = bar.subviews.compactMap { $0 as? NSTextField }
    XCTAssertEqual(labels.count, 2)
    XCTAssertEqual(Set(labels.map(\.stringValue)), ["example.com"])
    XCTAssertEqual(Set(labels.map { NSStringFromRect($0.frame) }).count, 1, "one on top of the other")
    for flavor in [ThemeFlavor.dark, .light] {
      container.setFlavor(flavor)
      let shown = labels.filter { $0.alphaValue == 1 }
      XCTAssertEqual(shown.count, 1)
      XCTAssertEqual(labels.filter { $0.alphaValue == 0 }.count, 1)
      XCTAssertEqual(shown.first?.textColor, ShellTokens.secondaryText.resolve(flavor).nsColor())
      XCTAssertEqual(bar.layer?.backgroundColor, ShellTokens.sidebarItemBackground.resolve(flavor).cgColor)
    }
  }

  /// A letter tile's flip gives AppKit's image view nothing to lay out or draw; a favicon is still its to scale.
  func testALetterTileFlipsOnItsLayerAndAFaviconStaysWithTheImageView() throws {
    let icon = try XCTUnwrap(tiles.first).faviconView
    let light = try XCTUnwrap(icon.image)
    let bitmap = try XCTUnwrap(icon.layer?.sublayers?.first)
    XCTAssertNil((icon.cell as? NSImageCell)?.image)
    let shown = bitmap.contents as AnyObject
    controller.window?.displayIfNeeded()
    drag(to: 0.6)
    XCTAssertFalse(icon.image === light)
    XCTAssertFalse(bitmap.contents as AnyObject === shown)
    XCTAssertFalse(icon.needsDisplay)
    XCTAssertFalse(icon.needsLayout)

    let favicon = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { NSColor.red.setFill(); $0.fill(); return true }
    icon.image = favicon
    XCTAssertTrue((icon.cell as? NSImageCell)?.image === favicon)
    XCTAssertNil(bitmap.contents)
  }

  /// A hidden X is not re-imaged by a flip; it has the flipped flavor's glyph as soon as it shows.
  func testTheHoverCloseTakesTheFlavorWhenItShows() throws {
    let tile = try XCTUnwrap(tiles.first)
    let scale = tile.shellBackingScale
    tile.setCloseAction(.closeFavorite)
    container.setFlavor(.dark)
    XCTAssertFalse(tile.closeButton.image === SidebarGlyphs.close(flavor: .dark, scale: scale))
    tile.isHovered = true
    XCTAssertTrue(tile.closeButton.image === SidebarGlyphs.close(flavor: .dark, scale: scale))
    container.setFlavor(.light)
    XCTAssertTrue(tile.closeButton.image === SidebarGlyphs.close(flavor: .light, scale: scale), "a shown X flips at once")
  }

  private func shownBanner(_ notice: SidebarNotice) -> (NSWindow, SidebarBannerView) {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 120), styleMask: [.titled],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let banner = SidebarBannerView(frame: NSRect(x: 10, y: 40, width: 240, height: 40))
    banner.reduceMotion = { true }
    banner.symbols = SymbolImageCache()
    window.contentView?.addSubview(banner)
    banner.setNotice(notice)
    banner.isHidden = false
    window.makeFirstResponder(nil)
    for _ in 0..<2 {                                         // a text field asks for a layout after its first drawing
      window.layoutIfNeeded()
      window.displayIfNeeded()
    }
    return (window, banner)
  }

  private static let notices: [SidebarNotice] = [.update(version: "1.4.2"),
                                                 .announcement(id: "a", title: "News", body: "Text")]

  /// #1038: the first flip after a notice showed finds every glyph drawn, also when the pointer is over the banner.
  func testABannersFlipDrawsNoGlyph() {
    for notice in Self.notices {
      let (window, banner) = shownBanner(notice)
      defer { window.close() }
      let drawn = banner.symbols.renderCount
      XCTAssertGreaterThan(drawn, 0)
      banner.flavor = .dark
      banner.setHovered(true)
      banner.flavor = .light
      XCTAssertEqual(banner.symbols.renderCount, drawn, notice.title)
    }
  }

  /// #1038: the glyphs and the text change, and AppKit gets nothing to lay out or draw for them, for Restart, which
  /// looks the same in both flavors, or for the hidden X.
  func testABannersFlipLeavesNothingToLayOutOrDraw() throws {
    for notice in Self.notices {
      let (window, banner) = shownBanner(notice)
      defer { window.close() }
      let icon = notice.isUpdate ? banner.glyph : banner.chevron
      let shown = try XCTUnwrap(icon.layer?.sublayers?.first?.contents) as AnyObject
      let hiddenX = banner.closeButton.image
      let parts = [banner, banner.row, banner.glyph, banner.chevron, banner.label, banner.darkLabel,
                   banner.restartButton, banner.closeButton] as [NSView]
      XCTAssertEqual([banner.label.alphaValue, banner.darkLabel.alphaValue], [1, 0])
      for view in parts {
        XCTAssertFalse(view.needsDisplay || view.needsLayout, "\(notice.title): settled")
      }
      banner.flavor = .dark
      XCTAssertFalse(try XCTUnwrap(icon.layer?.sublayers?.first?.contents) as AnyObject === shown)
      XCTAssertTrue(banner.closeButton.image === hiddenX, "\(notice.title): the hidden X waits")
      XCTAssertEqual([banner.label.alphaValue, banner.darkLabel.alphaValue], [0, 1])
      XCTAssertEqual(banner.darkLabel.textColor, ShellTokens.primaryText.resolve(.dark).nsColor())
      XCTAssertEqual(banner.darkLabel.stringValue, notice.rowLabel)
      XCTAssertEqual(banner.darkLabel.frame, banner.label.frame)
      for view in parts {
        XCTAssertFalse(view.needsDisplay || view.needsLayout, "\(notice.title): \(type(of: view))")
      }
      banner.setHovered(true)
      XCTAssertTrue(banner.closeButton.image === banner.closeButton.glyphImage(.dark), "it shows in the new flavor")
      XCTAssertEqual(banner.closeButton.layer?.backgroundColor, BrandTokens.surfaceBrand.resolve(.dark).cgColor)
      banner.flavor = .light
      XCTAssertTrue(banner.closeButton.image === banner.closeButton.glyphImage(.light), "a shown X flips at once")
    }
  }

  /// The chevron's 7 pt square in its 7 x 12 pt view, on whole points as `NSImageView` drew it.
  func testTheBannersChevronSitsOnWholePoints() {
    let (window, banner) = shownBanner(Self.notices[1])
    defer { window.close() }
    XCTAssertEqual(banner.chevron.layer?.sublayers?.first?.frame, CGRect(x: 0, y: 3, width: 7, height: 7))
  }

  func testHiddenViewsTakeTheFlavorWhenTheyAreShown() throws {
    container.setFlavor(.dark)
    XCTAssertEqual(container.banner.flavor, .light, "hidden: nothing to recolor")
    XCTAssertEqual(container.privatePages.flavor, .light)

    container.setPrivateKind(.incognito)
    XCTAssertEqual(container.privatePages.flavor, .dark)
    XCTAssertEqual(container.windowKindLabel.textColor, ShellTokens.sidebarForeground.resolve(.dark).nsColor())
    container.setFlavor(.light)
    XCTAssertEqual(container.privatePages.flavor, .light, "shown: flips with the chrome")
    container.setFlavor(.dark)
    container.setPrivateKind(.standard)

    let model = SidebarBannerModel(source: ManualSidebarNoticeSource(notices: [.update(version: "1.4.2")]),
                                   dismissals: .ephemeral()) { _, _ in }
    model.reduceMotion = { true }
    let center = SidebarBannerCenter(model: model)
    center.attach(to: controller)
    XCTAssertFalse(container.banner.isHidden)
    XCTAssertEqual(container.banner.flavor, .dark)
    container.setFlavor(.light)
    XCTAssertEqual(container.banner.flavor, .light)
    withExtendedLifetime(center) {}
  }
}
