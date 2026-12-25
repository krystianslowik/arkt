import CoreGraphics
import Testing
@testable import ShellUI

/// The zoom pill's geometry (#579, design/extensions/prototype.html `.zoom`).
struct ZoomPillLayoutTests {
  private let page = CGRect(x: 0, y: 0, width: 900, height: 600)

  @Test func `the parts sit in a row, 2 points apart, Reset 4 points further`() {
    let parts = ZoomPillLayout.parts(resetWidth: 60)
    #expect(parts.zoomOut == CGRect(x: 4, y: 4, width: 28, height: 28))
    #expect(parts.percent == CGRect(x: 34, y: 8, width: 48, height: 20))
    #expect(parts.zoomIn == CGRect(x: 84, y: 4, width: 28, height: 28))
    #expect(parts.reset == CGRect(x: 118, y: 4, width: 60, height: 28))
    #expect(ZoomPillLayout.width(resetWidth: 60) == parts.reset.maxX + 4)
  }

  @Test func `the pill is 12 points from the top and trailing edges`() {
    let frame = ZoomPillLayout.frame(in: page, resetWidth: 60)
    #expect(frame == CGRect(x: 900 - 12 - 182, y: 600 - 12 - 36, width: 182, height: 36))
  }

  @Test func `below an open find bar with 8 points between them`() {
    let bar = CGRect(x: 516, y: 552, width: 372, height: 36)
    let frame = ZoomPillLayout.frame(in: page, resetWidth: 60, below: bar)
    #expect(frame.maxY == bar.minY - 8)
    #expect(frame.maxX == bar.maxX)
  }

  @Test func `a page narrower than the pill clamps it to the page minus the insets`() {
    let narrow = CGRect(x: 0, y: 0, width: 120, height: 300)
    let frame = ZoomPillLayout.frame(in: narrow, resetWidth: 60)
    #expect(frame.width == 96)
    #expect(frame.minX == 12)
    #expect(ZoomPillLayout.frame(in: .zero, resetWidth: 60).width == 0, "an empty page never goes negative")
  }

  @Test func `a part fits only inside the trailing padding`() {
    let parts = ZoomPillLayout.parts(resetWidth: 60)
    let full = ZoomPillLayout.width(resetWidth: 60)
    #expect(ZoomPillLayout.fits(parts.reset, inWidth: full))
    #expect(!ZoomPillLayout.fits(parts.reset, inWidth: full - 1))
    #expect(ZoomPillLayout.fits(parts.zoomIn, inWidth: 116), "minus, the percent and plus need 116")
    #expect(!ZoomPillLayout.fits(parts.zoomIn, inWidth: 115))
  }
}
