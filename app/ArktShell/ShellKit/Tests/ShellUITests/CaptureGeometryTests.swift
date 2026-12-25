import CoreGraphics
import Testing
@testable import ShellUI

/// Where a capture's frame, readout and dock go, and which pixels it takes (#646, design/capture).
struct CaptureGeometryTests {
  private let page = CGRect(x: 0, y: 0, width: 800, height: 600)

  @Test func aDragInAnyDirectionMakesTheSameFrameOnWholePoints() {
    let (a, b) = (CGPoint(x: 100.4, y: 80.6), CGPoint(x: 500.2, y: 270.7))
    let expected = CGRect(x: 100, y: 81, width: 400, height: 190)
    #expect(CaptureGeometry.frame(from: a, to: b, in: page) == expected)
    #expect(CaptureGeometry.frame(from: b, to: a, in: page) == expected)
    #expect(CaptureGeometry.frame(from: CGPoint(x: b.x, y: a.y), to: CGPoint(x: a.x, y: b.y), in: page) == expected)
  }

  @Test func aDragOutOfThePageStopsAtItsEdge() {
    #expect(CaptureGeometry.frame(from: CGPoint(x: 700, y: 500), to: CGPoint(x: 2000, y: -50), in: page)
      == CGRect(x: 700, y: 0, width: 100, height: 500))
  }

  @Test func aFrameSmallerThanAClickIsNone() {
    #expect(!CaptureGeometry.isUsable(CGRect(x: 0, y: 0, width: 7, height: 300)))
    #expect(CaptureGeometry.isUsable(CGRect(x: 0, y: 0, width: 8, height: 8)))
  }

  @Test func thereAreEightHandlesAndEachIsFoundAtItsCenter() {
    let frame = CGRect(x: 100, y: 100, width: 200, height: 100)
    #expect(CaptureGeometry.Handle.all.count == 8)
    for handle in CaptureGeometry.Handle.all {
      #expect(CaptureGeometry.handle(at: handle.center(on: frame), on: frame) == handle)
    }
    #expect(CaptureGeometry.handle(at: CGPoint(x: 200, y: 150), on: frame) == nil)
  }

  @Test func aHandleMovesItsEdgesOnly() {
    let frame = CGRect(x: 100, y: 100, width: 200, height: 100)
    let offset = CGSize(width: 30, height: -20)
    #expect(CaptureGeometry.resized(frame, .init(x: 1, y: 1), by: offset, in: page)
      == CGRect(x: 100, y: 100, width: 230, height: 80))
    #expect(CaptureGeometry.resized(frame, .init(x: -1, y: -1), by: offset, in: page)
      == CGRect(x: 130, y: 80, width: 170, height: 120))
    #expect(CaptureGeometry.resized(frame, .init(x: 0, y: 1), by: offset, in: page)
      == CGRect(x: 100, y: 100, width: 200, height: 80))
  }

  @Test func aHandleStopsAtThePageAndAtTheOtherSide() {
    let frame = CGRect(x: 100, y: 100, width: 200, height: 100)
    let far = CGSize(width: 5000, height: 5000)
    #expect(CaptureGeometry.resized(frame, .init(x: 1, y: 1), by: far, in: page)
      == CGRect(x: 100, y: 100, width: 700, height: 500))
    #expect(CaptureGeometry.resized(frame, .init(x: -1, y: -1), by: far, in: page)
      == CGRect(x: 292, y: 192, width: 8, height: 8))
  }

  @Test func aMovedFrameKeepsItsSizeInsideThePage() {
    let frame = CGRect(x: 100, y: 100, width: 200, height: 100)
    #expect(CaptureGeometry.moved(frame, by: CGSize(width: -500, height: 900), in: page)
      == CGRect(x: 0, y: 500, width: 200, height: 100))
  }

  @Test func growingStaysInsideThePage() {
    #expect(CaptureGeometry.grown(CGRect(x: 100, y: 100, width: 200, height: 100), by: 10, in: page)
      == CGRect(x: 95, y: 95, width: 210, height: 110))
    #expect(CaptureGeometry.grown(page, by: 10, in: page) == page)
    #expect(CaptureGeometry.grown(CGRect(x: 0, y: 0, width: 10, height: 10), by: -10, in: page).size
      == CGSize(width: 8, height: 8))
  }

  @Test func aFrameFollowsAPageThatShrinks() {
    #expect(CaptureGeometry.fitted(CGRect(x: 500, y: 400, width: 300, height: 200),
                                   in: CGRect(x: 0, y: 0, width: 400, height: 500))
      == CGRect(x: 100, y: 300, width: 300, height: 200))
  }

  @Test func theDockIsUnderTheFrameThenAboveItThenInside() {
    let middle = CGRect(x: 100, y: 100, width: 400, height: 190)
    #expect(CaptureGeometry.dockFrame(for: middle, width: 260, in: page)
      == CGRect(x: 100, y: 302, width: 260, height: 40))
    let low = CGRect(x: 100, y: 300, width: 400, height: 280)
    #expect(CaptureGeometry.dockFrame(for: low, width: 260, in: page).maxY == 288)
    #expect(CaptureGeometry.dockFrame(for: page, width: 260, in: page) == CGRect(x: 8, y: 548, width: 260, height: 40))
    let right = CGRect(x: 700, y: 100, width: 100, height: 50)
    #expect(CaptureGeometry.dockFrame(for: right, width: 260, in: page).maxX == 792, "whole inside the page")
  }

  @Test func theReadoutIsAboveTheFrameUnlessTheDockOrThePagesTopIsThere() {
    let middle = CGRect(x: 100, y: 100, width: 400, height: 190)
    #expect(CaptureGeometry.readoutFrame(for: middle, width: 80, in: page)
      == CGRect(x: 100, y: 72, width: 80, height: 22))
    let top = CGRect(x: 100, y: 10, width: 400, height: 190)
    #expect(CaptureGeometry.readoutFrame(for: top, width: 80, in: page).minY == 18)
    let low = CGRect(x: 100, y: 300, width: 400, height: 280)
    let readout = CaptureGeometry.readoutFrame(for: low, width: 80, in: page)
    #expect(!readout.intersects(CaptureGeometry.dockFrame(for: low, width: 260, in: page)))
  }

  /// No frame puts the dock over its own readout or out of the page, at the smallest window's page size too.
  @Test func dockAndReadoutNeverCoverEachOther() {
    let small = CGRect(x: 0, y: 0, width: 480, height: 370)
    for y in stride(from: 0.0, through: 350, by: 10) {
      for height in stride(from: 80.0, through: 370 - y, by: 10) {
        let frame = CGRect(x: 40, y: y, width: 200, height: height)
        let dock = CaptureGeometry.dockFrame(for: frame, width: 280, in: small)
        #expect(small.contains(dock), "\(frame)")
        #expect(!dock.intersects(CaptureGeometry.readoutFrame(for: frame, width: 80, in: small)), "\(frame)")
      }
    }
  }

  @Test func pixelsFollowTheImagesOwnScale() {
    let frame = CGRect(x: 100, y: 50, width: 400, height: 190)
    #expect(CaptureGeometry.pixels(of: frame, page: page.size, image: CGSize(width: 1600, height: 1200))
      == CGRect(x: 200, y: 100, width: 800, height: 380))
    #expect(CaptureGeometry.pixels(of: page, page: page.size, image: CGSize(width: 1601, height: 1199))
      == CGRect(x: 0, y: 0, width: 1601, height: 1199))
    #expect(CaptureGeometry.pixels(of: CGRect(x: 900, y: 0, width: 50, height: 50), page: page.size,
                                   image: CGSize(width: 1600, height: 1200)) == nil)
    #expect(CaptureGeometry.pixels(of: frame, page: .zero, image: page.size) == nil)
  }
}
