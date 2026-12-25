import CoreGraphics
import Testing
@testable import ShellUI

/// The measures of the command bar and Little Arkt's lookup (design/look-2027/README.md, group 7), all in points.
struct CommandBarGeometryTests {
  typealias G = CommandBarGeometry

  /// Lists of the design's height sums: rows, and the rows that start a group.
  static let typical = (rows: 9, headers: Set([0, 2, 3, 5, 6]))
  static let recent = (rows: 7, headers: Set([1, 4]))
  static let longest = (rows: 16, headers: Set([1, 4, 7, 10, 13]))
  static let commands = (rows: 18, headers: Set([0, 3, 6, 9, 12, 15]))

  @Test func `the measures table`() {
    #expect(G.width == 560)
    #expect(G.sideMargin == 24)
    #expect(G.listInset == 6)
    #expect(G.partGap == 10)
    #expect(G.edgeInset == G.listInset + G.partGap)
    #expect(G.textStart == 42)
    #expect(G.cornerRadius == 16)
    #expect(G.rowRadius == 10)
    #expect(G.cornerRadius == G.rowRadius + G.listInset, "the two curves run parallel")
    #expect(G.inputHeight == 48)
    #expect(G.iconSize == 16)
    #expect(G.rowHeight == 34)
    #expect(G.trailingGap == 16)
    #expect(G.groupHeaderHeight == 32)
    #expect(G.groupHeaderBaseline == 24)
    #expect(G.dividerHeight == 1)
    #expect(G.returnKeyCap == CGSize(width: 22, height: 20))
    #expect(G.returnGlyphSize == 12)
    #expect(G.scrollerWidth + 2 * G.scrollerMargin == G.listInset)
  }

  /// The design's sums.
  @Test func `heights`() {
    func height(_ list: (rows: Int, headers: Set<Int>)) -> CGFloat {
      G.height(rowCount: list.rows, headers: list.headers)
    }
    #expect(height(Self.typical) == 521)
    #expect(height(Self.recent) == 363)
    #expect(height(Self.longest) == 765)
    #expect(height(Self.commands) == 859)
    #expect(height((5, [])) == 231, "lookup")
    #expect(height((8, [])) == 333, "longest lookup")
    #expect(height((0, [])) == 48, "the field alone")
  }

  @Test(arguments: [(420.0, 48.0), (593, 48), (616, 48), (800, 140), (1200, 340), (1560, 520), (1800, 600)])
  func `the command bar's top`(_ height: CGFloat, _ top: CGFloat) {
    #expect(G.top(in: height, typicalHeight: G.typicalHeight) == top)
  }

  @Test(arguments: [(420.0, 48.0), (875, 273), (990, 330), (1200, 400)])
  func `the lookup's top`(_ height: CGFloat, _ top: CGFloat) {
    #expect(G.top(in: height, typicalHeight: G.lookupTypicalHeight) == top)
  }

  /// Typing changes the rows; the top edge and the sides stay.
  @Test func `the results never move the bar`() {
    let window = CGRect(x: 100, y: 50, width: 1280, height: 800)
    for rows in 0...18 {
      let frame = G.frame(in: window, rowCount: rows, headers: [0])
      #expect(frame.maxY == window.maxY - 140)
      #expect(frame.minX == 460)
      #expect(frame.width == 560)
      #expect(frame.minY >= window.minY + 24)
    }
  }

  // MARK: Sideways

  @Test func `the bar is centered on the page area`() {
    let window = CGRect(x: 100, y: 50, width: 1281, height: 800)
    let page = CGRect(x: 340, y: 60, width: 1033, height: 780)
    let frame = G.frame(in: window, pageArea: page, rowCount: 3, headers: [])
    #expect(frame.minX == (page.midX - 280).rounded())
    #expect(frame.minX == frame.minX.rounded())
  }

