import AppKit
import Testing
@testable import ShellUI

/// The popover shell (#1197, design/look-2027/README.md, group 2).
@MainActor
struct PopoverShellTests {
  let window = CGRect(x: 0, y: 0, width: 1000, height: 700)

  func place(_ control: CGRect, _ sides: [PopoverPlacement.Side] = [.below, .above],
             size: CGSize = CGSize(width: 320, height: 200), lead: CGFloat = 26,
             flipped: Bool = true) -> PopoverPlacement {
    PopoverPlacement.place(size, at: control, in: window, sides: sides, lead: lead, flipped: flipped)
  }

  // MARK: Placement

  @Test func thePanelIsTenFromTheControlAndTheTailOnItsMiddle() {
    let control = CGRect(x: 400, y: 100, width: 28, height: 28)
    let below = place(control)
    #expect(below.body == CGRect(x: 388, y: 138, width: 320, height: 200))
    #expect(below.tail == PopoverTail(edge: .top, offset: 26))
    let above = place(control, [.above, .below])
    #expect(above.side == .below, "200 do not fit above a control at 100")
    let beside = place(control, [.trailing])
    #expect(beside.body.minX == 438 && beside.tail == PopoverTail(edge: .leading, offset: 26))
    let before = place(control, [.leading])
    #expect(before.body.maxX == 390 && before.tail.edge == .trailing)
  }

  @Test func theTailNeedsThirtyFourFromTheWindowsEdge() {
    let at34 = place(CGRect(x: 20, y: 100, width: 28, height: 28))
    #expect(at34.body.minX == 8 && at34.tail.offset == 26)
    // The lock at 25: the panel stays 8 inside, the tail 26 from the panel's edge, 9 beside the lock.
    let lock = place(CGRect(x: 18, y: 100, width: 14, height: 14))
    #expect(lock.body.minX == 8 && lock.tail.offset == 26)
    #expect(lock.body.minX + lock.tail.offset - 25 == 9)
    let right = place(CGRect(x: 960, y: 100, width: 28, height: 28))
    #expect(right.body.maxX == 992 && right.tail.offset == 320 - 26)
  }

  @Test func aLeadLongerThanThePanelStillEndsAtTheControl() {
    let far = place(CGRect(x: 400, y: 100, width: 28, height: 28), lead: 406)
    #expect(far.tail.offset == 320 - 26 && far.body.minX + far.tail.offset == 414)
  }

  @Test func aFlipKeepsTheTailOnTheControl() {
    let control = CGRect(x: 401, y: 600, width: 31, height: 28)
    let flipped = place(control)
    #expect(flipped.side == .above && flipped.tail.edge == .bottom)
    #expect(flipped.body.maxY == 590)
    #expect(flipped.body.minX + flipped.tail.offset == control.midX)
    let row = CGRect(x: 8, y: 300, width: 700, height: 34)
    let under = place(row, [.trailing, .below, .above])
    #expect(under.side == .below, "no 320 beside a row that ends at 708")
    #expect(under.body.minX + under.tail.offset == row.midX)
  }

  @Test func aPanelWithoutRoomTakesTheLargerSideAndScrolls() {
    let control = CGRect(x: 400, y: 300, width: 28, height: 28)
    let long = place(control, size: CGSize(width: 320, height: 900))
    #expect(long.side == .below)
    #expect(long.body.minY == 338 && long.body.maxY == 692, "8 from the window's edge")
    let beside = place(control, [.trailing], size: CGSize(width: 320, height: 900))
    #expect(beside.body.minY == 8 && beside.body.maxY == 692)
    #expect(beside.body.minY + beside.tail.offset == control.midY)
  }

