import AppKit
import Testing
@testable import ShellUI

/// Dragging the window from the top of a page (#114, BH-168): what the page still gets, and when the window moves.
@MainActor
struct PageTopDragTests {
  /// AppKit has no cursors before the app object is there: they compare unequal, and a test that makes one just ends.
  init() { _ = NSApplication.shared }

  private final class Log {
    var ended = 0
    var drags: [NSPoint] = []
  }

  private func event(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws -> NSEvent {
    try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: 0,
                                    windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
  }

  private func make(onPageTop: Bool = true) -> (PageTopDrag, Log) {
    let drag = PageTopDrag(), log = Log()
    drag.isPageTop = { _ in onPageTop }
    drag.cursor = { .arrow }
    drag.endPagePress = { _ in log.ended += 1 }
    drag.performDrag = { log.drags.append($0.locationInWindow) }
    return (drag, log)
  }

  @Test func aClickIsThePages() throws {
    let (drag, log) = make()
    #expect(try !drag.handle(event(.leftMouseDown, 100, 700)))
    _ = drag.handle(try event(.leftMouseDragged, 102, 701))
    #expect(try !drag.handle(event(.leftMouseUp, 102, 701)), "a hand that shakes still clicks")
    #expect(log.drags.isEmpty && log.ended == 0)
  }

  @Test func aDragMovesTheWindowFromThePressAndEndsThePagesPress() throws {
    let (drag, log) = make()
    _ = drag.handle(try event(.leftMouseDown, 100, 700))
    #expect(try drag.handle(event(.leftMouseDragged, 104, 700)))
    #expect(log.drags == [NSPoint(x: 100, y: 700)])
    #expect(log.ended == 1)
    #expect(try drag.handle(event(.leftMouseDragged, 150, 690)), "the page sees nothing of the drag")
    #expect(try drag.handle(event(.leftMouseUp, 150, 690)))
    #expect(log.drags.count == 1 && log.ended == 1)
  }

  /// The system can keep the release for itself; the next click is an ordinary one all the same.
  @Test func aLostReleaseDoesNotSwallowTheNextClick() throws {
    let (drag, _) = make()
    _ = drag.handle(try event(.leftMouseDown, 100, 700))
    _ = drag.handle(try event(.leftMouseDragged, 120, 700))
    #expect(try !drag.handle(event(.leftMouseDown, 100, 700)))
    #expect(try !drag.handle(event(.leftMouseUp, 100, 700)))
  }

  /// Text, a link, a handle or a hidden pointer: the press is the page's.
  @Test func onlyTheArrowDrags() throws {
    let clear = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { _ in true }
    let cursors = [NSCursor.iBeam, .pointingHand, .openHand, .resizeLeftRight, .crosshair,
                   NSCursor(image: clear, hotSpot: .zero)]
    var checked = 0
    defer { #expect(checked == cursors.count, "every cursor was tried") }
    for cursor in cursors {
      let (drag, log) = make()
      drag.cursor = { cursor }
      _ = drag.handle(try event(.leftMouseDown, 100, 700))
      #expect(try !drag.handle(event(.leftMouseDragged, 150, 700)))
      #expect(try !drag.handle(event(.leftMouseUp, 150, 700)))
      #expect(log.drags.isEmpty && log.ended == 0)
      checked += 1
    }
  }

  /// Pointer lock: the pointer stays in place and the page reads the deltas.
  @Test func aDragThatOnlyHasDeltasIsThePages() throws {
    func locked(_ type: CGEventType, dx: Double) throws -> NSEvent {
      let event = try #require(CGEvent(mouseEventSource: nil, mouseType: type,
                                       mouseCursorPosition: CGPoint(x: 100, y: 100), mouseButton: .left))
      event.setDoubleValueField(.mouseEventDeltaX, value: dx)
      return try #require(NSEvent(cgEvent: event))
    }
    let (drag, log) = make()
    #expect(try !drag.handle(locked(.leftMouseDown, dx: 0)))
    let moved = try locked(.leftMouseDragged, dx: 12)
    try #require(moved.deltaX == 12, "fixture")
    #expect(!drag.handle(moved))
    #expect(log.drags.isEmpty && log.ended == 0)
  }

  @Test func aDragFromElsewhereIsThePages() throws {
    let (drag, log) = make(onPageTop: false)
    _ = drag.handle(try event(.leftMouseDown, 100, 300))
    #expect(try !drag.handle(event(.leftMouseDragged, 200, 300)))
    #expect(try !drag.handle(event(.leftMouseUp, 200, 300)))
    #expect(log.drags.isEmpty && log.ended == 0)
  }

  @Test func theStripIsTheTopOfThePageWithoutItsScroller() {
    #expect(PageTopDrag.isInStrip(CGPoint(x: 0, y: 0), pageWidth: 800))
    #expect(PageTopDrag.isInStrip(CGPoint(x: 783, y: 23), pageWidth: 800))
    #expect(!PageTopDrag.isInStrip(CGPoint(x: 400, y: 24), pageWidth: 800))
    #expect(!PageTopDrag.isInStrip(CGPoint(x: 784, y: 5), pageWidth: 800))
    #expect(!PageTopDrag.isInStrip(CGPoint(x: 400, y: -1), pageWidth: 800))
  }
}
