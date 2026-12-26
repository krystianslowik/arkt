import CoreGraphics
import EngineAPI
import Testing
@testable import ShellUI

/// Where docked Developer Tools and their page go in a card (#996). The engine's rectangle has its origin at the top
/// left; the card's have it at the bottom left.
struct DockedToolsGeometryTests {
  private let area = CGRect(x: 0, y: 0, width: 1000, height: 700)

  private func frames(_ area: CGRect, _ side: DockedToolsSide, page: CGRect, hidesPage: Bool = false)
    -> DockedToolsGeometry.Frames {
    DockedToolsGeometry.frames(in: area, side: side) { _ in DockedToolsLayout(page: page, hidesPage: hidesPage) }
  }

  @Test func thePageGoesWhereTheToolsLeaveItFree() {
    let right = frames(area, .right, page: CGRect(x: 0, y: 0, width: 700, height: 700))
    #expect(right.tools == area)
    #expect(right.page == CGRect(x: 0, y: 0, width: 700, height: 700))
    #expect(right.messages == right.page)
    let left = frames(area, .left, page: CGRect(x: 300, y: 0, width: 700, height: 700))
    #expect(left.page == CGRect(x: 300, y: 0, width: 700, height: 700))
    // Tools below: the page is at the top of the card.
    let bottom = frames(area, .bottom, page: CGRect(x: 0, y: 0, width: 1000, height: 450))
    #expect(bottom.page == CGRect(x: 0, y: 250, width: 1000, height: 450))
  }

  /// A card narrower than 400 cuts the tools off on the page's side and keeps their own edge in view.
  @Test func toolsBesideThePageAreCutOffOnThePagesSide() {
    let narrow = CGRect(x: 0, y: 0, width: 240, height: 700)
    var sizes: [CGSize] = []
    let right = DockedToolsGeometry.frames(in: narrow, side: .right) { size in
      sizes.append(size)
      return DockedToolsLayout(page: CGRect(x: 0, y: 0, width: 150, height: size.height))
    }
    #expect(sizes == [CGSize(width: 400, height: 700)])
    #expect(right.tools == CGRect(x: -160, y: 0, width: 400, height: 700))
    #expect(right.page == nil, "the page's 150 points are all outside the card")
    #expect(right.messages == narrow)
    let left = frames(narrow, .left, page: CGRect(x: 250, y: 0, width: 150, height: 700))
    #expect(left.tools == CGRect(x: 0, y: 0, width: 400, height: 700))
    #expect(left.page == nil)
    let bottom = frames(narrow, .bottom, page: CGRect(x: 0, y: 0, width: 240, height: 500))
    #expect(bottom.tools == narrow, "tools below the page take any width")
  }

  /// A page under 240 points either way has no room for what lies over it; from 240 it has.
  @Test(arguments: [(239.0, 700.0, false), (240, 700, true), (240, 239, false), (700, 240, true)])
  func messagesUseTheWholeCardWhenThePageIsSmall(width: Double, height: Double, keepsToPage: Bool) {
    let result = frames(area, .right, page: CGRect(x: 0, y: 0, width: width, height: height))
    #expect(result.messages == (keepsToPage ? result.page : area))
  }

  @Test func aHiddenPageLeavesTheCardToTheTools() {
    let result = frames(area, .right, page: CGRect(x: 0, y: 0, width: 700, height: 700), hidesPage: true)
    #expect(result.page == nil)
    #expect(result.tools == area)
    #expect(result.messages == area)
  }

  /// Whatever the engine sends, the page stays inside the page area, which ends below the Toolbar.
  @Test func thePageNeverLeavesThePageArea() {
    let values: [CGFloat] = [-.infinity, -.greatestFiniteMagnitude, -5000, -1, 0, 0.4, 300, 699, 5000,
                             .greatestFiniteMagnitude, .infinity, .nan]
    let areas = [area, CGRect(x: 0, y: 0, width: 240, height: 100), CGRect(x: 0, y: 0, width: 1, height: 1)]
    for area in areas {
      for side in [DockedToolsSide.right, .left, .bottom, .deviceBarOnly] {
        for x in values {
          for y in values {
            for width in values {
              for height in values {
                let sent = CGRect(origin: CGPoint(x: x, y: y), size: CGSize(width: width, height: height))
                let result = frames(area, side, page: sent)
                if let page = result.page, !area.contains(page) {
                  Issue.record("\(sent) at \(side) puts the page at \(page), outside \(area)")
                  return
                }
                if !area.contains(result.messages) {
                  Issue.record("\(sent) at \(side) puts the messages at \(result.messages), outside \(area)")
                  return
                }
              }
            }
          }
        }
      }
    }
  }

  @Test func aCardWithoutSizeAsksNothing() {
    let result = DockedToolsGeometry.frames(in: .zero, side: .right) { _ in
      Issue.record("asked for a layout without a size")
      return DockedToolsLayout(page: .zero)
    }
    #expect(result.page == .zero)
  }

  /// An infobar strip lies above both: the tools start below it, and a page at the top reaches up behind it.
  @Test func toolsStartBelowAnInfobarStrip() {
    let open = CGSize(width: 1000, height: 660)
    let right = DockedToolsGeometry.frames(in: area, below: 40, side: .right) { size in
      #expect(size == open)
      return DockedToolsLayout(page: CGRect(x: 0, y: 0, width: 700, height: size.height))
    }
    #expect(right.tools == CGRect(origin: .zero, size: open))
    #expect(right.page == CGRect(x: 0, y: 0, width: 700, height: 700))
    #expect(right.messages == right.page)
    let hidden = DockedToolsGeometry.frames(in: area, below: 40, side: .bottom) { _ in
      DockedToolsLayout(page: .zero, hidesPage: true)
    }
    #expect(hidden.page == nil)
    #expect(hidden.messages == area)
  }

  // MARK: The gap between panes

  /// Dragging the gap stops at a longer minimum for the pane that has one, on either side of the gap.
  @Test func draggingStopsAtAPanesOwnMinimum() {
    let bounds = CGRect(x: 0, y: 0, width: 1210, height: 800)
    func widths(to position: CGFloat, _ minimums: [CGFloat]) -> [CGFloat] {
      SplitLayout.factors(dragging: 0, to: position, in: bounds, axis: .sideBySide, factors: [0.5, 0.5], gap: 10,
                          minimum: 240, minimums: minimums).map { ($0 * 1200).rounded() }
    }
    #expect(widths(to: 0, [490, 240]) == [490, 710])
    #expect(widths(to: 1200, [490, 240]) == [960, 240])
    #expect(widths(to: 1200, [240, 490]) == [710, 490])
    #expect(widths(to: 0, []) == [240, 960])
    #expect(widths(to: 0, [700, 700]) == [240, 960], "no room for both: the usual minimum")
  }
}
