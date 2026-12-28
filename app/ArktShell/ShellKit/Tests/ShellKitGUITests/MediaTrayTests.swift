import AppKit
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import CoreBridge
@testable import ShellUI

/// The media tray and the Picture in Picture commands in a real window (#117, BH-183, BH-184): a page out of sight that
/// plays or records has a row above the bottom bar, which goes to it and runs its player.
@MainActor
final class MediaTrayTests: XCTestCase {
  private var windows: [EngineHarnessWindow] = []

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  override func tearDown() async throws {
    for window in windows { window.controller.close() }
    windows = []
  }

  private func make(_ sidebar: SidebarModel.Sidebar) -> EngineHarnessWindow {
    let window = EngineHarnessWindow(sidebar)
    window.controller.sidebarController.view.mediaTray.reduceMotion = { true }
    windows.append(window)
    return window
  }

  private func tray(_ window: EngineHarnessWindow) -> MediaTrayView {
    window.controller.sidebarController.view.mediaTray
  }

  private func titles(_ window: EngineHarnessWindow) -> [String] { tray(window).rows.map(\.titleLabel.stringValue) }
  private let playing = TabPlayback(state: .playing, pictureInPicture: .available)

  /// Opens each node's page; the last one stays in sight.
  private func open(_ nodes: [UUID], in window: EngineHarnessWindow) throws -> [TabID] {
    try nodes.map {
      window.controller.activate(node: $0)
      return try XCTUnwrap(window.controller.currentTab)
    }
  }

  func testAPageThatPlaysOutOfSightHasARowThatLeadsBackToIt() throws {
    let world = try EngineWorld.make()
    let window = make(world.sidebar)
    let sidebar = window.controller.sidebarController.view
    let tabs = try open([world.today[1], world.today[0]], in: window)
    sidebar.layoutSubtreeIfNeeded()
    let list = sidebar.pager.frame
    XCTAssertFalse(tray(window).isUp, "nothing plays")

    window.engine.setPlayback(tabs[1], playing)
    XCTAssertFalse(tray(window).isUp, "the page in sight needs no row")
    window.engine.setPlayback(tabs[0], playing)
    XCTAssertEqual(titles(window), ["T1"])
    XCTAssertFalse(tray(window).isHidden)
    XCTAssertEqual(tray(window).frame.maxY, sidebar.bottomBar.frame.minY)
    XCTAssertEqual(sidebar.pager.frame.height, list.height - 34 - MediaTrayLayout.gap, "the tab rows make room")

    tray(window).rows[0].onPress?()
    XCTAssertEqual(window.controller.currentTab, tabs[0])
    XCTAssertEqual(titles(window), ["T0"], "the page left behind plays too")
    window.engine.setPlayback(tabs[1], .none)
    XCTAssertFalse(tray(window).isUp)
    XCTAssertEqual(sidebar.pager.frame, list)
  }

  func testTheButtonsRunThePlayer() throws {
    let world = try EngineWorld.make()
    let window = make(world.sidebar)
    let tab = try open([world.today[1], world.today[0]], in: window)[0]
    window.engine.setPlayback(tab, playing)
    let row = try XCTUnwrap(tray(window).rows.first)
    XCTAssertTrue(row.muteButton.isHidden, "only under the pointer")
    XCTAssertEqual(row.accessibilityValue() as? String, "playing")

    row.playButton.performClick(nil)
    XCTAssertEqual(window.engine.snapshot(of: tab)?.playback.state, .paused)
    XCTAssertEqual(row.playButton.cell?.accessibilityLabel(), "Play T1")
    XCTAssertTrue(tray(window).rows.first === row, "a paused page keeps its row")
    row.playButton.performClick(nil)
    XCTAssertEqual(window.engine.snapshot(of: tab)?.playback.state, .playing)

    row.setHovered(true)
    XCTAssertFalse(row.muteButton.isHidden)
    row.muteButton.performClick(nil)
    XCTAssertEqual(window.engine.snapshot(of: tab)?.isMuted, true)
    row.setHovered(false)
    XCTAssertFalse(row.muteButton.isHidden, "a muted page says so")
    XCTAssertEqual(row.accessibilityValue() as? String, "playing, muted")

    let menu = try XCTUnwrap(row.menuProvider?())
    XCTAssertEqual(menu.items.map(\.title), ["Pause", "Unmute", "", "Enter Picture in Picture"])
    menu.performActionForItem(at: 3)
    XCTAssertEqual(window.engine.snapshot(of: tab)?.playback.pictureInPicture, .active)
  }

