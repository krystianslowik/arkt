import AppKit
import CoreBridge
import CoreTestSupport
import EngineAPI
import EngineAPITestSupport
import MemoryDefaults
import SidebarModel
import XCTest
@_spi(Smoke) @testable import ShellUI

/// What the first window costs at the start of Arkt, in the order of `AppComposition.start` and split by phase: from
/// the loaded sidebar to the first committed frame, then the icons. The files before it are measured by the
/// `StartSpeedTests` of ArktCore: only the app links both.
///
/// Only the first window of a process costs what a start costs, so read the numbers with one test in a process
/// (`first=yes`). Only instructions have a limit: those of `testRealistic`, and those of a first move right
/// after the first frame.
@MainActor
final class StartSpeedTests: XCTestCase {
  private static var isFirst = true

  func testRealistic() async throws { try await start(.realistic) }
  func testSmall() async throws { try await start(.small) }

  /// The main thread of a start waits for the files first, and macOS may put what follows on a slow core. The wait is
  /// what is measured here; nothing depends on it being exact.
  func testRealisticAfterARest() async throws { try await start(.realistic, rests: true) }

  /// The first swipe or switch of a start, right after the first frame and a moment later: rows not built yet would
  /// make it slow. `ARKT_START_DELAY_MS` sets another moment.
  func testSwipeAtOnce() async throws { try await start(.realistic, then: .swipe, after: 0) }
  func testSwipeSoon() async throws { try await start(.realistic, then: .swipe, after: 0.3) }
  func testSwitchAtOnce() async throws { try await start(.realistic, then: .next, after: 0) }
  func testSwitchSoon() async throws { try await start(.realistic, then: .next, after: 0.3) }
  func testSwitchToTheFirstSpaceAtOnce() async throws { try await start(.realistic, then: .first, after: 0) }

  private enum FirstMove: String {
    case swipe, next, first

    /// The main thread's instructions in the pass that begins the move right after the first frame, in millions in a
    /// debug build: a quarter to a third over the most measured in a process with other test classes (295, 256 and 533;
    /// 237, 192 and 471 with this class alone). Building every Space in the first move takes 743.
    var limit: Double {
      switch self {
      case .swipe: 380
      case .next: 340
      case .first: 660
      }
    }
  }

  private func start(_ data: StartData, rests: Bool = false, then move: FirstMove? = nil, after delay: Double = 0)
    async throws {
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

    let began = CACurrentMediaTime()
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
    let window = try XCTUnwrap(controller.window)
    // Measured where the run loop would wait: it ends a little later and can begin the work that follows the frame.
    let committed = Self.runUntilCommitted {
      meter.end("first-frame")
      // Nothing may be left to draw, or the frame above was not the whole one.
      window.displayIfNeeded()
      CATransaction.flush()
      meter.end("rest-of-frame")
    }
    if let move {
      print(meter.summary("start.window.\(data)", upTo: "rest-of-frame"))
      return try await firstMove(move, after: delay, of: controller, began: began)
    }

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

    if data == .realistic, !rests { checkLimit(name, meter, first: first) }

    XCTAssertTrue(committed, "a frame was committed")
    XCTAssertTrue(window.isVisible)
    XCTAssertEqual(controller.currentSpace, space, "the saved Space is back")
    XCTAssertEqual(controller.currentNode, tab, "the saved tab is back")
    XCTAssertEqual(source.spaceOrder.count, loaded.spaceOrder.count)
    XCTAssertEqual(stored.count, data.tabCount + data.favoriteCount)
    XCTAssertEqual(sidebar.favicons.count, stored.count, "every icon was decoded")
  }

  /// The main thread's instructions until the first frame, in a debug build: about 1,720 million, and 2,310 with the
  /// rows of every Space built before it. A later window of the process runs half of that, so it is only printed.
  private func checkLimit(_ name: String, _ meter: PhaseMeter, first: Bool) {
    let limit = 2000.0
    let last = meter.phases.firstIndex { $0.label == "rest-of-frame" } ?? meter.phases.count - 1
    let own = Double(meter.phases[...last].reduce(0) { $0 + ($1.ownInstructions ?? 0) }) / 1e6
    let reason: String? = if ThreadInstructions.now() == 0 {
      "this machine does not count them"
    } else if !_isDebugAssertConfiguration() {
      "optimized build"
    } else if !first {
      "not the first window of the process"
    } else {
      nil
    }
    print(String(format: "%@.instructions million own=%.1f limit=%.0f asserted=%@", name, own, limit,
                 reason.map { "no (\($0))" } ?? "yes"))
    guard reason == nil else { return }
    XCTAssertGreaterThan(own, 0, "the instructions were counted")
    XCTAssertLessThan(own, limit, "the start runs more instructions before the first frame (millions)")
  }

