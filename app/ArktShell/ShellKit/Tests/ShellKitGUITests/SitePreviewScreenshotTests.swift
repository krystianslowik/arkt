import AppKit
@testable import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@_spi(Smoke) @testable import ShellUI

/// Light and dark window pictures of the site previews (#650), to compare with design/previews/screens, and of their
/// switches in Settings. Skipped unless `ARKT_SITE_PREVIEW_SHOTS_DIR` names a folder; writes
/// `previews-<state>-<light|dark>.png` there. Synthetic mail, events and pages only; each window is captured on its own
/// (`screencapture -l`).
@MainActor
final class SitePreviewScreenshotTests: XCTestCase {
  private var folder: URL?

  override func setUp() async throws {
    guard let path = ProcessInfo.processInfo.environment["ARKT_SITE_PREVIEW_SHOTS_DIR"], !path.isEmpty else {
      throw XCTSkip("set ARKT_SITE_PREVIEW_SHOTS_DIR to write the site preview screenshots")
    }
    let url = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    folder = url
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  private static let mail = """
    {"unread":12,"summary":"trail@hut.example","items":[
      {"title":"Hut warden","subject":"Second hut water is back on","unread":true,"time":"9:41",
       "detail":"The pump was fixed this morning, so you can fill up there again."},
      {"title":"Trail crew","subject":"Bridge plan for Saturday","unread":true,"time":"8:02",
       "detail":"We meet at the lower car park at seven. Bring gloves."},
      {"title":"Map club","subject":"New sheet for the north side","time":"Fri",
       "detail":"The proof is ready, please look at the contour lines."},
      {"title":"Ferry office","subject":"Your booking for two","time":"Thu",
       "detail":"The boat leaves at 10:15 from the west pier."}]}
    """
  private static let calendar = """
    {"summary":"Today, 3 events","items":[
      {"title":"Trail crew stand-up","time":"9:30","end":"10:00","detail":"Hut meeting room"},
      {"title":"Lunch with the map club","time":"12:30","end":"13:30","detail":"Lakeside kitchen"},
      {"title":"Bridge inspection","time":"15:00","end":"16:30","detail":"Lower bridge, north bank"}]}
    """
  private static let long = """
    {"unread":123456,"summary":"a.very.long.account.name.for.the.trail.office@mountain-huts.example","items":[
      {"title":"The Northern Lakes and Mountain Huts Volunteer Coordinators","unread":true,"time":"Yesterday, 11:59 PM",
       "subject":"Minutes of the autumn meeting, next year's budget and all we could not talk about on the day itself",
       "detail":"Dear all, thank you for coming in such numbers and for staying until the very end of the evening."}]}
    """

  func testCardShots() async throws {
    for dark in [false, true] {
      try await shot("mail", dark: dark, answer: Self.mail)
      try await shot("calendar", dark: dark, onCalendar: true, answer: Self.calendar)
      try await shot("long", dark: dark, answer: Self.long)
      try await shot("empty", dark: dark, answer: #"{"items":[],"unread":0,"summary":"trail@hut.example"}"#)
      try await shot("fallback", dark: dark, answer: nil)
    }
  }

  func testSettingsShots() throws {
    for dark in [false, true] {
      let suite = "dev.arkt.tests.sitePreviewShots.\(UUID().uuidString)"
      let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
      defer { UserDefaults().removePersistentDomain(forName: suite) }
      let controller = SettingsWindowController(settings: AppSettings(defaults: defaults), services: SettingsServices())
      defer { controller.close() }
      controller.window?.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      controller.show(pane: .general)
      let control = try XCTUnwrap(controller.previewSwitches[.calendar])
      control.scrollToVisible(control.bounds.insetBy(dx: 0, dy: -120))
      try save(controller.window, "settings", dark: dark)
    }
  }

  private func shot(_ state: String, dark: Bool, onCalendar: Bool = false, answer: String?) async throws {
    var model = SidebarModel.Sidebar()
    let space = model.addSpace(title: "Trails")
    let mail = try model.addTab(url: try XCTUnwrap(URL(string: "https://mail.google.com/mail/u/0/")), title: "Mail",
                                in: .favorites(profile: "default"))
    let calendar = try model.addTab(url: try XCTUnwrap(URL(string: "https://calendar.google.com/calendar/u/0/r")),
                                    title: "Calendar", in: .pinned(space))
    let page = try model.addTab(url: try XCTUnwrap(URL(string: "https://trails.example/north")), title: "North side",
                                in: .today(space))
    let engine = InMemoryEngine()
    let controller = ShellWindowController(engine: engine, sidebar: ModelSidebarSource(sidebar: model, now: { .now }))
    defer { controller.close() }
    let window = try XCTUnwrap(controller.window)
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    controller.themeContextObserver?.notify()
    controller.sidebar.setTheme(space, to: SpaceThemeInfo(baseColors: [.srgb(hex: dark ? 0x1D1838 : 0xF6C6D3)],
                                                          isDark: dark))
    window.setFrame(NSRect(x: 60, y: 60, width: 1080, height: 640), display: false)
    controller.showWindow(nil)
    for node in [mail, calendar, page] { controller.activate(node: node) }
    for tab in controller.tabsByNode.values {
      let view = engine.contentView(for: tab)
      view?.wantsLayer = true
      view?.layer?.backgroundColor = NSColor(white: dark ? 0.16 : 0.97, alpha: 1).cgColor
    }
    let node = onCalendar ? calendar : mail
    controller.previewSites = SitePreviewSite.all.map { .init(kind: $0.kind, host: $0.host, script: "read()") }
    if let answer { engine.pageAnswers = [try XCTUnwrap(controller.engineTab(of: node)): answer] }
    let picture = try Self.pagePicture()
    let preview = controller.sidebarController.sitePreview
    preview.picture = { _ in picture }
    preview.isKeyWindow = { true }                                // a test window is not key
    window.contentView?.layoutSubtreeIfNeeded()
    preview.hoverChanged(node, hovered: true)
    preview.firePendingTimer()
    await preview.loading?.value
    XCTAssertEqual(preview.shownNode, node)
    try save(window, state, dark: dark)
  }

  /// A made-up mail page, 640 by 800 pixels.
  private static func pagePicture() throws -> LittleArktSnapshot {
    let context = try XCTUnwrap(CGContext(data: nil, width: 640, height: 800, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    func fill(_ white: CGFloat, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) {
      context.setFillColor(CGColor(gray: white, alpha: 1))
      context.fill(CGRect(x: x, y: 800 - y - height, width: width, height: height))
    }
    fill(1, 0, 0, 640, 800)
    fill(0.93, 0, 0, 640, 56)
    fill(0.8, 120, 14, 320, 28)
    fill(0.96, 0, 56, 130, 744)
    for row in 0..<14 {
      let y = 76 + CGFloat(row) * 50
      fill(0.35, 150, y, 90, 10)
      fill(0.6, 260, y, 300 - CGFloat(row % 4) * 36, 10)
      fill(0.9, 140, y + 30, 490, 1)
    }
    return LittleArktSnapshot(image: try XCTUnwrap(context.makeImage()), scale: 2)
  }

  private func save(_ window: NSWindow?, _ state: String, dark: Bool) throws {
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.8))
    let file = try XCTUnwrap(folder).appendingPathComponent("previews-\(state)-\(dark ? "dark" : "light").png")
    let capture = Process()
    capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    capture.arguments = ["-x", "-o", "-l", String(try XCTUnwrap(window).windowNumber), file.path]
    try capture.run()
    capture.waitUntilExit()
    XCTAssertEqual(capture.terminationStatus, 0)
  }
}
