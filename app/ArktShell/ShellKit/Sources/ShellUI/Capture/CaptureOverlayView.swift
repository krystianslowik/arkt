import AppKit
import Carbon.HIToolbox
import EngineAPI
import Motion

/// The dimmed page of a capture (#646, design/capture): the scrim, the frame with its handles and size, and the dock;
/// or the full page panel. It sits directly above the page view in the page's own superview, as `PageDimView` does, so
/// the card's rounded corners cut it and what the shell draws over a page stays over it.
///
/// The pointer draws a frame, moves it and drags its handles. Return captures, Esc cancels, the arrow keys move the
/// frame by 1 pt and with Shift by 10.
@MainActor
final class CaptureOverlayView: NSView {
  enum Mode {
    /// A frame to draw and adjust, with the dock.
    case select
    /// The frame of a held Command-Shift drag: no handles to take, no dock.
    case drag
    case fullPage
  }

  private enum Gesture {
    case none
    case drawing(from: CGPoint)
    case moving(CGRect, from: CGPoint)
    case resizing(CGRect, CaptureGeometry.Handle, from: CGPoint)
  }

  let mode: Mode
  private(set) weak var page: NSView?
  let areaView = CaptureAreaView()
  let readout = CaptureReadoutView()
  let dock: CaptureDockView
  private(set) var panel: FullPagePanelView?
  /// The scrim: above, below and beside the frame; without one the first covers the page.
  let scrim = [CALayer(), CALayer(), CALayer(), CALayer()]
  private var gesture = Gesture.none
  /// The frame; nil: none is drawn.
  private(set) var area: CGRect?

  var onCapture: @MainActor () -> Void = {}
  var onCancel: @MainActor () -> Void = {}
  var onFullPage: @MainActor () -> Void = {}
  var announce: @MainActor (String) -> Void = { AXAnnouncement.post($0, priority: .high) }
  /// False while the picture is taken: nothing moves the frame any more, and only Esc and Cancel work.
  var isAdjustable = true {
    didSet {
      dock.captureButton.isEnabled = isAdjustable
      dock.fullPageButton.isEnabled = isAdjustable
      window?.invalidateCursorRects(for: self)
    }
  }

