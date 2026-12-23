import AppKit
import CoreBridge
import EngineAPITestSupport
import FakeEngineKit
import SidebarModel
import XCTest
@_spi(Smoke) @testable import ShellUI

/// Go to the address already on screen loads it again (#1022), in a shell window with a real page and a second tab on
/// the same address.
@MainActor
final class CommandBarSameAddressLoadTests: XCTestCase {
  func testCmdLRetypedAddressRequestsThePageAgainInTheSameTab() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    let page = LoopbackServer.Response(mime: "text/html", body: Data("<title>Page</title>".utf8))
    let server = try await LoopbackServer.start(routes: ["/page": page])
    defer { server.stop() }
    let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(server.port)/page"))
    var sidebar = SidebarModel.Sidebar()
    let space = sidebar.addSpace(title: "Work")
    let node = try sidebar.addTab(url: url, title: "Shown", in: .today(space))
    _ = try sidebar.addTab(url: url, title: "Same address", in: .today(space))
    let engine = FakeEngine()
    let shell = ShellWindowController(engine: engine, sidebar: ModelSidebarSource(sidebar: sidebar, now: { .now }))
    defer { shell.close() }
    shell.showWindow(nil)
    shell.activate(node: node)
    let tab = try XCTUnwrap(shell.currentTab)
    func loads() -> Int { server.requestedPaths.filter { $0 == "/page" }.count }
    try await EngineContract.waitUntil(timeout: .seconds(10)) {
      loads() == 1 && engine.snapshot(of: tab)?.url == url && engine.snapshot(of: tab)?.isLoading == false
    }

    shell.openLocation(nil)
    let field = shell.commandBar.barView.field
    let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
    XCTAssertEqual(editor.string, url.absoluteString)
    editor.insertText(url.absoluteString, replacementRange: editor.selectedRange())
    XCTAssertTrue(shell.commandBar.control(field, textView: editor,
                                           doCommandBy: #selector(NSResponder.insertNewline(_:))))

    try await EngineContract.waitUntil(timeout: .seconds(10)) {
      loads() == 2 && engine.snapshot(of: tab)?.isLoading == false
    }
    XCTAssertEqual(shell.currentTab, tab, "no switch to the other tab on the same address")
  }
}