  /// Prints the longest passes of the wait before the first move, and of the move.
  private func firstMove(_ move: FirstMove, after delay: Double, of controller: ShellWindowController,
                         began: CFTimeInterval) async throws {
    let milliseconds = ProcessInfo.processInfo.environment["ARKT_START_DELAY_MS"].flatMap(Double.init)
    let delay = milliseconds.map { $0 / 1000 } ?? delay
    let pager = controller.pager
    pager.reduceMotionForTesting = false                   // whatever this Mac is set to
    let before = MainThreadBusyProbe(capacity: 4096), probe = MainThreadBusyProbe(capacity: 4096)
    let rows = Self.realizedRows(pager)
    before.start()
    let end = CACurrentMediaTime() + delay
    // Not a wait for something: the moment is what is measured.
    while CACurrentMediaTime() < end { Self.runMainLoop(for: end - CACurrentMediaTime()) }
    before.stop()
    let rowsBefore = Self.realizedRows(pager)
    let settled = expectation(description: "settled")
    pager.onSettleForTesting = { _ in settled.fulfill() }
    let from = pager.index
    let start = ThreadInstructions.now()
    probe.start()
    // The pass of the move builds the rows it needs and draws them.
    var firstPass: UInt64?
    let passEnd = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, false,
                                                     CFIndex.max) { _, _ in
      firstPass = UInt64(ThreadInstructions.now() - start)
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), passEnd, .commonModes)
    defer { CFRunLoopObserverInvalidate(passEnd) }
    switch move {
    case .next: controller.nextSpace(nil)
    case .first: controller.sidebarController.goToSpace(at: 0)
    case .swipe:
      pager.gestureMayBegin()
      pager.beginTracking()
      for _ in 0..<20 {
        pager.track(delta: -9, at: CACurrentMediaTime())
        Self.runMainLoop(for: 1.0 / 120)
      }
      pager.endTracking()
    }
    await fulfillment(of: [settled], timeout: 5)
    probe.stop()
    let passes = probe.spans.map { $0.cpu * 1000 }
    let reached = ((probe.spans.first?.end ?? 0) - began) * 1000
    let longest = passes.sorted(by: >).prefix(3).map { String(format: "%.1f", $0) }.joined(separator: ",")
    let waiting = before.spans.map { $0.cpu * 1000 }.filter { $0 > 0.5 }.map { String(format: "%.1f", $0) }
    print(String(format: "start.move kind=%@ delayMs=%.0f firstPassMs=%.1f firstPassEndsMs=%.1f longestMs=%@ "
                   + "firstPassMillion=%.1f million=%.0f rows=%d,%d,%d",
                 move.rawValue, delay * 1000, passes.first ?? 0, reached, longest, Double(firstPass ?? 0) / 1e6,
                 Double(ThreadInstructions.now() - start) / 1e6, rows, rowsBefore, Self.realizedRows(pager))
            + " beforeMs=\(waiting.joined(separator: ","))")
    XCTAssertNotEqual(pager.index, from)
    guard delay == 0, _isDebugAssertConfiguration(), ThreadInstructions.now() > 0 else { return }
    let million = Double(try XCTUnwrap(firstPass, "the pass of the move ended")) / 1e6
    XCTAssertLessThan(million, move.limit, "the first move after a start runs more instructions (millions)")
  }

  private static func runMainLoop(for seconds: Double) { CFRunLoopRunInMode(.defaultMode, seconds, false) }

  private static func realizedRows(_ pager: SpacePagerView) -> Int {
    var count = 0
    for case let page as SpacePageView in pager.pages {
      page.outlineView.enumerateAvailableRowViews { _, _ in count += 1 }
    }
    return count
  }

  /// Runs the main run loop through one pass, to where it would wait: Core Animation has committed by then. False when
  /// that takes longer than ten seconds.
  private static func runUntilCommitted(_ atCommit: @escaping () -> Void = {}) -> Bool {
    var isOver = false
    let activity = CFRunLoopActivity.beforeWaiting.rawValue
    let observer = CFRunLoopObserverCreateWithHandler(nil, activity, false, CFIndex.max) { _, _ in
      atCommit()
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
