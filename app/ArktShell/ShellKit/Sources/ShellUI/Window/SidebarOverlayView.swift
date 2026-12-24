import AppKit
import Motion

/// Hosts the sidebar column above the content card (#102).
///
/// Docked (`isDocked`, the sidebar is shown) it is the plain column at the window's left edge: no backdrop, corner,
/// border or shadow, and the Space theme behind it is the root's own. Undocked (Cmd-S or the edge drag hid the
/// sidebar, BH-001 and BH-002) it is a floating card inset from the window's edges with its own copy of the Space theme,
/// hidden until the pointer reaches the window's left edge (BH-004, GS-018). Then it slides out over the page on a
/// spring and slides back once the pointer leaves it.
///
/// Motion is transform and opacity on this view's layer only (`SidebarRevealMotion`): the frame is set at rest, never
/// per frame, so a reveal does no layout, display or tracking-area work. The spring is interruptible: turning around
/// mid-flight starts the new spring from the presented offset and velocity. Reduce Motion fades in place instead of
/// sliding. Each reveal and conceal is measured by a `FramePacer` (`lastPacing`, the frame-time gate).
///
/// A sidebar that was hidden before the window first showed it has no images yet, and drawing them in the reveal's
/// first frame held it back by 25 to 32 ms (#780). `drawAhead` draws it once during the wait at the edge.
///
/// Delay and dismissal are PARITY(NEEDS-RUNTIME-CHECK RT-10): Arc's rules are unknown (BH-004).
@MainActor
public final class SidebarOverlayView: NSView {
  /// How long the pointer rests at the edge before the overlay comes out, so a pointer passing by (or reaching for
  /// the window's resize edge) does not flash it. PARITY(NEEDS-RUNTIME-CHECK RT-10).
  public static let defaultRevealDelay: Duration = .milliseconds(100)
  /// How long the pointer may be outside before the overlay goes back, so a quick overshoot does not dismiss it.
  /// PARITY(NEEDS-RUNTIME-CHECK RT-10).
  public static let defaultConcealDelay: Duration = .milliseconds(250)

  /// How soon drawing ahead looks again after it found something going on.
  static let drawAheadPause: Duration = .milliseconds(5)
  /// A key pressed this recently counts as typing.
  static let typingPause: TimeInterval = 0.5

  public let sidebar: SidebarContainerView
  /// Clips the backdrop and the sidebar to the overlay's rounded corners and draws its hairline border.
  let clip = NSView(frame: .zero)
  /// The Space theme behind the overlay; the root's theme background mirrors into it.
  let backdrop = ThemeBackgroundView(frame: .zero)

  /// The sidebar is shown (docked) rather than hidden. Docking or undocking is instant: Cmd-S is a keyboard action.
  public var isDocked = true {
    didSet {
      guard isDocked != oldValue else { return }
      settle(revealed: false)
      applyChrome()
    }
  }
  /// The overlay is out, or heading out.
  public private(set) var isRevealed = false
  /// Something anchored to the revealed sidebar is open (the Edit Pin popover, #363): the pointer leaving does not
  /// take the overlay away. Letting go checks again, so an abandoned overlay then goes back as usual.
  public var isHeldOpen = false {
    didSet { if oldValue, !isHeldOpen { pointerLeft() } }
  }
  public var isAnimating: Bool { driver.isRunning }
  /// Pacing of the last finished reveal or conceal.
  public private(set) var lastPacing: FrameStats?
  /// What the overlay presents, on every frame and when docking (no slide, opaque): its layer translation along x and
  /// its opacity (0 while concealed). The root draws the traffic lights with it (#807).
  public var onPresent: (@MainActor (_ slide: CGFloat, _ alpha: CGFloat) -> Void)?
  /// Test hook: a reveal (true) or conceal (false) came to rest.
  @_spi(Smoke) public var onSettleForTesting: (@MainActor (Bool) -> Void)?

