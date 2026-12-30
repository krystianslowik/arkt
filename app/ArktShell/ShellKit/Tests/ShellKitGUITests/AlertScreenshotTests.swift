import AppKit
import CoreBridge
import EngineAPI
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// Window screenshots of the toasts and the Delete Space sheet in light and dark, for the pull request. Skipped unless
/// `ARKT_ALERT_SHOTS_DIR` names a folder; writes `<name>-<light|dark>.png` there. Synthetic sidebar only.
@MainActor
final class AlertScreenshotTests: XCTestCase {
  private var folder: URL?

  override func setUp() async throws {
    guard let path = ProcessInfo.processInfo.environment["ARKT_ALERT_SHOTS_DIR"], !path.isEmpty else {
      throw XCTSkip("set ARKT_ALERT_SHOTS_DIR to write the alert screenshots")
    }
    folder = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: URL(fileURLWithPath: path), withIntermediateDirectories: true)
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  /// The prototype's blue Work theme, light and dark.
  static func workTheme(dark: Bool) -> SpaceThemeInfo {
    dark ? SpaceThemeInfo(baseColors: [.srgb(hex: 0x1E3A5F), .srgb(hex: 0x24304A)], isDark: true)
      : SpaceThemeInfo(baseColors: [.srgb(hex: 0xC9DBF5), .srgb(hex: 0xDCE7F7)], isDark: false)
  }

  private func makeWindow(dark: Bool, engine: InMemoryEngine = InMemoryEngine()) -> ShellWindowController {
    let stub = StubSidebar()
    let space = stub.addSpace(title: "Work", theme: Self.workTheme(dark: dark))
    stub.setIcon(space, to: .symbol("diamond.fill"))
    for title in ["Field guide to lichens", "Release checklist", "Weekend recipes"] {
      _ = stub.addTab(url: URL(string: "https://example.com/\(title.count)")!, title: title, in: .today(space),
                      at: nil)
    }
    let controller = ShellWindowController(engine: engine, sidebar: stub)
    let window = controller.window
    window?.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window?.setFrame(NSRect(x: 80, y: 80, width: 1080, height: 720), display: true)
    controller.showWindow(nil)
    controller.rootView.layoutSubtreeIfNeeded()
    return controller
  }

  private func settle(_ seconds: TimeInterval = 0.8) {
    RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
  }

  /// The window as on screen, shadows and an attached sheet included, through `screencapture -l` (window only, no
  /// shadow margin).
  private func save(_ window: NSWindow, _ name: String) throws {
    let folder = try XCTUnwrap(folder)
    let file = folder.appendingPathComponent("\(name).png")
    let capture = Process()
    capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    capture.arguments = ["-x", "-o", "-l", String(window.windowNumber), file.path]
    try capture.run()
    capture.waitUntilExit()
    XCTAssertEqual(capture.terminationStatus, 0)
  }

  func testToastShots() throws {
    for dark in [false, true] {
      let suffix = dark ? "dark" : "light"
      let controller = makeWindow(dark: dark)
      let window = try XCTUnwrap(controller.window)
      controller.toasts.show(Toast(text: "Tab restored to Work", glyph: "arrow.counterclockwise",
                                   actionTitle: "View"))
      settle()
      try save(window, "toast-restored-\(suffix)")
      controller.toasts.show(Toast(text: "Archived 3 tabs", kind: .undo, actionTitle: "Undo"))
      settle()
      try save(window, "toast-undo-\(suffix)")
      controller.toasts.show(Toast(text: "Arkt couldn't read its saved sidebar and restored it from a backup. "
                                   + "Recent changes may be missing.", kind: .persistent, actionTitle: "Show Files"))
      settle()
      try save(window, "toast-recovery-\(suffix)")
      controller.close()
    }
  }

  /// The launch notices after a failed copy from before an update (#126).
  func testFailedCopyToastShots() throws {
    let notices: [(String, RecoveryNotice)] = [
      ("toast-updated-without-copy", .updatedWithoutCopy),
      ("toast-backup-restored-without-copy", .restoredFromBackup(liveFileWasDamaged: true, copyFailed: true)),
      ("toast-missing-restored-without-copy", .restoredFromBackup(liveFileWasDamaged: false, copyFailed: true)),
      ("toast-empty-without-copy", .recreatedEmpty(liveFileWasDamaged: true, copyFailed: true)),
    ]
    for dark in [false, true] {
      let controller = makeWindow(dark: dark)
      let window = try XCTUnwrap(controller.window)
      for (name, notice) in notices {
        controller.toasts.show(notice.toast)
        settle()
        try save(window, "\(name)-\(dark ? "dark" : "light")")
      }
      controller.close()
    }
  }

