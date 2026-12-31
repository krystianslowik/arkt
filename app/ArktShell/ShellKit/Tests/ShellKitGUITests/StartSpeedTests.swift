import AppKit
import CoreBridge
import CoreTestSupport
import EngineAPI
import EngineAPITestSupport
import MemoryDefaults
import SidebarModel
import XCTest
@testable import ShellUI

/// What the first window costs at the start of Arkt, in the order of `AppComposition.start` and split by phase: from
/// the loaded sidebar to the first committed frame, then the icons. The files before it are measured by the
/// `StartSpeedTests` of ArktCore: only the app links both.
///
/// Only the first window of a process costs what a start costs, so read the numbers with one test in a process
/// (`first=yes`). Nothing is held under a limit.
@MainActor
final class StartSpeedTests: XCTestCase {
  private static var isFirst = true

  func testRealistic() async throws { try await start(.realistic) }
  func testSmall() async throws { try await start(.small) }

  /// The main thread of a start waits for the files first, and macOS may put what follows on a slow core. The wait is
  /// what is measured here; nothing depends on it being exact.
  func testRealisticAfterARest() async throws { try await start(.realistic, rests: true) }

  private func start(_ data: StartData, rests: Bool = false) async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    // In a longer run the tests before this class have opened windows.
    let first = Self.isFirst && PacingEnvironment.gateAsserts(for: Self.self, environment: [:])
    Self.isFirst = false

    // What the files hold.
    let loaded = try SidebarStorageFormat.decode(try SidebarStorageFormat.encode(try data.sidebar()))
    let space = loaded.spaceOrder[loaded.spaceOrder.count / 2]
    let tab = try XCTUnwrap(loaded.children(of: .today(space)).last)
    let defaults = MemoryDefaults()
    let screen = try XCTUnwrap(NSScreen.main)
    WindowSessionStore(defaults: defaults).save(WindowSessionState(
      frame: screen.visibleFrame.insetBy(dx: 40, dy: 40), screenFrame: screen.frame, space: space, currentTab: tab,
      selectedTabs: [space: tab]))
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("arkt-start-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let icons = try FaviconStore(directory: folder)
    let tabs = loaded.nodes.values.filter { if case .tab = $0.kind { true } else { false } }.map(\.id)
    try await icons.save(Dictionary(uniqueKeysWithValues: tabs.enumerated().map { ($1, Self.icon($0)) }))

    if rests {
      let rested = expectation(description: "a second of rest")
      DispatchQueue.main.asyncAfter(deadline: .now() + 1) { rested.fulfill() }
      await fulfillment(of: [rested], timeout: 10)
    } else {
      PhaseMeter.spin()
    }

    var meter = PhaseMeter(ownCounter: ThreadInstructions.now)
    let commands = AppCommands()
    let editor = ShortcutEditorModel(
      catalog: ShortcutCatalog.definitions(from: MainMenu.make(commands: commands, hasDeveloperCommands: true,
                                                               hasUpdates: true).menu), defaults: defaults)
    meter.end("menu-for-shortcuts")
    let menu = MainMenu.make(commands: commands).menu
    ShortcutCatalog.bind(model: editor, to: menu)
    defer { ShortcutCatalog.unbind(from: menu) }
    meter.end("menu")

    let source = ModelSidebarSource(sidebar: loaded)
    let windows = ShellWindowSet(engine: InMemoryEngine(), sidebar: source,
                                 toolbarSetting: ToolbarSetting(defaults: defaults),
                                 sidebarStateStore: SidebarWindowStateStore(defaults: defaults),
                                 sessionStore: WindowSessionStore(defaults: defaults))
    meter.end("session")
    windows.configure = { _ in meter.end("window-built") }
    let controller = windows.openWindow()
    defer { controller.close() }
    meter.end("window-shown")
    windows.beginSessionRecovery(nil)
    windows.openProfilesOfSpaces()
    let committed = Self.runUntilCommitted()
    meter.end("first-frame")
    // Nothing may be left to draw, or the frame above was not the whole one.
    let window = try XCTUnwrap(controller.window)
    window.displayIfNeeded()
    CATransaction.flush()
    meter.end("rest-of-frame")

    let sidebar = controller.sidebarController
    let writer = FaviconWriter(store: icons)
    let stored = await writer.loadStored(Set(source.sidebar.nodes.keys)).value
    meter.end("later-icons-read")
    sidebar.setFavicons(stored)
    await sidebar.settleFaviconDecodes()
    meter.end("later-icons-decoded-and-set")
    _ = Self.runUntilCommitted()
    meter.end("later-icons-drawn")

    let name = "start.window.\(data)\(rests ? ".rested" : "")"
    let summary = meter.summary(name, upTo: "rest-of-frame")
    print(summary + "\n\(name) first=\(first ? "yes" : "no") load1=\(PacingEnvironment.load1() ?? 0)")
    let attachment = XCTAttachment(string: summary)
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)

    XCTAssertTrue(committed, "a frame was committed")
    XCTAssertTrue(window.isVisible)
    XCTAssertEqual(controller.currentSpace, space, "the saved Space is back")
    XCTAssertEqual(controller.currentNode, tab, "the saved tab is back")
    XCTAssertEqual(source.spaceOrder.count, loaded.spaceOrder.count)
    XCTAssertEqual(stored.count, data.tabCount + data.favoriteCount)
    XCTAssertEqual(sidebar.favicons.count, stored.count, "every icon was decoded")
  }

  /// Runs the main run loop through one pass, to where it would wait: Core Animation has committed by then. False when
  /// that takes longer than ten seconds.
  private static func runUntilCommitted() -> Bool {
    var isOver = false
    let activity = CFRunLoopActivity.beforeWaiting.rawValue
    let observer = CFRunLoopObserverCreateWithHandler(nil, activity, false, CFIndex.max) { _, _ in
      isOver = true
      CFRunLoopStop(CFRunLoopGetMain())
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    CFRunLoopRunInMode(.defaultMode, 10, false)
    CFRunLoopObserverInvalidate(observer)
    return isOver
  }

  /// A 32 px icon, each of another color.
  private static func icon(_ index: Int) -> Data {
    let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8,
                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                 bytesPerRow: 0, bitsPerPixel: 0)!
    for y in 0..<32 {
      for x in 0..<32 {
        var pixel = [(index * 7 + x * 5) % 256, (index * 13 + y * 5) % 256, (x * y + index) % 256, 255]
        image.setPixel(&pixel, atX: x, y: y)
      }
    }
    return image.representation(using: .png, properties: [:])!
  }
}
