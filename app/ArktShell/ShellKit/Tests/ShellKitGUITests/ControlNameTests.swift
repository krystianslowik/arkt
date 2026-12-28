import AppKit
import EngineAPI
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// Every control says its name to VoiceOver (#1114). AppKit offers a control through its cell, and a label set only on
/// the control does not reach the cell. The walk covers what a client reaches now, and every control in the view tree,
/// so a button that shows only on hover is checked too. `ControlTextLintTests` has the other half: texts set later.
///
/// Not walked: onboarding, the import windows (their checkboxes are views, not controls), the Archive's and Library's
/// lists, Restore Pages, folder previews, the emoji prompt, permission panels, and dialogs other than a prompt.
@MainActor
final class ControlNameTests: XCTestCase {
  private var suiteName = ""
  private var defaults = UserDefaults.standard

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    suiteName = "dev.arkt.tests.controlNames.\(UUID().uuidString)"
    defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
  }

  override func tearDown() async throws {
    UserDefaults().removePersistentDomain(forName: suiteName)
  }

  // MARK: The rules

  private static let namedRoles: Set<NSAccessibility.Role> = [
    .button, .popUpButton, .menuButton, .checkBox, .radioButton, .textField, .comboBox, .slider,
  ]

  /// Get their name together with what they do, before they show; `testAFavoritesCloseButton` and `testAToastsButtons`
  /// check them then.
  private static let namedWhenShown: Set<String> = [AXID.Favorites.tileClose, AXID.Toast.action]

  private func reached(from root: any NSAccessibilityProtocol) -> [any NSAccessibilityProtocol] {
    if root.accessibilityRole() == .scrollBar { return [] }   // its parts are the system's
    return NSAccessibility.unignoredChildren(from: root.accessibilityChildren() ?? [])
      .compactMap { $0 as? any NSAccessibilityProtocol }.flatMap { [$0] + reached(from: $0) }
  }

  private func controls(in view: NSView) -> [NSControl] {
    ((view as? NSControl).map { [$0] } ?? []) + view.subviews.flatMap { controls(in: $0) }
  }

  private func name(of element: any NSAccessibilityProtocol) -> String {
    for name in [element.accessibilityLabel(), element.accessibilityTitle()] {
      if let name, !name.isEmpty { return name }
    }
    return ""
  }

  /// What is wrong in `root`; empty when every control has its name, once.
  private func problems(in root: NSView) -> [String] {
    var found: [String] = []
    for element in reached(from: root) {
      guard let role = element.accessibilityRole(), Self.namedRoles.contains(role) else { continue }
      let name = self.name(of: element), id = element.accessibilityIdentifier() ?? ""
      if name.isEmpty { found.append("no name: \(role.rawValue) \(type(of: element)) \(id)") }
      if !name.isEmpty, element.accessibilityHelp() == name { found.append("said twice, as name and help: \(name)") }
    }
    for control in controls(in: root) {
      guard let cell = control.cell, let wanted = control.accessibilityLabel(), !wanted.isEmpty else { continue }
      // The control falls back to its cell's texts, so a difference is a label that stops at the control.
      let said = cell.accessibilityLabel() ?? ""
      if said != wanted, !(said.isEmpty && wanted == name(of: cell)), wanted != control.stringValue {
        found.append("only on the control: \(type(of: control)) '\(wanted)', the cell says '\(said)'")
      }
    }
    for control in controls(in: root) {
      guard let cell = control.cell, cell.isAccessibilityElement() else { continue }
      if control is NSButton, control.isHidden, name(of: cell).isEmpty,
         !Self.namedWhenShown.contains(control.accessibilityIdentifier()) {
        found.append("hidden, no name: \(type(of: control)) \(control.accessibilityIdentifier())")
      }
      if let help = control.accessibilityHelp(), !help.isEmpty, cell.accessibilityHelp() != help {
        found.append("help only on the control: '\(help)', the cell says '\(cell.accessibilityHelp() ?? "")'")
      }
      let value = control.accessibilityValue() as? NSObject
      let said = (cell as any NSAccessibilityProtocol).accessibilityValue() as? NSObject
      if let value, !value.isEqual(""), !value.isEqual(said) {
        found.append("value only on the control: '\(value)', the cell says '\(said.map { "\($0)" } ?? "")'")
      }
      if let button = control as? NSButton, isNamedOnlyByItsImage(button) {
        found.append("named only by its image: '\(name(of: cell))' \(button.accessibilityIdentifier())")
      }
    }
    return found
  }

  /// A symbol brings a name of its own: a chevron without a label says "go down".
  private func isNamedOnlyByItsImage(_ button: NSButton) -> Bool {
    guard let cell = button.cell, let image = button.image, !name(of: cell).isEmpty else { return false }
    button.image = nil
    defer { button.image = image }
    return name(of: cell).isEmpty
  }

  private func check(_ surface: String, _ root: NSView, atLeast count: Int = 1, file: StaticString = #filePath,
                     line: UInt = #line) {
    XCTAssertEqual(problems(in: root), [], surface, file: file, line: line)
    XCTAssertGreaterThanOrEqual(controls(in: root).count, count, "\(surface): the walk reaches its controls",
                                file: file, line: line)
  }

  /// `view` in a parent, as a client reaches it.
  private func mounted(_ view: NSView, size: CGSize = CGSize(width: 600, height: 400)) -> NSView {
    let host = NSView(frame: NSRect(origin: .zero, size: size))
    if view.frame.isEmpty { view.frame = host.bounds }
    host.addSubview(view)
    host.layoutSubtreeIfNeeded()
    return host
  }

  func testTheRulesSeeAMissingAndADoubledName() {
    let bare = NSButton(image: NSImage(size: NSSize(width: 8, height: 8)), target: nil, action: nil)
    bare.setAccessibilityLabel("Archive")
    XCTAssertEqual(problems(in: mounted(bare)).count, 2, "no name on the cell, and the label stops at the control")
    let doubled = NSButton(image: NSImage(size: NSSize(width: 8, height: 8)), target: nil, action: nil)
    doubled.setAccessibilityLabelWithCell("Archive")
    doubled.toolTip = "Archive"
    XCTAssertEqual(problems(in: mounted(doubled)), ["said twice, as name and help: Archive"])
    doubled.setNameAndToolTip("Archive")
    XCTAssertEqual(problems(in: mounted(doubled)), [])
    XCTAssertEqual(doubled.toolTip, "Archive", "the tooltip stays on screen")
  }

  func testTheRulesSeeASymbolsNameAHiddenButtonAndTextsThatStopAtTheControl() throws {
    let chevron = try XCTUnwrap(NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil))
    let symbol = NSButton(image: chevron, target: nil, action: nil)
    XCTAssertEqual(problems(in: mounted(symbol)).filter { $0.hasPrefix("named only by its image") }.count, 1)
    let hidden = NSButton(image: NSImage(size: NSSize(width: 8, height: 8)), target: nil, action: nil)
    hidden.isHidden = true
    XCTAssertEqual(problems(in: mounted(hidden)).filter { $0.hasPrefix("hidden, no name") }.count, 1)
    let told = NSButton(title: "Record", target: nil, action: nil)
    told.setAccessibilityHelpWithCell("Old")
    told.setAccessibilityValueWithCell("Old")
    XCTAssertEqual(problems(in: mounted(told)), [])
    told.setAccessibilityHelp("New")
    told.setAccessibilityValue("New")
    let found = problems(in: mounted(told))
    XCTAssertEqual(found.filter { $0.hasPrefix("help only") }.count, 1, "\(found)")
    XCTAssertEqual(found.filter { $0.hasPrefix("value only") }.count, 1, "\(found)")
  }

  // MARK: Surfaces

  func testTheShellWindow() throws {
    let controller = ShellWindowController(engine: InMemoryEngine(), sidebar: StubSidebar.sample(),
                                           toolbarSetting: .ephemeral())
    defer { controller.close() }
    controller.window?.setFrame(NSRect(x: 0, y: 0, width: 1200, height: 800), display: false)
    controller.rootView.layoutSubtreeIfNeeded()
    check("shell window", controller.rootView, atLeast: 10)
    let sidebar = controller.sidebarController.view
    for button in [sidebar.newTabButton, sidebar.archiveButton] as [NSButton] {
      XCTAssertFalse(name(of: try XCTUnwrap(button.cell)).isEmpty)
    }
    sidebar.newTabOffersPasteAndGo = true
    XCTAssertEqual(sidebar.newTabButton.cell?.accessibilityLabel(), "Paste and Go")
    check("Paste and Go", controller.rootView, atLeast: 10)
    sidebar.newTabOffersPasteAndGo = false
    XCTAssertEqual(sidebar.newTabButton.cell?.accessibilityLabel(), "New Tab")
  }

  func testTheToolbar() {
    let toolbar = ContentToolbarView(frame: NSRect(x: 0, y: 0, width: 900, height: ContentToolbarView.height))
    check("Toolbar", mounted(toolbar), atLeast: 3)
    XCTAssertEqual([toolbar.backButton, toolbar.forwardButton, toolbar.reloadButton]
      .map { $0.cell?.accessibilityLabel() }, ["Back", "Forward", "Reload"])
  }

  func testCollapsePinnedSaysWhatItDoesNext() throws {
    let source = StubSidebar.sample()
    let page = SpacePageView(source: source, spaceID: try XCTUnwrap(source.spaceOrder.first))
    page.frame = NSRect(x: 0, y: 0, width: 240, height: 600)
    check("Space page", mounted(page), atLeast: 3)
    page.setPinnedCollapsed(true)
    XCTAssertEqual(page.collapsePinnedButton.cell?.accessibilityLabel(), "Expand Pinned")
    XCTAssertEqual(page.collapsePinnedButton.toolTip, "Expand Pinned")
    page.setPinnedCollapsed(false)
    XCTAssertEqual(page.collapsePinnedButton.cell?.accessibilityLabel(), "Collapse Pinned")
  }

  /// The close and mute buttons of a row show only on hover or while the page plays.
  func testATabRowsButtons() {
    let row = SidebarTabCellView(frame: NSRect(x: 0, y: 0, width: 220, height: 32))
    let image = NSImage(size: NSSize(width: 16, height: 16))
    for (action, audio, mute) in [(RowCloseAction.archiveTab, TabAudio.playing, "Mute"),
                                  (.closeKeepPinned, .muted, "Unmute")] {
      row.configure(title: "Notes", image: image, flavor: .light, closeAction: action, audio: audio)
      row.setCloseButtonShown(true, animated: false)
      XCTAssertEqual(row.closeButton.cell?.accessibilityLabel(), action.tooltip)
      XCTAssertEqual(row.audioButton.cell?.accessibilityLabel(), mute)
      check("tab row, \(mute)", mounted(row), atLeast: 2)
    }
  }

  func testAFavoritesCloseButton() {
    let tile = FavoriteTileView(frame: NSRect(x: 0, y: 0, width: 60, height: 44))
    tile.setAccessibilityLabel("Notes")
    tile.setCloseAction(.closeFavorite)
    tile.setCloseButtonShown(true, animated: false)
    check("favorite", mounted(tile))
    XCTAssertEqual(tile.closeButton.cell?.accessibilityLabel(), RowCloseAction.closeFavorite.tooltip)
  }

  func testTheBannerAndItsPopover() {
    let banner = SidebarBannerView(frame: NSRect(x: 0, y: 0, width: 240, height: 40))
    for kind in [SidebarNotice.Kind.update, .announcement] {
      let notice = SidebarNotice(id: "a", kind: kind, title: "Arkt is ready", body: "News", actionTitle: "Restart")
      banner.setNotice(notice)
      banner.isHidden = false
      check("banner", mounted(banner), atLeast: 2)
      check("banner popover", mounted(SidebarBannerPopoverView(notice: notice, flavor: .light)))
    }
  }

  func testLittleArkt() {
    let bar = LittleArktTopBar(frame: NSRect(x: 0, y: 0, width: 600, height: 40))
    bar.configure(host: "example.com", fullURL: "https://example.com/", secure: true, openLabel: "Open in Work",
                  openHelp: "Command-O", accent: false, swatch: [])
    check("Little Arkt bar", mounted(bar), atLeast: 4)
    XCTAssertEqual(bar.chooserButton.cell?.accessibilityLabel(), LittleArktCopy.chooseSpace)
    let row = CommandBarCellView(frame: NSRect(x: 0, y: 0, width: 500, height: 40))
    row.removeButton.isHidden = false
    check("lookup row", mounted(row))
    check("lookup", mounted(LittleArktLookupView(frame: NSRect(x: 0, y: 0, width: 500, height: 300))))
  }

  func testSmallSurfaces() {
    check("command bar", mounted(CommandBarView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))))
    check("find bar", mounted(FindBarView(presenter: FindBarPresenter(engine: InMemoryEngine()))))
    check("zoom", mounted(ZoomPillView(presenter: ZoomPillPresenter(engine: InMemoryEngine()))), atLeast: 4)
    let creator = ThemeCreatorView(frame: NSRect(x: 0, y: 0, width: 300, height: 400))
    let color = ShellTokens.primaryText.resolve(.light)
    creator.countButton.update(colors: [color], flavor: .light, surface: color, animated: false)
    check("theme creator", mounted(creator))
    check("split close", mounted(SplitPaneCloseButton()))
    check("Peek", mounted(PeekControlButton(symbol: "xmark", label: "Close Peek", help: "Escape", toolTip: "Close",
                                            identifier: "x")))
    check("infobar close", mounted(InfobarCloseButton(label: "Dismiss")))
    check("download button", mounted(DownloadIconButton(symbol: "xmark", label: "Cancel download")))
    check("Library button", mounted(LibraryButton()))
  }

  func testRowsAndPanels() throws {
    let tab = TabID()
    let page = PrivatePageRowView(tab: tab)
    page.frame = NSRect(x: 0, y: 0, width: 220, height: 34)
    page.apply(PrivatePageRowContent(tab: tab, title: "Radio", url: nil, favicon: nil, isShown: true, audio: .playing),
               favicon: nil)
    check("private page row", mounted(page), atLeast: 2)
    let editPin = EditPinView(nodeID: NodeID(), title: "Edit Pinned Tab")
    check("Edit Pin", mounted(editPin), atLeast: 5)
    editPin.setErrorShown(true)
    check("Edit Pin, invalid address", mounted(editPin), atLeast: 5)
    let extensions = ExtensionsPanelView(frame: NSRect(x: 0, y: 0, width: ExtensionsPanelMetrics.width, height: 400))
    extensions.reload(ExtensionsPanelModel(actions: [ExtensionAction(id: "a", name: "Notes")]))
    check("Extensions panel", mounted(extensions), atLeast: 2)
    let downloads = DownloadsPopoverView(frame: NSRect(x: 0, y: 0, width: 320, height: 200))
    downloads.showKey(ShortcutKeyText(ShortcutBinding(key: "l", modifiers: [.command, .option])))
    check("Downloads popover", mounted(downloads))
    let info = PageInfo(tab: tab, origin: "https://atlas.example", host: "atlas.example", connection: .secure,
                        siteData: SiteData(cookies: 14, bytes: 2_400_000),
                        permissions: [SitePermission(kind: .location, title: "Location", setting: .allow,
                                                     isDefault: false)])
    let pageInfo = PageInfoPanelView(frame: NSRect(x: 0, y: 0, width: 320, height: 400))
    pageInfo.reload(try XCTUnwrap(PageInfoModel(info, deniedInMacOS: [:])))
    check("page info", mounted(pageInfo), atLeast: 2)
  }

  func testAToastsButtons() throws {
    let controller = ShellWindowController(engine: InMemoryEngine(), sidebar: StubSidebar.sample(),
                                           toolbarSetting: .ephemeral())
    defer { controller.close() }
    controller.toasts.show(Toast(text: "Restored", kind: .persistent, actionTitle: "Show Files"))
    check("toast", try XCTUnwrap(controller.toasts.view), atLeast: 2)
  }

  func testAPromptsFieldIsNamedByItsQuestion() throws {
    let prompt = JavaScriptDialog(id: DialogID(), tab: TabID(), kind: .prompt, title: "example.com says",
                                  message: "What is your name?", defaultPromptText: "Ada", acceptTitle: "OK",
                                  cancelTitle: "Cancel")
    let view = DialogSheetView(content: .javaScriptDialog(prompt))
    check("prompt", mounted(view), atLeast: 3)
    let field = try XCTUnwrap(reached(from: mounted(view)).first { $0.accessibilityRole() == .textField })
    XCTAssertEqual(field.accessibilityLabel(), "What is your name?")
    XCTAssertEqual(field.accessibilityValue() as? String, "Ada", "its content is still said")
  }

  // MARK: Settings

  private func settings(_ configure: (inout SettingsServices) -> Void = { _ in }) -> SettingsWindowController {
    var services = SettingsServices()
    let menu = MainMenu.make(commands: AppCommands()).menu
    services.shortcutsMenu = { menu }
    services.isSystemShortcut = { _ in false }
    services.shortcutEditor = ShortcutEditorModel(catalog: ShortcutCatalog.definitions(from: menu), defaults: defaults)
    let sidebar = StubSidebar.sample()
    services.spaces = { SettingsSpaceSummary.list(from: sidebar) }
    configure(&services)
    return SettingsWindowController(settings: AppSettings(defaults: defaults), services: services)
  }

  func testEverySettingsPane() throws {
    let engine = InMemoryEngine()
    engine.setInstalledExtensions([InstalledExtensionInfo(id: "notes", name: "Notes", version: "1",
                                                          description: "Takes notes.", hasOptionsPage: true)])
    engine.setExtensionCommands([
      ExtensionCommand(id: ExtensionCommandID(extensionID: "notes", name: "open"), extensionName: "Notes",
                       description: "Open Notes",
                       shortcut: ExtensionShortcut(key: .letter(.q), modifiers: [.option, .shift])),
      ExtensionCommand(id: ExtensionCommandID(extensionID: "notes", name: "list"), extensionName: "Notes",
                       description: "Open list"),
    ])
    engine.setPermission(.camera, to: .block, forOrigin: "https://fieldguide.example")
    let controller = settings {
      $0.extensions = engine
      $0.siteSettings = engine
    }
    defer { controller.window?.close() }
    for pane in controller.panes {
      controller.select(pane, animated: false)
      let root = try XCTUnwrap(controller.window?.contentView)
      root.layoutSubtreeIfNeeded()
      check("Settings, \(pane.rawValue)", root)
    }
  }

  /// The notice shows three names at most; VoiceOver gets all of them, once, though the tooltip has them too.
  func testTheResetNoticeSaysEveryCommand() throws {
    let controller = settings()
    defer { controller.window?.close() }
    controller.select(.shortcuts, animated: false)
    let binding = ShortcutBinding(key: "n", modifiers: .command)
    controller.showShortcutsNotReset(["One", "Two", "Three", "Four", "Five"].map {
      (ShortcutDefinition(id: ShortcutActionID($0), title: $0, defaultBinding: binding),
       [.init(title: "Clip", binding: binding)])
    })
    let root = try XCTUnwrap(controller.window?.contentView)
    let notice = try XCTUnwrap(controls(in: root).first {
      $0.accessibilityIdentifier() == "settings.shortcuts.notReset"
    } as? NSTextField)
    XCTAssertFalse(notice.stringValue.contains("Five"))
    let cell = try XCTUnwrap(notice.cell)
    XCTAssertTrue(((cell as any NSAccessibilityProtocol).accessibilityValue() as? String)?.contains("Five") ?? false)
    XCTAssertEqual(cell.accessibilityHelp() ?? "", "")
  }

  /// Remove names its extension, and keeps doing so when the link is drawn again.
  func testAnExtensionsRemoveLinkKeepsItsName() throws {
    let engine = InMemoryEngine()
    engine.setInstalledExtensions([InstalledExtensionInfo(id: "notes", name: "Notes", version: "1")])
    let controller = settings { $0.extensions = engine }
    defer { controller.window?.close() }
    controller.select(.extensions, animated: false)
    let root = try XCTUnwrap(controller.window?.contentView)
    let row = AXID.Settings.control("extensions", "row.notes")
    try XCTUnwrap(controls(in: root).first { $0.accessibilityIdentifier() == row }).performClick(nil)
    root.layoutSubtreeIfNeeded()
    check("extension details", root)
    let link = try XCTUnwrap(controls(in: root).compactMap { $0 as? ArchiveLinkButton }
      .first { $0.title == "Remove..." })
    XCTAssertEqual(link.cell?.accessibilityLabel(), "Remove Notes")
    link.viewDidChangeEffectiveAppearance()
    XCTAssertEqual(link.cell?.accessibilityLabel(), "Remove Notes", "after a redraw")
    for type in [NSEvent.EventType.mouseEntered, .mouseExited] {
      let event = try XCTUnwrap(NSEvent.enterExitEvent(
        with: type, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: controller.window?.windowNumber ?? 0, context: nil, eventNumber: 0, trackingNumber: 0,
        userData: nil))
      if type == .mouseEntered { link.mouseEntered(with: event) } else { link.mouseExited(with: event) }
      XCTAssertEqual(link.cell?.accessibilityLabel(), "Remove Notes", "pointer: \(type)")
      XCTAssertEqual(link.accessibilityLabel(), "Remove Notes", "pointer: \(type)")
    }
    link.isEnabled = false
    XCTAssertEqual(link.cell?.accessibilityLabel(), "Remove Notes", "switched off")
  }

  /// A recorder's name says the command, its value the key: both reach VoiceOver.
  func testAShortcutRecorderSaysItsCommandAndItsKey() throws {
    let controller = settings()
    defer { controller.window?.close() }
    controller.select(.shortcuts, animated: false)
    let root = try XCTUnwrap(controller.window?.contentView)
    root.layoutSubtreeIfNeeded()
    let recorder = try XCTUnwrap(reached(from: root).first {
      $0.accessibilityIdentifier() == "settings.shortcuts.record.newTab"
    })
    XCTAssertEqual(recorder.accessibilityLabel(), "Record shortcut for New Tab")
    let button = try XCTUnwrap(controls(in: root).first {
      $0.accessibilityIdentifier() == "settings.shortcuts.record.newTab"
    } as? NSButton)
    XCTAssertFalse(button.title.isEmpty)
    XCTAssertEqual(recorder.accessibilityValue() as? String, button.title)
  }

  /// The pop-up draws its choice itself, so the cell has to be told what it is and what is chosen.
  func testAPopUpSaysItsChoice() throws {
    let popUp = SettingsPopUpButton(items: ["Downloads", "Desktop"], selected: "Downloads")
    popUp.setAccessibilityLabelWithCell("Folder")
    popUp.frame = NSRect(x: 0, y: 0, width: 120, height: 26)
    let element = try XCTUnwrap(reached(from: mounted(popUp)).first)
    XCTAssertEqual(element.accessibilityRole(), .popUpButton)
    XCTAssertEqual(element.accessibilityLabel(), "Folder")
    XCTAssertEqual(element.accessibilityValue() as? String, "Downloads")
    popUp.show("Desktop")
    XCTAssertEqual(element.accessibilityValue() as? String, "Desktop")
  }
}