  @Test func bothCoordinateSystemsGiveTheSamePicture() {
    for control in [CGRect(x: 60, y: 100, width: 30, height: 28), CGRect(x: 900, y: 640, width: 30, height: 28)] {
      for sides: [PopoverPlacement.Side] in [[.below, .above], [.trailing, .leading]] {
        func mirrored(_ rect: CGRect) -> CGRect {
          CGRect(x: rect.minX, y: 700 - rect.maxY, width: rect.width, height: rect.height)
        }
        let down = place(control, sides)
        let up = place(mirrored(control), sides, flipped: false)
        #expect(up.side == down.side && up.tail == down.tail)
        #expect(up.body == mirrored(down.body))
        let upTail = up.tail.frame(around: up.body, flipped: false)
        let downTail = mirrored(down.tail.frame(around: down.body, flipped: true))
        #expect(upTail == downTail)
      }
    }
  }

  // MARK: Surface

  @Test func panelAndTailAreOnePath() {
    let size = CGSize(width: 320, height: 200)
    for edge in [PopoverTail.Edge.top, .bottom, .leading, .trailing] {
      let tail = PopoverTail(edge: edge, offset: 100)
      let path = PopoverSurface.path(size: size, tail: tail)
      var starts = 0
      path.applyWithBlock { if $0.pointee.type == .moveToPoint { starts += 1 } }
      #expect(starts == 1, "\(edge): one outline")
      let box = path.boundingBoxOfPath
      let tip = tail.tip(size: size)
      let expected = CGRect(origin: .zero, size: size).union(CGRect(origin: tip, size: .zero))
      #expect(abs(box.minX - expected.minX) < 0.01 && abs(box.minY - expected.minY) < 0.01)
      #expect(abs(box.maxX - expected.maxX) < 0.01 && abs(box.maxY - expected.maxY) < 0.01)
    }
    #expect(PopoverSurface.path(size: size, tail: nil).boundingBoxOfPath.size == size)
  }

  /// At 26 the foot stands where the corner has begun to curve: the outline must not dip between them.
  @Test func theTailNearTheCornerLeavesNoNotch() {
    let size = CGSize(width: 320, height: 200)
    let path = PopoverSurface.path(size: size, tail: PopoverTail(edge: .top, offset: 26))
    func top(_ x: CGFloat) -> CGFloat {
      stride(from: -8, through: 20, by: 0.02).first { path.contains(CGPoint(x: x, y: $0)) } ?? 20
    }
    var last = top(6)
    for x in stride(from: 6.25, through: 26, by: 0.25) {
      let y = top(x)
      #expect(y <= last + 0.03, "the outline falls back at \(x)")
      last = y
    }
    #expect(top(15.5) - top(14.5) > -0.5, "no step wider than half a point at the foot")
  }

