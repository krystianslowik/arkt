import AppKit
import Carbon.HIToolbox
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// The sidebar's right-click menus take their commands' current keys (#1053). A context menu's key acts while the
/// menu is open, so a stale one is not only a wrong label: these tests open real menus and send them real key events.
@MainActor
final class SidebarMenuKeyTests: XCTestCase {
  private var savedMenu: NSMenu?
  private var suite = ""
  private var model: ShortcutEditorModel!

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    savedMenu = NSApp.mainMenu
    let menu = MainMenu.make(commands: AppCommands()).menu
    NSApp.mainMenu = menu
    suite = "dev.arkt.tests.sidebarMenuKeys.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    model = ShortcutEditorModel(catalog: ShortcutCatalog.definitions(from: menu), defaults: defaults)
    ShortcutCatalog.bind(model: model, to: menu)
  }

  override func tearDown() async throws {
    if let menu = NSApp.mainMenu { ShortcutCatalog.unbind(from: menu) }
    NSApp.mainMenu = savedMenu
    savedMenu = nil
    model = nil
    UserDefaults().removePersistentDomain(forName: suite)
  }

  // MARK: Open menus

  /// Opens a menu for real, sends it one key press and then Escape, and records what the menu ran.
  @MainActor
  private final class OpenMenu: NSObject {
    private(set) var opened = false
    private(set) var chosen: [SidebarMenuAction] = []
    private var events: [NSEvent] = []
    private weak var menu: NSMenu?

    @objc func choose(_ item: NSMenuItem) {
      if let action = item.representedObject as? SidebarMenuAction { chosen.append(action) }
    }

    @objc private func menuOpens() {
      opened = true
      for event in events { NSApp.postEvent(event, atStart: false) }      // in order: the key, then Escape
    }

    @objc private func giveUp() { menu?.cancelTrackingWithoutAnimation() }

    /// Escape ends the tracking; the timer only keeps a menu that never got it from staying up.
    func press(_ events: [NSEvent], in menu: NSMenu, over view: NSView) {
      self.events = events
      self.menu = menu
      let center = NotificationCenter.default
      center.addObserver(self, selector: #selector(menuOpens), name: NSMenu.didBeginTrackingNotification, object: menu)
      let timer = Timer(timeInterval: 5, target: self, selector: #selector(giveUp), userInfo: nil, repeats: false)
      RunLoop.main.add(timer, forMode: .common)
      menu.popUp(positioning: nil, at: .zero, in: view)
      timer.invalidate()
      center.removeObserver(self)
      NSApp.discardEvents(matching: .keyDown, before: nil)
    }
  }

  /// A key press backed by a system event, as the keyboard's are: an open menu ignores the shortcut of any other. It
  /// is posted to this app only.
  private func keyDown(_ code: Int, _ flags: CGEventFlags) throws -> NSEvent {
    let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: true))
    event.flags = flags
    return try XCTUnwrap(NSEvent(cgEvent: event))
  }

  /// What the open menu of a Today tab runs for one Command press. Returns once the menu's windows are gone (#1143):
  /// AppKit autoreleases them, and now and then its own work on the main thread holds them for a few more turns.
  private func actions(pressing code: Int, _ flags: CGEventFlags = .maskCommand) throws -> [SidebarMenuAction] {
    let before = autoreleasepool { Set(NSApp.windows.map(ObjectIdentifier.init)) }
    let actions = try autoreleasepool { try openMenu(pressing: code, flags) }
    waitUntil("the menu's and the test's windows to go") {
      autoreleasepool { WindowLeakGuard.leftOpen(before: before, after: NSApp.windows).isEmpty }
    }
    return actions
  }

  private func openMenu(pressing code: Int, _ flags: CGEventFlags) throws -> [SidebarMenuAction] {
    let sidebar = StubSidebar()
    let tab = sidebar.addTab(url: URL(string: "https://example.com/a")!, title: "T",
                             in: .today(sidebar.addSpace(title: "Work")))
    let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 300, height: 300), styleMask: [.titled],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.orderFront(nil)
    defer { window.close() }
    let open = OpenMenu()
    let menu = SidebarContextMenu.menu(SidebarContextMenu.entries(for: .rows([tab]), in: sidebar,
                                                                  context: SidebarMenuContext()),
                                       target: open, action: #selector(OpenMenu.choose(_:)))
    open.press([try keyDown(code, flags), try keyDown(kVK_Escape, [])], in: menu,
               over: try XCTUnwrap(window.contentView))
    XCTAssertTrue(open.opened, "the menu was open")
    return open.chosen.map { if case .archive = $0 { .archive([]) } else { $0 } }
  }

  func testAnOpenMenuTakesTheDefaultKey() throws {
    XCTAssertEqual(try actions(pressing: kVK_ANSI_W), [.archive([])])
  }

  /// Stands in for the window behind the menu bar's Archive Tab.
  @MainActor
  private final class MenuBarTarget: NSObject {
    private(set) var archived = 0
    @objc func closeTab(_ sender: Any?) { archived += 1 }
  }

  /// Both menus have the key; one press must archive once.
  func testTheMenuBarDoesNotActWhileTheMenuIsOpen() throws {
    let menuBar = try XCTUnwrap(NSApp.mainMenu)
    let archive = try XCTUnwrap(menuBar.items.flatMap { $0.submenu?.items ?? [] }.first {
      $0.action == #selector(ShellWindowController.closeTab(_:))
    })
    let target = MenuBarTarget()
    archive.target = target

    XCTAssertEqual(try actions(pressing: kVK_ANSI_W), [.archive([])])
    XCTAssertEqual(target.archived, 0)

    XCTAssertTrue(menuBar.performKeyEquivalent(with: try keyDown(kVK_ANSI_W, .maskCommand)))
    XCTAssertEqual(target.archived, 1, "the menu bar's item is live once the menu is closed")
  }

  func testAnOpenMenuTakesTheReboundKeyAndNotTheOldOne() throws {
    model.setBinding(ShortcutBinding(key: "u", modifiers: .command), for: ShortcutCommands.closeTab)
    XCTAssertEqual(try actions(pressing: kVK_ANSI_W), [], "the old key no longer archives")
    XCTAssertEqual(try actions(pressing: kVK_ANSI_U), [.archive([])])
  }

  /// The menu holds a shifted key in the form the menu bar does (#1068).
  func testAnOpenMenuTakesAShiftedKeyInTheMenuBarsForm() throws {
    try XCTSkipUnless(KeyboardLayout.character(UInt16(kVK_ANSI_1), shift: true) == "!", "needs a US-like layout")
    model.setBinding(ShortcutBinding(key: "!", modifiers: [.command, .shift]), for: ShortcutCommands.closeTab)
    let sidebar = StubSidebar()
    let tab = sidebar.addTab(url: URL(string: "https://example.com/a")!, title: "T",
                             in: .today(sidebar.addSpace(title: "Work")))
    let menu = SidebarContextMenu.menu(SidebarContextMenu.entries(for: .rows([tab]), in: sidebar,
                                                                  context: SidebarMenuContext()),
                                       target: self, action: #selector(NSObject.description))
    XCTAssertEqual(menu.items.first { $0.keyEquivalent == "!" }?.keyEquivalentModifierMask, [.command])
    XCTAssertEqual(try actions(pressing: kVK_ANSI_1), [], "not without Shift")
    XCTAssertEqual(try actions(pressing: kVK_ANSI_1, [.maskCommand, .maskShift]), [.archive([])])
  }

  func testAnOpenMenuTakesNoKeyOfACommandWithoutOne() throws {
    model.setBinding(nil, for: ShortcutCommands.closeTab)
    XCTAssertEqual(try actions(pressing: kVK_ANSI_W), [])
  }

  // MARK: The archive button's menu

  /// Its menu is built once, so the key is looked up each time it opens.
  func testTheArchiveButtonsMenuTakesTheCurrentKeyEachTimeItOpens() throws {
    let sidebar = StubSidebar()
    sidebar.addSpace(title: "Work")
    let controller = ShellWindowController(engine: InMemoryEngine(), sidebar: sidebar)
    defer { controller.close() }
    let menu = try XCTUnwrap(controller.sidebarController.view.archiveButton.menu)
    let clear = menu.items[0]
    func open() { menu.delegate?.menuNeedsUpdate?(menu) }

    open()
    XCTAssertEqual(clear.keyEquivalent, "k")
    XCTAssertEqual(clear.keyEquivalentModifierMask, [.command, .shift])

    model.setBinding(ShortcutBinding(key: "u", modifiers: [.command, .control]), for: ShortcutCommands.clearTodayTabs)
    open()
    XCTAssertEqual(clear.keyEquivalent, "u")
    XCTAssertEqual(clear.keyEquivalentModifierMask, [.command, .control])

    model.needsShift = { _ in true }
    model.setBinding(ShortcutBinding(key: "!", modifiers: [.command, .shift]), for: ShortcutCommands.clearTodayTabs)
    open()
    XCTAssertEqual(clear.keyEquivalent, "!")
    XCTAssertEqual(clear.keyEquivalentModifierMask, [.command], "the menu bar's form (#1068)")

    model.setBinding(nil, for: ShortcutCommands.clearTodayTabs)
    open()
    XCTAssertEqual(clear.keyEquivalent, "")
    XCTAssertEqual(menu.items[1].keyEquivalent, "", "Clear unselected has no command in the menu bar")
  }
}
