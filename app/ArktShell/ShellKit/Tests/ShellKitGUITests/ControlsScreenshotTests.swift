import AppKit
@testable import CoreBridge
import EngineAPI
import EngineAPITestSupport
@preconcurrency import ScreenCaptureKit
import SidebarModel
import XCTest
@testable import ShellUI

/// Whole windows at true size with the app's own buttons, pickers, icon buttons and bars in light and dark (#1196):
/// taken before and after a change of the controls. Skipped unless `ARKT_CONTROLS_SHOTS_DIR` names a folder; writes
/// `<window>-<light|dark>.png` there. Synthetic data only.
@MainActor
final class ControlsScreenshotTests: XCTestCase {
  private var folder: URL?
  private var suiteName = ""

  override func setUp() async throws {
    guard let path = ProcessInfo.processInfo.environment["ARKT_CONTROLS_SHOTS_DIR"], !path.isEmpty else {
      throw XCTSkip("set ARKT_CONTROLS_SHOTS_DIR to write the control screenshots")
    }
    folder = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: URL(fileURLWithPath: path), withIntermediateDirectories: true)
    suiteName = "dev.arkt.tests.controlsShots.\(UUID().uuidString)"
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  override func tearDown() async throws {
    if !suiteName.isEmpty { UserDefaults().removePersistentDomain(forName: suiteName) }
  }

  private static func appearance(_ dark: Bool) -> NSAppearance? { NSAppearance(named: dark ? .darkAqua : .aqua) }

  private func settle(_ seconds: TimeInterval = 0.8) {
    RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
  }

  /// The window as on screen with what lies over it, without its shadow.
  private func save(_ window: NSWindow, _ name: String, dark: Bool) throws {
    window.contentView?.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    settle()
    let file = try XCTUnwrap(folder).appendingPathComponent("\(name)-\(dark ? "dark" : "light").png")
    let capture = Process()
    capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    capture.arguments = ["-x", "-o", "-l", String(window.windowNumber), file.path]
    try capture.run()
    capture.waitUntilExit()
    XCTAssertEqual(capture.terminationStatus, 0)
  }

  func testSettingsShots() throws {
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    for dark in [false, true] {
      for pane in SettingsPane.allCases {
        let menu = MainMenu.make(commands: AppCommands()).menu
        let editor = ShortcutEditorModel(catalog: ShortcutCatalog.definitions(from: menu), defaults: defaults)
        ShortcutCatalog.bind(model: editor, to: menu)
        var services = SettingsServices()
        services.shortcutsMenu = { menu }
        services.shortcutEditor = editor
        services.extensions = InMemoryEngine()
        let controller = SettingsWindowController(settings: AppSettings(defaults: defaults), services: services)
        let window = try XCTUnwrap(controller.window)
        window.appearance = Self.appearance(dark)
        controller.show(pane: pane)
        controller.select(pane, animated: false)
        try save(window, "settings-\(pane.rawValue)", dark: dark)
        window.close()
      }
    }
  }

  func testArchiveAndLibraryShots() async throws {
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    for dark in [false, true] {
      let archive = ArchiveWindowController(dataSource: ArchiveRowsStub(count: 6))
      let archiveWindow = try XCTUnwrap(archive.window)
      archiveWindow.appearance = Self.appearance(dark)
      await archive.reload()
      archiveWindow.orderFront(nil)
      try save(archiveWindow, "archive", dark: dark)
      archiveWindow.close()

      let settings = AppSettings(defaults: defaults)
      let engine = InMemoryEngine()
      let model = DownloadsModel(engine: engine, settings: settings)
      for (name, state) in [("Field guide.pdf", DownloadState.complete), ("Release notes.zip", .complete)] {
        engine.addScriptedDownload(DownloadItem(url: try XCTUnwrap(URL(string: "https://files.example/item")),
                                                filename: name, state: state))
      }
      let library = LibraryWindowController(model: model, settings: settings)
      let libraryWindow = try XCTUnwrap(library.window)
      libraryWindow.appearance = Self.appearance(dark)
      libraryWindow.orderFront(nil)
      try save(libraryWindow, "library", dark: dark)
      libraryWindow.close()
    }
  }

  private func makeWindow(dark: Bool, engine: InMemoryEngine = InMemoryEngine()) throws
    -> (controller: ShellWindowController, node: NodeID) {
    let stub = StubSidebar()
    let space = stub.addSpace(title: "Work", theme: AlertScreenshotTests.workTheme(dark: dark))
    stub.setIcon(space, to: .symbol("diamond.fill"))
    var nodes: [NodeID] = []
    for title in ["Field guide to lichens", "Release checklist", "Weekend recipes"] {
      nodes.append(stub.addTab(url: try XCTUnwrap(URL(string: "https://example.com/\(title.count)")), title: title,
                               in: .today(space), at: nil))
    }
    let controller = ShellWindowController(engine: engine, sidebar: stub)
    controller.window?.appearance = Self.appearance(dark)
    controller.window?.setFrame(NSRect(x: 80, y: 80, width: 1080, height: 720), display: true)
    controller.showWindow(nil)
    controller.activate(node: nodes[0])
    controller.rootView.layoutSubtreeIfNeeded()
    return (controller, nodes[0])
  }

