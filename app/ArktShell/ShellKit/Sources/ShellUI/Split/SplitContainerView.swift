import AppKit
import Motion

/// Lays out the pane cards of one split side by side or stacked, with a `SplitDividerView` in each gap. Each pane is
/// a `ContentCardView` (its own rounded clip, hairline, shadow and Toolbar). Frames come from `SplitLayout` and are
/// set directly with actions disabled; no Auto Layout. A divider drag keeps `liveFactors` here and sets frames per
/// event; the source hears about it once, through `onCommitFactors`, when the drag ends.
@MainActor
public final class SplitContainerView: NSView {
  /// Pane cards in pane order. Only the first `paneCount` show; cards are reused across `show` calls, never rebuilt.
  public var paneCards: [ContentCardView] { Array(cards.prefix(paneCount)) }
  /// The dividers between the shown panes (`paneCount - 1`), reused like the cards.
  public var dividers: [SplitDividerView] { Array(dividerViews.prefix(max(0, paneCount - 1))) }
  public private(set) var paneCount = 0
  public private(set) var axis: SplitAxis = .sideBySide
  /// The factors on screen: the shown ones while idle, the dragged ones during a drag.
  public private(set) var liveFactors: [Double] = []
  /// The focused pane draws the stronger border. PARITY(NEEDS-RUNTIME-CHECK RT-37)
  public var focusedIndex = 0 {
    didSet { if focusedIndex != oldValue { updateBorderEmphasis() } }
  }
  /// Pacing of the last finished divider drag ("split-divider") or pane close reflow ("split-reflow").
  public private(set) var lastPacing: FrameStats?
  /// Toasts while a split is shown (the single card is hidden then): above every pane, centered on the whole content
  /// area like on the single card [I] (BH-190 deferred). `ShellRootView.showsSplit` moves it here and back.
  var toastView: ToastView? {
    didSet {
      guard toastView !== oldValue else { return }
      oldValue?.removeFromSuperview()
      if let toastView { addSubview(toastView, positioned: .above, relativeTo: nil) }
      needsLayout = true
    }
  }

