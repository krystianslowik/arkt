import AppKit
@testable import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// The menu of a Space (#1271) for the pull request: `space-menu-<state>-<light|dark>.png`. Skipped unless
/// `ARKT_SPACE_MENU_SHOTS_DIR` names a folder. Each window is captured on its own (`screencapture -l`), never a screen
/// region.
@MainActor
final class SpaceMenuScreenshotTests: XCTestCase {
  private var folder: URL!
  private var file: URL!
  private var shot = false

  override func setUp() async throws {
    guard let path = ProcessInfo.processInfo.environment["ARKT_SPACE_MENU_SHOTS_DIR"], !path.isEmpty else {
      throw XCTSkip("set ARKT_SPACE_MENU_SHOTS_DIR to write the Space menu screenshots")
    }
    folder = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  func testSpaceMenuShots() throws {
    for dark in [false, true] {
      let suffix = dark ? "dark" : "light"
      let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      NSApp.appearance = appearance
      defer { NSApp.appearance = nil }
      var sidebar = SidebarModel.Sidebar()
      _ = sidebar.addSpace(title: "Home")
      let work = sidebar.addSpace(title: "Work")
      _ = sidebar.addSpace(title: "Reading")
      _ = try sidebar.addTab(url: url("plan"), title: "Project plan", in: .pinned(work))
      for name in ["Release notes", "Design review", "Weekly report"] {
        _ = try sidebar.addTab(url: url("page"), title: name, in: .today(work))
      }
      let engine = InMemoryEngine()
      let source = ModelSidebarSource(sidebar: sidebar)
      let family = SpaceThemeCatalog.defaultFamily
      for space in source.spaceOrder { source.setTheme(space, to: dark ? family.dark : family.light) }
      let set = ShellWindowSet(engine: engine, sidebar: source, hostLookup: { engine.host(of: $0) })
      defer { set.closeAllForTesting() }

      let controller = set.openWindow(opensFirstTab: false)
      let window = try XCTUnwrap(controller.window)
      window.setFrame(NSRect(x: 80, y: 80, width: 900, height: 620), display: true)
      controller.onRemoveSpace = { _ in }
      controller.sidebarController.showSpace(work)
      controller.activate(node: try XCTUnwrap(source.children(of: .today(work)).first))
      window.appearance = appearance
      settle(0.8)
      let page = try XCTUnwrap(controller.page(of: work))
      try saveWithMenu(page.makeOptionsMenu(), at: page.optionsButton, "name-\(suffix)")

      let section = set.makeSpacesSection()
      section.announce = { _ in }
      section.isOnScreen = { true }
      section.onArchive = { _ = source.archive($0, reason: .manual, at: .now) }
      section.onRemoveSpace = { _ in }
      let host = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 900, height: 560), styleMask: [.titled],
                          backing: .buffered, defer: false)
      host.isReleasedWhenClosed = false
      host.appearance = appearance
      defer { host.close() }
      host.contentView = section.view
      host.orderFront(nil)
      section.open(startsOver: true)
      settle(0.8)
      let column = try XCTUnwrap(section.column(of: work))
      let point = NSPoint(x: column.titleField.frame.midX, y: column.headRect.midY)
      let event = try XCTUnwrap(NSEvent.mouseEvent(
        with: .rightMouseDown, location: column.convert(point, to: nil), modifierFlags: [], timestamp: 0,
        windowNumber: host.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
      try saveWithMenu(try XCTUnwrap(column.menu(for: event)), at: column, point: point, "board-\(suffix)")

      section.perform(.delete, on: work)
      settle(0.8)
      try save(host, "delete-\(suffix)")
      try XCTUnwrap(section.spaceRemovalSheet).view.cancelButton?.performClick(nil)
      settle(0.5)
      set.closeAllForTesting()
      section.perform(.clearToday, on: work)
      settle(0.8)
      try save(host, "board-cleared-\(suffix)")
    }
  }

  /// `space-menu-profile-<light|dark>.png`: the profiles to choose from (#610), opened with the keys.
  func testProfileShots() throws {
    for dark in [false, true] {
      let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      NSApp.appearance = appearance
      defer { NSApp.appearance = nil }
      var sidebar = SidebarModel.Sidebar()
      _ = sidebar.addSpace(title: "Home")
      let id = try sidebar.addProfile(name: "Work")
      _ = try sidebar.addProfile(name: "Client with a long name")
      let work = sidebar.addSpace(title: "Work", profile: id)
      for name in ["Release notes", "Design review", "Weekly report"] {
        _ = try sidebar.addTab(url: url("page"), title: name, in: .today(work))
      }
      let engine = InMemoryEngine()
      engine.offersProfiles = true
      let source = ModelSidebarSource(sidebar: sidebar)
      let family = SpaceThemeCatalog.defaultFamily
      for space in source.spaceOrder { source.setTheme(space, to: dark ? family.dark : family.light) }
      let set = ShellWindowSet(engine: engine, sidebar: source, hostLookup: { engine.host(of: $0) })
      defer { set.closeAllForTesting() }
      let controller = set.openWindow(opensFirstTab: false)
      let window = try XCTUnwrap(controller.window)
      window.setFrame(NSRect(x: 80, y: 80, width: 900, height: 620), display: true)
      window.appearance = appearance
      controller.onRemoveSpace = { _ in }
      controller.sidebarController.showSpace(work)
      settle(0.8)
      let page = try XCTUnwrap(controller.page(of: work))
      let menu = page.makeOptionsMenu()
      let steps = menu.items.prefix { $0.title != "Profile" }.filter {
        $0.isEnabled && !$0.isSeparatorItem && !$0.isAlternate
      }.count
      let keys = Timer(timeInterval: 0.4, repeats: false) { _ in
        MainActor.assumeIsolated {
          for key in Array(repeating: (NSEvent.SpecialKey.downArrow, UInt16(125)), count: steps + 1)
            + [(.rightArrow, 124)] {
            let text = String(key.0.unicodeScalar)
            for type in [NSEvent.EventType.keyDown, .keyUp] {
              guard let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [.function, .numericPad], timestamp: 0,
                windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false,
                keyCode: key.1) else { continue }
              NSApp.postEvent(event, atStart: false)
            }
          }
        }
      }
      RunLoop.main.add(keys, forMode: .common)
      try saveWithMenu(menu, at: page.optionsButton, "profile-\(dark ? "dark" : "light")", after: 2)
    }
  }

