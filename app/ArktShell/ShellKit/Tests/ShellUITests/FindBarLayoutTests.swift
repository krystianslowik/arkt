import CoreGraphics
import Testing
@testable import ShellUI

/// The find bar's geometry (direction A, design/find-in-page/README.md and prototype.html `.fa`): a 372 x 36 bar, 12
/// points from the top and trailing edges of the page, padding 12 before and 4 after, 8 between the parts, the buttons
/// 2 apart (#1196).
struct FindBarLayoutTests {
  @Test func `the bar is 372 by 36 with the corner of its height`() {
    #expect(FindBarLayout.preferredWidth == 372)
    #expect(FindBarLayout.height == 36)
    #expect(FindBarLayout.cornerRadius == 12)
  }

  @Test func `it sits 12 points from the top and trailing edges of the card`() {
    let card = CGRect(x: 0, y: 0, width: 900, height: 600)
    #expect(FindBarLayout.frame(in: card) == CGRect(x: 900 - 12 - 372, y: 600 - 12 - 36, width: 372, height: 36))
  }

  @Test func `below the Toolbar when it shows`() {
    let belowToolbar = CGRect(x: 0, y: 0, width: 900, height: 567)           // a 600 high card minus the 33 high Toolbar
    let expectedTop: CGFloat = 555
    #expect(FindBarLayout.frame(in: belowToolbar).maxY == expectedTop)
  }

  @Test func `in a narrow card it shrinks to the card width minus 24`() {
    let card = CGRect(x: 0, y: 0, width: 380, height: 600)
    #expect(FindBarLayout.frame(in: card).width == 356)
    #expect(FindBarLayout.frame(in: card).minX == 12)
  }

  @Test func `a split pane anchors the bar to that pane, not the card around it`() {
    let pane = CGRect(x: 510, y: 0, width: 400, height: 600)
    #expect(FindBarLayout.frame(in: pane) == CGRect(x: 510 + 400 - 12 - 372, y: 600 - 12 - 36, width: 372, height: 36))
    let narrow = CGRect(x: 20, y: 40, width: 240, height: 500)             // the shortest pane
    let shrunk = FindBarLayout.frame(in: narrow)
    #expect(shrunk.width == 216)
    #expect(shrunk.maxX == narrow.maxX - 12)
    #expect(shrunk.maxY == narrow.maxY - 12)
    #expect(shrunk.minX == narrow.minX + 12)
  }

  @Test func `the parts at 372 with the minimum count width`() {
    let parts = FindBarLayout.parts(width: 372, countWidth: 56)
    #expect(parts.glyph == CGRect(x: 12, y: 11, width: 14, height: 14))
    #expect(parts.close == CGRect(x: 340, y: 4, width: 28, height: 28))
    #expect(parts.next == CGRect(x: 310, y: 4, width: 28, height: 28))
    #expect(parts.previous == CGRect(x: 280, y: 4, width: 28, height: 28))
    #expect(parts.separator == CGRect(x: 269, y: 11, width: 1, height: 14))
    #expect(parts.count == CGRect(x: 203, y: 8, width: 56, height: 20))
    #expect(parts.field == CGRect(x: 34, y: 8, width: 161, height: 20))
  }

  @Test func `a wider count takes its room from the field, never from the buttons`() {
    let parts = FindBarLayout.parts(width: 372, countWidth: 70)
    #expect(parts.count.width == 70)
    #expect(parts.count.maxX == 259)
    #expect(parts.field.maxX == parts.count.minX - 8)
    #expect(parts.field.width == 147)
    #expect(parts.previous.minX == 280)
  }

  @Test func `a long query scrolls inside the field, so the field never grows the bar`() {
    let parts = FindBarLayout.parts(width: 372, countWidth: 56)
    #expect(parts.field.width == 161, "its width is what is left, whatever the text")
  }

  @Test func `the count width is at least 56 and follows the text`() {
    #expect(FindBarLayout.countWidth(textWidth: 30) == 56)
    #expect(FindBarLayout.countWidth(textWidth: 61.2) == 62)
  }

  @Test func `the field never has a negative width`() {
    let parts = FindBarLayout.parts(width: 200, countWidth: 200)
    #expect(parts.field.width >= 0)
  }

  @Test func `the baseline puts the capitals on the middle of the pill, on a whole pixel`() {
    #expect(FindBarLayout.baseline(capHeight: 9.16, scale: 2) == 13.5)
    #expect(FindBarLayout.baseline(capHeight: 9.16, scale: 1) == 13)
  }

  @Test func `a slot moves to the baseline and keeps its size`() {
    let slot = CGRect(x: 34, y: 8, width: 161, height: 20)
    #expect(FindBarLayout.place(slot, baseline: 13.5, offset: 13) == CGRect(x: 34, y: 6.5, width: 161, height: 20))
  }
}
