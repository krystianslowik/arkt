import AppKit
import Motion
import QuartzCore

/// The Arkt mark with its motions Close and Press (`design/logo-motion/README.md`). Its frame is the mark's drawn part,
/// as `ArktMarkView`'s, which it shows whenever nothing moves. The moving ribbon reaches past the frame, by less than a
/// quarter of its width: keep that much free around it, and do not clip it.
///
/// Nothing runs between two motions: no display link, no Metal layer. A motion ends when the window closes or cannot be
/// seen. Without Metal the mark stays still.
@MainActor
final class ArktMarkMotionView: NSView {
  /// The room the ribbon is drawn in on each side, as a share of the mark's width.
  static let room: CGFloat = 0.25

  /// Whether a click on the mark plays Press.
  var playsPressOnClick = false
  var reduceMotion: @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
  /// Makes the ribbon for a texture of so many pixels.
  var makeRenderer: @MainActor (Int) async -> RibbonRenderer? = { side in
    await RibbonRenderer.makeParts(paintSide: side).flatMap { RibbonRenderer($0) }
  }
  var draw: @MainActor (RibbonRenderer, RibbonShape, RibbonRenderer.Placement, CAMetalLayer) -> RibbonRenderer.Outcome
    = { $0.draw($1, at: $2, in: $3) }
  /// The window server says this late, so tests give their own answer.
  var canBeSeen: @MainActor (NSWindow) -> Bool = { $0.occlusionState.contains(.visible) }
  /// Tests step the motion by hand.
  var drivesDisplayLink = true

  let stillView = ArktMarkView(frame: .zero)
  private(set) var player = ArktMarkPlayer()
  private(set) var renderer: RibbonRenderer?
  private(set) var ribbonLayer: CAMetalLayer?
  private var preparing: Task<Void, Never>?
  private var isUnavailable = false
  private var displayLink: CADisplayLink?
  private var lastTimestamp: CFTimeInterval?
  private var pressedAt: NSEvent?

  var isRunning: Bool { displayLink != nil }

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    clipsToBounds = false
    addSubview(stillView)
    hideFromAccessibility()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  // MARK: - Motions

  /// Close: the last fold drops shut. For a mark that appears.
  func playClose() {
    let reduced = reduceMotion()
    if !reduced { prepare() }
    player.close(ribbon: ribbon, reduced: reduced)
    run()
  }

  /// Press: the foot lifts and lies down again. May be asked for at any time.
  func playPress() {
    let reduced = reduceMotion()
    if !reduced { prepare() }
    player.press(ribbon: ribbon, reduced: reduced)
    run()
  }

  /// Back to the still mark at once.
  func stop() {
    player.stop()
    run()
  }

  private var ribbon: ArktMarkPlayer.Ribbon {
    renderer != nil ? .ready : isUnavailable ? .unavailable : .preparing
  }

  /// Makes the ribbon off the main thread, once.
  private func prepare() {
    guard renderer == nil, preparing == nil, !isUnavailable else { return }
    let side = Self.paintSide(markWidth: bounds.width, scale: window?.backingScaleFactor ?? 2), make = makeRenderer
    preparing = Task { [weak self] in
      let made = await make(side)
      guard let self, !Task.isCancelled else { return }
      self.preparing = nil
      self.renderer = made
      self.isUnavailable = made == nil
      self.step(by: 0)
    }
  }

  /// The paint is made once, so for a 2x display also when the window is on a 1x one now.
  static func paintSide(markWidth: CGFloat, scale: CGFloat) -> Int {
    let pixels = ArktMarkView.canvas * markWidth / ArktMarkView.drawnPart.width * max(2, scale)
    return Int(min(1_024, max(64, pixels.rounded(.up))))
  }

  // MARK: - Frames

  /// Moves on by `seconds` and shows the result.
  func step(by seconds: Double) {
    player.advance(by: seconds, ribbon: ribbon, reduced: reduceMotion())
    run()
  }