  func testAPageThatRecordsShowsItsSignInsteadOfButtonsAndComesFirst() throws {
    let world = try EngineWorld.make()
    let window = make(world.sidebar)
    let tabs = try open([world.today[1], world.today[2], world.today[0]], in: window)
    window.engine.setPlayback(tabs[0], playing)
    window.engine.setMediaUse(tabs[1], [.camera, .microphone])
    window.engine.setPlayback(tabs[1], playing)
    XCTAssertEqual(titles(window), ["T2", "T1"])
    let call = tray(window).rows[0]
    tray(window).layoutSubtreeIfNeeded()
    XCTAssertTrue(call.playButton.isHidden && call.muteButton.isHidden)
    XCTAssertFalse(call.sign.isHidden)
    XCTAssertLessThanOrEqual(call.titleClip.frame.maxX, call.sign.frame.minX)
    XCTAssertEqual(call.accessibilityValue() as? String, "camera in use, microphone in use")
    window.engine.engineCloseTab(tabs[1])
    XCTAssertEqual(titles(window), ["T1"])
  }

  /// Both panes of a split are in sight.
  func testAPaneOfTheShownSplitHasNoRow() throws {
    let world = try EngineWorld.make()
    let window = make(world.sidebar)
    window.controller.activate(node: world.split)
    let panes = try world.panes.map { try XCTUnwrap(window.controller.engineTab(of: $0)) }
    for pane in panes { window.engine.setPlayback(pane, playing) }
    XCTAssertFalse(tray(window).isUp)
    window.controller.activate(node: world.today[0])
    XCTAssertEqual(tray(window).rows.count, 2)
  }

  func testAHiddenPeekHasARowThatShowsItAgain() throws {
    let world = try EngineWorld.make()
    let window = make(world.sidebar)
    let controller = window.controller
    controller.peek.reduceMotion = { true }
    let source = try open([world.today[0]], in: window)[0]
    controller.peek.open(EngineWorld.url("peek"), from: source)
    let peek = try XCTUnwrap(controller.peek.session).tab
    window.engine.setMediaUse(peek, .microphone)
    XCTAssertFalse(tray(window).isUp, "the open Peek is in sight")
    controller.activate(node: world.today[1])
    XCTAssertEqual(tray(window).rows.map(\.tab), [peek])
    XCTAssertFalse(titles(window)[0].isEmpty)
    tray(window).rows[0].onPress?()
    XCTAssertEqual(controller.peek.tabInFront, peek)
    XCTAssertEqual(controller.currentTab, source)
    XCTAssertFalse(tray(window).isUp)
  }

  func testATabOfAnotherSpaceIsReached() throws {
    var sidebar = SidebarModel.Sidebar()
    let work = sidebar.addSpace(title: "Work"), home = sidebar.addSpace(title: "Home")
    let song = try sidebar.addTab(url: EngineWorld.url("song"), title: "Song", in: .today(work))
    let note = try sidebar.addTab(url: EngineWorld.url("note"), title: "Note", in: .today(home))
    let window = make(sidebar)
    let tabs = try open([song, note], in: window)
    window.engine.setPlayback(tabs[0], playing)
    XCTAssertEqual(window.controller.currentSpace, home)
    tray(window).rows[0].onPress?()
    XCTAssertEqual(window.controller.currentSpace, work)
    XCTAssertEqual(window.controller.currentTab, tabs[0])
  }

