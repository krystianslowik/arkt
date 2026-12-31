import AppKit
import CoreBridge
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// The command bar at its worst (#606): 2,000 open tabs across 10 Spaces, every one of them matching each prefix of a
/// 12-character query, typed one character at a time. A keystroke's work (results, pill counts, the rows, and the
/// panel's layout, display and commit) stays under 8 ms of main-thread CPU time; each keystroke is the median of its
/// passes. The first keystroke, which turns the empty state into results and resizes the panel, is reported on its own
/// line and not asserted (see the pull request).
///
/// The bar has the app's menu, and each pass opens it again: the second keystroke is the first that lists commands and
/// reads them for this show (#1032).
///
/// CPU time, not wall time, so no clock decides the result. It still depends on the machine: a run under `nice` or
/// with the cores saturated lands on slower cores and reads high. The gate follows `CONTRIBUTING.md` section 7
/// (`PacingEnvironment.checkCPUGate`, #842).
@MainActor
final class CommandBarKeystrokeBudgetTests: XCTestCase {
  static let spaceCount = 10
  /// Open tabs listed per Space. A split lists its first pane only, so each Space also holds the split's second pane.
  static let tabsPerSpace = 200
  /// Every title contains it, so every prefix matches all 2,000 tabs.
  static let query = "quarterly pl"
  static let measuredPasses = 6
  static let budget = 0.008

