import AppKit
import Motion

/// The Extensions panel's motion (design/extensions, Motion), as data. Transform and opacity only.
@MainActor
enum ExtensionsPanelMotion {
  /// The design system's `firmFast` `cubic-bezier(0.2, 1, 0.4, 1)` for the panel, `firm` for the drop.
  static let firmFast = CAMediaTimingFunction(controlPoints: 0.2, 1, 0.4, 1)
  static let firm = CAMediaTimingFunction(controlPoints: 0.25, 1, 0.5, 1)
  static let easeOut = MotionCurve.strongEaseOut.timingFunction
  /// The panel appears: opacity 0 to 1, scale 0.97 to 1 and 4 pt down to its place over 0.22 s; Reduce Motion fades
  /// in 0.15 s.
  static let appearDuration: CFTimeInterval = 0.22
  static let appearScale: CGFloat = 0.97
  static let appearOffset: CGFloat = 4
  static let reducedAppearDuration: CFTimeInterval = FadeDuration.standard
  static let exitDuration: CFTimeInterval = FadeDuration.quick
  /// The row lifted by its grip scales to 1.02 (Reduce Motion: no scale) and follows the pointer.
  static let liftScale: CGFloat = 1.02
  /// The dropped row settles into its slot in 0.18 s (Reduce Motion: it jumps).
  static let settleDuration: CFTimeInterval = 0.18
}

/// The row's main button: the icon, name and status area. Clicking it runs the extension's action, anchored to the
/// row. A real `NSButton` that always takes keyboard focus (the panel is a keyboard surface even without Full Keyboard
/// Access), with the ink focus ring on its inside edge: the list clips what lies outside a row.
@MainActor
final class ExtensionsRowButton: NSButton {
  /// Shown while the button has keyboard focus.
  private(set) lazy var keyboardFocusRing = KeyboardFocusRingView.attach(inside: self,
                                                                         radius: ExtensionsPanelMetrics.rowCorner)

  init() {
    super.init(frame: .zero)
    title = ""
    isBordered = false
    bezelStyle = .regularSquare
    setButtonType(.momentaryChange)
    imagePosition = .noImage
    focusRingType = .none
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var acceptsFirstResponder: Bool { true }
  override var canBecomeKeyView: Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }
  override func draw(_ dirtyRect: NSRect) {}

  override func becomeFirstResponder() -> Bool {
    let became = super.becomeFirstResponder()
    if became { keyboardFocusRing.setFocused(true) }
    return became
  }

  override func resignFirstResponder() -> Bool {
    let resigned = super.resignFirstResponder()
    if resigned { keyboardFocusRing.setFocused(false) }
    return resigned
  }

  /// Right-click on the row's main area: the row's context menu.
  override func menu(for event: NSEvent) -> NSMenu? { superview?.menu(for: event) }

  /// Ctrl-click opens the row's context menu instead of running the action.
  override func mouseDown(with event: NSEvent) {
    if event.modifierFlags.contains(.control), let row = superview as? ExtensionsPanelRow {
      row.showMenu()
      return
    }
    super.mouseDown(with: event)
  }
}

/// The row's pin toggle (design: "Pin <name>", pressed when pinned): lit with the filled pin when pinned, a quiet pin
/// otherwise. VoiceOver reads it as a toggle button with its state; the state changes only when the engine reports the
/// new pin, never on the click itself.
@MainActor
final class ExtensionsPinToggle: ShellIconButton {
  static let symbol = "pin"
  /// The fill behind a pinned pin. Off in Settings (#970): there the filled glyph says it; hover keeps its.
  var showsPinnedFill = true { didSet { isLit = isOn && showsPinnedFill } }

  /// Pinned: the toggle is pressed.
  var isOn = false {
    didSet {
      guard isOn != oldValue else { return }
      setAccessibilityValueWithCell(isOn)
      restColor = isOn ? ShellTokens.primaryText : ShellTokens.controlIcon
      isLit = isOn && showsPinnedFill
      symbolName = isOn ? "pin.fill" : Self.symbol
    }
  }