  /// The new factors after a drag, a double-click or an accessibility adjustment; called once per change, and not
  /// for a drag that ends where it began.
  public var onCommitFactors: (@MainActor ([Double]) -> Void)?
  /// A click asked to focus (or, on a closed pane's placeholder, to reopen) pane N.
  public var onFocusRequest: (@MainActor (Int) -> Void)?
  /// Pane N's close button was clicked or pressed (#388).
  public var onCloseRequest: (@MainActor (Int) -> Void)?
  /// Read when a reflow starts; tests replace it. Reduce Motion swaps the spring for a short crossfade.
  var reduceMotion: @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion } {
    didSet { for card in cards { card.closeButton?.reducesMotion = reduceMotion } }
  }
  /// A reflow is moving the panes to their frames.
  public var isReflowing: Bool { reflow != nil }

  let pacer = FramePacer()
  private var pacerSession = 0
  private let metrics: ShellMetrics
  private var cards: [ContentCardView] = []
  private var dividerViews: [SplitDividerView] = []
  private var placeholders: [Int: SplitPanePlaceholderView] = [:]
  private var draggingIndex: Int?
  /// `liveFactors` when the running drag began; a drag that ends there commits nothing.
  private var factorsAtDragStart: [Double] = []
  private var minimumsAtDragStart: [CGFloat] = []
  /// The running reflow (#388): where each shown pane started (nil: already at its target), the spring's length in
  /// points and how far along it is.
  private var reflow: (from: [CGRect?], distance: Double, progress: CGFloat)?
  /// The reflow's clock; tests freeze it and step the driver themselves.
  var reflowClock: @MainActor () -> CFTimeInterval = { CACurrentMediaTime() }
  private(set) lazy var reflowDriver = SpringDriver(now: { [weak self] in self?.reflowClock() ?? CACurrentMediaTime() },
                                                    reduceMotion: { [weak self] in self?.reduceMotion() ?? true })

  /// The gap between pane cards; it is the divider's hit area. TODO(measure) PARITY(NEEDS-RUNTIME-CHECK RT-37)
  public var gap: CGFloat { metrics.cardInsetRight }

  public init(metrics: ShellMetrics = .standard) {
    self.metrics = metrics
    super.init(frame: .zero)
    wantsLayer = true
    setAccessibilityElement(true)
    setAccessibilityRole(.splitGroup)
    setAccessibilityIdentifier(AXID.Split.container)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  public override var mouseDownCanMoveWindow: Bool { false }

  /// A Peek covers the whole content area (#348): the split leaves the accessibility tree with every pane. A live
  /// flag read by the overrides (see `ContentCardView.isAccessibilitySuppressed`).
  var isAccessibilitySuppressed = false {
    didSet {
      guard isAccessibilitySuppressed != oldValue else { return }
      NSAccessibility.post(element: self, notification: .layoutChanged)
    }
  }

  public override func isAccessibilityElement() -> Bool {
    isAccessibilitySuppressed ? false : super.isAccessibilityElement()
  }

  public override func accessibilitySplitters() -> [Any]? {
    isAccessibilitySuppressed ? [] : dividers
  }

  public override func accessibilityChildren() -> [Any]? {
    isAccessibilitySuppressed ? [] : NSAccessibility.unignoredChildren(from: paneCards + dividers
                                                                      + (toastView.map { [$0] } ?? []))
  }

  public override func isAccessibilityHidden() -> Bool {
    isAccessibilitySuppressed || super.isAccessibilityHidden()
  }

  // MARK: Showing panes

  /// Shows `panes` (at most `SplitLayoutInfo.maximumPanes`) along `axis` with `factors` (normalized here). A nil
  /// pane is a closed pane and shows a placeholder (decision 6). Ends any running drag without committing.
  ///
  /// `animated` (a pane closed by its X, #388): every page still shown moves from where it is on screen to its new
  /// frame on one interruptible spring; a reflow still running hands over its position and speed. The model state
  /// (`paneCount`, `liveFactors`, the cards' pages) and the cards' real frames change at once; only the cards' layer
  /// translations and masks move (#602). Reduce Motion sets the frames at once under a short crossfade.
  public func show(panes: [NSView?], axis: SplitAxis, factors: [Double], animated: Bool = false) {
    cancelDrag()
    let onScreen = animated ? framesOnScreen() : [:]
    let handover = endReflow()
    let panes = Array(panes.prefix(SplitLayoutInfo.maximumPanes))
    // Detach pages that move to another card first: `setContent` on their old card would otherwise pull them out
    // of the new one.
    for (index, card) in cards.enumerated() {
      guard let content = card.contentView else { continue }
      if index >= panes.count || panes[index] !== content { card.setContent(nil) }
    }
    while cards.count < panes.count { cards.append(makeCard()) }
    while dividerViews.count < max(0, panes.count - 1) { dividerViews.append(makeDivider(dividerViews.count)) }
    for (index, card) in cards.enumerated() {
      let shown = index < panes.count
      card.isHidden = !shown
      card.setContent(shown ? panes[index] : nil)
      card.setEmptyState(shown && panes[index] == nil ? placeholder(at: index) : nil)
      card.allowsClose = shown && panes[index] != nil
    }
    for (index, divider) in dividerViews.enumerated() {
      divider.isHidden = index >= panes.count - 1
      divider.axis = axis
    }
    paneCount = panes.count
    self.axis = axis
    liveFactors = SplitLayout.normalized(factors, count: panes.count)
    focusedIndex = min(max(focusedIndex, 0), max(0, panes.count - 1))
    updateBorderEmphasis()
    if animated { beginReflow(from: onScreen, handover: handover) }
    applyFrames()
  }

  // MARK: Reflow (#388)

  /// Each shown page's card frame as it is on screen now, by page.
  private func framesOnScreen() -> [ObjectIdentifier: CGRect] {
    var frames: [ObjectIdentifier: CGRect] = [:]
    for (card, frame) in zip(paneCards, presentedPaneFrames) {
      guard let page = card.contentView else { continue }
      frames[ObjectIdentifier(page)] = frame
    }
    return frames
  }

  /// Where each shown pane is drawn: its layout frame, or while a reflow runs, the part of it shown on its way there.
  var presentedPaneFrames: [CGRect] { paneCount > 0 ? presented(targetFrames()).panes : [] }

  /// `targets` as drawn: unchanged at rest; while a reflow runs, each pane on its way (`SplitReflow.drawnFrame`) and
  /// the gaps between.
  private func presented(_ targets: SplitFrames) -> SplitFrames {
    guard let reflow else { return targets }
    var frames = targets
    frames.panes = zip(targets.panes, reflow.from).map { target, from in
      guard let from else { return target }
      let spring = SplitReflow.frame(from: from, to: target, progress: reflow.progress, scale: backingScale)
      return SplitReflow.drawnFrame(presenting: spring, in: target, flipped: isFlipped)
    }
    frames.dividers = SplitReflow.dividers(between: frames.panes, axis: axis)
    return frames
  }

  /// Starts the spring from `onScreen` (by page) to the current layout. A page new to the split starts at its target.
  private func beginReflow(from onScreen: [ObjectIdentifier: CGRect],
                           handover: (value: Double, velocity: Double, distance: Double)?) {
    guard paneCount > 0, bounds.width > 0, bounds.height > 0 else { return }
    if reduceMotion() {
      SplitReflow.crossfade(layer)
      return
    }
    let targets = targetFrames().panes
    let from: [CGRect?] = paneCards.map { card in card.contentView.flatMap { onScreen[ObjectIdentifier($0)] } }
    let distance = SplitReflow.distance(from: zip(from, targets).map { $0 ?? $1 }, to: targets)
    guard distance >= 0.5 else { return }
    let velocity = handover.map {
      SplitReflow.carriedVelocity($0.velocity, distance: $0.distance, progress: $0.value / max($0.distance, 1),
                                  newDistance: distance)
    } ?? 0
    reflow = (from, distance, 0)
    pacerSession = pacer.begin("split-reflow", in: self)
    reflowDriver.animate(in: self, from: 0, to: distance, initialVelocity: velocity,
                         parameters: SplitReflow.parameters) { [weak self] value in
      guard let self, self.reflow != nil else { return }
      self.reflow?.progress = CGFloat(value / distance)
      self.applyFrames()
    } completion: { [weak self] finished in
      guard finished, let self else { return }
      self.reflow = nil
      self.endReflowPacing()
      self.applyFrames()
    }
  }

  /// Ends a running reflow where it is (the next `applyFrames` sets the targets). Returns its spring state, so a new
  /// reflow can carry its speed.
  @discardableResult
  private func endReflow() -> (value: Double, velocity: Double, distance: Double)? {
    guard let running = reflow else { return nil }
    reflow = nil
    endReflowPacing()
    guard let state = reflowDriver.stop() else { return nil }
    return (state.value, state.velocity, running.distance)
  }

  /// Ends the "split-reflow" pacing session, settled or interrupted. A divider drag's session is not touched.
  private func endReflowPacing() {
    guard pacer.isRunning, pacer.label == "split-reflow" else { return }
    if let stats = pacer.end(session: pacerSession) { lastPacing = stats }
  }

  // MARK: Layout

  public override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    needsLayout = true
  }

  /// A move between 1x and 2x screens puts the pane edges on the new pixel grid.
  public override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    needsLayout = true
  }

  /// A window resize keeps `liveFactors` and only recomputes frames.
  public override func layout() {
    super.layout()
    applyFrames()
    layoutToast()
  }

  private var backingScale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

  private func targetFrames() -> SplitFrames {
    SplitLayout.frames(in: bounds, axis: axis, factors: liveFactors, gap: gap, scale: backingScale)
  }

  /// The layout's frames. While a reflow runs (#602), the cards keep their layout frames, so each page is resized
  /// once, when the reflow starts; per spring frame only each card's layer translation and rounded mask change
  /// (`SplitReflow.present`), nothing is scaled. The dividers are empty hit areas (no layer content, no page), so
  /// they follow the visible gaps by frame and stay clickable mid-flight.
  private func applyFrames() {
    guard paneCount > 0 else { return }
    let targets = targetFrames()
    let frames = presented(targets)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for (card, frame) in zip(cards, targets.panes) where card.frame != frame { card.frame = frame }
    for (index, card) in cards.enumerated() {
      let drawn = reflow != nil && index < frames.panes.count ? frames.panes[index] : nil
      SplitReflow.present(card, in: drawn, cornerRadius: metrics.cardCornerRadius)
      // A growing pane is cropped at its trailing edge: its close button moves in with that edge (layer only).
      if let layer = card.closeButton?.layer {
        let shift = drawn.map { closeButtonShift(drawn: $0, real: card.frame) } ?? 0
        let transform = CATransform3DMakeTranslation(shift, 0, 0)
        if !CATransform3DEqualToTransform(layer.transform, transform) { layer.transform = transform }
      }
    }
    for (divider, frame) in zip(dividerViews, frames.dividers) where divider.frame != frame { divider.frame = frame }
    CATransaction.commit()
  }

  private func layoutToast() {
    guard let toastView, !toastView.isHidden else { return }       // laid out again when it shows
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    toastView.frame = toastView.frame(centeredIn: bounds)
    CATransaction.commit()
  }

  private func updateBorderEmphasis() {
    for (index, card) in cards.enumerated() {
      let focused = index == focusedIndex
      card.borderEmphasis = focused ? 1 : 0.5
      card.isFocusedSplitPane = focused
      card.setAccessibilitySelected(focused)
    }
  }

  // MARK: Divider drag (driven by SplitDividerView)

  /// Main-axis position (from the leading edge) of an event's pointer.
  func mainAxisPosition(of event: NSEvent) -> CGFloat {
    SplitLayout.position(of: convert(event.locationInWindow, from: nil), in: bounds, axis: axis)
  }

  /// Where pane `index` currently ends along the main axis, measured from the leading edge.
  func dividerPosition(_ index: Int) -> CGFloat {
    let available = mainLength - gap * CGFloat(max(0, paneCount - 1))
    let lead = liveFactors.prefix(index + 1).reduce(0, +)
    return available * CGFloat(lead) + gap * CGFloat(index)
  }

  private var mainLength: CGFloat { axis == .sideBySide ? bounds.width : bounds.height }

  /// The shortest each pane may become by a drag of divider `index`. One with docked tools beside its page keeps more
  /// (#996) while the two dragged panes have room for it, but never more than it has now, so a drag that starts in a
  /// shorter pane does not jump.
  private func paneMinimums(dragging index: Int) -> [CGFloat] {
    let shortest = Array(repeating: SplitLayout.minimumPaneLength, count: paneCount)
    let wanted = paneCards.map(\.minimumPaneWidth)
    let widths = targetFrames().panes.map(\.width)
    guard axis == .sideBySide, widths.count == paneCount, wanted.indices.contains(index + 1) else { return shortest }
    let room: CGFloat = widths[index] + widths[index + 1]
    let needed: CGFloat = wanted[index] + wanted[index + 1]
    guard needed <= room else { return shortest }
    return zip(wanted, widths).map { max(SplitLayout.minimumPaneLength, min($0, $1)) }
  }

  func beginDividerDrag(_ index: Int) {
    guard draggingIndex == nil, dividers.indices.contains(index) else { return }
    if endReflow() != nil { applyFrames() }          // the panes go to rest at once, even if the pointer never moves
    draggingIndex = index
    factorsAtDragStart = liveFactors
    minimumsAtDragStart = paneMinimums(dragging: index)
    pacerSession = pacer.begin("split-divider", in: self)
  }

  func dragDivider(_ index: Int, to position: CGFloat) {
    guard draggingIndex == index else { return }
    liveFactors = SplitLayout.factors(dragging: index, to: position, in: bounds, axis: axis, factors: liveFactors,
                                      gap: gap, minimum: SplitLayout.minimumPaneLength, minimums: minimumsAtDragStart)
    applyFrames()
  }

  func endDividerDrag(_ index: Int) {
    guard draggingIndex == index else { return }
    draggingIndex = nil
    if let stats = pacer.end(session: pacerSession) { lastPacing = stats }
    // A plain click on the gap (or the first click of a double-click) moved nothing: no source write.
    if liveFactors != factorsAtDragStart { onCommitFactors?(liveFactors) }
  }

  /// Double-click on a divider: every pane gets an equal share, committed once. [I] PARITY(NEEDS-RUNTIME-CHECK RT-33)
  func equalize() {
    guard draggingIndex == nil, paneCount >= 2 else { return }
    let equal = SplitLayout.equalShares(paneCount)
    // Already equal (every new split starts that way): no source write.
    guard liveFactors != equal else { return }
    endReflow()
    liveFactors = equal
    applyFrames()
    onCommitFactors?(liveFactors)
  }

  /// Accessibility increment or decrement: moves divider `index` by `delta` points and commits once.
  func nudgeDivider(_ index: Int, by delta: CGFloat) -> Bool {
    guard draggingIndex == nil, dividers.indices.contains(index) else { return false }
    let factors = SplitLayout.factors(dragging: index, to: dividerPosition(index) + delta, in: bounds, axis: axis,
                                      factors: liveFactors, gap: gap, minimum: SplitLayout.minimumPaneLength,
                                      minimums: paneMinimums(dragging: index))
    guard factors != liveFactors else { return false }
    endReflow()
    liveFactors = factors
    applyFrames()
    onCommitFactors?(liveFactors)
    return true
  }

  /// Ends a running drag where it is, without committing (a new `show`, or the view leaving its window).
  private func cancelDrag() {
    guard draggingIndex != nil else { return }
    draggingIndex = nil
    if let stats = pacer.end(session: pacerSession) { lastPacing = stats }
  }

  /// Leaving the window ends any drag (the pacer's display link would otherwise keep ticking).
  public override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil {
      cancelDrag()
      if endReflow() != nil { applyFrames() }
    }
  }

  // MARK: Pointer

  /// The pane a mouse-down at `point` (in this view) focuses: nil outside every pane and on a shown close button,
  /// whose click closes its pane instead of focusing it first.
  /// The pane a mouse-down at `point` (in this view) focuses: nil outside every pane and on a shown close button. While
  /// a reflow runs, the panes are hit where they are drawn (#602), not at their real frames.
  public func paneIndex(forMouseDownAt point: CGPoint) -> Int? {
    guard let index = drawnPaneIndex(at: point), !isOnShownCloseButton(point, pane: index) else { return nil }
    return index
  }

  /// The shown pane drawn under `point` (in this view).
  private func drawnPaneIndex(at point: CGPoint) -> Int? {
    let drawn = presentedPaneFrames
    return paneCards.indices.first { !paneCards[$0].isHidden && drawn[$0].contains(point) }
  }

  /// How far a pane's close button is moved in from the real trailing edge to the drawn one: the drawn width minus
  /// the real width (0 at rest and for a shrinking pane, which is drawn at its real size).
  private func closeButtonShift(drawn: CGRect, real: CGRect) -> CGFloat { min(0, drawn.width - real.width) }

  /// Whether `point` (in this view) is on pane `index`'s close button, shown and where it is drawn.
  private func isOnShownCloseButton(_ point: CGPoint, pane index: Int) -> Bool {
    let card = paneCards[index]
    guard let button = card.closeButton, button.isRevealed, !button.isHidden else { return false }
    let drawn = presentedPaneFrames[index]
    let move = SplitReflow.translation(drawing: drawn, in: card.frame, flipped: isFlipped)
    let shift = reflow == nil ? 0 : closeButtonShift(drawn: drawn, real: card.frame)
    let real = CGPoint(x: point.x - move.m41 - shift, y: point.y - move.m42)
    return button.bounds.contains(button.convert(real, from: self))
  }

  /// While a reflow runs (#602) the cards are drawn away from their real frames, and AppKit would hand a click to a
  /// view at the real frame's coordinates (it maps event locations without layer transforms). So this view takes
  /// every mouse-down on a drawn pane itself (`mouseDown`); dividers and the toast are hit where they are drawn.
  public override func hitTest(_ point: NSPoint) -> NSView? {
    guard reflow != nil, !isHidden else { return super.hitTest(point) }
    let local = superview.map { convert(point, from: $0) } ?? point
    if let toastView, !toastView.isHidden, toastView.frame.contains(local) { return super.hitTest(point) }
    if dividers.contains(where: { !$0.isHidden && $0.frame.contains(local) }) { return super.hitTest(point) }
    return drawnPaneIndex(at: local) != nil ? self : super.hitTest(point)
  }

  /// A mouse-down on a drawn pane mid-reflow: a click on its shown close button closes that pane; a Control-click
  /// elsewhere is a secondary click and goes to the page as a right-click does (#715); any other click focuses the
  /// pane. The page does not get a plain click: its view would place it by its real frame.
  public override func mouseDown(with event: NSEvent) {
    if !isForwardingEvent { controlClickTarget = nil }   // a menu loop that took the last mouse-up leaves no target
    let point = convert(event.locationInWindow, from: nil)
    guard !isForwardingEvent, reflow != nil, let index = drawnPaneIndex(at: point) else {
      return super.mouseDown(with: event)
    }
    if isOnShownCloseButton(point, pane: index) {
      onCloseRequest?(index)
    } else if event.modifierFlags.contains(.control) {
      guard let click = atRestTarget(for: event, at: point) else { return super.mouseDown(with: event) }
      controlClickTarget = click.view
      controlClickOffset = click.offset
      controlClickNumber = event.eventNumber
      forward { click.view.mouseDown(with: click.event) }
    } else if index != focusedIndex {
      onFocusRequest?(index)
    }
  }

  public override func mouseDragged(with event: NSEvent) {
    guard !isForwardingEvent, let target = controlClickTarget, event.eventNumber == controlClickNumber,
          let moved = Self.mouseEvent(event, movedBy: controlClickOffset) else {
      return super.mouseDragged(with: event)
    }
    forward { target.mouseDragged(with: moved) }
  }

  public override func mouseUp(with event: NSEvent) {
    let target = isForwardingEvent ? nil : controlClickTarget
    if !isForwardingEvent { controlClickTarget = nil }
    guard let target, event.eventNumber == controlClickNumber, let moved = Self.mouseEvent(event, movedBy: controlClickOffset) else {
      return super.mouseUp(with: event)
    }
    forward { target.mouseUp(with: moved) }
  }

  /// The page view a scroll gesture that began on a drawn pane mid-reflow goes to (#677). AppKit keeps every event of
  /// a gesture, momentum included, on the view it began on (this one, by `hitTest`), though the reflow has ended.
  private weak var scrollGestureTarget: NSView?
  /// The running gesture was targeted by its touch-down (may begin); its began keeps that target, even when the reflow
  /// settled in between.
  private var scrollGestureMayBegan = false
  /// The view a right-click mid-reflow went to, and how far its location was moved, so its mouse-up follows it.
  private weak var rightClickTarget: NSView?
  private var rightClickOffset = CGVector.zero
  /// The same for a Control-click mid-reflow (#715), so its drag and mouse-up follow it, and its mouse-down's event
  /// number: a mouse-up carries its own mouse-down's number, so one of another click (whose mouse-down a subview
  /// took, after a menu loop took this click's mouse-up) passes up and does not reach the old target. A drag is held to
  /// it too; at worst a drag of a secondary click is dropped, and a context menu's loop tracks those itself.
  private weak var controlClickTarget: NSView?
  private var controlClickOffset = CGVector.zero
  private var controlClickNumber = 0
  /// An event is being forwarded: a target that does not take it passes it up its responder chain, back here, and
  /// it then goes on up from this view instead of round again.
  private var isForwardingEvent = false

  /// A scroll on a drawn pane mid-reflow ends the reflow at rest first, then goes to the view of that pane's page under
  /// the pointer (#716). A page places a scroll by the event's own location, and an event built from a scroll cannot be
  /// given a window, so the event cannot be moved to the spot the pane was drawn at; at rest the two agree, and the
  /// page scrolls the nested scroller drawn under the pointer. A gesture is targeted at its touch-down (may begin), or
  /// when it begins without one, or for each wheel click, and keeps its target to its end.
  public override func scrollWheel(with event: NSEvent) {
    guard !isForwardingEvent else { return super.scrollWheel(with: event) }
    let phase = event.phase
    if event.momentumPhase.isEmpty {
      let retargets = phase.isEmpty || phase.contains(.mayBegin) || (phase.contains(.began) && !scrollGestureMayBegan)
      if retargets { scrollGestureTarget = atRestScrollTarget(at: convert(event.locationInWindow, from: nil)) }
      scrollGestureMayBegan = phase.contains(.mayBegin)
    }
    guard let target = scrollGestureTarget else { return super.scrollWheel(with: event) }
    forward { target.scrollWheel(with: event) }
  }

  /// For a scroll at `point` (in this view) on a drawn pane mid-reflow: ends the reflow at rest and returns the view
  /// under `point` there. Nil with no reflow running, off a drawn pane (the reflow then keeps running), or when
  /// nothing but this view is there.
  private func atRestScrollTarget(at point: CGPoint) -> NSView? {
    guard reflow != nil, drawnPaneIndex(at: point) != nil else { return nil }
    endReflow()
    applyFrames()
    guard let target = hitTest(superview.map { convert(point, to: $0) } ?? point), target !== self else { return nil }
    return target
  }

  /// A right-click on a drawn pane mid-reflow ends the reflow at rest first, then goes to that pane's page at the spot
  /// it was drawn under the pointer, which is now at the pane's real frame.
  public override func rightMouseDown(with event: NSEvent) {
    if !isForwardingEvent { rightClickTarget = nil }   // a menu loop that took the last mouse-up leaves no target
    let point = convert(event.locationInWindow, from: nil)
    guard !isForwardingEvent, reflow != nil, let click = atRestTarget(for: event, at: point) else {
      return super.rightMouseDown(with: event)
    }
    rightClickTarget = click.view
    rightClickOffset = click.offset
    forward { click.view.rightMouseDown(with: click.event) }
  }

  /// For a secondary click at `point` (in this view) on a drawn pane mid-reflow: ends the reflow at rest, and returns
  /// the view under the spot of that pane it was drawn at, which is now at the pane's real frame, with `event` moved
  /// there and the offset it was moved by. Nil off a drawn pane (the reflow then keeps running) or when nothing but
  /// this view is there.
  private func atRestTarget(for event: NSEvent, at point: CGPoint)
    -> (view: NSView, event: NSEvent, offset: CGVector)? {
    guard let (_, real) = drawnTarget(at: point) else { return nil }
    endReflow()
    applyFrames()
    let offset = CGVector(dx: real.x - point.x, dy: real.y - point.y)
    guard let target = hitTest(superview.map { convert(real, to: $0) } ?? real), target !== self,
          let moved = Self.mouseEvent(event, movedBy: offset) else { return nil }
    return (target, moved, offset)
  }

  public override func rightMouseDragged(with event: NSEvent) {
    guard !isForwardingEvent, let target = rightClickTarget,
          let moved = Self.mouseEvent(event, movedBy: rightClickOffset) else {
      return super.rightMouseDragged(with: event)
    }
    forward { target.rightMouseDragged(with: moved) }
  }

  public override func rightMouseUp(with event: NSEvent) {
    let target = isForwardingEvent ? nil : rightClickTarget
    if !isForwardingEvent { rightClickTarget = nil }
    guard let target, let moved = Self.mouseEvent(event, movedBy: rightClickOffset) else {
      return super.rightMouseUp(with: event)
    }
    forward { target.rightMouseUp(with: moved) }
  }

  private func forward(_ send: () -> Void) {
    isForwardingEvent = true
    defer { isForwardingEvent = false }
    send()
  }

  /// The view of the drawn pane under `point` (in this view) that is under it at the pane's real frame, and that
  /// point: `point` moved back by the pane's translation.
  private func drawnTarget(at point: CGPoint) -> (view: NSView, real: CGPoint)? {
    guard let index = drawnPaneIndex(at: point) else { return nil }
    let card = paneCards[index]
    let move = SplitReflow.translation(drawing: presentedPaneFrames[index], in: card.frame, flipped: isFlipped)
    let real = CGPoint(x: point.x - move.m41, y: point.y - move.m42)
    guard let view = card.hitTest(real) else { return nil }
    return (view, real)
  }

  /// `event` (a mouse event) with its window location moved by `offset`.
  private static func mouseEvent(_ event: NSEvent, movedBy offset: CGVector) -> NSEvent? {
    let location = CGPoint(x: event.locationInWindow.x + offset.dx, y: event.locationInWindow.y + offset.dy)
    return NSEvent.mouseEvent(with: event.type, location: location, modifierFlags: event.modifierFlags,
                              timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
                              eventNumber: event.eventNumber, clickCount: event.clickCount, pressure: event.pressure)
  }

  // MARK: Building blocks

  private func makeCard() -> ContentCardView {
    let card = ContentCardView(metrics: metrics)
    let index = cards.count
    card.setAccessibilityIdentifier(AXID.Split.pane)
    card.autoresizingMask = []
    card.installCloseButton()
    card.closeButton?.reducesMotion = reduceMotion
    card.onClose = { [weak self] in self?.onCloseRequest?(index) }
    addSubview(card, positioned: .below, relativeTo: dividerViews.first)
    return card
  }

  private func makeDivider(_ index: Int) -> SplitDividerView {
    let divider = SplitDividerView(index: index)
    divider.container = self
    addSubview(divider, positioned: toastView == nil ? .above : .below, relativeTo: toastView)
    return divider
  }

  private func placeholder(at index: Int) -> SplitPanePlaceholderView {
    if let existing = placeholders[index] { return existing }
    let view = SplitPanePlaceholderView()
    view.onClick = { [weak self] in self?.onFocusRequest?(index) }
    placeholders[index] = view
    return view
  }
}

/// What a closed pane shows (decision 6): an empty card; a click asks to reopen the page. [I]
/// PARITY(NEEDS-RUNTIME-CHECK RT-36)
@MainActor
final class SplitPanePlaceholderView: NSView {
  var onClick: (@MainActor () -> Void)?

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityLabel("Reopen page")
    setAccessibilityIdentifier(AXID.Split.reopen)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var mouseDownCanMoveWindow: Bool { false }

  override func mouseDown(with event: NSEvent) { onClick?() }
  /// The placeholder takes its own click whole: its drag and mouse-up do not go on up the responder chain to the
  /// container, where they could reach a page.
  override func mouseDragged(with event: NSEvent) {}
  override func mouseUp(with event: NSEvent) {}

  override func accessibilityPerformPress() -> Bool {
    onClick?()
    return true
  }
}
