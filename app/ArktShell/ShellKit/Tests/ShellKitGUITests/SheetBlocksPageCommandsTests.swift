import AppKit
import EngineAPI
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// While a sheet is open on a browser window, the menu's page commands leave the pages under it alone. AppKit sends an
/// action the sheet does not take to the window behind it. The runner is never active, so the items of the real main
/// menu are asked and performed on that window here, as the responder chain would.
@MainActor
final class SheetBlocksPageCommandsTests: XCTestCase {
  private var harness: EngineHarnessWindow!
  private var sheet: NSWindow!
  private var window: ShellWindow { harness.controller.window as! ShellWindow }

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    let world = try EngineWorld.make()
    harness = EngineHarnessWindow(world.sidebar)
    harness.controller.showWindow(nil)
    harness.controller.activate(node: world.today[1])
    harness.controller.activate(node: world.today[0])
    sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 120), styleMask: [.titled],
                     backing: .buffered, defer: false)
    sheet.isReleasedWhenClosed = false
  }

  override func tearDown() async throws {
    if window.attachedSheet != nil { window.endSheet(sheet) }
    harness.controller.close()
    sheet = nil
    harness = nil
  }

  /// The items without a target that the browser window or its controller answers, submenus included.
  private func pageItems(of menu: NSMenu? = nil) -> [NSMenuItem] {
    (menu ?? MainMenu.make(commands: AppCommands()).menu).items.flatMap { item -> [NSMenuItem] in
      if let submenu = item.submenu { return pageItems(of: submenu) }
      guard item.target == nil, let action = item.action else { return [] }
      return isPageCommand(item) || harness.controller.responds(to: action) ? [item] : []
    }
  }

  private func isPageCommand(_ item: NSMenuItem) -> Bool { item.action == #selector(ShellWindow.commandDispatch(_:)) }

  private func isEnabled(_ item: NSMenuItem) -> Bool {
    isPageCommand(item) ? window.validateUserInterfaceItem(item) : harness.controller.validateMenuItem(item)
  }

  func testASheetTurnsThePageItemsOffAndItsEndTurnsThemOnAgain() throws {
    let items = pageItems()
    let enabled = items.filter(isEnabled).map(\.title)
    for title in ["New Tab", "Open Command Bar", "Archive Tab", "Reload This Page"] {
      XCTAssertTrue(enabled.contains(title), title)
    }
    window.beginSheet(sheet)
    XCTAssertEqual(items.filter(isEnabled).map(\.title), [])
    window.endSheet(sheet)
    XCTAssertEqual(items.filter(isEnabled).map(\.title), enabled)
  }

  /// Also without the menu's check: the engine hands Cmd-W over as a command.
  func testArchiveTabClosesNoPageUnderASheet() throws {
    let item = try XCTUnwrap(pageItems().first { $0.title == "Archive Tab" })
    let action = try XCTUnwrap(item.action)
    let tabs = harness.engine.tabIDs, current = harness.controller.currentNode
    let shown = try XCTUnwrap(harness.controller.currentTab)
    XCTAssertTrue(tabs.contains(shown))
    window.beginSheet(sheet)
    XCTAssertTrue(window.tryToPerform(action, with: item), "it reaches the window's controller")
    XCTAssertTrue(harness.controller.engineHost.perform(.closeTab, disposition: .currentTab))
    XCTAssertEqual(harness.engine.tabIDs, tabs)
    XCTAssertEqual(harness.controller.currentNode, current)
    XCTAssertEqual(harness.archived, [])
    window.endSheet(sheet)
    XCTAssertTrue(window.tryToPerform(action, with: item))
    XCTAssertFalse(harness.engine.tabIDs.contains(shown), "with the sheet gone the page closes")
    XCTAssertEqual(harness.archived.count, 1)
  }
}