  init() {
    super.init(frame: NSRect(x: 0, y: 0, width: ExtensionsPanelMetrics.buttonSize,
                             height: ExtensionsPanelMetrics.buttonSize))
    size = ControlStyle.normal
    symbolName = Self.symbol
    hoverScope = .activeAlways
    setAccessibilityRole(.checkBox)
    setAccessibilitySubrole(.toggle)
    cell?.setAccessibilityRole(.checkBox)
    cell?.setAccessibilitySubrole(.toggle)
    setAccessibilityValueWithCell(false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  /// Off, a pinned toggle still looks pressed, dimmed like its glyph (#917).
  override var displayedFill: RGBA? {
    guard !isEnabled, isLit else { return super.displayedFill }
    var fill = ControlStyle.iconFill(hovering: false, pressing: false, isOn: true)?.resolve(drawnFlavor)
    fill?.alpha *= Double(ControlStyle.iconOffOpacity)
    return fill
  }

  override var acceptsFirstResponder: Bool { isEnabled }
  override var canBecomeKeyView: Bool { isEnabled }
  override func accessibilityValue() -> Any? { isOn }
  override func menu(for event: NSEvent) -> NSMenu? { superview?.menu(for: event) }
}

/// The 10 pt grip at a pinned row's leading edge (six dots). Pressing it lifts the row; dragging moves it among the
/// pinned rows. The pointer becomes the open hand over it. Hidden from accessibility: Move Up and Move Down are the
/// row's actions there.
@MainActor
final class ExtensionsGripView: NSView {
  var onBegin: (@MainActor (NSPoint) -> Void)?
  var onMove: (@MainActor (NSPoint) -> Void)?
  var onEnd: (@MainActor () -> Void)?
  private let dots = CAShapeLayer()

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layer?.addSublayer(dots)
    setAccessibilityElement(false)
    restyle()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func layout() {
    super.layout()
    let path = CGMutablePath()
    let top = (bounds.height - 14) / 2
    for row in 0..<3 {
      for column in 0..<2 {
        let center = CGPoint(x: (bounds.width - 10) / 2 + 3 + CGFloat(column) * 4, y: top + 3 + CGFloat(row) * 4)
        path.addEllipse(in: CGRect(x: center.x - 1.1, y: center.y - 1.1, width: 2.2, height: 2.2))
      }
    }
    ArchiveMotion.set {
      dots.frame = bounds
      dots.path = path
    }
  }

  override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
  override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); restyle() }

  private func restyle() {
    var color = ShellTokens.primaryText.resolve(archiveFlavor)
    color.alpha *= 0.55
    ArchiveMotion.set { dots.fillColor = color.cgColor }
  }

  private func listPoint(_ event: NSEvent) -> NSPoint {
    (superview?.superview ?? self).convert(event.locationInWindow, from: nil)
  }

  /// The closed hand is pushed while the row is lifted.
  private(set) var holdsCursor = false

  override func mouseDown(with event: NSEvent) {
    // Ctrl-click is a context click (#596): AppKit shows the row's menu.
    guard !event.modifierFlags.contains(.control) else { super.mouseDown(with: event); return }
    NSCursor.closedHand.push()
    holdsCursor = true
    onBegin?(listPoint(event))
  }

  override func mouseDragged(with event: NSEvent) {
    guard holdsCursor else { return }
    onMove?(listPoint(event))
  }

  override func mouseUp(with event: NSEvent) {
    guard holdsCursor else { return }
    releaseCursor()
    onEnd?()
  }

  /// Pops the closed hand: on the drop, or when the row goes away or the drag is cancelled mid-gesture.
  func releaseCursor() {
    guard holdsCursor else { return }
    holdsCursor = false
    NSCursor.pop()
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow == nil { releaseCursor() }
    super.viewWillMove(toWindow: newWindow)
  }
}