  init(page: NSView, mode: Mode, offersFullPage: Bool) {
    self.page = page
    self.mode = mode
    dock = CaptureDockView(offersFullPage: offersFullPage)
    super.init(frame: .zero)
    wantsLayer = true
    autoresizingMask = []
    for layer in scrim { self.layer?.addSublayer(layer) }
    // VoiceOver stays on the frame and the dock, or the panel, as the pointer and the keys do. It has no name of its
    // own: those have one.
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityModal(true)
    setAccessibilityIdentifier(AXID.Capture.root)
    if mode == .fullPage {
      let panel = FullPagePanelView()
      self.panel = panel
      addSubview(panel)
      panel.stopButton.target = self
      panel.stopButton.action = #selector(cancelPressed(_:))
      return
    }
    addSubview(areaView)
    addSubview(readout)
    areaView.onAdjust = { [weak self] larger in self?.adjust(larger: larger) }
    guard mode == .select else { return }
    addSubview(dock)
    for (button, action) in [(dock.fullPageButton, #selector(fullPagePressed(_:))),
                             (dock.cancelButton, #selector(cancelPressed(_:))),
                             (dock.captureButton, #selector(capturePressed(_:)))] {
      button.target = self
      button.action = action
    }
    // Tab goes from the frame through the dock and back, not to the page under the scrim.
    let stops = [areaView] + dock.buttons.row
    for (stop, next) in zip(stops, stops.dropFirst() + [areaView]) { stop.nextKeyView = next }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }
  override var focusRingType: NSFocusRingType { get { .none } set {} }
  override var mouseDownCanMoveWindow: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }
  override var wantsUpdateLayer: Bool { true }

  /// What takes the keyboard when the overlay comes.
  var initialResponder: NSView { panel?.stopButton ?? areaView }

  override func updateLayer() {
    let color = ShellTokens.captureScrim.resolve(archiveFlavor).cgColor
    ArchiveMotion.set { for layer in scrim { layer.backgroundColor = color } }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }

  // MARK: Place

  /// Puts the overlay directly above its page, over the page below `topInset` (its infobar rows). A frame that no
  /// longer fits moves and shrinks into the page.
  func place(topInset: CGFloat) {
    guard let page, page.window != nil else { return }
    let container = PageDimView.container(of: page)
    if superview !== container {
      container.addSubview(self, positioned: .above, relativeTo: container === page ? nil : page)
    }
    var rect = page.bounds
    rect.size.height = max(0, rect.height - topInset)
    if page.isFlipped { rect.origin.y += topInset }
    let target = container.convert(rect, from: page)
    guard target != frame else { return }
    frame = target
    if let area { self.area = CaptureGeometry.fitted(area, in: bounds) }
    refresh()
  }

  /// The frame in the page's own points from its top left corner; without one all of the page below its rows.
  var areaOnPage: CGRect? {
    guard let page else { return nil }
    var rect = page.convert(area ?? bounds, from: self)
    if !page.isFlipped { rect.origin.y = page.bounds.height - rect.maxY }
    return rect
  }

  func show(_ area: CGRect?) {
    self.area = area
    refresh()
  }

  private func refresh() {
    let hole = area ?? CGRect(x: 0, y: bounds.maxY, width: bounds.width, height: 0)
    ArchiveMotion.set {
      scrim[0].frame = CGRect(x: 0, y: 0, width: bounds.width, height: hole.minY)
      scrim[1].frame = CGRect(x: 0, y: hole.maxY, width: bounds.width, height: bounds.height - hole.maxY)
      scrim[2].frame = CGRect(x: 0, y: hole.minY, width: hole.minX, height: hole.height)
      scrim[3].frame = CGRect(x: hole.maxX, y: hole.minY, width: bounds.width - hole.maxX, height: hole.height)
    }
    if let panel {
      let size = FullPagePanelView.size(in: bounds.size)
      panel.frame = CGRect(x: ((bounds.width - size.width) / 2).rounded(),
                           y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
      return
    }
    areaView.show(area, in: bounds)
    readout.isHidden = area == nil
    if let area {
      readout.text = "\(Int(area.width)) \u{D7} \(Int(area.height))"
      readout.frame = CaptureGeometry.readoutFrame(for: area, width: readout.width, in: bounds)
    }
    if mode == .select {
      // Asked first: a button that goes hands the keyboard to the next one.
      let hadKeyboard = window?.firstResponder === dock.fullPageButton
      dock.fit(bounds.width - 2 * CaptureGeometry.margin)
      if hadKeyboard, dock.fullPageButton.isHidden {
        window?.makeFirstResponder(areaView)
      }
      dock.frame = area.map { CaptureGeometry.dockFrame(for: $0, width: dock.width, in: bounds) }
        ?? CaptureGeometry.dockFrame(width: dock.width, in: bounds)
    }
    window?.invalidateCursorRects(for: self)
  }

  // MARK: Motion

  /// The scrim fades in; the dock or the panel comes as panels do.
  func appear(reduceMotion: Bool) {
    layoutSubtreeIfNeeded()
    let fade = CABasicAnimation(keyPath: "opacity")
    (fade.fromValue, fade.toValue, fade.duration) = (0, 1, FadeDuration.standard)
    fade.timingFunction = ArchiveMotion.easeOut
    for layer in scrim { layer.add(fade, forKey: CaptureStyle.fadeKey) }
    guard let surface: NSView = panel ?? (mode == .select ? dock : nil) else { return }
    let center = CGPoint(x: surface.bounds.midX, y: surface.bounds.midY)
    PopoverMotion.open(surface, from: center, reduceMotion: reduceMotion)
  }

  // MARK: Pointer

  override func resetCursorRects() {
    guard mode != .fullPage, isAdjustable else { return addCursorRect(bounds, cursor: .arrow) }
    addCursorRect(bounds, cursor: .crosshair)
    guard mode == .select, let area else { return }
    addCursorRect(area.intersection(bounds), cursor: .openHand)
    let reach = CaptureGeometry.handleReach
    for handle in CaptureGeometry.Handle.all {
      let center = handle.center(on: area)
      let rect = CGRect(x: center.x - reach, y: center.y - reach, width: 2 * reach, height: 2 * reach)
      addCursorRect(rect.intersection(bounds),
                    cursor: .frameResize(position: Self.position(of: handle), directions: .all))
    }
  }

  private static func position(of handle: CaptureGeometry.Handle) -> NSCursor.FrameResizePosition {
    switch (handle.x, handle.y) {
    case (-1, -1): .topLeft
    case (0, -1): .top
    case (1, -1): .topRight
    case (-1, 0): .left
    case (1, 0): .right
    case (-1, 1): .bottomLeft
    case (0, 1): .bottom
    default: .bottomRight
    }
  }

  override func mouseDown(with event: NSEvent) {
    guard mode == .select, isAdjustable else { return }
    window?.makeFirstResponder(areaView)
    let point = convert(event.locationInWindow, from: nil)
    if let area, let handle = CaptureGeometry.handle(at: point, on: area) {
      gesture = .resizing(area, handle, from: point)
    } else if let area, area.contains(point) {
      gesture = .moving(area, from: point)
    } else {
      gesture = .drawing(from: point)
    }
  }

  override func mouseDragged(with event: NSEvent) {
    guard isAdjustable else { return }
    let point = convert(event.locationInWindow, from: nil)
    switch gesture {
    case .none: return
    case .drawing(let start):
      let frame = CaptureGeometry.frame(from: start, to: point, in: bounds)
      if CaptureGeometry.isUsable(frame) { show(frame) }
    case .moving(let area, let start):
      show(CaptureGeometry.moved(area, by: CGSize(width: point.x - start.x, height: point.y - start.y), in: bounds))
    case .resizing(let area, let handle, let start):
      show(CaptureGeometry.resized(area, handle, by: CGSize(width: point.x - start.x, height: point.y - start.y),
                                   in: bounds))
    }
  }

  override func mouseUp(with event: NSEvent) { gesture = .none }
  override func rightMouseDown(with event: NSEvent) {}       // no page menu through the scrim
  override func scrollWheel(with event: NSEvent) {}           // the page under the frame stays where it is

  // MARK: Keys and VoiceOver

  override func keyDown(with event: NSEvent) {
    let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
    switch Int(event.keyCode) {
    case kVK_Escape where flags.isEmpty: onCancel()
    case kVK_Return where flags.isEmpty, kVK_ANSI_KeypadEnter where flags.isEmpty:
      if mode == .select, isAdjustable, !event.isARepeat { onCapture() }
    case kVK_Tab where flags.isEmpty && mode == .select: window?.selectNextKeyView(nil)
    case kVK_Tab where flags == .shift && mode == .select: window?.selectPreviousKeyView(nil)
    case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow:
      guard mode == .select, isAdjustable, flags.isSubset(of: .shift) else { return }
      move(event.keyCode, by: flags == .shift ? 10 : 1)
    default:
      break                                                 // keys do not reach the page under the scrim
    }
  }

  private func move(_ key: UInt16, by step: CGFloat) {
    let offset = switch Int(key) {
    case kVK_LeftArrow: CGSize(width: -step, height: 0)
    case kVK_RightArrow: CGSize(width: step, height: 0)
    case kVK_UpArrow: CGSize(width: 0, height: -step)
    default: CGSize(width: 0, height: step)
    }
    show(area.map { CaptureGeometry.moved($0, by: offset, in: bounds) } ?? CaptureGeometry.initialFrame(in: bounds))
    announce(CaptureAreaView.spoken(area))
  }

  private func adjust(larger: Bool) {
    guard mode == .select, isAdjustable else { return }
    show(area.map { CaptureGeometry.grown($0, by: larger ? 10 : -10, in: bounds) }
      ?? CaptureGeometry.initialFrame(in: bounds))
    NSAccessibility.post(element: areaView, notification: .valueChanged)
  }

  @objc private func capturePressed(_ sender: Any?) { onCapture() }
  @objc private func cancelPressed(_ sender: Any?) { onCancel() }
  @objc private func fullPagePressed(_ sender: Any?) { onFullPage() }
}
