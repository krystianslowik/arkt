import AppKit
import CoreBridge
import CoreTestSupport
import EngineAPI
import EngineAPITestSupport
import MemoryDefaults
import SidebarModel
import XCTest
@testable import ShellUI

/// What one change of a tab costs the main thread in a large sidebar (12 Spaces, 2,000 tabs), in instructions, which
/// do not depend on how busy the machine is. Each limit is far below what it takes to copy and compare every node, and
/// about one and a half times what the change takes. Debug builds only; not where the machine does not count.
@MainActor
final class TabChangeCostTests: XCTestCase {
  private var engine: InMemoryEngine!
  private var source: ModelSidebarSource!
  private var windows: ShellWindowSet!
  private var shell: ShellWindowController!
  /// 50 tabs of the Space shown, each with a page.
  private var nodes: [NodeID] = []

  override func setUp() async throws {
    try XCTSkipIf(ThreadInstructions.now() == 0, "this machine does not count instructions")
    try XCTSkipUnless(_isDebugAssertConfiguration(), "the limits are those of a Debug build")
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    let sidebar = try StartData.realistic.sidebar(), space = sidebar.spaceOrder[3], defaults = MemoryDefaults()
    WindowSessionStore(defaults: defaults).save(WindowSessionState(
      frame: NSRect(x: 60, y: 60, width: 1200, height: 800), screenFrame: try XCTUnwrap(NSScreen.main).frame,
      space: space, currentTab: nil, selectedTabs: [:]))
    engine = InMemoryEngine()
    source = ModelSidebarSource(sidebar: sidebar)
    windows = ShellWindowSet(engine: engine, sidebar: source, toolbarSetting: ToolbarSetting(defaults: defaults),
                             sidebarStateStore: SidebarWindowStateStore(defaults: defaults),
                             sessionStore: WindowSessionStore(defaults: defaults))
    windows.configure = { [weak source] window in
      window.onTabHidden = { source?.markInactive([$0], at: .now) }
    }
    shell = windows.openWindow()
    windows.beginSessionRecovery(nil)
    nodes = Array(sidebar.children(of: .today(space)).prefix(50))
    for node in nodes { shell.activate(node: node) }
    XCTAssertEqual(nodes.compactMap { shell.tabsByNode[$0] }.count, 50)
    for (index, node) in nodes.enumerated() { engine.finishLoad(tab(node), title: "Loaded \(index)") }
    shell.window?.layoutIfNeeded()
    settle()
  }

  override func tearDown() async throws {
    for window in windows?.controllers ?? [] { window.close() }
    (shell, windows, source, engine, nodes) = (nil, nil, nil, nil, [])
  }

  private func tab(_ node: NodeID) -> TabID { shell.tabsByNode[node]! }

  /// What the changes before left for the next turns of the main queue.
  private func settle() {
    CATransaction.flush()
    for _ in 0..<20 { RunLoop.main.run(mode: .default, before: .now) }
    CATransaction.flush()
  }

  /// The middle of `times` runs in millions, each with its layout and commit.
  private func cost(times: Int = 9, _ body: (Int) -> Void) -> Double {
    let runs = (0..<times).map { index in
      let start = ThreadInstructions.now()
      autoreleasepool { body(index) }
      shell.window?.layoutIfNeeded()
      CATransaction.flush()
      let used = ThreadInstructions.now() - start
      settle()
      return Double(used) / 1e6
    }
    return runs.sorted()[times / 2]
  }

  private func check(_ name: String, _ cost: Double, atMost limit: Double) {
    print(String(format: "TAB-CHANGE %@ %.2fM (limit %.1fM)", name, cost, limit))
    XCTAssertLessThan(cost, limit, name)
  }

  func testATitle() {
    check("title", cost { engine.setDocumentTitle(tab(nodes[$0]), "Title \($0)") }, atMost: 1)
  }

  func testATabSwitch() {
    check("switch", cost { shell.activate(node: nodes[$0 * 7 % 50]) }, atMost: 1)
  }

  func testOpeningAndClosing() {
    let space = shell.sidebarController.currentSpace!
    var opened: [NodeID] = []
    check("open", cost {
      shell.open(URL(string: "https://new\($0).example.com/")!, inNewTab: true)
      opened.append(shell.currentNode!)
    }, atMost: 1)
    XCTAssertEqual(Set(opened).subtracting(nodes).count, 9)
    check("close", cost { _ in shell.closeTab(nil) }, atMost: 1)
    XCTAssertTrue(Set(source.children(of: .today(space))).isDisjoint(with: opened))
  }

  /// 50 pages report an address, a title, the end of their load and another title in one turn.
  func testFiftyPagesAtOnce() {
    check("50 pages", cost(times: 5) { round in
      for node in nodes { engine.navigate(tab(node), to: URL(string: "https://load\(round).example.com/\(node)")!) }
      for node in nodes { engine.setDocumentTitle(tab(node), "Loading \(round)") }
      for node in nodes { engine.finishLoad(tab(node), title: "Loaded \(round)") }
      for node in nodes { engine.setDocumentTitle(tab(node), "(1) Loaded \(round)") }
    }, atMost: 1)
    for node in nodes {
      guard case .tab(_, let url, let title)? = source.node(node) else { return XCTFail("the tab is there") }
      XCTAssertEqual(title, "(1) Loaded 4")
      XCTAssertEqual(url.host(), "load4.example.com")
    }
  }
}
