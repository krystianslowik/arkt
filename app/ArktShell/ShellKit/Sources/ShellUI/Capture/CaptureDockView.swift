import AppKit

/// The dock under a capture's frame (#646, design/capture): Full Page, a divider, Cancel and Capture.
@MainActor
final class CaptureDockView: NSView {
  private static let padding: CGFloat = (CaptureGeometry.dockHeight - ControlStyle.normal.height) / 2
  private static let dividerHeight: CGFloat = 16

  let fullPageButton = ArchivePillButton(style: .quiet, title: "Full Page")
  let cancelButton = ArchivePillButton(style: .quiet, title: "Cancel")
  let captureButton = ArchivePillButton(style: .primary, title: "Capture")
  private let surface = ShadowPathLayer()
  private let contact = ShadowPathLayer()
  private let divider = CALayer()
  private let offersFullPage: Bool

  /// `offersFullPage`: whether the engine captures full pages.
  init(offersFullPage: Bool) {
    self.offersFullPage = offersFullPage
    super.init(frame: .zero)
    wantsLayer = true
    layer?.masksToBounds = false
    captureButton.shortcut = "\u{21A9}"
    captureButton.setAccessibilityLabelWithCell("Capture")
    fullPageButton.setAccessibilityLabelWithCell("Full Page")
    cancelButton.setAccessibilityLabelWithCell("Cancel")
    fullPageButton.setAccessibilityIdentifierWithCell(AXID.Capture.fullPage)
    cancelButton.setAccessibilityIdentifierWithCell(AXID.Capture.cancel)
    captureButton.setAccessibilityIdentifierWithCell(AXID.Capture.capture)
    for sublayer in [contact, surface] {
      ControlStyle.round(sublayer, corner: ControlStyle.groupCorner)
      layer?.addSublayer(sublayer)
    }
    surface.addSublayer(divider)
    for button in buttons.row { addSubview(button) }
    setAccessibilityElement(true)
    setAccessibilityRole(.toolbar)
    setAccessibilityLabel("Capture")
    setAccessibilityIdentifier(AXID.Capture.dock)
    showsFullPage = offersFullPage
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  var buttons: ButtonGroup { ButtonGroup(extra: [fullPageButton], cancel: cancelButton, action: captureButton) }

  override var isFlipped: Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }
  override var wantsUpdateLayer: Bool { true }
  /// A press between the buttons is not a new frame.
  override func mouseDown(with event: NSEvent) {}
  override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

  private var showsFullPage = true {
    didSet {
      fullPageButton.isHidden = !showsFullPage
      divider.isHidden = !showsFullPage
      needsLayout = true
    }
  }

  /// Drops Full Page where the row is wider than `width`, as in a narrow split pane; the menu still has it.
  func fit(_ width: CGFloat) {
    guard offersFullPage else { return }
    showsFullPage = true
    if self.width > width { showsFullPage = false }
  }

  /// The gap around the divider is the gap between buttons on both of its sides.
  private var dividerSpace: CGFloat { divider.isHidden ? 0 : ControlStyle.gap + 1 }

  var width: CGFloat { buttons.rowWidth + dividerSpace + 2 * Self.padding }

  override func layout() {
    super.layout()
    ArchiveMotion.set {
      surface.frame = bounds
      contact.frame = bounds
      var x = Self.padding
      for button in buttons.row {
        let width = ButtonGroup.width(of: button)
        button.frame = NSRect(x: x, y: Self.padding, width: width, height: ControlStyle.normal.height)
        x += width + ControlStyle.gap
        if button === fullPageButton {
          divider.frame = CGRect(x: x, y: (bounds.height - Self.dividerHeight) / 2, width: 1,
                                 height: Self.dividerHeight)
          x += dividerSpace
        }
      }
    }
  }

  override func updateLayer() {
    let flavor = archiveFlavor
    ArchiveMotion.set {
      CaptureStyle.float(surface, contact, flavor)
      divider.backgroundColor = ShellTokens.controlFill3.resolve(flavor).cgColor
    }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }
}

/// What the dock and the full page panel share.
@MainActor
enum CaptureStyle {
  /// The dialogs' surface, shadow and edge on two layers of the same shape, `contact` under `surface`. In a flipped
  /// view, where down is positive.
  static func float(_ surface: CALayer, _ contact: CALayer, _ flavor: ThemeFlavor) {
    surface.backgroundColor = AlertTokens.dialogSurface.resolve(flavor).cgColor
    contact.backgroundColor = surface.backgroundColor
    let edge = ControlStyle.increaseContrast() ? AlertTokens.increasedContrastEdge : AlertTokens.overlayEdge
    surface.borderColor = edge.resolve(flavor).cgColor
    surface.borderWidth = ControlStyle.increaseContrast() ? 1 : 0.5
    for (layer, drop) in zip([contact, surface], AlertTokens.overlayShadow.drops(flavor)) {
      (layer.shadowColor, layer.shadowOpacity, layer.shadowRadius) = (drop.color, drop.opacity, drop.radius)
      layer.shadowOffset = CGSize(width: 0, height: drop.offsetY)
    }
  }

  /// Fades `view` in and scales it from 0.97; Reduce Motion only fades it (design/capture, "Motion").
  static func appear(_ view: NSView, reduceMotion: Bool) {
    guard let layer = view.layer, view.window != nil else { return }
    let duration = reduceMotion ? PageInfoMotion.reducedAppearDuration : PageInfoMotion.appearDuration
    let fade = CABasicAnimation(keyPath: "opacity")
    (fade.fromValue, fade.toValue, fade.duration) = (0, 1, duration)
    fade.timingFunction = PageInfoMotion.firmFast
    layer.add(fade, forKey: fadeKey)
    guard !reduceMotion else { return }
    // About the center, wherever AppKit put the layer's anchor.
    let (x, y) = ((0.5 - layer.anchorPoint.x) * view.bounds.width, (0.5 - layer.anchorPoint.y) * view.bounds.height)
    var start = CATransform3DMakeTranslation(x, y, 0)
    start = CATransform3DScale(start, PageInfoMotion.appearScale, PageInfoMotion.appearScale, 1)
    start = CATransform3DTranslate(start, -x, -y, 0)
    let scale = CABasicAnimation(keyPath: "transform")
    (scale.fromValue, scale.duration) = (NSValue(caTransform3D: start), duration)
    scale.toValue = NSValue(caTransform3D: CATransform3DIdentity)
    scale.timingFunction = PageInfoMotion.firmFast
    layer.add(scale, forKey: scaleKey)
  }

  static let fadeKey = "captureFade"
  static let scaleKey = "captureScale"
}