  private func url(_ path: String) -> URL { URL(string: "https://example.com/\(path)")! }

  private func settle(_ seconds: Double) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }

  private func save(_ window: NSWindow, _ name: String) throws {
    try capture(window.windowNumber, to: folder.appendingPathComponent("space-menu-\(name).png"))
  }

  private func capture(_ number: Int, to file: URL) throws {
    let shot = Process()
    shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    shot.arguments = ["-x", "-o", "-l", String(number), file.path]
    try shot.run()
    shot.waitUntilExit()
    XCTAssertEqual(shot.terminationStatus, 0)
  }

  @objc private func shootMenu(_ timer: Timer) {
    let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
    for info in windows where info[kCGWindowOwnerPID as String] as? Int32 == getpid()
      && info[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.popUpMenuWindow)) {
      guard let number = info[kCGWindowNumber as String] as? Int else { continue }
      try? capture(number, to: file)
      shot = true
      break
    }
    (timer.userInfo as? NSMenu)?.cancelTrackingWithoutAnimation()
  }

  /// `screencapture` of the menu's window takes the window it belongs to with it. Then the menu closes by itself.
  private func saveWithMenu(_ menu: NSMenu, at view: NSView, point: NSPoint = .zero, _ name: String,
                            after delay: TimeInterval = 1) throws {
    shot = false
    file = folder.appendingPathComponent("space-menu-\(name).png")
    let timer = Timer(timeInterval: delay, target: self, selector: #selector(shootMenu(_:)), userInfo: menu,
                      repeats: false)
    RunLoop.main.add(timer, forMode: .common)
    menu.popUp(positioning: nil, at: point, in: view)
    XCTAssertTrue(shot, "no menu window")
  }
}
