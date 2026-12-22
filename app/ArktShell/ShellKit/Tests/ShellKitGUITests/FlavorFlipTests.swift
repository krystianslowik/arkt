import AppKit
import CoreBridge
import EngineAPITestSupport
import XCTest
@_spi(Smoke) @testable import ShellUI

/// The light/dark flip of the sidebar chrome during a Space switch (#275): the colors change in the frame that
/// crosses halfway, and everything that does not show then waits, so that frame stays short. The frame's cost is
/// measured in `SpaceSwipeHitchTests`.
@MainActor
final class FlavorFlipTests: XCTestCase {
  private var controller: ShellWindowController!
  private var container: SidebarContainerView { controller.sidebarController.view }
  /// The work the container put off until after rest; run by hand, so no test waits on a clock.
  private var afterRest: [@MainActor () -> Void] = []

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    controller = ShellWindowController(engine: InMemoryEngine(), sidebar: StubSidebar.sample())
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
