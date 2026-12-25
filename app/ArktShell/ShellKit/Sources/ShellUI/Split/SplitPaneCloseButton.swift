import AppKit
import Motion

/// The close (X) at the top trailing corner of a split pane (#388, BH-121 "the X above a pane"): closes that pane the
/// way Cmd-W closes the focused one. Shown while the pointer is over the pane or the button has keyboard focus.
///
/// Never `isHidden` while its pane has a page, so VoiceOver and Full Keyboard Access always reach it; while not shown
/// it is transparent and takes no clicks (`hitTest` passes them to the page). It floats over the page, so the steps
/// lie on `toastSurface` with the `cardBorder` hairline. PARITY(NEEDS-RUNTIME-CHECK RT-37): Arc's exact chrome is
/// unmeasured.
@MainActor
public final class SplitPaneCloseButton: ShellIconButton {
  /// The Toolbar's button height, so it sits centered in the Toolbar strip when that shows.
  static let side = ControlStyle.small.height
  /// Distance from the card's top and trailing edges while the Toolbar is off (inside the 10 pt corner radius).
  static let inset: CGFloat = 8
  /// Full fade, 0 to 1 or back; an interrupted fade covers only what is left (`HoverCloseFade`).
  static let fadeDuration = FadeDuration.standard

  /// Shown: visible and clickable. Hover and keyboard focus show it; the pane card decides.
  public private(set) var isRevealed = false
  /// Read on every show or hide; tests replace it.
  var reducesMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
  /// Keyboard focus came or went; the card combines it with the hover.
  var onFocusChange: (@MainActor (Bool) -> Void)?
  private var generation = 0

  public override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    surface = ShellTokens.toastSurface
    surfaceEdge = ShellTokens.cardBorder
    symbolName = "xmark"
    ringRaisesHost = false                       // it lies under the find bar and the zoom bar
    alphaValue = 0
    // Explicit: AppKit reports a borderless button at alpha 0 as an unknown element.
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setNameAndToolTip("Close Pane")
    setAccessibilityIdentifier(AXID.Split.close)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  /// Clicks go to the page below while the button is not shown.
  public override func hitTest(_ point: NSPoint) -> NSView? {
    isRevealed ? super.hitTest(point) : nil
  }

  /// VoiceOver presses it whether or not the pointer has shown it.
  public override func accessibilityPerformPress() -> Bool {
    guard isEnabled, !isHidden else { return false }
    performClick(nil)
    return true
  }

  // MARK: Showing

  /// Fades to shown or hidden. With Reduce Motion, outside a window or `animated: false`, the change is immediate.
  func setRevealed(_ revealed: Bool, animated: Bool = true) {
    guard revealed != isRevealed else { return }
    isRevealed = revealed
    generation &+= 1
    let target: CGFloat = revealed ? 1 : 0
    guard animated, window != nil, !reducesMotion() else {
      layer?.removeAnimation(forKey: "opacity")
      alphaValue = target
      return
    }
    let start = layer?.presentation().map { CGFloat($0.opacity) } ?? alphaValue
    NSAnimationContext.runAnimationGroup { context in
      context.duration = HoverCloseFade.duration(from: start, to: target, full: Self.fadeDuration)
      context.timingFunction = MotionCurve.strongEaseOut.timingFunction
      context.allowsImplicitAnimation = true
      animator().alphaValue = target
    }
  }

  // MARK: Keyboard focus

  override func focusChanged(_ focused: Bool) {
    super.focusChanged(focused)
    onFocusChange?(focused)
  }
}