  private var shell: ShellWindowController!
  private var source: ModelSidebarSource!
  private var bar: CommandBarController { shell.commandBar }

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    let (source, first) = try Self.worstCaseSidebar()
    self.source = source
    shell = ShellWindowController(engine: InMemoryEngine(), sidebar: source)
    let window = try XCTUnwrap(shell.window)
    window.setFrame(NSRect(x: 100, y: 100, width: 1400, height: 900), display: false)
    shell.showWindow(nil)
    shell.activate(node: first)
    let menu = MainMenu.make(commands: AppCommands()).menu
    shell.menuProvider = { menu }
    bar.clipboardURLProvider = { nil }                 // never reads the system pasteboard
    window.contentView?.layoutSubtreeIfNeeded()
  }

  override func tearDown() async throws {
    bar.invalidate()
    shell?.close()
    shell = nil
  }

  /// 10 Spaces of 200 open tabs: long titles in several scripts, long paths, punycode hosts (the shown-host check
  /// decodes them), a folder and a split (the open-tabs walk descends into both).
  static func worstCaseSidebar() throws -> (ModelSidebarSource, NodeID) {
    var sidebar = SidebarModel.Sidebar()
    var first: NodeID?
    let scripts = ["Notes", "Заметки по проекту", "会议记录和计划", "ملاحظات الاجتماع", "Ελληνικές σημειώσεις"]
    for spaceIndex in 0..<spaceCount {
      let space = sidebar.addSpace(title: "Space \(spaceIndex) with a fairly long title for the pills")
      let folder = try sidebar.addFolder(title: "Folder \(spaceIndex)", in: .pinned(space))
      let split = try sidebar.addSplit(orientation: .horizontal, widthFactors: [0.5, 0.5], in: .today(space))
      for index in 0...tabsPerSpace {                  // one more: the split's second pane is not listed
        let host = index % 7 == 0 ? "xn--bcher-kva\(index).example" : "docs-\(index).example-company.com"
        let url = try XCTUnwrap(URL(string: "https://\(host)/team/\(spaceIndex)/reports/quarterly-planning/"
          + String(repeating: "segment/", count: 12) + "page-\(index)?ref=sidebar&id=\(index)"))
        let title = "Quarterly planning \(scripts[index % scripts.count]) \(index) "
          + String(repeating: "and a very long tail of words ", count: 6)
        let location: SidebarModel.Location = switch index % 10 {
        case 0: .folder(folder)
        case 1 where sidebar.children(of: .split(split)).count < 2: .split(split)
        case 2: .pinned(space)
        default: .today(space)
        }
        let node = try sidebar.addTab(url: url, title: title, in: location)
        if first == nil, case .today = location { first = node }
      }
    }
    return (ModelSidebarSource(sidebar: sidebar), try XCTUnwrap(first))
  }

  private func threadCPU() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9 }

  /// One keystroke as AppKit delivers it: the field's text changes and the delegate hears it; then the panel's
  /// layout, display and commit, where the rows are drawn.
  private func type(_ text: String) {
    let field = bar.barView.field
    field.stringValue = text
    bar.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
    bar.panel.contentView?.layoutSubtreeIfNeeded()
    bar.panel.displayIfNeeded()
    CATransaction.flush()
  }

  /// Every row the table holds has its own cell, showing that row's result: rows refreshed in place never leave a row
  /// empty or showing another row's result.
  private func assertRowsShowTheResults(file: StaticString = #filePath, line: UInt = #line) {
    let table = bar.barView.table
    var seen = Set<ObjectIdentifier>()
    var rows = 0
    table.enumerateAvailableRowViews { rowView, row in
      rows += 1
      let cell = rowView.view(atColumn: 0) as? CommandBarCellView
      XCTAssertEqual(cell?.result, bar.results[row], "row \(row)", file: file, line: line)
      if let cell { XCTAssertTrue(seen.insert(ObjectIdentifier(cell)).inserted, "one cell in two rows", file: file, line: line) }
    }
    XCTAssertGreaterThan(rows, 0, file: file, line: line)
  }

  func testTypedKeystrokesTwoToTwelveOfATwelveCharacterQueryStayUnderEightMilliseconds() throws {
    XCTAssertEqual(Self.query.count, 12)
    let openTabs = bar.openTabsProvider()
    XCTAssertEqual(openTabs.count, Self.spaceCount * Self.tabsPerSpace)
    var reads = 0
    let commands = bar.commandsProvider
    bar.commandsProvider = { reads += 1; return commands() }

    var samples = Array(repeating: [Double](), count: Self.query.count)
    for pass in 0...Self.measuredPasses {                 // pass 0 warms the caches and the cells
      bar.hide()
      bar.toggle(.newTab)
      XCTAssertTrue(bar.isVisible)
      type("")
      for length in 1...Self.query.count {
        let start = threadCPU()
        type(String(Self.query.prefix(length)))
        let spent = threadCPU() - start
        if pass > 0 { samples[length - 1].append(spent) }
      }
      assertRowsShowTheResults()
      XCTAssertEqual(reads, pass + 1, "the commands are read in each pass")
      XCTAssertEqual(bar.results.filter { $0.group == .tabs }.count, CommandBarResults.maxRowsPerGroup)
    }

    let medians = samples.map { values in values.sorted()[values.count / 2] }
    for (index, values) in samples.enumerated() {
      print(String(format: "commandbar.keystroke n=%d query=\"%@\" median=%.3f max=%.3f ms", index + 1,
                   String(Self.query.prefix(index + 1)), medians[index] * 1000, (values.max() ?? 0) * 1000))
    }
    let typed = medians.dropFirst()
    print(String(format: "commandbar.keystroke tabs=%d spaces=%d passes=%d first=%.3f worstTyped=%.3f ms",
                 openTabs.count, Self.spaceCount, Self.measuredPasses, medians[0] * 1000, (typed.max() ?? 0) * 1000))
    PacingEnvironment.checkCPUGate("commandbar.keystroke", typed.enumerated().map { index, median in
      .init(label: "keystroke-\(index + 2)", seconds: median, budget: Self.budget,
            failure: "over 8 ms of main-thread CPU time")
    }, gate: Self.self, in: self)
  }

  // MARK: The open tabs kept between keystrokes

  private func firstTabRow() throws -> (node: NodeID, title: String) {
    let row = try XCTUnwrap(bar.results.first { $0.group == .tabs })
    guard case .switchTo(let node) = row.kind else { throw XCTSkip("not a tab row") }
    return (node, row.title)
  }

  func testATitleChangedWhileTypingShowsOnTheNextKeystroke() throws {
    bar.toggle(.newTab)
    type("qu")
    let first = try firstTabRow()
    source.updateTab(first.node, url: nil, title: "Quarterly review, renamed while the bar is open")
    type("qua")
    XCTAssertEqual(bar.results.first { $0.kind == .switchTo(first.node) }?.title,
                   "Quarterly review, renamed while the bar is open")
  }

  func testATabViewedSinceTheLastShowLeadsTheRecentTabs() throws {
    let tabs = bar.openTabsProvider().map(\.node)
    shell.activate(node: tabs[5])
    shell.activate(node: tabs[9])
    bar.toggle(.newTab)
    XCTAssertEqual(bar.results.first { $0.group == .tabs }?.kind, .switchTo(tabs[5]))
    bar.hide()
    shell.activate(node: tabs[12])
    bar.toggle(.newTab)
    XCTAssertEqual(bar.results.first { $0.group == .tabs }?.kind, .switchTo(tabs[9]),
                   "the tab left last leads, not the one the earlier show listed")
  }
}