  func testAPrivateWindowHasNoTray() throws {
    let world = try EngineWorld.make()
    let window = make(world.sidebar)
    window.controller.makeIncognito()
    window.controller.openPrivately(EngineWorld.url("one"), inNewPage: true)
    let first = try XCTUnwrap(window.controller.currentTab)
    window.controller.openPrivately(EngineWorld.url("two"), inNewPage: true)
    window.engine.setPlayback(first, playing)
    window.engine.setMediaUse(first, .camera)
    XCTAssertFalse(tray(window).isUp)
    XCTAssertEqual(window.controller.sidebarController.view.privatePages.rows.first?.mediaSign.use, .camera)
  }

  /// Five pages, one with a very long title, in the smallest window and the narrowest sidebar, with the notice row up.
  func testFivePagesFitTheSmallestWindow() throws {
    var sidebar = SidebarModel.Sidebar()
    let space = sidebar.addSpace(title: "Work")
    let long = String(repeating: "How lichens colonise bare rock ", count: 8)
    let nodes = try (0..<6).map {
      try sidebar.addTab(url: EngineWorld.url("m\($0)"), title: $0 == 0 ? long : "M\($0)", in: .today(space))
    }
    let window = make(sidebar)
    let tabs = try open(nodes, in: window)
    for tab in tabs.dropLast() { window.engine.setPlayback(tab, playing) }
    let view = window.controller.sidebarController.view
    let media = tray(window)
    XCTAssertEqual(media.moreRow.label.stringValue, "3 more")

    view.frame = NSRect(x: 0, y: 0, width: 150, height: 420)
    view.layoutSubtreeIfNeeded()
    XCTAssertEqual(media.moreRow.label.stringValue, "4 more")
    XCTAssertGreaterThan(view.pager.frame.height, 3 * SidebarMetrics.rowPitch, "tabs stay in reach")
    XCTAssertLessThanOrEqual(view.pager.frame.maxY, media.frame.minY)
    let row = media.rows[0]
    XCTAssertGreaterThan(row.titleClip.frame.width, 60)
    XCTAssertLessThanOrEqual(row.titleLabel.frame.width, row.titleClip.frame.width)

    media.moreRow.onPress?()
    XCTAssertTrue(media.shownLayout.isExpanded)
    XCTAssertEqual(media.moreRow.label.stringValue, "Show Less")
    XCTAssertGreaterThan(view.pager.frame.height, SidebarMetrics.rowPitch)
    XCTAssertGreaterThan(media.scrollView.documentView?.frame.height ?? 0, media.scrollView.frame.height)
    media.moreRow.onPress?()

    let plain = view.pager.frame.height
    view.setBanner(.update(version: "1.0"), animated: false, reduceMotion: true)
    view.layoutSubtreeIfNeeded()
    XCTAssertLessThanOrEqual(view.bannerRowFrame.maxY, media.frame.minY, "the notice sits above the tray")
    XCTAssertLessThanOrEqual(view.pager.frame.maxY, view.bannerRowFrame.minY)
    XCTAssertEqual(view.pager.frame.height, plain - SidebarBannerMetrics.reservedHeight)
  }

