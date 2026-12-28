import AppKit
import EngineAPI
import XCTest
@testable import ShellUI

/// The command bar in a right-to-left interface, and right-to-left titles in a left-to-right one (#1001,
/// design/command-bar/README.md, "Right to left").
@MainActor
final class CommandBarDirectionTests: XCTestCase {
  private static let arabic = "\u{0648}\u{0635}\u{0641}\u{0629} \u{062D}\u{0633}\u{0627}\u{0621} "
    + "\u{0627}\u{0644}\u{0639}\u{062F}\u{0633}"
  private static let width: CGFloat = 548

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  private func cell(_ title: String, _ direction: NSUserInterfaceLayoutDirection, flavor: ThemeFlavor = .light,
                    selected: Bool = false, hovered: Bool = false) -> CommandBarCellView {
    var result = CommandBarResults.Result(kind: .history(URL(string: "https://example.com/a")!), title: title,
                                          subtitle: "example.com/a", trailingHint: nil, removalID: "a")
    result.group = .history
    result.timeText = "Yesterday"
    let height = CommandBarGeometry.rowHeight(hasHeader: true)
    let cell = CommandBarCellView(frame: NSRect(x: 0, y: 0, width: Self.width, height: height))
    cell.userInterfaceLayoutDirection = direction
    cell.onRemove = {}
    cell.isRowSelected = selected
    cell.configure(result, query: "", position: 1, count: 1, flavor: flavor, scale: 2, groupHeader: "History",
                   favicon: nil, increasedContrast: false)
    cell.setHovered(hovered)
    cell.layoutSubtreeIfNeeded()
    return cell
  }

  private func parts(_ cell: CommandBarCellView) -> [(String, NSView)] {
    [("icon", cell.icon), ("title", cell.title), ("address", cell.subtitle), ("verb or time", cell.trailingText),
     ("Return key", cell.returnKey), ("remove", cell.removeButton), ("header", cell.header)]
  }

  func testEveryPartOfARowMirrors() {
    for flavor in [ThemeFlavor.light, .dark] {
      for (selected, hovered) in [(false, false), (true, false), (true, true)] {
        let ltr = cell("Git - Book", .leftToRight, flavor: flavor, selected: selected, hovered: hovered)
        let rtl = cell("Git - Book", .rightToLeft, flavor: flavor, selected: selected, hovered: hovered)
        for ((name, left), (_, right)) in zip(parts(ltr), parts(rtl)) {
          XCTAssertEqual(left.isHidden, right.isHidden, name)
          guard !left.isHidden else { continue }
          let mirrored = NSRect(x: Self.width - left.frame.maxX, y: left.frame.minY, width: left.frame.width,
                                height: left.frame.height)
          XCTAssertEqual(right.frame, mirrored, "\(name), selected \(selected), pointer \(hovered)")
        }
        XCTAssertGreaterThan(rtl.icon.frame.minX, rtl.title.frame.maxX - 2 * CommandBarGeometry.labelInset)
        XCTAssertEqual(ltr.trailingText.alignment, .right, "at the row's end")
        XCTAssertEqual(rtl.trailingText.alignment, .left)
      }
    }
  }

  /// The address stands next to the title and reads from left to right.
  func testTheAddressStandsNextToTheTitleAndKeepsItsDirection() {
    let rtl = cell(Self.arabic, .rightToLeft)
    XCTAssertEqual(rtl.subtitle.alignment, .right)
    XCTAssertEqual(rtl.subtitle.baseWritingDirection, .leftToRight)
    XCTAssertEqual(cell(Self.arabic, .leftToRight).subtitle.alignment, .left)
  }

  /// In a left-to-right interface an Arabic title moves nothing: the slot, its own start and the trailing group stay.
  func testARightToLeftTitleMovesNothing() {
    for flavor in [ThemeFlavor.light, .dark] {
      let latin = cell("Git - Book", .leftToRight, flavor: flavor)
      let arabic = cell(Self.arabic, .leftToRight, flavor: flavor)
      XCTAssertEqual(arabic.icon.frame, latin.icon.frame)
      XCTAssertEqual(arabic.title.frame.minX, latin.title.frame.minX)
      XCTAssertEqual(arabic.trailingText.frame, latin.trailingText.frame)
    }
  }