  var revealDelay = SidebarOverlayView.defaultRevealDelay
  var concealDelay = SidebarOverlayView.defaultConcealDelay
  /// Whether the pointer is over the overlay right now (a conceal waits while it is).
  lazy var pointerIsInside: @MainActor () -> Bool = { [weak self] in
    guard let self, let window = self.window else { return false }
    let point = self.convert(window.mouseLocationOutsideOfEventStream, from: nil)
    return self.bounds.contains(point)
  }
  /// A mouse button is down: a drag out of the overlay (a tab to the page) or the edge drag that hid it.
  var mouseButtonsDown: @MainActor () -> Bool = { NSEvent.pressedMouseButtons != 0 }
  /// Takes every wait of the overlay; tests step it by hand.
  var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
  /// Input that arrived but is not handled yet.
  var hasQueuedInput: @MainActor () -> Bool = {
    NSApp.nextEvent(matching: SpaceDrawAhead.input, until: .distantPast, inMode: .default, dequeue: false) != nil
  }
  /// Someone types or something moves: drawing ahead would hold it up.
  var isBusy: @MainActor () -> Bool = {
    MainThreadMotion.isRunning || CGEventSource.secondsSinceLastEventType(
      .combinedSessionState, eventType: .keyDown) < SidebarOverlayView.typingPause
  }
  /// Tests: force the Reduce Motion variant on (true) or off (false); nil follows the system setting.
  var reduceMotionForTesting: Bool?

  /// The spring drives `offset` in points. Reduce Motion is the fade variant below, not the driver's jump.
  private lazy var driver = SpringDriver(reduceMotion: { false })
  let pacer = FramePacer()
  private var pacerSession = 0
  /// Points from the resting place: 0 revealed, `concealedOffset` fully off the window.
  private var offset: CGFloat = 0
  private var pending: Task<Void, Never>?
  private var pendingDraw: Task<Void, Never>?
  /// This window drew the sidebar at least once, docked, revealed or ahead. Drawn once, not up to date: rows that
  /// change under a hidden sidebar are drawn by the next reveal.
  private(set) var wasDrawn = false
  /// Inside `drawAhead`: not hidden, but not shown either.
  private(set) var isDrawingAhead = false
  private var exitArea: NSTrackingArea?

  public init(sidebar: SidebarContainerView) {
    self.sidebar = sidebar
    super.init(frame: .zero)
    wantsLayer = true
    clip.wantsLayer = true
    backdrop.isHidden = true
    for view in [backdrop, sidebar] {
      view.autoresizingMask = []
      clip.addSubview(view)
    }
    clip.autoresizingMask = []
    addSubview(clip)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  public override var isFlipped: Bool { true }
  public override var wantsUpdateLayer: Bool { true }

  var offsetForTesting: CGFloat { offset }
  /// The scheduled reveal or conceal, if any: tests await it instead of sleeping.
  var pendingForTesting: Task<Void, Never>? { pending }
  /// The scheduled drawing ahead, if any.
  var pendingDrawForTesting: Task<Void, Never>? { pendingDraw }
  /// Test hook: called with the offset on every spring frame.
  var onFrameForTesting: (@MainActor (CGFloat) -> Void)?

  private var reducesMotion: Bool {
    reduceMotionForTesting ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
  }

  private var concealedOffset: CGFloat { SidebarRevealMotion.concealedOffset(overlayFrame: frame) }

  // MARK: Layout

  public override func layout() {
    super.layout()
    clip.frame = bounds
    backdrop.frame = clip.bounds
    sidebar.frame = clip.bounds
    layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: cornerRadius, cornerHeight: cornerRadius,
                               transform: nil)
    // A concealed overlay stays fully off the window whatever its new size.
    if !isDocked, !isRevealed, !driver.isRunning { offset = concealedOffset }
    present()
  }