  /// Shows the player's state, and keeps the display link only while there is something to show.
  private func run() {
    show()
    if player.isPlaying, drivesDisplayLink, window != nil {
      guard displayLink == nil else { return }
      let link = displayLink(target: self, selector: #selector(tick(_:)))
      link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
      link.add(to: .main, forMode: .common)
      MainThreadMotion.track(link)
      displayLink = link
      lastTimestamp = nil
    } else {
      displayLink?.invalidate()
      displayLink = nil
    }
  }

  @objc private func tick(_ link: CADisplayLink) {
    let signpost = ShellSignposts.signposter.beginInterval("mark.frame")
    defer { ShellSignposts.signposter.endInterval("mark.frame", signpost) }
    let now = link.targetTimestamp
    // A long frame, as while the window opens, slows the motion instead of skipping a part of it.
    let step = min(0.05, max(0, now - (lastTimestamp ?? now)))
    lastTimestamp = now
    self.step(by: step)
  }

  private func show() {
    CATransaction.begin()
    defer { CATransaction.commit() }
    CATransaction.setDisableActions(true)
    if let renderer, let shape = player.shape(renderer.motion) {
      let layer = ribbonLayer ?? addRibbonLayer(renderer)
      layer.opacity = Float(player.opacity.ribbon)
      let scale = window?.backingScaleFactor ?? 2
      layer.contentsScale = scale
      layer.frame = ribbonFrame
      let pixels = CGSize(width: (ribbonFrame.width * scale).rounded(), height: (ribbonFrame.height * scale).rounded())
      if layer.drawableSize != pixels { layer.drawableSize = pixels }
      switch draw(renderer, shape, Self.placement(markWidth: bounds.width, scale: scale), layer) {
      case .drawn: break
      case .busy: ShellSignposts.signposter.emitEvent("mark.busy")   // a frame left out; counted in a trace
      case .failed:
        player.stop()                                  // the still mark, and no second try in this motion
        removeRibbonLayer()
      }
    } else {
      removeRibbonLayer()
    }
    stillView.alphaValue = player.opacity.mark
  }

  private func removeRibbonLayer() {
    guard let layer = ribbonLayer else { return }
    layer.removeFromSuperlayer()
    ribbonLayer = nil
    renderer?.endMotion()
  }

  private var ribbonFrame: CGRect { bounds.insetBy(dx: -bounds.width * Self.room, dy: -bounds.width * Self.room) }

  /// Where the mark's grid lies in the ribbon's layer, in pixels from its top left.
  static func placement(markWidth: CGFloat, scale: CGFloat) -> RibbonRenderer.Placement {
    let unit = markWidth / ArktMarkView.drawnPart.width, room = markWidth * Self.room
    return .init(scale: unit * scale, origin: SIMD2((room - ArktMarkView.drawnPart.minX * unit) * scale,
                                                   (room - ArktMarkView.drawnPart.minY * unit) * scale))
  }

  private func addRibbonLayer(_ renderer: RibbonRenderer) -> CAMetalLayer {
    let ribbon = CAMetalLayer()
    ribbon.device = renderer.device
    ribbon.pixelFormat = RibbonRenderer.format
    ribbon.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
    ribbon.isOpaque = false
    ribbon.presentsWithTransaction = true
    ribbon.zPosition = -1                              // the still mark fades in over it
    layer?.addSublayer(ribbon)
    ribbonLayer = ribbon
    return ribbon
  }

  override func layout() {
    super.layout()
    stillView.frame = bounds
  }

  // MARK: - Out of sight

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    super.viewWillMove(toWindow: newWindow)
    let center = NotificationCenter.default
    for name in [NSWindow.willCloseNotification, NSWindow.didChangeOcclusionStateNotification] {
      if let window { center.removeObserver(self, name: name, object: window) }
      guard let newWindow else { continue }
      center.addObserver(self, selector: #selector(windowChanged(_:)), name: name, object: newWindow)
    }
    if newWindow == nil { stop() }
  }

  @objc private func windowChanged(_ notification: Notification) {
    let isClosing = notification.name == NSWindow.willCloseNotification
    if isClosing || window.map(canBeSeen) != true { stop() }
  }

  override func viewDidHide() {
    super.viewDidHide()
    stop()
  }

  // MARK: - Clicks

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard playsPressOnClick, !isHidden, frame.contains(point) else { return nil }
    return self
  }

  /// A drag that starts on the mark moves the window, as on the background around it.
  override var mouseDownCanMoveWindow: Bool { false }

  override func mouseDown(with event: NSEvent) { pressedAt = event }

  override func mouseDragged(with event: NSEvent) {
    guard let start = pressedAt, window?.isMovableByWindowBackground == true else { return }
    let way = CGVector(dx: event.locationInWindow.x - start.locationInWindow.x,
                       dy: event.locationInWindow.y - start.locationInWindow.y)
    guard hypot(way.dx, way.dy) > 3 else { return }
    pressedAt = nil
    window?.performDrag(with: start)
  }

  override func mouseUp(with event: NSEvent) {
    guard pressedAt != nil else { return }
    pressedAt = nil
    if bounds.contains(convert(event.locationInWindow, from: nil)) { playPress() }
  }
}