  @Test func theEdgeFollowsIncreaseContrast() {
    let before = ControlStyle.increaseContrast
    defer { ControlStyle.increaseContrast = before }
    let surface = PopoverSurface(in: CALayer(), castsShadow: true)
    ControlStyle.increaseContrast = { false }
    surface.update(size: CGSize(width: 100, height: 100), tail: nil, flavor: .light, scale: 2)
    #expect(surface.edge.lineWidth == 1, "half of it is masked: 0.5")
    #expect(surface.edge.strokeColor == ShellTokens.overlayEdge.light.cgColor)
    #expect(surface.fill.fillColor == RGBA.srgb(hex: 0xFAF9F5).cgColor)
    #expect(surface.shadows.map(\.shadowRadius) == [24, 5])
    ControlStyle.increaseContrast = { true }
    surface.update(size: CGSize(width: 100, height: 100), tail: nil, flavor: .dark, scale: 2)
    #expect(surface.edge.lineWidth == 2)
    #expect(surface.edge.strokeColor == ShellTokens.increasedContrastEdge.dark.cgColor)
    #expect(surface.fill.fillColor == RGBA.srgb(hex: 0x262927).cgColor)
    ControlStyle.increaseContrast = { false }
    NSWorkspace.shared.notificationCenter.post(
      name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    #expect(surface.edge.lineWidth == 1, "an open popover follows the setting")
    #expect(surface.edge.strokeColor == ShellTokens.overlayEdge.dark.cgColor)
  }

  // MARK: Motion

  @Test func opensFromTheTailAndFadesOnlyWithReduceMotion() throws {
    let view = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 200))
    view.wantsLayer = true
    PopoverMotion.open(view, from: CGPoint(x: 26, y: 200), reduceMotion: false)
    let layer = try #require(view.layer)
    let fade = try #require(layer.animation(forKey: PopoverMotion.fadeKey))
    let scale = try #require(layer.animation(forKey: PopoverMotion.scaleKey) as? CABasicAnimation)
    #expect(fade.duration == 0.18 && scale.duration == 0.18)
    let start = try #require(scale.fromValue as? NSValue).caTransform3DValue
    #expect(abs(start.m11 - 0.97) < 1e-9)
    // The tip stays where it is.
    let anchor = CGPoint(x: layer.bounds.width * layer.anchorPoint.x, y: layer.bounds.height * layer.anchorPoint.y)
    #expect(abs((26 - anchor.x) * start.m11 + start.m41 + anchor.x - 26) < 1e-6)
    #expect(abs((200 - anchor.y) * start.m22 + start.m42 + anchor.y - 200) < 1e-6)
    PopoverMotion.open(view, from: .zero, reduceMotion: true)
    #expect(layer.animation(forKey: PopoverMotion.scaleKey) == nil)
    #expect(layer.animation(forKey: PopoverMotion.fadeKey) != nil)
    #expect(PopoverMotion.closeDuration == 0.10)
  }

  // MARK: One at a time

  final class Owner {}
  @MainActor final class Counter { var count = 0 }

  @Test func theOpenPopoverSaysWhereItIs() {
    let window = NSWindow()
    window.isReleasedWhenClosed = false
    let a = Owner(), b = Owner(), view = NSView(frame: NSRect(x: 0, y: 0, width: 50, height: 50))
    let tail = PopoverTail(edge: .leading, offset: 20)
    let changes = Counter()
    let observer = NotificationCenter.default.addObserver(forName: OpenPopover.didChange, object: window, queue: nil) {
      _ in MainActor.assumeIsolated { changes.count += 1 }
    }
    defer { NotificationCenter.default.removeObserver(observer) }
    OpenPopover.willOpen(a, in: window) { OpenPopover.didClose(a) }
    #expect(OpenPopover.shape(in: window) == nil, "not in place yet")
    OpenPopover.didOpen(a, view: view) { tail }
    #expect(OpenPopover.shape(in: window)?.view === view && OpenPopover.shape(in: window)?.tail == tail)
    #expect(changes.count == 1)
    view.setFrameSize(NSSize(width: 50, height: 70))
    #expect(changes.count == 2, "it grew")
    OpenPopover.willOpen(b, in: window) {}
    #expect(OpenPopover.shape(in: window) == nil)
    OpenPopover.didOpen(b, view: NSView())
    OpenPopover.didClose(b)
    #expect(changes.count == 4 && OpenPopover.shape(in: window) == nil)
    view.setFrameSize(NSSize(width: 50, height: 90))
    #expect(changes.count == 4, "a closed one is not followed")
  }

  @Test func aSecondPopoverClosesTheFirstOfItsWindow() {
    let first = NSWindow(), second = NSWindow()
    first.isReleasedWhenClosed = false
    second.isReleasedWhenClosed = false
    let a = Owner(), b = Owner(), c = Owner()
    var closed: [String] = []
    OpenPopover.willOpen(a, in: first) { closed.append("a") }
    OpenPopover.willOpen(c, in: second) { closed.append("c") }
    #expect(closed.isEmpty, "another window has its own")
    OpenPopover.willOpen(b, in: first) { closed.append("b") }
    #expect(closed == ["a"])
    OpenPopover.didClose(a)
    #expect(OpenPopover.isOpen(in: first), "the first one's late close leaves the second alone")
    OpenPopover.didClose(b)
    OpenPopover.didClose(c)
    #expect(!OpenPopover.isOpen(in: first) && !OpenPopover.isOpen(in: second))
    OpenPopover.willOpen(a, in: first) { closed.append("a") }
    #expect(closed == ["a"])
    OpenPopover.didClose(a)
  }
}