  func testDeleteSpaceShots() throws {
    for dark in [false, true] {
      let controller = makeWindow(dark: dark)
      let window = try XCTUnwrap(controller.window)
      controller.onRemoveSpace = { _ in }
      controller.deleteSpace(nil)
      settle(1.2)
      try save(window, "delete-space-\(dark ? "dark" : "light")")
      if let sheet = window.attachedSheet { window.endSheet(sheet) }
      controller.close()
    }
  }

  /// Restart in the update banner while downloads run (#722, design/restart-downloads): one, three, and many downloads.
  func testRestartWithDownloadsShots() throws {
    for dark in [false, true] {
      for (name, count) in [("one", 1), ("three", 3), ("many", 128)] {
        let controller = makeWindow(dark: dark)
        let window = try XCTUnwrap(controller.window)
        let source = ManualSidebarNoticeSource(notices: [.update(version: "1.4.2")])
        let model = SidebarBannerModel(source: source, dismissals: .ephemeral()) { _, _ in }
        let center = SidebarBannerCenter(model: model)
        center.restartLoss = { RestartLoss(downloads: count) }
        center.attach(to: controller)
        controller.sidebarController.view.banner.restartButton.performClick(nil)
        settle(1.2)
        try save(window, "restart-downloads-\(name)-\(dark ? "dark" : "light")")
        center.withdraw()
        controller.close()
      }
    }
  }

  /// The last Incognito window closes while downloads from Incognito run (#557): one, three, and many.
  func testIncognitoCloseShots() throws {
    let downloads = FileManager.default.temporaryDirectory.appending(path: "arkt-incognito-shots-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: downloads) }
    for dark in [false, true] {
      for (name, count) in [("one", 1), ("three", 3), ("many", 128)] {
        let engine = InMemoryEngine(downloadFolder: downloads)
        let windows = ShellWindowSet(engine: engine, sidebar: StubSidebar.sample())
        let question = IncognitoCloseQuestion(powerOff: NotificationCenter())
        question.runningDownloads = { _ in count }
        let controller = windows.openWindow(opensFirstTab: false, kind: .incognito)
        let window = try XCTUnwrap(controller.window)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.setFrame(NSRect(x: 80, y: 80, width: 1080, height: 720), display: true)
        controller.openPrivately(URL(string: "https://example.com/")!)
        question.windows = { [controller] }
        XCTAssertFalse(question.allowsClose(of: controller))
        XCTAssertNotNil(window.attachedSheet)
        settle(1.2)
        try save(window, "incognito-close-\(name)-\(dark ? "dark" : "light")")
        question.withdraw()
        controller.close()
      }
    }
  }

  /// The extension remove sheet (#720, `ext-remove`), plus the 85-character worst case.
  func testExtensionRemoveShots() throws {
    let icon: Data = {
      let image = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
        NSColor(srgbRed: 0x4A / 255, green: 0x5A / 255, blue: 0x4E / 255, alpha: 1).setFill()
        rect.fill()
        let text = NSAttributedString(string: "{}", attributes: [
          .font: NSFont.systemFont(ofSize: 26, weight: .semibold), .foregroundColor: NSColor.white,
        ])
        let size = text.size()
        text.draw(at: NSPoint(x: (rect.width - size.width) / 2, y: (rect.height - size.height) / 2))
        return true
      }
      let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
      return rep.representation(using: .png, properties: [:])!
    }()
    let names = ["": "JSON Formatter",
                 "-long": String(String(repeating: "Quiet Reader for Long Articles and ", count: 3).prefix(85))]
    for dark in [false, true] {
      for (suffix, name) in names {
        let engine = InMemoryEngine()
        let controller = makeWindow(dark: dark, engine: engine)
        let window = try XCTUnwrap(controller.window)
        let action = ExtensionAction(id: "json", name: name, iconPNG: icon)
        engine.setExtensionActions([action], in: try XCTUnwrap(controller.engineWindow))
        try XCTUnwrap(controller.extensionsPanel).presentRemoveSheet(for: action)
        settle(1.2)
        try save(window, "ext-remove\(suffix)-\(dark ? "dark" : "light")")
        controller.extensionsPanel?.closeRemoveSheet()
        controller.close()
      }
    }
  }

  func testAppModalAlertShots() throws {
    let alerts: [(String, DialogContent)] = [("launch-failure", .launchFailure(errorCode: "SQLiteError 11")),
                                             ("quit-unsaved", .quitUnsaved()),
                                             ("quit-unsaved-downloads", .quitUnsaved(stoppingDownloads: 3)),
                                             ("quit-downloads", .quit(stoppingDownloads: 3)),
                                             ("quit-warning", .quitWarning),
                                             ("quit-warning-no-window", .quitWarningWithoutWindow)]
    for (name, content) in alerts {
      for dark in [false, true] {
        let alert = DialogAlert(content: content)
        alert.panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        alert.panel.center()
        alert.panel.orderFrontRegardless()
        alert.enter()
        settle()
        try save(alert.panel, "\(name)-\(dark ? "dark" : "light")")
        alert.panel.orderOut(nil)
      }
    }
  }
}
