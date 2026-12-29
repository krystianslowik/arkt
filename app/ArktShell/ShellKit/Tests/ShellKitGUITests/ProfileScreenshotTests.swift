import AppKit
import CoreBridge
import EngineAPI
@testable import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// Light and dark 2x shots of a window whose Space has another profile (#101): the profile that does not open, and the
/// questions before a move, Settings, and what names a profile elsewhere (#610). Skipped unless `ARKT_PROFILE_SHOTS_DIR` names a folder; writes `<state>-<light|dark>.png`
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
    var isOffered = true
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
      let none = profiles(["Default"])
      none.isOffered = false
      try settings("no-profiles", flavor, none, [("Personal", 0), ("Reading", 0)])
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

  // MARK: Extensions, sites and passwords of a profile (#610)

  private static let work = EngineProfileID("work")
  private static let longName = "Research and long reading for the whole of next year"

  func testDataShots() async throws {
    for flavor in [ThemeFlavor.light, .dark] {
      for (suffix, name) in [("", "Work"), ("-long", Self.longName)] {
        for pane in [SettingsPane.extensions, .shortcuts, .sites, .privacy] {
          try await data("data-\(pane.rawValue)\(suffix)", flavor, pane, name: name)
        }
        try await data("data-failed\(suffix)", flavor, .extensions, name: name) { $0.failingProfiles = [Self.work] }
        try await data("data-store\(suffix)", flavor, .extensions, name: name, hasSpace: false) {
          $0.setInstalledExtensions([])
        }
      }
      try await data("data-opening", flavor, .extensions, name: "Work") { $0.heldProfiles = [Self.work] }
      try await data("data-failed-shortcuts", flavor, .shortcuts, name: "Work") { $0.failingProfiles = [Self.work] }
      try await data("data-failed-sites", flavor, .sites, name: "Work") { $0.failingProfiles = [Self.work] }
      try await data("data-privacy-one", flavor, .privacy, name: "Work", several: false)
      try await data("data-shortcut-owner", flavor, .shortcuts, name: "Work", front: .default) { _ in
      } then: { controller in
        let window = try XCTUnwrap(controller.window), root = try XCTUnwrap(window.contentView)
        let record = SettingsWindowController.view("settings.shortcuts.record.copyCurrentURL", in: root)
        try XCTUnwrap(record as? NSButton).performClick(nil)
        window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [.control, .shift], timestamp: 0,
          windowNumber: window.windowNumber, context: nil, characters: "m", charactersIgnoringModifiers: "m",
          isARepeat: false, keyCode: 46)))
      }
    }
  }

  private func data(_ name: String, _ flavor: ThemeFlavor, _ pane: SettingsPane, name profile: String,
                    hasSpace: Bool = true, several: Bool = true, front: EngineProfileID = ProfileScreenshotTests.work,
                    prepare: (InMemoryEngine) -> Void = { _ in },
                    then act: (SettingsWindowController) throws -> Void = { _ in }) async throws {
    let engine = InMemoryEngine()
    engine.offersProfiles = true
    engine.inProfile(Self.work) {
      engine.setInstalledExtensions(["Mail", "Quiet Reader", "Tab Counter"].map {
        InstalledExtensionInfo(id: $0.lowercased(), name: $0, version: "2.4.1")
      })
      engine.setExtensionCommands([ExtensionCommand(
        id: ExtensionCommandID(extensionID: "mail", name: "open"), extensionName: "Mail", description: "Open Mail",
        shortcut: ExtensionShortcut(key: .letter(.m), modifiers: [.control, .shift]))])
      for site in ["https://office.example", "https://calls.example"] {
        engine.setPermission(.camera, to: .block, forOrigin: site)
      }
      prepare(engine)
    }
    let opensAtOnce = !engine.heldProfiles.contains(Self.work) && !engine.failingProfiles.contains(Self.work)
    if opensAtOnce { engine.openProfiles.insert(Self.work) }
    let suite = "dev.arkt.tests.profileShots.\(UUID().uuidString)"
    defer { UserDefaults().removePersistentDomain(forName: suite) }
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    let menu = MainMenu.make(commands: AppCommands()).menu
    var services = SettingsServices()
    services.shortcutsMenu = { menu }
    services.shortcutEditor = ShortcutEditorModel(catalog: ShortcutCatalog.definitions(from: menu), defaults: defaults)
    services.isSystemShortcut = { _ in false }
    services.extensions = engine
    services.siteSettings = engine
    services.passwordPage = { URL(string: "https://example.com/passwords") }
    services.openInBrowser = { _ in }
    services.openWebStore = {}
    let all = several ? [HistoryProfile(id: .default, name: "Default"), HistoryProfile(id: Self.work, name: profile)] : []
    services.dataProfiles = SettingsDataProfiles(
      all: { all }, front: { front }, isOpen: { engine.isProfileOpen($0) }, open: { await engine.openProfile($0) },
      extensions: { engine.extensions(of: $0) }, siteSettings: { engine.siteSettings(of: $0) },
      hasSpace: { _ in hasSpace }, openPage: { _, _ in }, showSpace: { _ in nil }, observe: { _ in SidebarObservation {} })
    let controller = SettingsWindowController(settings: AppSettings(defaults: defaults), services: services)
    let window = try XCTUnwrap(controller.window)
    window.appearance = NSAppearance(named: flavor == .dark ? .darkAqua : .aqua)
    window.stayUnderTheDesktop()
    controller.show(pane: pane)
    defer {
      engine.finishOpening(Self.work, succeeds: false)
      window.close()
    }
    if engine.failingProfiles.contains(Self.work) {
      await suspendUntil("the note") { controller.visibleTexts().contains { $0.contains("didn\u{2019}t open") } }
    }
    try act(controller)
    if pane == .shortcuts, let built = controller.builtPane(pane) {
      // The profile's part stands at the end of a long pane, the question about a key under its row.
      let message = SettingsWindowController.view("settings.shortcuts.conflict.message", in: built)
      let end = NSRect(x: 0, y: built.bounds.maxY - 1, width: 1, height: 1)
      if let message { message.scrollToVisible(message.bounds.insetBy(dx: 0, dy: -120)) } else { built.scrollToVisible(end) }
    }
    try write(try XCTUnwrap(window.contentView), name, flavor)
  }

  /// The messages in a window, the Incognito window and the import, each naming a profile.
  func testMessageShots() async throws {
    for flavor in [ThemeFlavor.light, .dark] {
      for (suffix, name) in [("", "Work"), ("-long", Self.longName)] {
        try await message("message-added\(suffix)", flavor, profile: name) { engine, _ in
          engine.inProfile(Self.workID(engine)) {
            engine.installExtension(InstalledExtension(id: "notes", name: "Notes"),
                                    action: ExtensionAction(id: "notes", name: "Notes"))
          }
        }
        try await message("message-not-open\(suffix)", flavor, profile: name, fails: true) { _, set in
          set.openProfilesOfSpaces()
        }
        try importSheet("import\(suffix)", flavor, profile: suffix.isEmpty ? "Default" : name)
      }
      try incognito("incognito", flavor, profile: "Default")
      try incognito("incognito-long", flavor, profile: Self.longName)
    }
  }

  private static func workID(_ engine: InMemoryEngine) -> EngineProfileID {
    engine.openProfiles.first { $0 != .default } ?? .default
  }

  private func message(_ name: String, _ flavor: ThemeFlavor, profile: String, fails: Bool = false,
                       act: (InMemoryEngine, ShellWindowSet) -> Void) async throws {
    var sidebar = SidebarModel.Sidebar()
    let id = EngineProfileID(try sidebar.addProfile(name: profile))
    let home = sidebar.addSpace(title: "Personal")
    sidebar.addSpace(title: "Office", profile: id.rawValue)
    let row = try sidebar.addTab(url: URL(string: "https://example.com/list")!, title: "Reading list", in: .today(home))
    let engine = InMemoryEngine()
    engine.offersProfiles = true
    if fails { engine.failingProfiles = [id] } else { engine.openProfiles.insert(id) }
    let source = ModelSidebarSource(sidebar: sidebar, now: { .now })
    source.setTheme(home, to: SpaceThemeCatalog.defaultFamily.theme(flavor))
    let set = ShellWindowSet(engine: engine, sidebar: source, hostLookup: { engine.host(of: $0) })
    set.configure = { controller in
      controller.window?.appearance = NSAppearance(named: flavor == .dark ? .darkAqua : .aqua)
      controller.window?.stayUnderTheDesktop()
    }
    let controller = set.openWindow(opensFirstTab: false)
    defer { set.closeAllForTesting() }
    controller.window?.setContentSize(NSSize(width: 960, height: 600))
    controller.activate(node: row)
    set.followExtensions(of: id)
    act(engine, set)
    await suspendUntil("the message") { controller.toasts.current != nil }
    settle(0.8)                                       // the toast has come in
    try write(controller.rootView, name, flavor)
  }

  private func incognito(_ name: String, _ flavor: ThemeFlavor, profile: String) throws {
    var sidebar = SidebarModel.Sidebar()
    _ = try sidebar.addProfile(name: "Work")
    if profile != "Default" { try sidebar.renameProfile("default", to: profile) }
    sidebar.addSpace(title: "Personal")
    let engine = InMemoryEngine()
    engine.offersProfiles = true
    let controller = ShellWindowController(engine: engine, sidebar: ModelSidebarSource(sidebar: sidebar, now: { .now }))
    self.controller?.close()
    self.controller = controller
    controller.makeIncognito()
    let window = try XCTUnwrap(controller.window)
    window.appearance = NSAppearance(named: flavor == .dark ? .darkAqua : .aqua)
    window.setContentSize(NSSize(width: 960, height: 600))
    window.stayUnderTheDesktop()
    controller.showWindow(nil)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
    try write(controller.rootView, name, flavor)
  }

  private final class ImportSource: BrowserDataImportSource {
    let state = BrowserDataImportState(
      phase: .consent, counts: BrowserDataCounts(items: [.history: 18_400, .passwords: 212], spaces: 4),
      selection: [.spacesAndTabs, .history, .passwords], locale: Locale(identifier: "en_US"))
    var onChange: (@MainActor () -> Void)?
    var onFinish: (@MainActor (BrowserDataImportOutcome) -> Void)?
    func start() {}
    func setSelected(_ kind: BrowserDataKind, _ isOn: Bool) {}
    func beginImport() {}
    func cancel() {}
    func retry() {}
    func finish() {}
  }

  private func importSheet(_ name: String, _ flavor: ThemeFlavor, profile: String) throws {
    let sheet = BrowserDataImportSheet(source: ImportSource(), profileName: profile, reduceMotion: true)
    let window = try XCTUnwrap(sheet.window)
    window.appearance = NSAppearance(named: flavor == .dark ? .darkAqua : .aqua)
    window.stayUnderTheDesktop()
    window.orderFront(nil)
    defer { window.close() }
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.4))
    try write(try XCTUnwrap(window.contentView), name, flavor)
  }

  private func settle(_ seconds: TimeInterval) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }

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
