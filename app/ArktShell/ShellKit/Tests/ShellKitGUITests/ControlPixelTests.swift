import AppKit
import XCTest
@testable import ShellUI

/// The shared controls as a display draws them (#1196): the text on the middle at 1x and 2x, the ring parallel to the
/// shape, nothing clipped, and Increase Contrast.
@MainActor
final class ControlPixelTests: XCTestCase {
  private final class ScaledWindow: NSWindow {
    var scale: CGFloat = 2
    override var backingScaleFactor: CGFloat { scale }
  }

  private var windows: [NSWindow] = []
  private let reduceMotion = ArchiveMotion.reduceMotion

  override func tearDown() async throws {
    windows.forEach { $0.close() }
    windows = []
    ControlStyle.increaseContrast = { false }
    ArchiveMotion.reduceMotion = reduceMotion
  }

  private func host(_ view: NSView, size: CGSize, scale: CGFloat = 2) -> NSWindow {
    let window = ScaledWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.borderless],
                              backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .aqua)
    window.scale = scale
    window.contentView?.addSubview(view)
    view.frame = CGRect(origin: CGPoint(x: 20, y: 20), size: size)
    view.viewDidChangeBackingProperties()
    view.needsLayout = true
    view.layoutSubtreeIfNeeded()
    windows.append(window)
    return window
  }

  /// The middle of the dark ink in the first `width` points of `layer`, from its top. Dark text only: the fill is pale.
  private func inkMiddle(_ layer: CALayer, first width: CGFloat, scale: CGFloat, flipped: Bool) throws -> CGFloat {
    let size = layer.bounds.size
    let pixels = (wide: Int(size.width * scale), high: Int(size.height * scale))
    let context = try XCTUnwrap(CGContext(data: nil, width: pixels.wide, height: pixels.high, bitsPerComponent: 8,
                                          bytesPerRow: pixels.wide * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(.white)
    context.fill(CGRect(x: 0, y: 0, width: pixels.wide, height: pixels.high))
    if flipped {
      context.translateBy(x: 0, y: CGFloat(pixels.high))
      context.scaleBy(x: scale, y: -scale)
    } else {
      context.scaleBy(x: scale, y: scale)
    }
    layer.render(in: context)
    let data = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
    let rows = (0..<pixels.high).filter { y in
      (0..<min(pixels.wide, Int(width * scale))).contains { data[(y * pixels.wide + $0) * 4] < 128 }
    }
    let first = try XCTUnwrap(rows.first, "no ink"), last = try XCTUnwrap(rows.last)
    return CGFloat(first + last + 1) / 2 / scale
  }

  func testTheTextOfEveryControlIsOnItsMiddle() throws {
    for scale in [1, 2] as [CGFloat] {
      for size in [ControlStyle.small, ControlStyle.normal] {
        for style in [ArchivePillButton.Style.neutral, .quiet, .plate] {
          let button = ArchivePillButton(style: style, title: "H", metrics: size)
          _ = host(button, size: button.intrinsicContentSize, scale: scale)
          let middle = try inkMiddle(XCTUnwrap(button.layer), first: 200, scale: scale, flipped: button.isFlipped)
          XCTAssertEqual(middle, size.height / 2, accuracy: 0.5 / scale, "\(style), \(size.height) at \(scale)x")
        }
        let picker = ShellPopUpButton(size: size)
        picker.addItem(withTitle: "H")
        _ = host(picker, size: picker.intrinsicContentSize, scale: scale)
        let middle = try inkMiddle(XCTUnwrap(picker.layer), first: size.padding + 9, scale: scale,
                                   flipped: picker.isFlipped)
        XCTAssertEqual(middle, size.height / 2, accuracy: 0.5 / scale, "picker, \(size.height) at \(scale)x")
      }
      let cap = KeyCapLayer()
      cap.show("H", at: .zero, fill: ShellTokens.controlFill1.resolve(.light),
               text: ShellTokens.primaryText.resolve(.light), edge: nil, scale: scale)
      let middle = try inkMiddle(cap, first: 100, scale: scale, flipped: true)
      XCTAssertEqual(middle, ControlStyle.keyCapHeight / 2, accuracy: 0.5 / scale, "key cap at \(scale)x")
    }
  }

  /// How far `path` reaches from the middle of `rect` toward its corner.
  private func reach(_ path: CGPath, in rect: CGRect, towards corner: CGPoint) -> CGFloat {
    let middle = CGPoint(x: corner.x - 20, y: corner.y - 20)
    var inside: CGFloat = 0, outside: CGFloat = 60
    for _ in 0..<40 {
      let half = (inside + outside) / 2
      if path.contains(CGPoint(x: middle.x + half, y: middle.y + half)) { inside = half } else { outside = half }
    }
    return inside * 2.0.squareRoot()
  }

  /// On the diagonal of a corner the ring is as far from the shape as on a straight side, within a pixel at 2x: with a
  /// circle around a continuous corner, or with the wrong radius, it is not.
  func testTheRingRunsParallelToTheShape() throws {
    for size in [ControlStyle.small, ControlStyle.normal, ControlStyle.large] {
      for gap in [ControlStyle.ringGap, ControlStyle.barRingGap] {
        let button = ShellIconButton(symbol: "xmark", label: "Close", size: size)
        button.ringGap = gap
        let frame = CGRect(x: 0, y: 0, width: 60, height: size.height)
        _ = host(button, size: frame.size)
        button.focusChanged(true)
        let ring = button.keyboardFocusRing
        ring.updateLayer()                               // the ring hides in a window that is not key
        XCTAssertEqual(ring.ring.lineWidth, 3)
        let line = try XCTUnwrap(ring.ring.path)
        var shift = CGAffineTransform(translationX: ring.frame.minX, y: ring.frame.minY)
        let around = try XCTUnwrap(line.copy(using: &shift))
        let corner = CGPoint(x: frame.maxX, y: frame.maxY)
        let shape = ControlStyle.path(in: frame, corner: size.corner)
        let distance = reach(around, in: frame, towards: corner) - reach(shape, in: frame, towards: corner)
        XCTAssertEqual(distance, gap + ControlStyle.ringWidth / 2, accuracy: 0.5, "\(size.height), gap \(gap)")
        XCTAssertEqual(around.boundingBox.maxX - frame.maxX, gap + ControlStyle.ringWidth / 2, accuracy: 0.01)
      }
    }
  }

  func testNothingClipsTheRing() {
    let button = ShellIconButton(symbol: "plus", label: "Add", size: .normal)
    _ = host(button, size: CGSize(width: 28, height: 28))
    let text = ArchivePillButton(style: .neutral, title: "Open")
    _ = host(text, size: text.intrinsicContentSize)
    for (view, ring) in [(button, button.keyboardFocusRing), (text, text.keyboardFocusRing)]
      as [(NSView, KeyboardFocusRingView)] {
      XCTAssertEqual(ring.frame, view.bounds.insetBy(dx: -5, dy: -5))
      XCTAssertFalse(view.clipsToBounds)
      XCTAssertEqual(view.layer?.masksToBounds, false)
    }
  }

  func testIncreaseContrastDrawsAnEdgeOnlyAroundAFill() throws {
    ControlStyle.increaseContrast = { true }
    let icon = ShellIconButton(symbol: "plus", label: "Add", size: .normal)
    _ = host(icon, size: CGSize(width: 28, height: 28))
    icon.restyle()
    let plate = try XCTUnwrap(icon.layer?.sublayers?.first)
    XCTAssertEqual(plate.borderWidth, 0, "no fill at rest, no edge")
    icon.isLit = true
    XCTAssertEqual(plate.borderWidth, 1)
    XCTAssertEqual(plate.borderColor, AlertTokens.increasedContrastEdge.resolve(.light).cgColor)
    let text = ArchivePillButton(style: .neutral, title: "Open")
    _ = host(text, size: text.intrinsicContentSize)
    XCTAssertEqual(text.layer?.sublayers?.first?.borderWidth, 1)
  }

  /// A host that sets the flavor keeps the button from following its appearance; the setting still reaches it.
  func testIncreaseContrastReachesAButtonWithItsHostsFlavor() throws {
    let icon = ShellIconButton(symbol: "plus", label: "Add", size: .normal)
    icon.iconFlavor = .dark
    icon.isLit = true
    _ = host(icon, size: CGSize(width: 28, height: 28))
    let plate = try XCTUnwrap(icon.layer?.sublayers?.first)
    XCTAssertEqual(plate.borderWidth, 0)
    ControlStyle.increaseContrast = { true }
    NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                                               object: nil)
    XCTAssertEqual(plate.borderWidth, 1)
    XCTAssertEqual(plate.borderColor, AlertTokens.increasedContrastEdge.resolve(.dark).cgColor)
  }

  /// White on a white page: the hairline is all that shows the button's shape.
  func testAButtonOverAPageHasAnEdge() throws {
    let split = SplitPaneCloseButton(frame: NSRect(x: 0, y: 0, width: 24, height: 24))
    let banner = SidebarBannerCloseButton(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
    for (button, edge) in [(split, ShellTokens.cardBorder), (banner, ShellTokens.overlayEdge)]
      as [(ShellIconButton, TokenPair)] {
      _ = host(button, size: button.frame.size)
      let fill = try XCTUnwrap(button.displayedFill).cgColor
      let plate = try XCTUnwrap(button.layer?.sublayers?.last { $0.backgroundColor == fill })
      XCTAssertEqual(plate.borderWidth, 0.5)
      XCTAssertEqual(plate.borderColor, edge.resolve(.light).cgColor)
    }
  }

  func testAPickerShowsThatItIsPressed() throws {
    for reduced in [true, false] {
      ArchiveMotion.reduceMotion = { reduced }
      let picker = ShellPopUpButton(size: .normal)
      picker.addItem(withTitle: "Ask")
      _ = host(picker, size: picker.intrinsicContentSize)
      let face = try XCTUnwrap(picker.layer?.sublayers?.first { $0 is PickerFace })
      XCTAssertEqual(picker.displayedFill, ShellTokens.controlFill1.resolve(.light))
      picker.highlight(true)
      XCTAssertEqual(picker.displayedFill, ShellTokens.controlFill3.resolve(.light))
      XCTAssertEqual(face.backgroundColor, ShellTokens.controlFill3.resolve(.light).cgColor)
      XCTAssertEqual(face.transform.m11, reduced ? 1 : ControlStyle.pressScale, accuracy: 0.001)
      picker.highlight(false)
      XCTAssertEqual(picker.displayedFill, ShellTokens.controlFill1.resolve(.light))
      XCTAssertEqual(face.transform.m11, 1, accuracy: 0.001)
    }
  }

  func testTheColourCountButtonHasTheSharedSteps() throws {
    for reduced in [true, false] {
      ArchiveMotion.reduceMotion = { reduced }
      let button = ThemeColourCountButton(frame: NSRect(x: 0, y: 0, width: 36, height: 24))
      _ = host(button, size: button.frame.size)
      button.update(colors: [.srgb(hex: 0x3366CC)], flavor: .dark, surface: .black(1), animated: false)
      let layer = try XCTUnwrap(button.layer)
      XCTAssertEqual(layer.backgroundColor, ShellTokens.controlFill1.resolve(.dark).cgColor)
      button.setHovering(true)
      XCTAssertEqual(layer.backgroundColor, ShellTokens.controlFill2.resolve(.dark).cgColor)
      button.setPressed(true)
      XCTAssertEqual(layer.backgroundColor, ShellTokens.controlFill3.resolve(.dark).cgColor)
      XCTAssertEqual(layer.transform.m11, reduced ? 1 : ControlStyle.pressScale, accuracy: 0.001)
      button.setPressed(false)
      button.setHovering(false)
      XCTAssertEqual(layer.backgroundColor, ShellTokens.controlFill1.resolve(.dark).cgColor)
      XCTAssertEqual(layer.transform.m11, 1, accuracy: 0.001)
    }
  }

  func testTheRenameFieldsPlateFollowsTheAppearance() throws {
    let field = SidebarRenameField(frame: NSRect(x: 8, y: 8, width: 120, height: 17))
    let holder = NSView(frame: NSRect(x: 0, y: 0, width: 140, height: 34))
    holder.wantsLayer = true
    holder.addSubview(field)
    _ = host(holder, size: holder.frame.size)
    field.needsLayout = true
    holder.layoutSubtreeIfNeeded()
    let plate = try XCTUnwrap(holder.layer?.sublayers?.first { $0 !== field.layer && $0.backgroundColor != nil })
    let light = plate.backgroundColor
    field.appearance = NSAppearance(named: .darkAqua)
    XCTAssertNotEqual(plate.backgroundColor, light, "without a layout")
  }

  func testReduceMotionKeepsTheGlyphsSize() throws {
    for reduced in [true, false] {
      let icon = ShellIconButton(symbol: "plus", label: "Add", size: .normal)
      icon.pressReducesMotion = { reduced }
      _ = host(icon, size: CGSize(width: 28, height: 28))
      icon.isHighlighted = true
      XCTAssertEqual(icon.displayedFill, ShellTokens.controlFill2.resolve(.light), "pressed shows at once")
      let glyph = try XCTUnwrap(icon.layer?.sublayers?.dropFirst().first)
      XCTAssertEqual(glyph.transform.m11, reduced ? 1 : ControlStyle.iconPressScale, accuracy: 0.001)
    }
  }

  /// The space before the swatch and after the label is the same, and the label is whole.
  func testLittleArktsOpenButtonHasEvenSides() throws {
    let bar = LittleArktTopBar(frame: NSRect(x: 0, y: 0, width: 480, height: 40))
    _ = host(bar, size: CGSize(width: 480, height: 40))
    bar.configure(host: "example.com", fullURL: "https://example.com/", secure: true, openLabel: "Open in H",
                  openHelp: "", accent: true, swatch: [.srgb(hex: 0xFF0000)])
    bar.layoutSubtreeIfNeeded()
    bar.updateLayer()
    let button = bar.openButton
    let rep = try XCTUnwrap(NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: Int(button.bounds.width * 2), pixelsHigh: 56, bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    rep.size = button.bounds.size
    // The text and swatch alone: the fill is the layer's.
    button.layer?.backgroundColor = nil
    button.cacheDisplay(in: button.bounds, to: rep)
    let columns = (0..<rep.pixelsWide).filter { x in
      (0..<56).contains { (rep.colorAt(x: x, y: $0)?.alphaComponent ?? 0) > 0.5 }
    }
    let first = CGFloat(try XCTUnwrap(columns.first)) / 2, last = CGFloat(try XCTUnwrap(columns.last) + 1) / 2
    XCTAssertEqual(first, ControlStyle.normal.padding, accuracy: 0.5)
    XCTAssertEqual(button.bounds.width - last, ControlStyle.normal.padding, accuracy: 1.5, "H keeps its side bearing")
  }
}
