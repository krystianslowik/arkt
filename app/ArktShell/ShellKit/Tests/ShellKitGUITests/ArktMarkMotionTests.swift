import AppKit
import Metal
import XCTest
@testable import ShellUI

/// The mark's motions in a window (`design/about/README.md`, "Motion"), stepped by hand; and the ribbon's pixels.
@MainActor
final class ArktMarkMotionTests: XCTestCase {
  private var window: NSWindow!
  private var mark: ArktMarkMotionView!
  private var about: AboutWindowController!
  private static let frame = NSRect(x: 60, y: 60, width: 176, height: 167)

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 296, height: 287), styleMask: [.titled, .closable],
                      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    mark = ArktMarkMotionView(frame: Self.frame)
    mark.drivesDisplayLink = false
    mark.reduceMotion = { false }
    mark.canBeSeen = { _ in true }
    window.contentView?.addSubview(mark)
    window.orderFront(nil)
  }

  override func tearDown() async throws {
    about?.close()
    about = nil
    window.close()
    window = nil
    mark = nil
  }

  private func renderer() async throws -> RibbonRenderer {
    guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal here") }
    let parts = await RibbonRenderer.makeParts(paintSide: 491)
    return try XCTUnwrap(RibbonRenderer(try XCTUnwrap(parts)))
  }

  /// Gives the view its ribbon and waits until it has it.
  private func makeReady(_ mark: ArktMarkMotionView) async throws {
    let made = try await renderer()
    mark.makeRenderer = { _ in made }
    mark.playPress()
    for _ in 0..<1_000 where mark.renderer == nil { await Task.yield() }
    XCTAssertNotNil(mark.renderer)
    mark.stop()
  }

  private func finish(_ mark: ArktMarkMotionView) -> Int {
    var frames = 0
    while mark.player.isPlaying, frames < 500 {
      mark.step(by: 1.0 / 120)
      frames += 1
    }
    return frames
  }

  private func click(_ mark: ArktMarkMotionView, at point: NSPoint) throws {
    let window = try XCTUnwrap(mark.window), place = mark.convert(point, to: nil)
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: place, modifierFlags: [], timestamp: 0,
                                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                   clickCount: 1, pressure: 1))
      if type == .leftMouseDown { mark.mouseDown(with: event) } else { mark.mouseUp(with: event) }
    }
  }

  // MARK: - The view

  func testCloseShowsTheRibbonAndLeavesOnlyTheStillMark() async throws {
    try await makeReady(mark)
    XCTAssertNil(mark.ribbonLayer)
    mark.playClose()
    XCTAssertEqual(mark.stillView.alphaValue, 0)
    for _ in 0..<24 { mark.step(by: 1.0 / 120) }
    XCTAssertEqual(mark.ribbonLayer?.opacity, 1)
    XCTAssertEqual(mark.ribbonLayer?.frame, NSRect(x: -44, y: -44, width: 264, height: 255))
    XCTAssertEqual(finish(mark), 36)
    XCTAssertNil(mark.ribbonLayer, "no layer between two motions")
    XCTAssertEqual(mark.stillView.alphaValue, 1)
  }

  func testAClickPlaysPressOnlyWhereItIsAskedFor() async throws {
    try await makeReady(mark)
    XCTAssertNil(mark.hitTest(NSPoint(x: 100, y: 100)), "a mark that does not answer lets clicks through")
    mark.playsPressOnClick = true
    XCTAssertTrue(mark.hitTest(NSPoint(x: 100, y: 100)) === mark)
    XCTAssertNil(mark.hitTest(NSPoint(x: 40, y: 100)), "the room around it is not part of it")
    try click(mark, at: NSPoint(x: 80, y: 80))
    XCTAssertEqual(mark.player.phase, .pressing(0, from: .zero))
    XCTAssertEqual(finish(mark), 72)
  }

  func testReduceMotionNeverMakesARibbon() async throws {
    var asked = 0
    mark.makeRenderer = { _ in asked += 1; return nil }
    mark.reduceMotion = { true }
    mark.playClose()
    mark.step(by: 0.1)
    XCTAssertGreaterThan(mark.stillView.alphaValue, 0)
    XCTAssertLessThan(mark.stillView.alphaValue, 1)
    XCTAssertNil(mark.ribbonLayer)
    _ = finish(mark)
    mark.playPress()
    mark.step(by: ArktMarkPlayer.dim / 2)
    XCTAssertEqual(mark.stillView.alphaValue, 0.78, accuracy: 0.001)
    _ = finish(mark)
    XCTAssertEqual(mark.stillView.alphaValue, 1)
    for _ in 0..<50 { await Task.yield() }
    XCTAssertEqual(asked, 0)
  }

  func testWithoutMetalTheMarkIsStill() async throws {
    mark.makeRenderer = { _ in nil }
    mark.playClose()
    for _ in 0..<1_000 where mark.player.isPlaying { await Task.yield() }
    XCTAssertEqual(mark.player.phase, .still)
    XCTAssertEqual(mark.stillView.alphaValue, 1)
    mark.playPress()
    XCTAssertFalse(mark.player.isPlaying)
  }

  /// A frame that cannot be drawn may have cost a second of waiting: the motion ends there.
  func testTheFirstFailedFrameEndsTheMotion() async throws {
    try await makeReady(mark)
    var asked = 0
    mark.draw = { renderer, shape, place, layer in
      asked += 1
      return asked < 4 ? renderer.draw(shape, at: place, in: layer) : .failed
    }
    mark.drivesDisplayLink = true
    mark.playClose()
    mark.playPress()
    mark.step(by: 0.1)
    XCTAssertEqual(mark.player.phase, .closing(0.1))
    XCTAssertTrue(mark.player.pressWaits)
    mark.step(by: 0.1)
    XCTAssertEqual(mark.player.phase, .still)
    XCTAssertFalse(mark.player.pressWaits)
    XCTAssertFalse(mark.isRunning)
    XCTAssertNil(mark.ribbonLayer)
    XCTAssertEqual(mark.stillView.alphaValue, 1)
    mark.step(by: 0.1)
    XCTAssertEqual(asked, 4, "no other try")
  }

  /// With no picture free the frame is left out, and the motion goes on without waiting.
  func testAScreenThatIsBehindLeavesFramesOut() async throws {
    try await makeReady(mark)
    var outcomes: [RibbonRenderer.Outcome] = []
    mark.draw = { renderer, shape, place, layer in
      if outcomes.count == 1 { for _ in 1..<layer.maximumDrawableCount { renderer.pictures.handOver() } }
      outcomes.append(renderer.draw(shape, at: place, in: layer))
      return outcomes[outcomes.count - 1]
    }
    mark.playClose()
    mark.step(by: 0.1)
    XCTAssertEqual(outcomes, [.drawn, .busy])
    XCTAssertEqual(mark.player.phase, .closing(0.1))
    XCTAssertEqual(mark.ribbonLayer?.opacity, 1, "the last picture stays")
    _ = finish(mark)
    XCTAssertEqual(mark.stillView.alphaValue, 1)
    let renderer = try XCTUnwrap(mark.renderer)
    XCTAssertFalse(renderer.pictures.isFull(of: 2), "the next motion starts with every picture free")
  }

  /// The paint is made once: opened first on a 1x display, it is not soft on a 2x one later.
  func testThePaintIsMadeForAtLeastTwoPixelsAPoint() {
    let side = ArktMarkMotionView.paintSide(markWidth: 176, scale: 2)
    XCTAssertGreaterThanOrEqual(side, 2 * 176)
    XCTAssertEqual(ArktMarkMotionView.paintSide(markWidth: 176, scale: 1), side)
    XCTAssertGreaterThan(ArktMarkMotionView.paintSide(markWidth: 176, scale: 3), side)
  }

  func testTheDisplayLinkRunsOnlyDuringAMotion() async throws {
    try await makeReady(mark)
    mark.drivesDisplayLink = true
    XCTAssertFalse(mark.isRunning)
    mark.playPress()
    XCTAssertTrue(mark.isRunning)
    _ = finish(mark)
    XCTAssertFalse(mark.isRunning)

    for end in ["hidden", "removed", "closed"] {
      mark.playClose()
      XCTAssertTrue(mark.isRunning, end)
      switch end {
      case "hidden":
        mark.isHidden = true
        mark.isHidden = false
      case "removed":
        mark.removeFromSuperview()
        window.contentView?.addSubview(mark)
      default: window.close()
      }
      XCTAssertFalse(mark.isRunning, end)
      XCTAssertEqual(mark.player.phase, .still, end)
      XCTAssertNil(mark.ribbonLayer, end)
    }
  }

  func testACoveredWindowStopsTheMotion() async throws {
    try await makeReady(mark)
    let changed = Notification(name: NSWindow.didChangeOcclusionStateNotification, object: window)
    mark.playClose()
    NotificationCenter.default.post(changed)
    XCTAssertEqual(mark.player.phase, .closing(0), "still in sight")
    mark.canBeSeen = { _ in false }
    NotificationCenter.default.post(changed)
    XCTAssertEqual(mark.player.phase, .still)
  }

  func testNothingAroundTheMarkCutsItOff() async throws {
    try await makeReady(mark)
    mark.playClose()
    mark.step(by: 0.1)
    var layer = try XCTUnwrap(mark.ribbonLayer) as CALayer
    while let parent = layer.superlayer, parent !== window.contentView?.layer {
      XCTAssertFalse(parent.masksToBounds)
      layer = parent
    }
  }

  // MARK: - The About window

  private func openAbout() {
    about = AboutWindowController(info: .example, canOpenWebsite: { true }, openWebsite: { _ in })
    about.content.markView.drivesDisplayLink = false
    about.content.markView.reduceMotion = { false }
    about.content.markView.canBeSeen = { _ in true }
  }

  func testAboutPlaysCloseWhenItOpensAndNotWhenItComesToTheFront() async throws {
    openAbout()
    let mark = about.content.markView
    try await makeReady(mark)
    about.show()
    XCTAssertEqual(mark.player.phase, .closing(0))
    _ = finish(mark)
    about.show()
    XCTAssertEqual(mark.player.phase, .still, "already open")
    about.close()
    about.show()
    XCTAssertEqual(mark.player.phase, .closing(0), "opened again")
    about.close()
    XCTAssertEqual(mark.player.phase, .still)
  }

  func testAboutPlaysPressOnceAfterClicksDuringClose() async throws {
    openAbout()
    let view = about.content, mark = view.markView
    try await makeReady(mark)
    about.show()
    mark.step(by: 0.2)
    let middle = NSPoint(x: mark.bounds.midX, y: mark.bounds.midY)
    XCTAssertTrue(view.hitTest(mark.convert(middle, to: view.superview)) === mark)
    try click(mark, at: middle)
    try click(mark, at: middle)
    XCTAssertTrue(mark.player.pressWaits)
    XCTAssertEqual(mark.player.phase, .closing(0.2))
    XCTAssertEqual(Double(finish(mark)), (0.3 + 0.6) * 120, accuracy: 2)
  }

  /// The room the ribbon needs is inside the window, with the mark on either side.
  func testTheRibbonsRoomIsInsideTheAboutWindow() {
    openAbout()
    for direction in [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
      about.content.userInterfaceLayoutDirection = direction
      about.content.needsLayout = true
      about.content.layoutSubtreeIfNeeded()
      let frame = about.content.markView.frame, room = frame.width * ArktMarkMotionView.room
      XCTAssertTrue(about.content.bounds.contains(frame.insetBy(dx: -room, dy: -room)))
    }
  }

  // MARK: - The pixels

  private struct Picture {
    let width, height: Int
    let bytes: [UInt8]
    func alpha(_ x: Int, _ y: Int) -> UInt8 { bytes[(y * width + x) * 4 + 3] }
  }

  private func draw(_ shape: RibbonShape, with renderer: RibbonRenderer) throws -> Picture {
    let width = 528, height = 510
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RibbonRenderer.format, width: width,
                                                              height: height, mipmapped: false)
    descriptor.usage = [.renderTarget, .shaderRead]
    descriptor.storageMode = .shared
    let target = try XCTUnwrap(renderer.device.makeTexture(descriptor: descriptor))
    let place = ArktMarkMotionView.placement(markWidth: 176, scale: 2)
    let commands = try XCTUnwrap(renderer.encode(shape, at: place, into: target))
    commands.commit()
    commands.waitUntilCompleted()
    XCTAssertEqual(commands.status, .completed)
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    target.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
    return Picture(width: width, height: height, bytes: bytes)
  }

  /// No frame of either motion touches the edge of the ribbon's layer.
  func testNoFrameIsCutOff() async throws {
    let renderer = try await renderer(), motion = renderer.motion
    var shapes = stride(from: 0.0, through: LogoMotion.Close.end, by: 1.0 / 60).map { motion.close(at: $0) }
    // A press while another is at its highest reaches farthest.
    let high = LogoMotion.pressState(at: 0.13)
    for from in [.zero, high] {
      shapes += stride(from: 0.0, through: LogoMotion.Press.end, by: 1.0 / 60)
        .map { motion.press(LogoMotion.pressState(at: $0, from: from)) }
    }
    var least = Int.max
    for shape in shapes {
      let picture = try draw(shape, with: renderer)
      var free = 0
      let edge = { (inset: Int) -> Bool in
        let right = picture.width - 1 - inset, bottom = picture.height - 1 - inset
        let across = (0..<picture.width).contains { picture.alpha($0, inset) > 0 || picture.alpha($0, bottom) > 0 }
        let down = (0..<picture.height).contains { picture.alpha(inset, $0) > 0 || picture.alpha(right, $0) > 0 }
        return across || down
      }
      while free < 200, !edge(free) { free += 1 }
      least = min(least, free)
    }
    print("mark.room leastFreePixels=\(least) of 88")
    XCTAssertGreaterThan(least, 0)
  }

  /// At the end of a motion the ribbon is the still mark, so the change between them is not seen.
  func testTheRibbonAtRestLooksLikeTheStillMark() async throws {
    let renderer = try await renderer()
    let ribbon = try draw(renderer.motion.close(at: LogoMotion.Close.end), with: renderer)
    let still = try XCTUnwrap(NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: ribbon.width, pixelsHigh: ribbon.height, bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: ribbon.width * 4, bitsPerPixel: 32)?
      .retagging(with: .sRGB))
    NSGraphicsContext.saveGraphicsState()
    let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: still))
    NSGraphicsContext.current = context
    context.cgContext.scaleBy(x: 2, y: 2)
    context.cgContext.translateBy(x: 44, y: 44)
    let view = ArktMarkView(frame: NSRect(x: 0, y: 0, width: 176, height: 167))
    view.draw(view.bounds)
    NSGraphicsContext.restoreGraphicsState()
    let pixels = try XCTUnwrap(still.bitmapData)
    var sum = 0, count = 0, far = 0
    for index in 0..<ribbon.width * ribbon.height {
      let i = index * 4
      guard ribbon.bytes[i + 3] > 0 || pixels[i + 3] > 0 else { continue }
      let differences = [(0, 2), (1, 1), (2, 0), (3, 3)]
        .map { abs(Int(ribbon.bytes[i + $0.0]) - Int(pixels[i + $0.1])) }
      let largest = differences.max() ?? 0
      sum += largest
      count += 1
      if largest > 48 { far += 1 }
    }
    let mean = Double(sum) / Double(count), share = Double(far) / Double(count)
    print(String(format: "mark.rest meanDifference=%.2f farShare=%.4f", mean, share))
    XCTAssertLessThan(mean, 6)
    XCTAssertLessThan(share, 0.02)
  }

  // MARK: - Speed

  private func cost(ofFrame frame: Int, with renderer: RibbonRenderer) throws -> Double {
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RibbonRenderer.format, width: 528,
                                                              height: 510, mipmapped: false)
    descriptor.usage = .renderTarget
    let target = try XCTUnwrap(renderer.device.makeTexture(descriptor: descriptor))
    let time = Double(frame % 60) / 120, place = ArktMarkMotionView.placement(markWidth: 176, scale: 2)
    let clock = ThreadCPU(), start = clock.seconds
    let shape = frame < 60 ? renderer.motion.close(at: time) : renderer.motion.press(LogoMotion.pressState(at: time))
    let commands = try XCTUnwrap(renderer.encode(shape, at: place, into: target))
    commands.commit()
    let seconds = clock.seconds - start
    commands.waitUntilCompleted()
    return seconds
  }

  /// Main-thread time to lay out and encode a frame, and the GPU's time for it, against one 120 Hz frame.
  func testAFrameCostsAFractionOfTheBudget() async throws {
    let renderer = try await renderer()
    var costs = try (0..<120).map { try cost(ofFrame: $0, with: renderer) }
    costs.sort()
    let gpu = renderer.gpuTimes.samples.sorted()
    print(String(format: "mark.frame cpuMedianMs=%.3f cpuP95Ms=%.3f gpuMedianMs=%.3f gpuMaxMs=%.3f", costs[60] * 1000,
                 costs[114] * 1000, gpu.isEmpty ? 0 : gpu[gpu.count / 2], gpu.last ?? 0))
    PacingEnvironment.checkCPUGate("mark.frame", [
      .init(label: "encode-p95", seconds: costs[114], budget: 0.004, failure: "a frame takes half of a 120 Hz frame"),
    ], gate: Self.self, in: self)
  }
}

/// This thread's own CPU time, which other work on the Mac does not add to.
private struct ThreadCPU {
  var seconds: Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9 }
}
