import AppKit
import CoreBridge
import SidebarModel
import XCTest
@testable import ShellUI

/// How long the board of Spaces (#635) takes with 1,000 tabs in 20 Spaces, 400 of them in one: to open, to scroll a
/// column and the board, to follow a drag, to search, and to show a changed title. It measures and prints, so it runs
/// only when asked: `ARKT_SPACES_SCALE=1`.
@MainActor
final class SpacesScaleTests: XCTestCase {
  /// 500 rows apart in a Space of 10,000 go to another one and come back, one write each.
  func testUndoOfManyRowsApart() throws {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["ARKT_SPACES_SCALE"] != nil, "set ARKT_SPACES_SCALE=1")
    var sidebar = SidebarModel.Sidebar()
    let work = sidebar.addSpace(title: "Work"), home = sidebar.addSpace(title: "Home")
    let tabs = try (0..<10_000).map { try sidebar.addTab(url: EngineWorld.url("\($0)"), title: "T", in: .today(work)) }
    let source = ModelSidebarSource(sidebar: sidebar, now: { EngineWorld.now })
    let mover = SpacesMover(source: source) { [] }
    let clock = ContinuousClock()
    var move: SpacesMove?
    let moved = try clock.measure {
      move = try mover.move(stride(from: 0, to: 10_000, by: 20).map { tabs[$0] }, to: .space(home))
    }
    let first = try XCTUnwrap(move)
    var again: SpacesMove?
    let undone = clock.measure { again = mover.undo(first).again }
    XCTAssertEqual(source.children(of: .today(work)), tabs)
    let last = try XCTUnwrap(again)
    let redone = clock.measure { mover.undo(last) }
    XCTAssertEqual(source.children(of: .today(home)), first.nodes)
    print("SPACES-SCALE 500 of 10,000 rows: move \(moved), undo \(undone), again \(redone)")
  }

  func testAThousandTabs() throws {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["ARKT_SPACES_SCALE"] != nil, "set ARKT_SPACES_SCALE=1")
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    let source = StubSidebar()
    let spaces = (0..<20).map { source.addSpace(title: "Space \($0)") }
    var tabs: [NodeID] = []
    for index in 0..<1000 {
      let space = index < 400 ? spaces[0] : spaces[1 + index % 19]
      tabs.append(source.addTab(url: URL(string: "https://site\(index % 90).example/\(index)")!,
                                title: "Page \(index) with a title that is too long for its column",
                                in: index % 5 == 0 ? .pinned(space) : .today(space)))
    }
    let clock = ContinuousClock()
    var results: [String: [Double]] = [:]
    for round in 0..<6 {
      let section = SpacesSectionController(source: source, mover: SpacesMover(source: source) { [] })
      section.announce = { _ in }
      let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 624, height: 488),
                            styleMask: [.titled, .closable], backing: .buffered, defer: true)
      window.isReleasedWhenClosed = false
      window.contentView = section.view
      window.orderFront(nil)
      func measure(_ name: String, steps: Int = 1, _ body: (Int) -> Void) {
        for step in 0..<steps {
          let start = clock.now
          body(step)
          window.contentView?.layoutSubtreeIfNeeded()
          window.displayIfNeeded()
          let time = start.duration(to: clock.now)
          // The first round also loads fonts and symbols.
          if round > 0 { results[name, default: []].append(time / .milliseconds(1)) }
        }
      }
      measure("open") { _ in section.open(startsOver: true) }
      let column = try XCTUnwrap(section.column(of: spaces[0])), clip = column.scrollView.contentView
      XCTAssertEqual(column.table.numberOfRows, 402)
      let depth = column.table.frame.height - clip.bounds.height
      measure("scroll a column, a step", steps: 300) { step in
        clip.scroll(to: NSPoint(x: 0, y: depth * CGFloat(step) / 299))
        column.scrollView.reflectScrolledClipView(clip)
      }
      let board = section.board.scrollView, width = section.board.columnsView.frame.width - board.contentSize.width
      measure("scroll the board, a step", steps: 300) { step in
        board.contentView.scroll(to: NSPoint(x: width * CGFloat(step) / 299, y: 0))
        board.reflectScrolledClipView(board.contentView)
      }
      board.contentView.scroll(to: .zero)
      section.beginDrag(of: [tabs[450]])
      measure("drag over a column, a step", steps: 200) { step in
        _ = column.drag(to: NSPoint(x: 70, y: 60 + CGFloat(step)))
      }
      section.dragClock.drivesDisplayLink = false
      column.scrollView.contentView.scroll(to: .zero)
      _ = column.drag(to: NSPoint(x: 70, y: column.scrollView.frame.maxY - 6))
      measure("scroll the rows under a drag, a frame", steps: 200) { _ in
        XCTAssertTrue(section.scrollForDrag(seconds: 1.0 / 120))
      }
      _ = section.dragMoved(to: section.board.convert(NSPoint(x: section.board.bounds.width - 4, y: 60), to: nil),
                            over: section.board.columnsView)
      measure("scroll the board under a drag, a frame", steps: 200) { _ in
        XCTAssertTrue(section.scrollForDrag(seconds: 1.0 / 120))
      }
      board.contentView.scroll(to: .zero)
      section.endDrag()
      column.table.selectAll(nil)
      let all = column.selectedNodes
      measure("start a drag of \(all.count) rows") { _ in
        for row in column.table.selectedRowIndexes.prefix(SpacesMetrics.mostLiftedRows) {
          _ = column.dragImage(ofRow: row)
        }
        section.beginDrag(of: all)
      }
      let other = try XCTUnwrap(section.column(of: spaces[1]))
      measure("drag \(all.count) rows, a step", steps: 100) { step in
        _ = other.drag(to: NSPoint(x: 70, y: 60 + CGFloat(step)))
      }
      section.endDrag()
      measure("a changed title") { _ in
        source.updateTab(tabs[399], url: nil, title: "Page renamed in round \(round)")
        section.flush(animated: false)
      }
      measure("a letter in the search") { _ in section.setSearchText("7") }
      section.setSearchText("")
      window.close()
    }
    for (name, times) in results.sorted(by: { $0.key < $1.key }) {
      let sorted = times.sorted()
      let late = sorted[min(sorted.count - 1, sorted.count * 99 / 100)]
      print("SPACES-SCALE \(name): median \(sorted[sorted.count / 2]) ms, 99 % \(late) ms,",
            "worst \(sorted.last ?? 0) ms")
    }
  }
}
