import AppKit
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// Pictures of the updates proposal (#126) from the real components. Skipped unless `ARKT_UPDATES_SHOTS_DIR` is set.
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

  private struct State {
    var name: String, label: String, caption: String?, button: String?
    var isEnabled = true, isOn = true
  }

  private let states = [
    State(name: "01-current", label: "Arkt is up to date.", caption: "Version 0.2. Last checked today at 09:41.",
          button: "Check for Updates"),
    State(name: "02-off", label: "Arkt 0.2", caption: "Last checked on 12 December.", button: "Check for Updates",
          isOn: false),
    State(name: "03-checking", label: "Checking for updates...", caption: "Version 0.2", button: "Check for Updates",
          isEnabled: false),
    State(name: "04-downloading", label: "Downloading Arkt 0.3...", caption: "You can keep browsing.",
          button: "Check for Updates", isEnabled: false),
    State(name: "05-ready", label: "Arkt 0.3 is ready.", caption: "It installs when you restart or quit Arkt.",
          button: "Restart"),
    State(name: "06-security", label: "Security update 0.3.1 is ready.",
          caption: "It fixes a serious security problem. Restart Arkt soon.", button: "Restart"),
    State(name: "06b-security-later", label: "A security update is available.",
          caption: "Restart Arkt to get it. Arkt 0.3 installs first.", button: "Restart"),
    State(name: "07-offline", label: "Can\u{2019}t check for updates.", caption: "Check your internet connection.",
          button: "Check for Updates"),
    State(name: "08-disk", label: "Not enough space for Arkt 0.3.", caption: "Free up 1.2 GB on this disk.",
          button: "Check for Updates"),
    State(name: "09-unverified", label: "The update wasn\u{2019}t installed.",
          caption: "Arkt couldn\u{2019}t verify where it came from.", button: "Check for Updates"),
    State(name: "10-no-admin", label: "Arkt 0.3 is available.",
          caption: "This account can\u{2019}t replace Arkt. Install it from the download page.",
          button: "Open Download Page"),
    State(name: "11-move", label: "Move Arkt to Applications to get updates.",
          caption: "Arkt can\u{2019}t update itself where it is now.", button: nil),
  ]

  private func settingsWindow(dark: Bool) throws -> (SettingsWindowController, SettingsPaneView) {
    let suite = "dev.arkt.tests.updatepictures.\(UUID().uuidString)"
    addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
    var services = SettingsServices()
    services.isDefaultBrowser = { true }
    let controller = SettingsWindowController(settings: AppSettings(defaults: try XCTUnwrap(UserDefaults(suiteName: suite))),
                                              services: services)
    controller.window?.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    controller.show(pane: .general)
    func find(_ view: NSView) -> SettingsPaneView? {
      (view as? SettingsPaneView) ?? view.subviews.lazy.compactMap(find).first
    }
    return (controller, try XCTUnwrap(find(try XCTUnwrap(controller.window?.contentView))))
  }

  private func updates(_ state: State, in controller: SettingsWindowController) -> SettingsSectionView {
    let toggle = controller.toggle(.general, "updateAutomatically", on: state.isOn)
    var trailing: [NSView] = []
    if let title = state.button {
      let button = controller.pill(.general, "updateAction", title) {}
      button.isEnabled = state.isEnabled
      trailing = [button]
    }
    return controller.section("Updates", [
      controller.row("Update Arkt automatically", "Downloads new versions and installs them when you quit.", [toggle]),
      controller.row(state.label, state.caption, trailing),
    ])
  }

  func testSettings() throws {
    for dark in [false, true] {
      let theme = dark ? "dark" : "light"
      let (controller, pane) = try settingsWindow(dark: dark)
      let content = try XCTUnwrap(controller.window?.contentView)
      let general = pane.blocks
      for state in states {
        let section = updates(state, in: controller)
        pane.setBlocks([section])
        controller.layoutPane()
        settle(0.1)
        let area = section.convert(section.bounds, to: content).insetBy(dx: -16, dy: -10).intersection(content.bounds)
        try save(content, area, "settings-\(state.name)-\(theme)")
        if !state.isEnabled {                        // the dimmed button is a layer opacity, blended in afterwards
          func pill(_ view: NSView) -> ArchivePillButton? {
            (view as? ArchivePillButton) ?? view.subviews.lazy.compactMap(pill).first
          }
          pill(section)?.isHidden = true
          settle(0.05)
          try save(content, area, "settings-\(state.name)-\(theme)-nobutton")
        }
      }
      pane.setBlocks([general[0], updates(states[0], in: controller)] + general.dropFirst())
      controller.layoutPane()
      settle(0.2)
      try save(content, nil, "settings-window-\(theme)")
      controller.close()
    }
  }

  func testBanner() throws {
    for dark in [false, true] {
      for (name, title, symbol) in [("update", "Update", SidebarBannerView.updateSymbol),
                                    ("security", "Security update", "exclamationmark.shield")] {
        for narrow in [false, true] {
          let stub = StubSidebar()
          let space = stub.addSpace(title: "Work", theme: AlertScreenshotTests.workTheme(dark: dark))
          for title in ["Field guide to lichens", "Release checklist", "Weekend recipes"] {
            _ = stub.addTab(url: URL(string: "https://example.com/\(title.count)")!, title: title, in: .today(space), at: nil)
          }
          let controller = ShellWindowController(engine: InMemoryEngine(), sidebar: stub)
          let model = SidebarBannerModel(source: ManualSidebarNoticeSource(notices: [.update(version: "0.3")]),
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
          if name == "security" {
            banner.label.stringValue = title
            banner.darkLabel.stringValue = title
            let flavor: ThemeFlavor = dark ? .dark : .light
            banner.glyph.image = SymbolImageCache.shared.symbol(
              symbol, box: SidebarBannerMetrics.glyphSize, color: ShellTokens.primaryText.resolve(flavor), scale: 2)
            for label in [banner.label, banner.darkLabel] {
              label.font = .systemFont(ofSize: SidebarBannerMetrics.wrappedLabelFontSize, weight: .semibold)
              label.usesSingleLineMode = false
              label.lineBreakMode = .byWordWrapping
              label.maximumNumberOfLines = 2
            }
            let pillWidth = banner.restartButton.intrinsicContentSize.width
            let layout = SidebarBannerLayout(rowWidth: banner.row.bounds.width, isUpdate: true, labelWidth: 54, pillWidth: pillWidth)
            banner.restartButton.frame = layout.pill
            for label in [banner.label, banner.darkLabel] {
              label.isHidden = layout.isCompact
              label.frame = NSRect(x: layout.label.minX, y: 2, width: layout.label.width, height: 30)
            }
          }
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

  private func question(_ title: String, _ body: String, items: [String] = []) -> DialogContent {
    DialogContent(title: title, icon: .symbol(SidebarBannerView.updateSymbol), paragraphs: [.init(body)],
                  listItems: items, primaryTitle: "Restart", cancelTitle: "Cancel", defaultButton: .cancel,
                  isDestructive: true)
  }

  func testQuestions() throws {
    let contents: [(String, DialogContent)] = [
      ("restart-1-downloads", .restart(stoppingDownloads: 3)),
      ("restart-2-private", question("Close 2 Incognito windows and restart?",
                                     "Arkt restarts to install the update. Their tabs don\u{2019}t come back.")),
      ("restart-3-camera", question("Stop the camera and restart?",
                                    "Arkt restarts to install the update. meet.example.com is using your camera and microphone.")),
      ("restart-4-together", question("Restart Arkt now?", "Arkt restarts to install the update. This will stop:",
                                      items: ["3 downloads", "2 Incognito windows", "1 Blank Window",
                                              "Camera and microphone on meet.example.com"])),
      ("check-dialog", DialogContent(title: "Arkt is up to date.", icon: .appIcon, iconPlacement: .stacked,
                                     paragraphs: [.init("Version 0.2")], primaryTitle: "OK", width: 280)),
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
