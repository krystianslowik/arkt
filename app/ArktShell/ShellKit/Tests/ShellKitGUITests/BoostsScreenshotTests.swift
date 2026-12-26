import AppKit
import EngineAPI
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// Whole windows at true size with the Boost panel, the picker, the code pane and the Library's list (#645), in light
/// and dark, to compare with design/boosts/screens. Skipped unless `ARKT_BOOSTS_SHOTS_DIR` names a folder; writes
/// `boosts-<state>-<light|dark>.png` there. Synthetic data only; the page is drawn here, as no engine applies Boosts.
@MainActor
final class BoostsScreenshotTests: XCTestCase {
  private var folder: URL?
  private static let site = "fieldguide.example"

  override func setUp() async throws {
    guard let path = ProcessInfo.processInfo.environment["ARKT_BOOSTS_SHOTS_DIR"], !path.isEmpty else {
      throw XCTSkip("set ARKT_BOOSTS_SHOTS_DIR to write the Boosts screenshots")
    }
    let url = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    folder = url
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  func testBoostsShots() throws {
    for dark in [false, true] {
      try window("panel", dark: dark) { boosts, controller in
        boosts.togglePanel(anchoredTo: controller.urlBar)
        boosts.panel.shell?.panel.makeFirstResponder(nil)         // the choices without the keyboard's ring
      }
      try window("focus", dark: dark) { $0.togglePanel(anchoredTo: $1.urlBar) }
      try window("reload", dark: dark) { boosts, controller in
        boosts.center.change(Self.site) { $0.script = "" }
        boosts.togglePanel(anchoredTo: controller.urlBar)
        boosts.panel.shell?.panel.makeFirstResponder(nil)
      }
      try window("small", dark: dark, size: NSSize(width: 640, height: 420), rows: 6) {
        $0.togglePanel(anchoredTo: $1.urlBar)
        $0.panel.shell?.panel.makeFirstResponder(nil)
      }
      try window("picker", dark: dark) { boosts, _ in
        boosts.startPicking()
        boosts.picker?.isPointerOnLabel = { false }
        boosts.picker?.showCount(2)
        boosts.picker?.show(BoostElement(selector: "aside.newsletter", name: "Newsletter banner",
                                         frame: Self.bannerFrame))
      }
      // A site's question over the bar: the worst case is a narrow page.
      try window("picker-question", dark: dark, size: NSSize(width: 760, height: 520)) { boosts, controller in
        controller.messageCards.reduceMotion = { true }
        controller.messageCards.isOnScreen = { true }
        boosts.startPicking()
        boosts.picker?.showCount(2)
        let engine = try XCTUnwrap(controller.engine as? InMemoryEngine)
        let tab = try XCTUnwrap(controller.currentTab)
        _ = engine.askPermission(in: tab, kinds: [.notifications])
        XCTAssertNotNil(controller.messageCards.panel(for: tab)?.question, "the question is up")
      }
      try window("code", dark: dark) { boosts, _ in boosts.showCode() }
      try window("script", dark: dark) { boosts, _ in
        boosts.showCode()
        boosts.codePane?.show(.script)
      }
      try library("library", dark: dark, samples())
      try library("library-no-results", dark: dark, samples(), search: "lichen")
      try library("library-empty", dark: dark, [])
    }
  }

  private static let bannerFrame = CGRect(x: 60, y: 210, width: 460, height: 72)

  private func samples(rows: Int = 2) -> [SiteBoost] {
    var guide = SiteBoost(site: Self.site)
    guide.pageColor = .paper
    guide.font = .serif
    guide.hidden = (0..<rows).map {
      .init(selector: "#h\($0)", name: ["Cookie notice", "Related guides", "Share buttons"][$0 % 3])
    }
    guide.css = "article {\n  max-width: 60ch;\n}\n\nh1 {\n  letter-spacing: -0.02em;\n}"
    guide.script = "document.title = 'Lichens';"
    guide.scriptSchemes = ["https"]
    guide.scriptDraft = "const title = document.title;\ndocument.title = title.trim();"
    var long = SiteBoost(site: "a-very-long-subdomain-for-the-worst-case.documentation.internal-tools.example")
    long.css = "a {}"
    var off = SiteBoost(site: "news.example")
    off.pageColor = .night
    off.isOn = false
    var mail = SiteBoost(site: "mail.example")
    mail.font = .mono
    mail.hidden = [.init(selector: "#ad", name: "Ad")]
    return [guide, long, off, mail]
  }

  private func window(_ state: String, dark: Bool, size: NSSize = NSSize(width: 1080, height: 720), rows: Int = 2,
                      _ show: (WindowBoosts, ShellWindowController) throws -> Void) throws {
    let engine = InMemoryEngine()
    engine.offersBoosts = true
    let center = try XCTUnwrap(BoostsCenter(engine: engine, boosts: samples(rows: rows)))
    let stub = StubSidebar()
    let space = stub.addSpace(title: "Work", theme: AlertScreenshotTests.workTheme(dark: dark))
    let node = stub.addTab(url: try XCTUnwrap(URL(string: "https://\(Self.site)/lichens")),
                           title: "Field guide to lichens", in: .today(space), at: nil)
    let controller = ShellWindowController(engine: engine, sidebar: stub)
    defer { controller.close() }
    let boosts = WindowBoosts(center: center, owner: controller)
    boosts.reduceMotion = { true }
    boosts.announce = { _ in }
    controller.boosts = boosts
    let window = try XCTUnwrap(controller.window)
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.setFrame(NSRect(origin: NSPoint(x: 80, y: 80), size: size), display: true)
    controller.showWindow(nil)
    controller.activate(node: node)
    let tab = try XCTUnwrap(controller.engineTab(of: node)), page = try XCTUnwrap(engine.contentView(for: tab))
    engine.finishLoad(tab, title: "Field guide to lichens")
    let drawn = BoostedPage(frame: page.bounds)
    drawn.autoresizingMask = [.width, .height]
    drawn.banner = Self.bannerFrame
    page.addSubview(drawn)
    controller.refreshBoosts()
    try show(boosts, controller)
    controller.rootView.layoutSubtreeIfNeeded()
    try save(window, state, dark: dark)
    boosts.closeAll()
  }

  private func library(_ state: String, dark: Bool, _ samples: [SiteBoost], search: String = "") throws {
    let engine = InMemoryEngine()
    engine.offersBoosts = true
    let settings = AppSettings.ephemeral()
    let center = try XCTUnwrap(BoostsCenter(engine: engine, boosts: samples))
    let library = LibraryWindowController(model: DownloadsModel(engine: engine, settings: settings), settings: settings,
                                          archive: ArchiveSectionController(dataSource: ArchiveRowsStub(count: 0)),
                                          spaces: BoostsInLibraryTests.spaces(),
                                          boosts: BoostsSectionController(center: center))
    let window = try XCTUnwrap(library.window)
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    library.show(section: .boosts)
    library.boosts?.announce = { _ in }
    library.boosts?.setSearchText(search)
    try save(window, state, dark: dark)
    window.close()
  }

  /// The window with its panel and the shadows, as on screen.
  private func save(_ window: NSWindow, _ state: String, dark: Bool) throws {
    window.contentView?.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.8))
    let shown = window.childWindows?.last { $0.isVisible } ?? window
    let file = try XCTUnwrap(folder).appendingPathComponent("boosts-\(state)-\(dark ? "dark" : "light").png")
    let tool = Process()
    tool.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    tool.arguments = ["-x", "-l", String(shown.windowNumber), file.path]
    try tool.run()
    tool.waitUntilExit()
    XCTAssertEqual(tool.terminationStatus, 0)
  }
}

