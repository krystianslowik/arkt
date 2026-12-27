import AppKit
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import CoreBridge
@testable import ShellUI

/// The sign of a page that uses the camera, the microphone or a shared screen (#117, BH-189) in a real window: its row,
/// a Favorite's tile, the address bars, the Tab Switcher, the Pages list and Little Arkt.
@MainActor
final class MediaUseSignTests: XCTestCase {
  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  private func cell(_ id: UUID, in window: EngineHarnessWindow) throws -> SidebarTabCellView {
    let outline = try XCTUnwrap(window.controller.sidebarController.view.currentOutline)
    window.controller.window?.contentView?.layoutSubtreeIfNeeded()
    let row = try XCTUnwrap(window.controller.sidebarController.currentPage?.outlineController.row(for: id))
    return try XCTUnwrap(outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? SidebarTabCellView)
  }

  func testTheWidthFollowsWhatIsUsed() {
    XCTAssertEqual(MediaUseSign.width(of: []), 0)
    XCTAssertEqual(MediaUseSign.width(of: .microphone), 24)
    XCTAssertEqual(MediaUseSign.width(of: [.camera, .microphone]), 41)
    XCTAssertEqual(TabMediaUse([.screen, .camera]).spoken, "camera in use, screen shared")
    XCTAssertNil(TabMediaUse([]).spoken)
    for name in TabMediaUse([.camera, .microphone, .screen]).symbolNames {
      XCTAssertNotNil(NSImage(systemSymbolName: name, accessibilityDescription: nil), name)
    }
  }

  func testARowShowsTheSignWhileItsPageUsesTheMicrophone() throws {
    let world = try EngineWorld.make()
    let window = EngineHarnessWindow(world.sidebar)
    defer { window.controller.close() }
    window.controller.activate(node: world.today[0])
    let tab = try XCTUnwrap(window.controller.currentTab)
    let row = try cell(world.today[0], in: window)
    XCTAssertNil(row.mediaSign, "most rows never make one")
    let end = row.titleField.frame.maxX

    window.engine.setMediaUse(tab, .microphone)
    let sign = try XCTUnwrap(row.mediaSign)
    XCTAssertFalse(sign.isHidden)
    XCTAssertEqual(sign.frame.maxX, end, "at the row's end")
    XCTAssertLessThan(row.titleField.frame.maxX, sign.frame.minX)

    row.setCloseButtonShown(true, animated: false)
    XCTAssertLessThan(sign.frame.maxX, row.closeButton.frame.minX, "the X never covers it")
    window.engine.setAudible(tab, true)
    XCTAssertLessThan(sign.frame.maxX, row.audioButton.frame.minX)
    window.engine.setAudible(tab, false)
    row.setCloseButtonShown(false, animated: false)

    window.engine.setMediaUse(tab, [])
    XCTAssertTrue(sign.isHidden)
    XCTAssertEqual(row.titleField.frame.maxX, end)
  }

  func testClosingThePageClearsTheSign() throws {
    let world = try EngineWorld.make()
    let window = EngineHarnessWindow(world.sidebar)
    defer { window.controller.close() }
    window.controller.activate(node: world.today[0])
    let tab = try XCTUnwrap(window.controller.currentTab)
    window.engine.setMediaUse(tab, .camera)
    XCTAssertEqual(window.controller.sidebarController.mediaUse, [world.today[0]: .camera])
    window.engine.engineCloseTab(tab)
    XCTAssertTrue(window.controller.sidebarController.mediaUse.isEmpty)
  }

  /// A page may use the camera before its row knows the page (a live tab moved between windows, a restored one).
  func testARowBuiltLaterCatchesUp() throws {
    let world = try EngineWorld.make()
    let window = EngineHarnessWindow(world.sidebar)
    defer { window.controller.close() }
    window.controller.activate(node: world.today[0])
    let tab = try XCTUnwrap(window.controller.currentTab)
    window.engine.setMediaUse(tab, .camera)
    window.controller.sidebarController.setMediaUse([], for: world.today[0])
    window.controller.replay(try XCTUnwrap(window.engine.snapshot(of: tab)), into: world.today[0])
    XCTAssertEqual(try cell(world.today[0], in: window).mediaSign?.use, .camera)
  }

  func testTheAddressBarsShowTheSignOfTheirPageAndSayIt() throws {
    let world = try EngineWorld.make()
    let window = EngineHarnessWindow(world.sidebar)
    defer { window.controller.close() }
    let controller = window.controller
    controller.activate(node: world.today[0])
    let tab = try XCTUnwrap(controller.currentTab)
    let plain = try XCTUnwrap(controller.urlBar.accessibilityValue() as? String)
    window.engine.setMediaUse(tab, [.camera, .microphone])
    for bar in [controller.urlBar, controller.rootView.card.toolbar.urlBar] {
      XCTAssertEqual(bar.mediaUse, [.camera, .microphone])
      bar.frame.size.width = max(bar.frame.width, 170)
      bar.layoutSubtreeIfNeeded()
      XCTAssertLessThanOrEqual(bar.label.frame.maxX, bar.mediaSign.frame.minX)
      XCTAssertLessThanOrEqual(bar.mediaSign.frame.maxX, bar.bounds.maxX)
    }
    XCTAssertEqual(controller.urlBar.accessibilityValue() as? String, plain + ", camera in use, microphone in use")

    controller.activate(node: world.today[1])
    XCTAssertEqual(controller.urlBar.mediaUse, [], "another page's address")
    XCTAssertTrue(controller.urlBar.mediaSign.isHidden)
  }