  /// A title that does not fit is cut at its own end: an Arabic one has its dots at the left.
  func testALongTitleIsCutAtItsOwnEnd() throws {
    let long = Array(repeating: Self.arabic, count: 9).joined(separator: " \u{0648} ")
    let latin = String(repeating: "Hidden history book ", count: 9)
    for direction in [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
      let arabicTitle = cell(long, direction).title, latinTitle = cell(latin, direction).title
      XCTAssertEqual(try dotsSide(of: arabicTitle), .left, "\(direction.rawValue)")
      XCTAssertEqual(try dotsSide(of: latinTitle), .right, "\(direction.rawValue)")
    }
  }

  private enum Side { case left, right }

  /// The side whose last 9 points hold the dots: ink only near the baseline, far below the tops of the letters.
  private func dotsSide(of field: NSTextField) throws -> Side? {
    let rep = try XCTUnwrap(field.bitmapImageRepForCachingDisplay(in: field.bounds))
    field.cacheDisplay(in: field.bounds, to: rep)
    let scale = CGFloat(rep.pixelsWide) / field.bounds.width
    /// The height of the ink in the columns from `start` to `end`, in points; nil for none.
    func ink(_ start: CGFloat, _ end: CGFloat) -> CGFloat? {
      var rows: [Int] = []
      for x in Int(start * scale)..<min(Int(end * scale), rep.pixelsWide) {
        for y in 0..<rep.pixelsHigh where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.3 { rows.append(y) }
      }
      guard let top = rows.min(), let bottom = rows.max() else { return nil }
      return CGFloat(bottom - top + 1) / scale
    }
    let width = field.bounds.width
    let left = ink(0, 9), right = ink(width - 9, width)
    let isLeft = left.map { $0 < 4 } ?? false, isRight = right.map { $0 < 4 } ?? false
    return isLeft == isRight ? nil : isLeft ? .left : .right
  }

  /// The field row: the magnifier and the text start at the right; the scroller is at the left.
  func testTheFieldRowMirrors() {
    func bar(_ direction: NSUserInterfaceLayoutDirection) -> CommandBarView {
      let view = CommandBarView(frame: NSRect(x: 0, y: 0, width: 560, height: 300))
      view.userInterfaceLayoutDirection = direction
      view.layoutSubtreeIfNeeded()
      view.layout()
      return view
    }
    let ltr = bar(.leftToRight), rtl = bar(.rightToLeft)
    XCTAssertEqual(ltr.magnifier.frame.minX, 16)
    XCTAssertEqual(rtl.magnifier.frame.maxX, 560 - 16)
    XCTAssertEqual(rtl.field.frame.minX, 560 - ltr.field.frame.maxX)
    XCTAssertEqual(rtl.field.frame.width, ltr.field.frame.width)
    XCTAssertEqual(ltr.field.alignment, .left)
    XCTAssertEqual(rtl.field.alignment, .right)
    let style = rtl.field.placeholderAttributedString?.attribute(.paragraphStyle, at: 0, effectiveRange: nil)
    XCTAssertEqual((style as? NSParagraphStyle)?.alignment, .right)
    XCTAssertEqual(rtl.placed(CGRect(x: 555, y: 60, width: 4, height: 40)).minX, 1, "the scroller's side")
  }

  /// Little Arkt's lookup is the same panel: its tag stands at the right, the field after it.
  func testTheLookupMirrors() {
    let view = LittleArktLookupView(frame: NSRect(x: 0, y: 0, width: 560, height: 48))
    view.userInterfaceLayoutDirection = .rightToLeft
    view.layoutSubtreeIfNeeded()
    view.layout()
    XCTAssertEqual(view.tagView.frame.maxX, 560 - 16)
    XCTAssertLessThan(view.field.frame.maxX, view.tagView.frame.minX)
  }

  /// The rows take the bar's direction.
  func testTheBarsRowsFollowItsDirection() throws {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: .titled,
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let bar = CommandBarController(parent: window)
    defer { bar.invalidate(); window.close() }
    bar.barView.userInterfaceLayoutDirection = .rightToLeft
    bar.openTabsProvider = {
      [.init(node: UUID(), title: Self.arabic, url: URL(string: "https://example.com")!, lastViewed: .distantPast)]
    }
    bar.toggle(.newTab)
    let table = bar.barView.table
    let cell = try XCTUnwrap(table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? CommandBarCellView)
    cell.layoutSubtreeIfNeeded()
    XCTAssertEqual(cell.userInterfaceLayoutDirection, .rightToLeft)
    XCTAssertGreaterThan(cell.icon.frame.minX, cell.bounds.midX)
  }
}
