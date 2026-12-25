import AppKit
@testable import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// Light and dark 2x shots of links from other apps in Little Arkt (#353): one link, three links, a launch by a link
/// and the switch in Settings. Skipped unless `ARKT_LINKS_SHOTS_DIR` names a folder; writes `links-<state>-<theme>.png`
/// there. Drawn in process from the test's own windows, never a screen capture. Synthetic pages, no engine and no
/// network; the system's window frames are not drawn, and the shadows are the test's own.
@MainActor
final class LittleArktLinksScreenshotTests: XCTestCase {
  private var folder: URL!
  private var set: ShellWindowSet?
  private let screen = CGRect(x: 0, y: 0, width: 1240, height: 780)

  override func setUp() async throws {
    guard let path = ProcessInfo.processInfo.environment["ARKT_LINKS_SHOTS_DIR"], !path.isEmpty else {
      throw XCTSkip("set ARKT_LINKS_SHOTS_DIR to write the screenshots of links in Little Arkt")
    }
    folder = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  override func tearDown() async throws {
    set?.closeAllForTesting()
    set = nil
    NSApp.appearance = nil
  }

  func testShots() throws {
    for flavor in [ThemeFlavor.light, .dark] {
      NSApp.appearance = NSAppearance(named: flavor == .dark ? .darkAqua : .aqua)
      let link = try url("fieldguide.example/trails/north-ridge")
      try shot("one", flavor) { set in
        _ = self.openMain(set)
        set.openFromOtherApp([link])
      }
      try shot("three", flavor) { set in
        _ = self.openMain(set)
        for next in [link, try self.url("example.org/news"), try self.url("example.net/recipes")] {
          set.openFromOtherApp([next])
        }
      }
      try shot("launch", flavor) { set in
        set.openFromOtherApp([link])
        self.place(set.openLaunchWindow(links: [link]))
      }
      try settingsShot(flavor)
    }
  }

  private func url(_ address: String) throws -> URL { try XCTUnwrap(URL(string: "https://" + address)) }

  private func place(_ main: ShellWindowController) {
    main.window?.setFrame(screen.insetBy(dx: 40, dy: 30), display: false)
  }

  private func openMain(_ set: ShellWindowSet) -> ShellWindowController {
    let main = set.openWindow()
    place(main)
    return main
  }

  private func shot(_ name: String, _ flavor: ThemeFlavor, _ act: (ShellWindowSet) throws -> Void) throws {
    var sidebar = SidebarModel.Sidebar()
    let space = sidebar.addSpace(title: "Work")
    for (title, address) in [("Release tracker", "example.com/tracker"), ("Glossary of terms", "example.com/notes")] {
      _ = try sidebar.addTab(url: try url(address), title: title, in: .today(space))
    }
    let engine = InMemoryEngine()
    let source = ModelSidebarSource(sidebar: sidebar, now: { .now })
    source.setTheme(space, to: SpaceThemeCatalog.defaultFamily.theme(flavor))
    let set = ShellWindowSet(engine: engine, sidebar: source, hostLookup: { [engine] in engine.host(of: $0) })
    self.set?.closeAllForTesting()
    self.set = set
    set.littleArktReduceMotion = { false }
    set.littleArktVisibleFrame = { [screen] in screen }
    set.littleArktConfigure = { $0.drivesDisplayLink = false }
    engine.windowHostProvider = { [unowned set] in set.host(for: $0) }
    try act(set)

    let titles = ["fieldguide.example": "North ridge", "example.org": "News", "example.net": "Recipes"]
    for little in set.littleArkts {
      little.finishMotion()
      let tab = try XCTUnwrap(little.shownTab)
      engine.finishLoad(tab, title: titles[engine.snapshot(of: tab)?.url?.host() ?? ""] ?? "Page")
      try fill(engine, tab, flavor)
    }
    let main = try XCTUnwrap(set.controllers.first)
    if let tab = main.currentTab {
      engine.finishLoad(tab, title: engine.snapshot(of: tab)?.title ?? "")
      try fill(engine, tab, flavor)
    }
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.6))          // the loading line is gone, the toasts are in
    XCTAssertTrue(set.littleArkts.allSatisfy { $0.link != nil })
    var windows: [NSWindow] = [try XCTUnwrap(main.window)]
    windows += set.littleArkts.map { $0.window }
    try write(windows, in: screen, backdrop: flavor == .dark ? 0.2 : 0.62, "links-\(name)-\(suffix(flavor))")
  }

  private func settingsShot(_ flavor: ThemeFlavor) throws {
    let suite = "arkt.links.shots.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let controller = SettingsWindowController(settings: AppSettings(defaults: defaults), services: SettingsServices())
    controller.show(pane: .general)
    defer { controller.close() }
    let window = try XCTUnwrap(controller.window)
    let control = try XCTUnwrap(controller.littleArktLinksSwitch)
    control.scrollToVisible(control.bounds.insetBy(dx: 0, dy: -160))
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.6))
    try write([window], in: window.frame, backdrop: nil, "links-settings-\(suffix(flavor))")
  }

  private func suffix(_ flavor: ThemeFlavor) -> String { flavor == .dark ? "dark" : "light" }

  /// Grey bars where a page's text would be.
  private func fill(_ engine: InMemoryEngine, _ tab: TabID, _ flavor: ThemeFlavor) throws {
    let page = try XCTUnwrap(engine.contentView(for: tab))
    page.window?.contentView?.layoutSubtreeIfNeeded()
    page.wantsLayer = true
    page.layer?.backgroundColor = CGColor(gray: flavor == .dark ? 0.12 : 1, alpha: 1)
    for (row, width) in [240.0, 330, 310, 325, 230].enumerated() {
      let bar = CALayer()
      bar.backgroundColor = CGColor(gray: flavor == .dark ? 0.24 : 0.9, alpha: 1)
      bar.cornerRadius = 4
      bar.frame = CGRect(x: 40, y: page.bounds.height - 70 - Double(row) * 26, width: width, height: row == 0 ? 20 : 12)
      page.layer?.addSublayer(bar)
    }
  }

  /// `windows` back to front at their places in `bounds`, at 2x.
  private func write(_ windows: [NSWindow], in bounds: CGRect, backdrop: CGFloat?, _ name: String) throws {
    let scale: CGFloat = 2
    let context = try XCTUnwrap(CGContext(data: nil, width: Int(bounds.width * scale),
                                          height: Int(bounds.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                          space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.scaleBy(x: scale, y: scale)
    if let backdrop {
      context.setFillColor(CGColor(gray: backdrop, alpha: 1))
      context.fill(CGRect(origin: .zero, size: bounds.size))
    }
    for window in windows {
      let content = try XCTUnwrap(window.contentView)
      content.layoutSubtreeIfNeeded()
      window.displayIfNeeded()
      let layer = try XCTUnwrap(content.layer)
      context.saveGState()
      context.translateBy(x: window.frame.minX - bounds.minX, y: window.frame.minY - bounds.minY)
      if backdrop != nil {
        context.setShadow(offset: CGSize(width: 0, height: -8), blur: 24, color: CGColor(gray: 0, alpha: 0.4))
      }
      context.beginTransparencyLayer(auxiliaryInfo: nil)
      context.addPath(CGPath(roundedRect: content.bounds, cornerWidth: 12, cornerHeight: 12, transform: nil))
      context.clip()
      if content.isFlipped {
        context.translateBy(x: 0, y: content.bounds.height)
        context.scaleBy(x: 1, y: -1)
      }
      layer.render(in: context)
      context.endTransparencyLayer()
      context.restoreGState()
    }
    let rep = NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))
    let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    try png.write(to: folder.appendingPathComponent(name + ".png"))
  }
}
