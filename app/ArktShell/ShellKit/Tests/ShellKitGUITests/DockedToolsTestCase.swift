import AppKit
import Carbon.HIToolbox
@testable import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// The windows and helpers of the tests about docked Developer Tools (#996). No synthetic input: keys go to the
/// handlers in the process.
@MainActor
class DockedToolsTestCase: XCTestCase {
  private var sets: [ShellWindowSet] = []
  var engine: InMemoryEngine!
  var source: ModelSidebarSource!
  var world: EngineWorld!

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    world = try EngineWorld.make()
    engine = InMemoryEngine()
    source = ModelSidebarSource(sidebar: world.sidebar, now: { EngineWorld.now })
  }

  // XCTest keeps each test case object until the run ends: release the windows too, not only hide them (#805).
  override func tearDown() async throws {
    for set in sets { for controller in set.controllers { controller.close() } }
    sets = []
    engine = nil
    source = nil
    world = nil
  }

  func makeSet() -> ShellWindowSet {
    let set = ShellWindowSet(engine: engine, sidebar: source, toolbarSetting: .ephemeral(),
                             hostLookup: { [engine] in engine?.host(of: $0) })
    sets.append(set)
    return set
  }

  func makeWindow(in set: ShellWindowSet? = nil, width: CGFloat = 1200) -> ShellWindowController {
    let controller = (set ?? makeSet()).openWindow(opensFirstTab: false)
    // After showing: showing constrains the frame to the screen, which is small on a CI runner.
    controller.window?.setFrame(NSRect(x: 0, y: 0, width: width, height: 800), display: false)
    controller.rootView.split.reduceMotion = { true }
    controller.rootView.reduceMotion = { true }
    controller.peek.reduceMotion = { true }
    controller.messageCards.reduceMotion = { true }
    controller.messageCards.isOnScreen = { true }
    layout(controller)
    return controller
  }

  func layout(_ controller: ShellWindowController) {
    controller.window?.contentView?.layoutSubtreeIfNeeded()
  }

  func shown(_ controller: ShellWindowController, _ node: UUID) throws -> TabID {
    controller.activate(node: node)
    layout(controller)
    return try XCTUnwrap(controller.currentTab)
  }

  func page(_ tab: TabID) throws -> NSView { try XCTUnwrap(engine.contentView(for: tab)) }

  func key(_ code: Int, _ characters: String, _ flags: NSEvent.ModifierFlags = [],
                   in window: NSWindow) throws -> NSEvent {
    try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                   windowNumber: window.windowNumber, context: nil, characters: characters,
                                   charactersIgnoringModifiers: characters, isARepeat: false, keyCode: UInt16(code)))
  }

  /// The tools fill the page area behind the page, and the page lies inside it, clear of the Toolbar.
  func assertFits(_ card: ContentCardView, _ tab: TabID, _ message: String, file: StaticString = #filePath,
                          line: UInt = #line) throws {
    let page = try page(tab)
    let clip = try XCTUnwrap(page.superview, file: file, line: line)
    let tools = try XCTUnwrap(card.dockedTools, message, file: file, line: line)
    XCTAssertTrue(tools.superview === clip, message, file: file, line: line)
    let order = clip.subviews
    XCTAssertLessThan(try XCTUnwrap(order.firstIndex(of: tools)), try XCTUnwrap(order.firstIndex(of: page)),
                      "the tools are behind the page", file: file, line: line)
    guard !page.isHidden else { return }
    XCTAssertTrue(clip.bounds.contains(page.frame), "\(message): \(page.frame) leaves the card", file: file, line: line)
    if card.showsToolbar {
      XCTAssertFalse(card.toolbar.frame.intersects(page.frame), "\(message): \(page.frame) covers the Toolbar",
                     file: file, line: line)
    }
  }

  /// Counts what the menu got.
  final class MenuTarget: NSObject {
    var count = 0
    @objc func chosen(_ sender: Any?) { count += 1 }
  }

  /// Installs `menu` as the main menu for `body`.
  func withMainMenu(_ items: [NSMenuItem], _ body: () throws -> Void) rethrows {
    let menu = NSMenu(), submenu = NSMenu()
    menu.addItem(withTitle: "Menu", action: nil, keyEquivalent: "").submenu = submenu
    for item in items { submenu.addItem(item) }
    let saved = NSApp.mainMenu
    NSApp.mainMenu = menu
    defer { NSApp.mainMenu = saved }
    try body()
  }

  func item(_ action: Selector, _ key: String, _ modifiers: NSEvent.ModifierFlags,
                    target: AnyObject) -> NSMenuItem {
    let item = NSMenuItem(title: key, action: action, keyEquivalent: key)
    item.keyEquivalentModifierMask = modifiers
    item.target = target
    return item
  }
}
