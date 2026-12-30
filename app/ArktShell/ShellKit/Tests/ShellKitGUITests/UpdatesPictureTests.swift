import AppKit
import EngineAPITestSupport
import XCTest
@testable import ShellUI

extension UpdateBench {
  /// A check the user asked for ends with `failure`.
  fileprivate func fail(_ failure: UpdateFailure) {
    center.check()
    driver.endCheck(failure)
  }
}

/// Pictures of every state of the updates (#126), from the real update center. Skipped unless `ARKT_UPDATES_SHOTS_DIR` is set.
@MainActor
final class UpdatesPictureTests: XCTestCase {
  private var folder: URL!

  override func setUp() async throws {
    guard let path = ProcessInfo.processInfo.environment["ARKT_UPDATES_SHOTS_DIR"], !path.isEmpty else {
      throw XCTSkip("set ARKT_UPDATES_SHOTS_DIR to write the pictures")
    }
    folder = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    if let icon = ProcessInfo.processInfo.environment["ARKT_UPDATES_ICON"] { NSApp.applicationIconImage = NSImage(contentsOfFile: icon) }
  }

  private func settle(_ seconds: TimeInterval = 0.4) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }

  /// `part` (in `view`, or all of it) at 2x.
  private func save(_ view: NSView, _ part: NSRect? = nil, _ name: String) throws {
    let rect = part ?? view.bounds
    let rep = try XCTUnwrap(NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: Int(rect.width * 2), pixelsHigh: Int(rect.height * 2), bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    rep.size = rect.size
    view.cacheDisplay(in: rect, to: rep)
    try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent(name + ".png"))
  }

  /// Each state, reached the way the updater reaches it.
  private let states: [(name: String, reach: @MainActor (UpdateBench) -> Void)] = [
    ("00-never", { _ in }),
    ("01-current", { $0.driver.endCheck() }),
    ("02-off", { bench in
      bench.driver.checksAutomatically = false
      bench.driver.endCheck()
      bench.now += 18 * 24 * 60 * 60
    }),
    ("03-checking", { $0.driver.delegate?.checkBegan() }),
    ("04-downloading", { bench in
      bench.driver.delegate?.checkBegan()
      _ = bench.driver.delegate?.shouldDownload(UpdateOffer(version: "0.3"))
    }),
    ("05-ready", { $0.driver.deliver(UpdateOffer(version: "0.3")) }),
    ("06-security", { $0.driver.deliver(UpdateOffer(version: "0.3.1", isCritical: true)) }),
    ("06b-security-later", {
      $0.driver.deliver(UpdateOffer(version: "0.3"))
      $0.driver.delegate?.foundSecurityUpdate(UpdateOffer(version: "0.3.1", isCritical: true))
    }),
    ("06c-ready-at-quit", {
      $0.driver.delegate?.checkBegan()
      $0.driver.delegate?.updateIsReady(UpdateOffer(version: "0.3"), canRestart: false)
    }),
    ("07-offline", { $0.fail(.offline) }),
    ("07b-server", { $0.fail(.checkFailed) }),
    ("08-disk", { bench in
      bench.freeBytes = [50_000_000]
      bench.driver.delegate?.checkBegan()
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
      bench.driver.deliver(UpdateOffer(version: "0.3", archiveBytes: 200_000_000))
    }),
    ("09-unverified", { $0.fail(.unverified) }),
    ("09b-not-installed", { $0.fail(.installFailed) }),
    ("10-no-admin", { bench in
      bench.isReplaceable = false
      bench.driver.deliver(UpdateOffer(version: "0.3"))
    }),
    ("10b-major", { $0.driver.deliver(UpdateOffer(version: "1.0", needsUser: true)) }),
    ("10c-newer-macos", { $0.driver.offerForNewerMacOS(UpdateOffer(version: "0.3")) }),
    ("11-move", { _ in }),
  ]

  private func settingsWindow(_ updates: UpdateCenter, dark: Bool) throws -> SettingsWindowController {
    let suite = "dev.arkt.tests.updatepictures.\(UUID().uuidString)"
    addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
    var services = SettingsServices()
    services.isDefaultBrowser = { true }
    services.updates = updates
    let controller = SettingsWindowController(settings: AppSettings(defaults: try XCTUnwrap(UserDefaults(suiteName: suite))),
                                              services: services)
    controller.window?.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    controller.show(pane: .general)
    return controller
  }

  func testSettings() throws {
    for dark in [false, true] {
      let theme = dark ? "dark" : "light"
      for state in states {
        let bench = UpdateBench(isMisplaced: state.name == "11-move")
        state.reach(bench)
        let controller = try settingsWindow(bench.center, dark: dark)
        let content = try XCTUnwrap(controller.window?.contentView)
        settle(0.1)
        if state.name == "01-current" { try save(content, nil, "settings-window-\(theme)") }
        let section = try XCTUnwrap(controller.updatesRow?.superview?.superview)
        let area = section.convert(section.bounds, to: content).insetBy(dx: -16, dy: -10).intersection(content.bounds)
        try save(content, area, "settings-\(state.name)-\(theme)")
        controller.close()
      }
    }
  }

  func testBanner() throws {
    for dark in [false, true] {
      for (name, notice) in [("update", SidebarNotice.update(version: "0.3")),
                             ("security", .securityUpdate(version: "0.3.1"))] {
        for narrow in [false, true] {
          let stub = StubSidebar()
          let space = stub.addSpace(title: "Work", theme: AlertScreenshotTests.workTheme(dark: dark))
          for title in ["Field guide to lichens", "Release checklist", "Weekend recipes"] {
            _ = stub.addTab(url: URL(string: "https://example.com/\(title.count)")!, title: title, in: .today(space), at: nil)
          }
          let controller = ShellWindowController(engine: InMemoryEngine(), sidebar: stub)
          let model = SidebarBannerModel(source: ManualSidebarNoticeSource(notices: [notice]),
                                         dismissals: .ephemeral()) { _, _ in }
          model.reduceMotion = { true }
          let center = SidebarBannerCenter(model: model)
          center.attach(to: controller)
          let window = try XCTUnwrap(controller.window)
          window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
          window.setFrame(NSRect(x: 80, y: 80, width: 700, height: 420), display: true)
          if narrow { controller.rootView.sidebarWidth = ShellMetrics.standard.sidebarMinWidth }
          controller.showWindow(nil)
          controller.rootView.layoutSubtreeIfNeeded()
          settle()
          let banner = controller.sidebarController.view.banner
          settle(0.1)
          let content = try XCTUnwrap(window.contentView)
          let row = banner.convert(banner.bounds, to: content)
          var area = NSRect(x: 0, y: row.minY, width: controller.rootView.sidebarWidth, height: row.height)
          area = area.insetBy(dx: 0, dy: -50).intersection(content.bounds)
          try save(content, area, "banner-\(name)\(narrow ? "-narrow" : "")-\(dark ? "dark" : "light")")
          withExtendedLifetime(center) { controller.close() }
        }
      }
    }
  }

  func testQuestions() throws {
    let meet = RestartLoss.Site(host: "meet.example.com", use: [.camera, .microphone])
    let all = RestartLoss(downloads: 3, incognitoWindows: 2, blankWindows: 1, sites: [meet])
    let contents: [(String, DialogContent)] = [
      ("restart-1-downloads", .restart(losing: RestartLoss(downloads: 3))),
      ("restart-2-private", .restart(losing: RestartLoss(incognitoWindows: 2))),
      ("restart-3-camera", .restart(losing: RestartLoss(sites: [meet]))),
      ("restart-4-together", .restart(losing: all)),
      ("restart-5-microphone", .restart(losing: RestartLoss(sites: [.init(host: "call.example.com", use: .microphone)]))),
      ("restart-6-screen", .restart(losing: RestartLoss(sites: [.init(host: "meet.example.com", use: .screen)]))),
      ("restart-7-unsaved", .restartUnsaved(losing: all)),
    ]
    for dark in [false, true] {
      for (name, content) in contents {
        let alert = DialogAlert(content: content)
        alert.panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        alert.panel.center()
        alert.panel.orderFrontRegardless()
        alert.enter()
        settle(0.7)
        try save(try XCTUnwrap(alert.panel.contentView), nil, "\(name)-\(dark ? "dark" : "light")")
        alert.panel.orderOut(nil)
      }
    }
  }
}