  /// 608 holds the bar with 24 on each side; one point less and the bar goes to the window's middle.
  @Test func `a narrow page area leaves the bar on the window`() {
    let window = CGRect(x: 0, y: 0, width: 900, height: 700)
    #expect(G.frame(in: window, pageArea: CGRect(x: 284, y: 8, width: 608, height: 684), rowCount: 3, headers: [])
      .minX == 308)
    #expect(G.frame(in: window, pageArea: CGRect(x: 285, y: 8, width: 607, height: 684), rowCount: 3, headers: [])
      .minX == 170)
  }

  @Test func `the smallest window and a narrow screen`() {
    let small = G.frame(in: CGRect(x: 0, y: 0, width: 640, height: 420), rowCount: 1, headers: [0])
    #expect(small.width == 560)
    #expect(small.minX == 40)
    #expect(G.frame(in: CGRect(x: 0, y: 0, width: 580, height: 420), rowCount: 1, headers: []).width == 532)
  }

  // MARK: A list that does not fit

  /// Whole rows that show with the list at its top.
  private func visibleRows(_ list: (rows: Int, headers: Set<Int>), windowHeight: CGFloat) -> Int {
    let frame = G.frame(in: CGRect(x: 0, y: 0, width: 1280, height: windowHeight), rowCount: list.rows,
                        headers: list.headers)
    let count = (1...list.rows).first { G.height(rowCount: $0, headers: list.headers) == frame.height }
    #expect(count != nil, "the bar ends 6 below a whole row")
    #expect(frame.minY >= 24)
    return count ?? 0
  }

  @Test func `the design's table of rows`() {
    #expect(visibleRows(Self.typical, windowHeight: 800) == 9)
    #expect(visibleRows(Self.longest, windowHeight: 800) == 13)
    #expect(visibleRows(Self.commands, windowHeight: 800) == 12)
    #expect(visibleRows(Self.typical, windowHeight: 420) == 5)
    #expect(visibleRows(Self.longest, windowHeight: 420) == 6)
    #expect(visibleRows(Self.commands, windowHeight: 420) == 6)
  }

  @Test func `the height from which all rows fit`() {
    for (list, height) in [(Self.typical, 593.0), (Self.longest, 1058), (Self.commands, 1246)] {
      #expect(visibleRows(list, windowHeight: height) == list.rows)
      #expect(visibleRows(list, windowHeight: height - 1) < list.rows)
    }
  }

  @Test func `every window height ends below a whole row`() {
    for list in [Self.typical, Self.recent, Self.longest, Self.commands] {
      for height in stride(from: 420.0, through: 1600, by: 1) {
        #expect(visibleRows(list, windowHeight: height) >= 1)
      }
    }
  }

  // MARK: Scroller

  @Test func `the scroller keeps 6 to the divider and to the end`() throws {
    let panel = CGSize(width: 560, height: 348)
    let start = try #require(G.scroller(panel: panel, contentHeight: 704, visibleHeight: 287, offset: 0))
    #expect(start.width == 4)
    #expect(start.maxX == 559)
    #expect(start.minY == 55)
    let end = try #require(G.scroller(panel: panel, contentHeight: 704, visibleHeight: 287, offset: 417))
    #expect(abs(end.maxY - 342) < 0.001)
    #expect(end.height == start.height)
    // A bounce past either end keeps it in its track.
    #expect(G.scroller(panel: panel, contentHeight: 704, visibleHeight: 287, offset: -40)?.minY == 55)
    #expect(try abs(#require(G.scroller(panel: panel, contentHeight: 704, visibleHeight: 287, offset: 500)).maxY - 342)
      < 0.001)
  }

  @Test func `the scroller is at least 24 long, and gone when all rows show`() {
    let panel = CGSize(width: 560, height: 348)
    #expect(G.scroller(panel: panel, contentHeight: 9000, visibleHeight: 287, offset: 0)?.height == 24)
    #expect(G.scroller(panel: panel, contentHeight: 287, visibleHeight: 287, offset: 0) == nil)
  }
}
