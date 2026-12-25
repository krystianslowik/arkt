import AppKit
import QuartzCore

/// The Library button in the sidebar's bottom bar (design/downloads, direction B): the download glyph, with a graphite
/// ring that fills while files download. When everything finished it shows a check, and a small dot (also for a failed
/// or held file) until the Library is opened. Idle it is one quiet glyph, so a browser that never downloads shows
/// nothing extra. A click toggles the popover; hovering it opens nothing (#987).
@MainActor
public final class LibraryButton: SidebarBarButton {
  static let symbols = (idle: "arrow.down.to.line", done: "checkmark", attention: "exclamationmark")

  private let ring = ProgressRing()
  private let dot = CALayer()
  private(set) public var ringState: DownloadsRingState = .idle
  var reduceMotion: @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion } {
    didSet { ring.reduceMotion = reduceMotion }
  }
  /// The clock the ring's tween reads (tests step it by hand).
  var now: @MainActor () -> CFTimeInterval = { CACurrentMediaTime() } {
    didSet { ring.now = now }
  }

  public init() {
    super.init(frame: .zero)
    layer?.addSublayer(ring.layer)
    dot.cornerRadius = DownloadsMetrics.dotSize / 2
    dot.isHidden = true
    layer?.addSublayer(dot)
    setAccessibilityIdentifierWithCell(AXID.Downloads.libraryButton)
    apply(.idle)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  /// The ring's arc position, for tests.
  var ringStrokeEnd: Double { ring.arcStrokeEnd }
  var ringAnimation: CABasicAnimation? { ring.arcAnimation }
  var ringIsShown: Bool { ring.showsRing }
  var dotIsShown: Bool { !dot.isHidden }
  var ringShownFraction: Double { ring.shownFraction }
  var ringLastStep: ProgressStep? { ring.lastStep }
  var glyphName: String {
    switch ringState {
    case .idle, .active: Self.symbols.idle
    case .done: Self.symbols.done
    case .attention: Self.symbols.attention
    }
  }

  /// Shows `next`: the arc eases to the whole's progress; the glyph and the dot follow the state.
  public func apply(_ next: DownloadsRingState) {
    ringState = next
    switch next {
    case .active(let fraction):
      ring.showsRing = true
      ring.setFraction(fraction ?? 0.25, attached: window != nil)
    case .idle, .done, .attention:
      ring.showsRing = false
      ring.setFraction(0, attached: false)
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    dot.isHidden = !(next == .done || next == .attention)
    CATransaction.commit()
    let label = DownloadsFormat.libraryButtonLabel(next)
    if accessibilityLabel() != label {
      setNameAndToolTip(label)
    }
    // A moving ring changes no glyph or colour: only the arc above and the label change, not the image.
    let rest = next == .idle ? ShellTokens.sidebarForeground : ShellTokens.primaryText
    if restColor != rest { restColor = rest }
    symbolName = glyphName
  }

  /// The chrome's flavor, set by the sidebar; nil follows the appearance.
  var flavor: ThemeFlavor? {
    get { iconFlavor }
    set { iconFlavor = newValue }
  }

  /// The ring's and the dot's colours with the glyph's.
  override func restyle(fading: Bool = false) {
    super.restyle(fading: fading)
    let flavor = drawnFlavor
    ring.restyle(flavor: flavor)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    dot.backgroundColor = DownloadsTokens.dot.resolve(flavor).cgColor
    CATransaction.commit()
  }

  override public func layout() {
    super.layout()
    let side = DownloadsMetrics.ringSize
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    ring.layer.frame = NSRect(x: ((bounds.width - side) / 2).rounded(), y: ((bounds.height - side) / 2).rounded(),
                              width: side, height: side)
    ring.layoutRing()
    let size = DownloadsMetrics.dotSize
    dot.frame = NSRect(x: ring.layer.frame.maxX - size - 1, y: ring.layer.frame.maxY - size - 1, width: size, height: size)
    CATransaction.commit()
  }
}
