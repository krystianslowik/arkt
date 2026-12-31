import AppKit
import EngineAPI
import XCTest
@testable import ShellUI

/// The command bar's rows keep each font's baseline instead of measuring it for every label in every layout. The labels
/// stand where a measured baseline puts them.
@MainActor
final class CommandBarLabelBaselineTests: XCTestCase {
  private static let titles = [
    "Plain page", "gjpqy", "Quarterly \u{141}\u{F3}d\u{17A}", "\u{417}\u{430}\u{43C}\u{435}\u{442}\u{43A}\u{438}",
    "\u{4F1A}\u{8BAE}\u{8BB0}\u{5F55}", "\u{D55C}\u{AE00}", "\u{645}\u{644}\u{627}\u{62D}\u{638}\u{627}\u{62A}",
    "\u{915}\u{94D}\u{937}\u{93F}", "\u{E17}\u{E35}\u{E48}", "\u{F40}\u{F71}\u{F72}", "\u{1F600} page",
    "\u{1F1F5}\u{1F1F1}", "e\u{301}\u{302}\u{303}\u{304}", "two\nlines", "two\r\nlines", "",
  ]

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  private func labels(_ cell: CommandBarCellView) -> [(String, NSTextField)] {
    [("title", cell.title), ("secondary text", cell.subtitle), ("trailing text", cell.trailingText),
     ("header", cell.header)]
  }

  func testEveryLabelStandsWhereItsMeasuredBaselinePutsIt() {
    let cell = CommandBarCellView(frame: NSRect(x: 0, y: 0, width: 548,
                                                height: CommandBarGeometry.rowHeight(hasHeader: true)))
    for title in Self.titles {
      for (selected, direction) in [(false, NSUserInterfaceLayoutDirection.leftToRight), (true, .rightToLeft)] {
        for (group, wording) in [(CommandBarResults.Group.history, CommandBarCellView.Wording.commandBar),
                                 (.bookmarks, .commandBar), (.history, .lookup)] {
          var result = CommandBarResults.Result(kind: .history(URL(string: "https://example.com/a")!), title: title,
                                                subtitle: "example.com/" + title, trailingHint: nil, removalID: nil)
          result.group = group
          result.timeText = "Yesterday"
          result.folderPath = title
          cell.userInterfaceLayoutDirection = direction
          cell.isRowSelected = selected
          // The whole title in semibold, or nothing of it.
          for query in [title, "zzz"] {
            cell.configure(result, query: query, position: 1, count: 1, flavor: .light, scale: 2,
                           groupHeader: "History", favicon: nil, increasedContrast: false, wording: wording)
            cell.layoutSubtreeIfNeeded()
            for (name, label) in labels(cell) where !label.isHidden {
              let kept = LabelBaseline.offset(of: label, font: cell.textFont(of: label), scale: cell.shellBackingScale)
              XCTAssertEqual(kept, label.firstBaselineOffsetFromTop, "\(name) of \(title.debugDescription)")
            }
          }
        }
      }
    }
  }

  /// The font is the key, so a label that gets another one never keeps the old baseline.
  func testAnotherFontOrSizeIsMeasuredAnew() throws {
    let label = NSTextField(labelWithString: "Page")
    var seen: Set<CGFloat> = []
    for size in [11.0, 13, 14, 17, 22, 28, 40, 13] {
      for weight in [NSFont.Weight.regular, .semibold] {
        label.font = .systemFont(ofSize: size, weight: weight)
        let offset = LabelBaseline.offset(of: label, font: try XCTUnwrap(label.font), scale: 2)
        XCTAssertEqual(offset, label.firstBaselineOffsetFromTop, "\(size)")
        seen.insert(offset)
      }
    }
    let tall = try XCTUnwrap(NSFont(name: "Zapfino", size: 13))
    label.font = tall
    XCTAssertEqual(LabelBaseline.offset(of: label, font: tall, scale: 2), label.firstBaselineOffsetFromTop)
    XCTAssertGreaterThan(seen.count, 4, "the sizes have baselines of their own, or this test guards nothing")
  }

  // The counter exists in Debug builds only (#1120).
  #if DEBUG
  func testLayingARowOutAgainMeasuresNothing() {
    let cell = CommandBarCellView(frame: NSRect(x: 0, y: 0, width: 548,
                                                height: CommandBarGeometry.rowHeight(hasHeader: true)))
    func show(_ title: String) {
      var result = CommandBarResults.Result(kind: .history(URL(string: "https://example.com/a")!), title: title,
                                            subtitle: "example.com/a", trailingHint: nil, removalID: nil)
      result.group = .history
      result.timeText = "Yesterday"
      cell.configure(result, query: "pa", position: 1, count: 1, flavor: .light, scale: 2, groupHeader: "History",
                     favicon: nil, increasedContrast: false)
      cell.layoutSubtreeIfNeeded()
    }
    show("First")
    let before = LabelBaseline.measuredCount
    XCTAssertGreaterThan(before, 0, "the counter counts")
    let placed = cell.title.frame.width
    for title in ["Page", "Another page", "\u{4F1A}\u{8BAE}"] { show(title) }
    XCTAssertNotEqual(cell.title.frame.width, placed, "the row was laid out again")
    XCTAssertEqual(LabelBaseline.measuredCount, before)
  }
  #endif
}
