import AppKit
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// Whether "Quit Arkt?" says that a window is still open (#928).
@MainActor
final class OpenWindowTests: XCTestCase {
  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  func testABrowserWindowOrAnotherClosableOneCounts() {
    let set = ShellWindowSet(engine: InMemoryEngine(), sidebar: StubSidebar.sample())
    let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled, .closable],
                         backing: .buffered, defer: true)
    other.isReleasedWhenClosed = false
    let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.borderless],
                        backing: .buffered, defer: true)
    other.alphaValue = 0
    panel.alphaValue = 0
    XCTAssertFalse(set.hasOpenWindow(others: [other, panel]), "neither is shown")
    panel.orderFront(nil)
    XCTAssertFalse(set.hasOpenWindow(others: [other, panel]), "a tip or toast is no window")
    other.orderFront(nil)
    XCTAssertTrue(set.hasOpenWindow(others: [other, panel]), "Settings alone")
    other.close()
    panel.orderOut(nil)

    let window = set.openWindow()
    XCTAssertTrue(set.hasOpenWindow(others: []), "also in the Dock or hidden")
    window.close()
    XCTAssertFalse(set.hasOpenWindow(others: []))
  }
}