/// An article as the Boost of the pictures would show it: Paper and Serif.
private final class BoostedPage: NSView {
  var banner = CGRect.zero
  override var isFlipped: Bool { true }

  override func draw(_ dirtyRect: NSRect) {
    let flavor = archiveFlavor
    BoostPageColor.paper.token.resolve(flavor).nsColor().setFill()
    bounds.fill()
    let ink = ShellTokens.primaryText.resolve(flavor).nsColor()
    func text(_ string: String, size: CGFloat, weight: NSFont.Weight = .regular, in rect: CGRect) {
      let base = NSFont.systemFont(ofSize: size, weight: weight)
      let font = base.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: size) } ?? base
      NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: ink])
        .draw(with: rect, options: [.usesLineFragmentOrigin])
    }
    let width = min(560, bounds.width - 120)
    text("Field guide to lichens", size: 30, weight: .bold, in: CGRect(x: 60, y: 80, width: width, height: 44))
    text("Crusts, leaves and shrubs: how to tell the three growth forms apart with a hand lens.", size: 15,
         in: CGRect(x: 60, y: 136, width: width, height: 60))
    ink.withAlphaComponent(0.08).setFill()
    NSBezierPath(roundedRect: banner, xRadius: 10, yRadius: 10).fill()
    text("Get the field notes by mail, every other week", size: 15, weight: .semibold,
         in: banner.insetBy(dx: 18, dy: 24))
    let body = "Lichens grow slowly and stay in place, so the same stone can be visited for years. Look at the edge "
      + "first: a crust has none you could lift, a leaf has a lower side, a shrub hangs or stands free.\n\n"
      + "Wet the surface before you compare colors. A dry thallus is grey in most species."
    text(body, size: 15, in: CGRect(x: 60, y: 310, width: width, height: 300))
  }
}