  /// The sidebar's bar shows an open Peek's address, so it shows the Peek's sign too, and its own page's again after.
  func testAnOpenPeeksSignShowsWithItsAddress() throws {
    let world = try EngineWorld.make()
    let window = EngineHarnessWindow(world.sidebar)
    defer { window.controller.close() }
    let controller = window.controller
    controller.peek.reduceMotion = { true }
    controller.activate(node: world.today[0])
    let source = try XCTUnwrap(controller.currentTab)
    window.engine.setMediaUse(source, .screen)
    controller.peek.open(EngineWorld.url("peek"), from: source)
    let peek = try XCTUnwrap(controller.peek.session).tab
    window.engine.setMediaUse(peek, .microphone)
    XCTAssertEqual(controller.peek.overlay?.card.toolbar.urlBar.mediaUse, .microphone)
    let isPeeksAddress = controller.peek.addressOverride != nil
    XCTAssertEqual(controller.urlBar.mediaUse, isPeeksAddress ? .microphone : .screen)
    window.engine.engineCloseTab(peek)
    XCTAssertEqual(controller.urlBar.mediaUse, .screen)
  }

  func testTheTabSwitcherShowsAndSaysIt() throws {
    let world = try EngineWorld.make()
    let window = EngineHarnessWindow(world.sidebar)
    defer { window.controller.close() }
    window.controller.activate(node: world.today[0])
    window.engine.setMediaUse(try XCTUnwrap(window.controller.currentTab), .camera)
    let row = try XCTUnwrap(window.controller.switcherRow(for: world.today[0]))
    XCTAssertEqual(row.mediaUse, .camera)
    let view = TabSwitcherRowView(frame: NSRect(x: 0, y: 0, width: 468, height: 40))
    view.configure(row, flavor: .light)
    view.layoutSubtreeIfNeeded()
    XCTAssertLessThanOrEqual(view.titleField.frame.maxX, view.mediaSign.frame.minX)
    XCTAssertLessThan(view.mediaSign.frame.maxX, view.spaceField.frame.minX)
    XCTAssertTrue(try XCTUnwrap(view.accessibilityLabel()).hasSuffix(", camera in use"))
  }

  func testAFavoriteTileShowsADotAndSaysWhich() {
    let tile = FavoriteTileView(frame: NSRect(x: 0, y: 0, width: 60, height: 48))
    tile.wantsLayer = true
    tile.isLoaded = true
    XCTAssertEqual(tile.accessibilityValueDescription(), "Favorites, loaded")
    tile.mediaUse = .microphone
    tile.updateLayer()
    tile.layoutSubtreeIfNeeded()
    XCTAssertFalse(tile.mediaDot.isHidden)
    XCTAssertFalse(tile.mediaDot.frame.intersects(tile.closeButton.frame))
    XCTAssertEqual(tile.accessibilityValueDescription(), "Favorites, loaded, microphone in use")
    tile.prepareForReuse()
    tile.updateLayer()
    XCTAssertTrue(tile.mediaDot.isHidden)
  }

  func testThePagesListShowsIt() {
    let engine = InMemoryEngine()
    let row = PrivatePageRowView(tab: engine.createTab(url: EngineWorld.url("call")))
    row.frame = NSRect(x: 0, y: 0, width: 170, height: 34)
    var content = PrivatePageRowContent(tab: row.tab, title: "A call with a very long name", isShown: false)
    content.mediaUse = [.camera, .microphone]
    content.audio = .playing
    row.apply(content, favicon: nil)
    row.setHovered(true)
    row.layoutSubtreeIfNeeded()
    XCTAssertLessThan(row.mediaSign.frame.maxX, row.muteButton.frame.minX)
    XCTAssertLessThanOrEqual(row.titleLabel.frame.maxX, row.mediaSign.frame.minX)
    XCTAssertEqual(row.accessibilityValue() as? String, "camera in use, microphone in use")
  }

  func testLittleArktsBarShowsIt() {
    let bar = LittleArktTopBar(frame: NSRect(x: 0, y: 0, width: 420, height: 40))
    bar.configure(host: "meet.example", fullURL: "https://meet.example/", secure: true, mediaUse: .camera,
                  openLabel: "Open in Work", openHelp: "", accent: true, swatch: [])
    bar.layoutSubtreeIfNeeded()
    XCTAssertFalse(bar.mediaSign.isHidden)
    XCTAssertLessThanOrEqual(bar.hostLabel.frame.maxX, bar.mediaSign.frame.minX)
    XCTAssertLessThan(bar.mediaSign.frame.maxX, bar.copyButton.frame.minX)
    XCTAssertEqual(bar.hostLabel.cell?.accessibilityValue() as? String, "meet.example, camera in use")
  }
}
