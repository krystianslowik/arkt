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

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    sidebar = StubSidebar.sample()
    controller = ShellWindowController(engine: InMemoryEngine(), sidebar: sidebar)
    controller.window?.animationBehavior = .none
    controller.showWindow(nil)
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    container.afterRest = { [weak self] in self?.afterRest.append($0) }
    controller.pager.jump(to: 1)
    XCTAssertEqual(container.flavor, .light)
    XCTAssertEqual(container.appearance?.name, .aqua)
  }

  override func tearDown() async throws {
    controller.close()
    controller = nil
    sidebar = nil
    afterRest = []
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

  private var openMenu: NSMenu?
  private var windowsBefore: Set<ObjectIdentifier> = []
  private var menuAppearance: NSAppearance.Name?
  private var looksLeft = 0

  /// Opens `menu` on `view` for real and closes it as soon as it is on screen; what it looked like there. A menu the
  /// system closes before it is seen (another app came forward) opens again.
  private func appearanceOnScreen(of menu: NSMenu, on view: NSView) -> NSAppearance.Name? {
    openMenu = menu
    menuAppearance = nil
    for _ in 0..<3 where menuAppearance == nil {
      looksLeft = 300
      windowsBefore = Set(NSApp.windows.map(ObjectIdentifier.init))
      let look = Timer(timeInterval: 0.01, target: self, selector: #selector(lookAtMenu), userInfo: nil, repeats: true)
      RunLoop.main.add(look, forMode: .eventTracking)
      menu.popUp(positioning: nil, at: .zero, in: view)
      look.invalidate()
    }
    openMenu = nil
    return menuAppearance
  }

  @objc private func lookAtMenu() {
    looksLeft -= 1
    let window = NSApp.windows.first { !windowsBefore.contains(ObjectIdentifier($0)) && $0.isVisible }
    guard window != nil || looksLeft <= 0 else { return }
    menuAppearance = window?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
    openMenu?.cancelTrackingWithoutAnimation()
  }

  private func rightClick(on view: NSView) throws -> NSEvent {
    let center = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
    return try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: center, modifierFlags: [], timestamp: 0,
                                            windowNumber: controller.window?.windowNumber ?? 0, context: nil,
                                            eventNumber: 0, clickCount: 1, pressure: 1))
  }

  /// Every menu of the chrome, opened in the wait after a switch, looks like the chrome it opens from.
  func testAMenuOpenedBeforeTheAppearanceIsAppliedTakesTheNewOne() throws {
    let tile = try XCTUnwrap(tiles.first)
    let owners: [(String, NSView, NSView)] = [
      ("URL bar", container.urlBar, container.urlBar),
      ("Favorite", container.favorites.collectionView, tile),
      ("Archive", container.archiveButton, container.archiveButton),
      ("New Tab", container.newTabButton, container.newTabButton),
    ]
    for (name, owner, target) in owners {
      controller.pager.jump(to: 1)
      runAfterRest()
      XCTAssertEqual(container.appearance?.name, .aqua, name)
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

  /// AppKit draws the pressed look, from the appearance; the new image reaches it too.
  func testAButtonPressedInTheWaitTakesTheNewAppearance() throws {
    let button = container.archiveButton
    let light = try XCTUnwrap(button.image)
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

  /// A Favorite's focus ring is the chrome's tone, not the appearance's.
  func testAFocusedFavoritesRingFlipsWithTheChrome() throws {
    let ring = try XCTUnwrap(tiles.first).keyboardFocusRing
    drag(to: 0.6)
    XCTAssertEqual(ring.strokeColor, ShellTokens.focusRing.resolve(.dark).cgColor)
    XCTAssertEqual(container.appearance?.name, .aqua)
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
