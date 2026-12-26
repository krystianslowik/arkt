import AppKit
@testable import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// Pictures of whole windows with the sheets and cards of #122 in light and dark, to compare with design/page-prompts.
/// Skipped unless `ARKT_PAGE_PROMPT_SHOTS_DIR` names a folder; writes `<name>-<light|dark>.png` there. Synthetic names
/// only.
@MainActor
final class PagePromptScreenshotTests: XCTestCase {
  private var folder: URL?

  override func setUp() async throws {
    guard let path = ProcessInfo.processInfo.environment["ARKT_PAGE_PROMPT_SHOTS_DIR"], !path.isEmpty else {
      throw XCTSkip("set ARKT_PAGE_PROMPT_SHOTS_DIR to write the pictures")
    }
    let url = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    folder = url
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  private static func account(byUser: Bool) -> PagePrompt.Request {
    .account(AccountPrompt(
      service: .origin(URL(string: "https://accounts.example")!),
      accounts: [SignInAccount(id: "a", name: "Robin Moss", email: "robin@mail.example"),
                 SignInAccount(id: "b", name: "Wren Alder", email: "wren@mail.example")],
      disclosure: "Your name, email address and picture are shared.",
      privacyPolicy: URL(string: "https://fieldguide.example/privacy"),
      termsOfService: URL(string: "https://fieldguide.example/terms"), startedByUser: byUser))
  }

  private static func day(_ year: Int, _ month: Int, _ day: Int) -> Date? {
    Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: 12))
  }

  private static let signIn = PagePrompt.Request.signIn(SignInPrompt(isSecure: true, userName: "robin"))

  private static let shots: [(name: String, request: PagePrompt.Request, focusesLink: Bool)] = [
    ("sheet-account", account(byUser: true), false),
    ("sheet-account-link-focus", account(byUser: true), true),
    ("card-account", account(byUser: false), false),
    ("sheet-sign-in", signIn, false),
    ("sheet-open-app", .openApp(OpenAppPrompt(appName: "Notes", scheme: "notes", mayRemember: true)), false),
    ("sheet-certificate", .certificate([
      ClientCertificate(id: "a", name: "Robin Moss", issuer: "Example Station CA", expires: day(2028, 3, 14)),
      ClientCertificate(id: "b", name: "Field Station", issuer: "Example Station CA", expires: day(2027, 1, 2)),
    ]), false),
    ("sheet-unresponsive", .unresponsive(UnresponsivePrompt()), false),
    ("card-password", .savePassword(SavePasswordPrompt(isUpdate: false, userName: "robin")), false),
    ("card-password-long", .savePassword(SavePasswordPrompt(
      isUpdate: false, userName: "robin.moss.of.the.northern.field.station@mail.example")), false),
    ("card-device", .device(DevicePrompt(kind: .usb, devices: [
      PromptDevice(id: "a", name: "Label Printer"), PromptDevice(id: "b", name: nil, numbers: "2341:0043"),
    ], state: .searching)), false),
    ("card-bluetooth-blocked", .device(DevicePrompt(kind: .bluetooth, devices: [], state: .bluetoothBlocked)), false),
  ]

  /// A window with one page, or with two panes one above the other.
  private func makeWindow(stacked: Bool, dark: Bool) throws -> (ShellWindowController, InMemoryEngine) {
    let engine = InMemoryEngine()
    var sidebar = SidebarModel.Sidebar()
    let space = sidebar.addSpace(title: "Work")
    let page = try XCTUnwrap(URL(string: "https://fieldguide.example/lichens"))
    let node: UUID
    if stacked {
      let split = try sidebar.addSplit(orientation: .vertical, widthFactors: [0.5, 0.5], in: .today(space))
      node = try sidebar.addTab(url: page, title: "Field guide", in: .split(split))
      _ = try sidebar.addTab(url: page, title: "Recipes", in: .split(split))
    } else {
      node = try sidebar.addTab(url: page, title: "Field guide", in: .today(space))
    }
    let source = ModelSidebarSource(sidebar: sidebar)
    source.setTheme(space, to: dark ? SpaceThemeCatalog.defaultFamily.dark : SpaceThemeCatalog.defaultFamily.light)
    let controller = ShellWindowController(engine: engine, sidebar: source)
    controller.window?.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    controller.window?.setFrame(NSRect(x: 80, y: 80, width: stacked ? 900 : 1080, height: stacked ? 560 : 720),
                                display: true)
    controller.showWindow(nil)
    controller.activate(node: node)
    controller.rootView.layoutSubtreeIfNeeded()
    settle(0.5)
    return (controller, engine)
  }

  private func settle(_ seconds: TimeInterval) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }

  /// The window with its child windows.
  private func save(_ controller: ShellWindowController, _ name: String) throws {
    let window = try XCTUnwrap(controller.window), folder = try XCTUnwrap(folder)
    let capture = Process()
    capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    capture.arguments = ["-x", "-o", "-l", String(window.windowNumber),
                         folder.appendingPathComponent("\(name).png").path]
    try capture.run()
    capture.waitUntilExit()
    XCTAssertEqual(capture.terminationStatus, 0)
  }

  func testPagePromptShots() throws {
    for dark in [false, true] {
      let suffix = dark ? "dark" : "light"
      for shot in Self.shots {
        let (controller, engine) = try makeWindow(stacked: false, dark: dark)
        defer { controller.close() }
        controller.pagePrompts.isOnScreen = { true }     // other windows may cover it, and then nothing answers
        let tab = try XCTUnwrap(controller.currentTab)
        _ = try XCTUnwrap(engine.raisePagePrompt(in: tab, shot.request), shot.name)
        settle(1.2)
        if shot.focusesLink {
          let sheet = try XCTUnwrap(controller.pagePrompts.sheet(for: tab))
          sheet.panel.makeKey()
          sheet.panel.makeFirstResponder(try XCTUnwrap(sheet.view.linkText.links.first))
          settle(0.3)
        }
        try save(controller, "\(shot.name)-\(suffix)")
        if shot.name == "sheet-account" {
          let sheet = try XCTUnwrap(controller.pagePrompts.sheet(for: tab))
          try XCTUnwrap(sheet.view.list?.rows.first).performClick(nil)
          settle(0.3)
          XCTAssertTrue(sheet.view.confirmButton.isEnabled)
          try save(controller, "sheet-account-chosen-\(suffix)")
        }
      }
      let (controller, engine) = try makeWindow(stacked: true, dark: dark)
      defer { controller.close() }
      let tab = try XCTUnwrap(controller.currentTab)
      _ = try XCTUnwrap(engine.raisePagePrompt(in: tab, Self.account(byUser: true)))
      settle(0.8)
      try save(controller, "sheet-account-low-pane-\(suffix)")
    }
  }
}