  /// The Toolbar, the find bar, the zoom bar and a toast over one page.
  func testMainWindowShots() throws {
    for dark in [false, true] {
      let engine = InMemoryEngine()
      let (controller, node) = try makeWindow(dark: dark, engine: engine)
      let window = try XCTUnwrap(controller.window)
      controller.zoomPill.sleep = { _ in try await Task.sleep(for: .seconds(3600)) }
      controller.toggleToolbar(nil)
      XCTAssertTrue(controller.engineHost.perform(.find, disposition: .currentTab))
      engine.zoomIn(try XCTUnwrap(controller.engineTab(of: node)))
      controller.toasts.show(Toast(text: "Archived 3 tabs", kind: .undo, actionTitle: "Undo"))
      try save(window, "window", dark: dark)
      controller.toggleToolbar(nil)
      controller.zoomPill.close()
      controller.close()
    }
  }

  /// The window without a Space, and a page's small window with its Open button.
  func testEmptyWindowAndLittleArktShots() throws {
    for dark in [false, true] {
      let empty = ShellWindowController(engine: InMemoryEngine(), sidebar: StubSidebar())
      let window = try XCTUnwrap(empty.window)
      window.appearance = Self.appearance(dark)
      window.setFrame(NSRect(x: 80, y: 80, width: 1080, height: 720), display: true)
      empty.showWindow(nil)
      try save(window, "no-space", dark: dark)
      empty.close()

      let engine = InMemoryEngine()
      let source = ModelSidebarSource(sidebar: try EngineWorld.make().sidebar, now: { EngineWorld.now })
      let set = ShellWindowSet(engine: engine, sidebar: source, hostLookup: { [engine] in engine.host(of: $0) })
      set.littleArktReduceMotion = { true }
      engine.windowHostProvider = { [weak set] request in
        guard let set else { preconditionFailure("the set outlives the test") }
        return set.host(for: request)
      }
      _ = set.openWindow(opensFirstTab: false)
      let little = set.openLittleArkt(url: try XCTUnwrap(URL(string: "https://atlas.example/three-days")))
      little.window.appearance = Self.appearance(dark)
      try save(little.window, "little-arkt", dark: dark)
      little.window.close()
      for controller in set.controllers { controller.close() }
      set.closeAllForTesting()
    }
  }

  /// `window` with its child windows and their shadows, as they lie on screen; nothing of another app.
  private func saveWithChildren(_ window: NSWindow, _ name: String, dark: Bool) async throws {
    window.displayIfNeeded()
    settle()
    let numbers = Set(([window] + (window.childWindows ?? [])).map { CGWindowID($0.windowNumber) })
    let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
    let windows = content.windows.filter { numbers.contains($0.windowID) }
    let main = try XCTUnwrap(windows.first { $0.windowID == CGWindowID(window.windowNumber) })
    let display = try XCTUnwrap(content.displays.first { $0.frame.intersects(main.frame) })
    let configuration = SCStreamConfiguration()
    configuration.sourceRect = main.frame.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
    configuration.width = Int(main.frame.width * 2)
    configuration.height = Int(main.frame.height * 2)
    configuration.showsCursor = false
    let image = try await SCScreenshotManager.captureImage(
      contentFilter: SCContentFilter(display: display, including: windows), configuration: configuration)
    let file = try XCTUnwrap(folder).appendingPathComponent("\(name)-\(dark ? "dark" : "light").png")
    try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])).write(to: file)
  }

  /// The permission questions over a page: two answers, and three with a long host and the find bar beside.
  func testQuestionShots() async throws {
    for dark in [false, true] {
      let engine = InMemoryEngine()
      let (controller, node) = try makeWindow(dark: dark, engine: engine)
      let window = try XCTUnwrap(controller.window), tab = try XCTUnwrap(controller.engineTab(of: node))
      _ = try XCTUnwrap(engine.askPermission(in: tab, kinds: [.notifications]))
      try await saveWithChildren(window, "question", dark: dark)
      XCTAssertTrue(controller.engineHost.perform(.find, disposition: .currentTab))
      controller.messageCards.handle(.permissionRequested(PermissionRequest(
        id: PermissionRequestID(), tab: tab, origin: "library.example", kinds: [.camera, .microphone],
        title: "library.lichens-and-mosses-of-the-north.example wants to",
        items: ["Use your camera", "Use your microphone"], allowTitle: "Allow while visiting the site",
        allowThisTimeTitle: "Allow this time", blockTitle: "Never allow")))
      try await saveWithChildren(window, "question-three-answers", dark: dark)
      controller.close()
    }
  }

  func testDialogShots() throws {
    let contents: [(String, DialogContent)] = [
      ("dialog-main", DialogContent(title: "Review permissions?", paragraphs: [.init("It asks for more access.")],
                                    primaryTitle: "Review Permissions", cancelTitle: "Cancel")),
      ("dialog-red", DialogContent(title: "Clear the Archive?", paragraphs: [.init("38 items will be deleted.")],
                                   primaryTitle: "Clear Archive", cancelTitle: "Cancel", defaultButton: .none,
                                   isDestructive: true)),
    ]
    for dark in [false, true] {
      for (name, content) in contents {
        let controller = try makeWindow(dark: dark).controller
        let window = try XCTUnwrap(controller.window)
        let sheet = DialogSheet(content: content)
        sheet.begin(on: window)
        settle()
        try save(window, name, dark: dark)
        sheet.dismiss()
        controller.close()
      }
    }
  }
}