  func testALongTitleScrollsUnderThePointerUnlessMotionIsReduced() throws {
    let tab = InMemoryEngine().createTab(url: nil)
    let host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 60), styleMask: [], backing: .buffered,
                        defer: true)
    host.isReleasedWhenClosed = false
    defer { host.close() }
    for (title, reduced, scrolls) in [(String(repeating: "long ", count: 30), false, true),
                                      (String(repeating: "long ", count: 30), true, false), ("Short", false, false)] {
      let row = MediaTrayRowView(tab: tab)
      row.reduceMotion = { reduced }
      host.contentView?.addSubview(row)
      row.frame = NSRect(x: 0, y: 0, width: 170, height: 34)
      row.apply(MediaTrayRowContent(tab: tab, title: title, use: [], playback: TabPlayback(state: .playing),
                                    isMuted: false), favicon: NSImage())
      row.layoutSubtreeIfNeeded()
      row.setHovered(true)
      XCTAssertEqual(row.isScrolling, scrolls, title)
      row.setHovered(false)
      XCTAssertFalse(row.isScrolling)
      XCTAssertEqual(row.titleLabel.frame.size, row.titleClip.bounds.size, "cut at its end again")
      row.removeFromSuperview()
    }
  }

  /// A row that moved starts where it was: a new page takes the top row's place in a tray that grows upward.
  func testRowsSlideFromWhereTheyWere() throws {
    let world = try EngineWorld.make()
    let window = make(world.sidebar)
    window.controller.window?.orderFront(nil)
    let media = tray(window)
    let tabs = try open([world.today[1], world.today[2], world.today[0]], in: window)
    window.engine.setPlayback(tabs[0], playing)
    media.reduceMotion = { false }
    window.engine.setPlayback(tabs[1], playing)                       // below it, so the first row moves up by one
    let layer = try XCTUnwrap(media.rows[0].layer)
    let move = try XCTUnwrap(layer.animation(forKey: PrivatePagesMotion.moveKey) as? CABasicAnimation)
    let start = try XCTUnwrap(move.fromValue as? CGFloat)
    XCTAssertEqual(start - layer.position.y, MediaTrayLayout.rowHeight, accuracy: 0.5)
    media.reduceMotion = { true }
    window.engine.setMediaUse(tabs[1], .camera)
    XCTAssertEqual(media.rows.map(\.tab), [tabs[1], tabs[0]])
  }

  // MARK: Picture in Picture

  func testTheMenusOfferPictureInPictureForAPageWithAVideo() throws {
    let world = try EngineWorld.make()
    let window = make(world.sidebar)
    let tab = try open([world.today[0]], in: window)[0]
    let outline = try XCTUnwrap(window.controller.sidebarController.currentPage?.outlineController)
    func rowItem() throws -> NSMenuItem? {
      let row = try XCTUnwrap(outline.row(for: world.today[0]))
      return outline.menu(forRow: row)?.items.first { $0.title.hasSuffix("Picture in Picture") }
    }
    let item = NSMenuItem(title: "", action: #selector(ShellWindowController.togglePictureInPicture(_:)),
                          keyEquivalent: "")
    XCTAssertNil(try rowItem())
    XCTAssertFalse(window.controller.validateMenuItem(item))
    XCTAssertFalse(item.isHidden)

    window.engine.setPlayback(tab, playing)
    XCTAssertTrue(window.controller.validateMenuItem(item))
    XCTAssertEqual(item.title, "Enter Picture in Picture")
    let row = try XCTUnwrap(try rowItem())
    _ = row.target?.perform(row.action, with: row)
    XCTAssertEqual(window.engine.snapshot(of: tab)?.playback.pictureInPicture, .active)
    XCTAssertTrue(window.controller.validateMenuItem(item))
    XCTAssertEqual(item.title, "Exit Picture in Picture")
    window.controller.togglePictureInPicture(nil)
    XCTAssertEqual(window.engine.snapshot(of: tab)?.playback.pictureInPicture, .available)
  }

  func testAnEngineWithoutMediaCommandsHasNoItem() throws {
    let world = try EngineWorld.make()
    let window = make(world.sidebar)
    window.engine.offersMedia = false
    let tab = try open([world.today[0]], in: window)[0]
    window.engine.setPlayback(tab, playing)
    let item = NSMenuItem(title: "", action: #selector(ShellWindowController.togglePictureInPicture(_:)),
                          keyEquivalent: "")
    XCTAssertFalse(window.controller.validateMenuItem(item))
    XCTAssertTrue(item.isHidden)
  }
}