  public override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    needsLayout = true
  }

  private var cornerRadius: CGFloat { isDocked ? 0 : ShellMetrics.standard.cardCornerRadius }

  public override func updateLayer() {
    if !isHiddenOrHasHiddenAncestor { wasDrawn = true }
    applyChrome()
  }

  public override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }

  /// Docked: nothing of its own. Undocked: backdrop, rounded clip, hairline border (the card's) and a shadow.
  private func applyChrome() {
    guard let layer, let clipLayer = clip.layer else { return }
    let flavor = ThemeFlavor(appearance: effectiveAppearance)
    let floating = !isDocked
    backdrop.isHidden = !floating
    clipLayer.cornerRadius = cornerRadius
    clipLayer.cornerCurve = .continuous
    clipLayer.masksToBounds = floating
    clipLayer.borderWidth = floating ? 1 / max(window?.backingScaleFactor ?? 2, 1) : 0
    clipLayer.borderColor = ShellTokens.cardBorder.resolve(flavor).cgColor
    layer.shadowOpacity = floating ? 1 : 0
    layer.shadowColor = ShellTokens.sidebarOverlayLiftShadow.color.resolve(flavor).cgColor
    layer.shadowRadius = ShellTokens.sidebarOverlayLiftShadow.radius
    layer.shadowOffset = ShellTokens.sidebarOverlayLiftShadow.flippedOffset   // this view is flipped
    layer.shadowPath = CGPath(roundedRect: bounds, cornerWidth: cornerRadius, cornerHeight: cornerRadius,
                              transform: nil)
  }

  // MARK: Pointer (GS-018)

  /// The pointer reached the window's left edge: the overlay comes out after `revealDelay`. Ignored while docked or
  /// while a button is held (the edge drag that just hid the sidebar ends there).
  public func pointerReachedEdge() {
    guard !isDocked else { return }
    if isRevealed { cancelPending(); return }      // came back to the edge from the overlay
    guard !mouseButtonsDown() else { return }
    schedule(after: revealDelay) { [weak self] in
      guard let self, !self.isDocked, !self.mouseButtonsDown() else { return }
      self.reveal()
    }
    if !wasDrawn, revealDelay > .zero { scheduleDrawAhead() }
  }

  /// Draws halfway through the wait, so a pointer passing by costs nothing. The reveal has its own wait: it comes when
  /// it would have, drawn ahead or not, and ends this one.
  private func scheduleDrawAhead() {
    pendingDraw = Task { @MainActor [weak self, sleep, revealDelay] in
      var wait = revealDelay / 2
      repeat {
        do { try await sleep(wait) } catch { return }
        wait = Self.drawAheadPause
      } while self?.drawAheadIfQuiet() == false
    }
  }

  /// False if something else goes first: ask again.
  private func drawAheadIfQuiet() -> Bool {
    guard !hasQueuedInput(), !mouseButtonsDown(), !isBusy() else { return false }
    if !Task.isCancelled { drawAhead() }                     // looking for input can let the pointer leave
    return true
  }

  /// Draws the concealed overlay without showing it: it is committed once at opacity 0 in its resting place and hidden
  /// again, inside this call, so nothing is seen and no event or accessibility request finds it.
  private func drawAhead() {
    guard !isDocked, !isRevealed, isHidden, !wasDrawn, window != nil, let layer else { return }
    isDrawingAhead = true
    alphaValue = 0
    layer.setAffineTransform(.identity)
    isHidden = false
    layoutSubtreeIfNeeded()
    displayIfNeeded()
    wasDrawn = layer.opacity == 0
    if wasDrawn { CATransaction.flush() }
    isHidden = true
    isDrawingAhead = false
    presentLayer()
  }

  /// The pointer left the edge strip: before the overlay came out, nothing happens; after, it goes back unless the
  /// pointer moved onto it (the strip is in the gutter left of the overlay, so leaving the window also lands here).
  public func pointerLeftEdge() {
    if isRevealed { pointerLeft() } else { cancelPending() }
  }

  /// The pointer left the overlay: it goes back after `concealDelay`, unless the pointer returned or a button is held
  /// (then it checks again when the button comes up).
  public func pointerLeft() {
    guard !isDocked, isRevealed else { return }
    schedule(after: concealDelay) { [weak self] in self?.concealIfAbandoned() }
  }

  public func pointerEntered() { if isRevealed { cancelPending() } }

  private func concealIfAbandoned() {
    guard !isDocked, isRevealed, !isHeldOpen, !pointerIsInside() else { return }
    if mouseButtonsDown() {
      schedule(after: .milliseconds(100)) { [weak self] in self?.concealIfAbandoned() }
      return
    }
    conceal()
  }

  private func schedule(after delay: Duration, _ body: @escaping @MainActor () -> Void) {
    cancelPending()
    pending = Task { @MainActor [weak self, sleep] in
      if delay > .zero {
        do { try await sleep(delay) } catch { return }
      } else {
        await Task.yield()
      }
      guard !Task.isCancelled else { return }
      self?.pending = nil
      self?.cancelPending()
      body()
    }
  }

  private func cancelPending() {
    pending?.cancel()
    pending = nil
    pendingDraw?.cancel()
    pendingDraw = nil
  }

  public override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let exitArea { removeTrackingArea(exitArea) }
    exitArea = nil
    guard !isDocked else { return }
    let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self,
                              userInfo: nil)
    addTrackingArea(area)
    exitArea = area
  }

  public override func mouseEntered(with event: NSEvent) { pointerEntered() }
  public override func mouseExited(with event: NSEvent) { pointerLeft() }

  // MARK: Motion (BH-004)

  /// Slides the overlay out on `SidebarRevealMotion.revealPreset` (or fades it in under Reduce Motion).
  public func reveal() {
    guard !isDocked else { return }
    cancelPending()
    guard !isRevealed || driver.isRunning else { return }
    isRevealed = true
    animate(to: 0, preset: SidebarRevealMotion.revealPreset)
  }

  /// Slides the overlay back off the window's left edge.
  public func conceal() {
    guard !isDocked else { return }
    cancelPending()
    guard isRevealed else { return }
    isRevealed = false
    animate(to: concealedOffset, preset: SidebarRevealMotion.concealPreset)
  }

  private func animate(to target: CGFloat, preset: SpringPreset) {
    // An interrupted spring hands over where it is and how fast it moves.
    let state = driver.stop()
    let from = state.map { CGFloat($0.value) } ?? offset
    let velocity = state?.velocity ?? 0
    offset = from
    if isHidden { isHidden = false }
    present()
    let revealing = isRevealed
    pacerSession = pacer.begin(revealing ? "sidebar-reveal" : "sidebar-conceal", in: self)
    let session = pacerSession
    driver.animate(in: self, from: Double(from), to: Double(target), initialVelocity: velocity,
                   parameters: preset.parameters,
                   onUpdate: { [weak self] value in
                     guard let self else { return }
                     self.offset = CGFloat(value)
                     self.present()
                     self.onFrameForTesting?(self.offset)
                   },
                   completion: { [weak self] finished in
                     guard let self else { return }
                     if let stats = self.pacer.end(session: session) { self.lastPacing = stats }
                     guard finished else { return }
                     self.settle(revealed: revealing)
                     self.onSettleForTesting?(revealing)
                   })
  }

  /// Puts the overlay at rest: docked or revealed at its place, or concealed and hidden.
  private func settle(revealed: Bool) {
    if driver.isRunning { driver.stop() }
    pacer.end(session: pacerSession)
    cancelPending()
    isRevealed = revealed && !isDocked
    offset = isDocked || isRevealed ? 0 : concealedOffset
    isHidden = !isDocked && !isRevealed
    present()
    updateTrackingAreas()
  }

  /// Presents `offset`: a layer translation (or, under Reduce Motion, an opacity). Docked shows as is.
  private func present() {
    guard !isDrawingAhead else { return }
    guard !isDocked else {
      if let layer, !layer.affineTransform().isIdentity { layer.setAffineTransform(.identity) }
      if alphaValue != 1 { alphaValue = 1 }
      onPresent?(0, 1)
      return
    }
    let p = presentLayer()
    onPresent?(p.translation, isHidden ? 0 : p.alpha)
  }

  @discardableResult
  private func presentLayer() -> (translation: CGFloat, alpha: CGFloat) {
    let p = SidebarRevealMotion.presentation(offset: offset, distance: -concealedOffset,
                                             reduceMotion: reducesMotion, scale: shellBackingScale)
    let transform = CGAffineTransform(translationX: p.translation, y: 0)
    if let layer, layer.affineTransform() != transform { layer.setAffineTransform(transform) }
    if alphaValue != p.alpha { alphaValue = p.alpha }
    return (p.translation, p.alpha)
  }

  /// A backing change can reset the layer's geometry; present the current offset again.
  public override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    present()
  }

  /// The window closed: no display link or timer outlives it.
  func invalidate() {
    driver.stop()
    pacer.end()
    cancelPending()
  }
}
