import AppKit
import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// Light and dark 2x shots of a window whose Space has another profile (#101): the profile that does not open, and the
/// questions before a move. Skipped unless `ARKT_PROFILE_SHOTS_DIR` names a folder; writes `<state>-<light|dark>.png`
/// there. Invented pages, no engine and no network.
@MainActor
final class ProfileScreenshotTests: XCTestCase {
  private var folder: URL!
  private var controller: ShellWindowController?

  override func setUp() async throws {
    guard let path = ProcessInfo.processInfo.environment["ARKT_PROFILE_SHOTS_DIR"], !path.isEmpty else {
      throw XCTSkip("set ARKT_PROFILE_SHOTS_DIR to write the profile screenshots")
    }
    folder = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  override func tearDown() async throws {
    controller?.close()
    controller = nil
  }

  func testShots() throws {
    let long = "A profile with a very long name that has to wrap"
    for flavor in [ThemeFlavor.light, .dark] {
      try window("not-open", flavor, NSSize(width: 960, height: 600), profile: "Work")
      try window("not-open-small", flavor, NSSize(width: 640, height: 420), profile: long)
      try question("move", flavor, tabs: 1, isOpen: true)
      try question("move-many", flavor, tabs: 12, isOpen: true)
      try question("move-not-open", flavor, tabs: 1, isOpen: false)
      try question("move-long", flavor, tabs: 12, isOpen: true, destination: "Reading list for the whole year",
                   profile: long)
    }
  }

  // MARK: Settings (#611)

  /// The profiles as Settings gets them, without a browser window behind.
  @MainActor
  private final class Profiles: SettingsProfiles {
    var isOffered: Bool { true }
    var profiles: [SettingsProfile]
    init(_ profiles: [SettingsProfile]) { self.profiles = profiles }
    func nameProblem(_ name: String, for id: String?) -> ProfileNameProblem? {
      if name.isEmpty { return .empty }
      return profiles.first { $0.id != id && $0.name.lowercased() == name.lowercased() }.map { .taken($0.name) }
    }
    func add(name: String) -> String? { nil }
    func rename(_ id: String, to name: String) {}
    func setArchiveAfter(_ title: String, of id: String, everyProfile: Bool) {}
    func setProfile(of space: SpaceID, to id: String, on window: NSWindow?,
                    done: @escaping @MainActor (_ failure: String?) -> Void) { done(nil) }
    func delete(_ id: String) -> Task<Bool, Never> { Task { false } }
    func observe(_ handler: @escaping @MainActor () -> Void) -> SidebarObservation { SidebarObservation {} }
  }

  private static let long = "Research and long reading for the whole of next year"

  func testSettingsShots() throws {
    let three = profiles(["Default", "Work", "Old client"])
    let spaces = [("Personal", 0), ("Work", 1), ("Reading", 0)]
    let many = ["Default", "Work"] + (3...12).map { "Client \($0)" }
    for flavor in [ThemeFlavor.light, .dark] {
      try settings("one", flavor, profiles(["Default"]), [("Personal", 0), ("Reading", 0)])
      try settings("pane", flavor, three, spaces)
      try settings("detail", flavor, three, spaces) { $0.expandedProfileID = "1" }
      try settings("unused", flavor, three, spaces) { $0.expandedProfileID = "2" }
      try settings("default", flavor, three, spaces) { $0.expandedProfileID = "default" }
      try settings("new", flavor, three, spaces) { $0.isNamingProfile = true }
      try settings("name-taken", flavor, three, spaces, open: { $0.expandedProfileID = "2" }, type: "Work")
      try settings("new-taken", flavor, three, spaces, open: { $0.isNamingProfile = true }, type: "Work")
      try settings("twelve", flavor, profiles(many), spaces)
      try settings("long", flavor, profiles(["Default", Self.long]),
                   [("Personal", 0), (Self.long, 1), ("Reading list for the train", 1), ("Trips", 1), ("Side", 1)]) {
        $0.expandedProfileID = "1"
      }
      try dialog("delete", flavor, ProfileDialogs.delete(three.profiles[2]))
      try dialog("archive", flavor, ProfileDialogs.archiveTime("24 hours", of: "Work", others: 2))
      try dialog("space", flavor, SpaceProfileQuestion(space: "Reading", profile: "Work", tabs: 3,
                                                       hasOpenPage: true).content)
      try dialog("space-favorites", flavor, SpaceProfileQuestion(
        space: "Reading", profile: "Work", tabs: 3, hasOpenPage: true, closesFavoritesOf: "Default").content)
      try dialog("not-deleted", flavor, ProfileDialogs.notDeleted("Old client"))
    }
  }

  private func profiles(_ names: [String]) -> Profiles {
    Profiles(names.enumerated().map { index, name in
      SettingsProfile(id: index == 0 ? "default" : "\(index)", name: name, color: index, archiveAfter: "12 hours",
                      favorites: 4)
    })
  }

  private func settings(_ name: String, _ flavor: ThemeFlavor, _ profiles: Profiles, _ spaces: [(String, Int)],
                        open: (SettingsWindowController) -> Void = { _ in }, type text: String? = nil) throws {
    let suite = "dev.arkt.tests.profileShots.\(UUID().uuidString)"
    defer { UserDefaults().removePersistentDomain(forName: suite) }
    var services = SettingsServices()
    services.shortcutsMenu = { NSMenu() }
    services.isSystemShortcut = { _ in false }
    services.archiveRows = SettingsArchiveRows(tabsAfter: { "12 hours" }, setTabsAfter: { _ in },
                                               littleArktAfter: { "6 hours" }, setLittleArktAfter: { _ in }, reset: {})
    let gradient = SpaceThemeCatalog.defaultFamily.theme(flavor).baseColors
    let list = spaces.map {
      SettingsSpaceSummary(id: SpaceID(), title: $0.0, gradient: gradient, icon: nil, pinned: 6, today: 4,
                           profile: profiles.profiles[$0.1].id)
    }
    services.spaces = { list }
    services.profiles = profiles
    let controller = SettingsWindowController(
      settings: AppSettings(defaults: try XCTUnwrap(UserDefaults(suiteName: suite))), services: services)
    let window = try XCTUnwrap(controller.window)
    window.appearance = NSAppearance(named: flavor == .dark ? .darkAqua : .aqua)
    window.stayUnderTheDesktop()
    controller.show(pane: .spaces)
    defer { window.close() }
    open(controller)
    controller.refreshProfilesPane()
    if let field = controller.profileNameField {
      window.makeFirstResponder(field.field)
      if let text { field.text = text }
    }
    try write(try XCTUnwrap(window.contentView), "settings-\(name)", flavor)
    // The window scrolls; the whole pane too.
    try write(try XCTUnwrap(controller.builtPane(.spaces)), "settings-\(name)-pane", flavor)
  }

  private func dialog(_ name: String, _ flavor: ThemeFlavor, _ content: DialogContent) throws {
    let window = try XCTUnwrap(DialogSheet(content: content).window)
    window.appearance = NSAppearance(named: flavor == .dark ? .darkAqua : .aqua)
    window.stayUnderTheDesktop()
    window.orderFront(nil)
    defer { window.close() }
    try write(try XCTUnwrap(window.contentView), "dialog-\(name)", flavor)
  }

  private func window(_ name: String, _ flavor: ThemeFlavor, _ size: NSSize, profile: String) throws {
    var sidebar = SidebarModel.Sidebar()
    let id = try sidebar.addProfile(name: profile)
    let space = sidebar.addSpace(title: "Office", profile: id)
    let row = try sidebar.addTab(url: URL(string: "https://example.com/tracker")!, title: "Release tracker",
                                 in: .today(space))
    let engine = InMemoryEngine()
    engine.failingProfiles = [EngineProfileID(id)]
    let source = ModelSidebarSource(sidebar: sidebar, now: { .now })
    source.setTheme(space, to: SpaceThemeCatalog.defaultFamily.theme(flavor))
    let controller = ShellWindowController(engine: engine, sidebar: source)
    self.controller?.close()
    self.controller = controller
    let window = try XCTUnwrap(controller.window)
    window.appearance = NSAppearance(named: flavor == .dark ? .darkAqua : .aqua)
    window.setContentSize(size)
    window.stayUnderTheDesktop()
    controller.showWindow(nil)
    controller.activate(node: row)
    waitUntil("the notice shows") { controller.profileWait?.hasFailed == true }
    try write(controller.rootView, name, flavor)
  }

  private func question(_ name: String, _ flavor: ThemeFlavor, tabs: Int, isOpen: Bool,
                        destination: String = "Personal", profile: String = "Default") throws {
    let sheet = DialogSheet(content: ProfileMoveQuestion(tabs: tabs, destination: destination, profile: profile,
                                                         hasOpenPage: isOpen).content)
    let window = try XCTUnwrap(sheet.window)
    window.appearance = NSAppearance(named: flavor == .dark ? .darkAqua : .aqua)
    window.stayUnderTheDesktop()
    window.orderFront(nil)
    defer { window.close() }
    try write(try XCTUnwrap(window.contentView), name, flavor)
  }

  private func write(_ content: NSView, _ name: String, _ flavor: ThemeFlavor) throws {
    content.layoutSubtreeIfNeeded()
    content.window?.displayIfNeeded()
    let scale: CGFloat = 2, size = content.bounds.size
    let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale),
                                             pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
                                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    rep.size = size
    content.cacheDisplay(in: content.bounds, to: rep)
    try XCTUnwrap(rep.representation(using: .png, properties: [:]))
      .write(to: folder.appendingPathComponent("\(name)-\(flavor == .dark ? "dark" : "light").png"))
  }
}
