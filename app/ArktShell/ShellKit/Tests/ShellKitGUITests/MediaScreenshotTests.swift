import AppKit
import EngineAPI
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// Window pictures of the media tray and the camera, microphone and screen signs (#117) in light and dark, for the pull
/// request. Skipped unless `ARKT_MEDIA_SHOTS_DIR` names a folder; writes `media-<state>-<light|dark>.png` there.
/// Synthetic pages only.
@MainActor
final class MediaScreenshotTests: XCTestCase {
  private var folder: URL?

  override func setUp() async throws {
    guard let path = ProcessInfo.processInfo.environment["ARKT_MEDIA_SHOTS_DIR"], !path.isEmpty else {
      throw XCTSkip("set ARKT_MEDIA_SHOTS_DIR to write the media pictures")
    }
    let url = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    folder = url
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  private static let titles = [
    "Field guide to lichens", "Morning radio, live from the harbour studio with guests and listeners' calls",
    "Weekly team call", "Lecture 7: tides and currents", "Rain sounds, ten hours", "Bird songs of the coast",
    "Release checklist", "Train times", "Gallery opening hours",
  ]

  private struct Scene {
    var name: String
    var size = NSSize(width: 1080, height: 720)
    var prepare: @MainActor (ShellWindowController, InMemoryEngine, [TabID]) -> Void
  }

  private let playing = TabPlayback(state: .playing, pictureInPicture: .available)

  private func scenes() -> [Scene] {
    let playing = playing
    func play(_ engine: InMemoryEngine, _ tabs: ArraySlice<TabID>) {
      for tab in tabs { engine.setPlayback(tab, playing) }
    }
    return [
      Scene(name: "one") { _, engine, tabs in play(engine, tabs[1...1]) },
      Scene(name: "call") { controller, engine, tabs in
        play(engine, tabs[1...1])
        engine.setMediaUse(tabs[2], [.camera, .microphone])
        engine.setPlayback(tabs[3], TabPlayback(state: .playing))
        engine.setPlayback(tabs[3], TabPlayback(state: .paused))
        engine.setMuted(tabs[1], muted: true)
        engine.setMediaUse(tabs[0], [.screen, .microphone])       // the page in sight: its row and the address
      },
      Scene(name: "five") { _, engine, tabs in play(engine, tabs[1...5]) },
      Scene(name: "five-open") { controller, engine, tabs in
        play(engine, tabs[1...5])
        controller.sidebarController.view.mediaTray.moreRow.onPress?()
      },
      Scene(name: "small", size: NSSize(width: 640, height: 420)) { controller, engine, tabs in
        controller.rootView.sidebarWidth = ShellMetrics.standard.sidebarMinWidth
        engine.setMediaUse(tabs[2], [.camera, .microphone])
        engine.setMediaUse(tabs[0], [.camera, .microphone])
        play(engine, tabs[1...1])
        play(engine, tabs[3...5])
      },
      Scene(name: "notice") { controller, engine, tabs in
        play(engine, tabs[1...2])
        controller.sidebarController.view.setBanner(.update(version: "1.4.2"), animated: false, reduceMotion: true)
      },
    ]
  }

  func testMediaShots() throws {
    let folder = try XCTUnwrap(folder)
    for dark in [false, true] {
      for scene in scenes() {
        let sidebar = StubSidebar()
        let space = sidebar.addSpace(title: "Work", theme: AlertScreenshotTests.workTheme(dark: dark))
        let nodes = try Self.titles.enumerated().map { index, title in
          sidebar.addTab(url: try XCTUnwrap(URL(string: "https://example.com/\(index)")), title: title,
                         in: .today(space), at: nil)
        }
        let engine = InMemoryEngine()
        let controller = ShellWindowController(engine: engine, sidebar: sidebar)
        let window = try XCTUnwrap(controller.window)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.setFrame(NSRect(origin: NSPoint(x: 80, y: 80), size: scene.size), display: true)
        controller.sidebarController.view.mediaTray.reduceMotion = { true }
        let tabs = try nodes.map {
          controller.activate(node: $0)
          return try XCTUnwrap(controller.currentTab)
        }
        controller.activate(node: nodes[0])
        window.orderFront(nil)
        scene.prepare(controller, engine, tabs)
        controller.rootView.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.8))
        let view = try XCTUnwrap(window.contentView)
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try data.write(to: folder.appendingPathComponent("media-\(scene.name)-\(dark ? "dark" : "light").png"))
        controller.close()
      }
    }
  }
}
