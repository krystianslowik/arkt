import AppKit
import Motion

/// The full screen hint's bar (#613, #626, design/full-screen/README.md): 36 high, one line around the "esc" key, with
/// an icon and the site in a page's hint. It takes no clicks, never the focus, and is not an element for VoiceOver: the
/// presenter announces the text. Its colors follow light or dark, not the page.
@MainActor
final class FullScreenHintView: NSView {
  static let maxWidth: CGFloat = 560
  static let sideMargin: CGFloat = 24
  static let topInset: CGFloat = 16
  static let keyHeight = ControlStyle.keyCapHeight
  static let leading = ControlStyle.barPadding
  static let trailing: CGFloat = 14
  static let gap: CGFloat = 8
  static let iconSize: CGFloat = 16
  /// The least room for a site's name before the words get shorter.
  static let minSiteWidth: CGFloat = 80
  static let fadeKey = "hintFade"
  static let dropKey = "hintDrop"
  static let fillKey = "hintFill"

  private(set) var hint: FullScreenModel.Hint
  private let words: FullScreenHintText
  private var dropLayers: [CALayer] = []
  let surfaceLayer = CALayer()
  private let icon = CALayer()
  private let before = ControlLabelLayer()
  let keyLayer = CALayer()
  /// The held share of the key, from its leading edge.
  let keyFill = CALayer()
  private let keyLabel = ControlLabelLayer()
  private let after = ControlLabelLayer()

  init(hint: FullScreenModel.Hint) {
    self.hint = hint
    words = FullScreenHintText(hint)
    super.init(frame: .zero)
    wantsLayer = true
    layer?.masksToBounds = false
    for _ in 0..<2 {
      let drop = CALayer()
      dropLayers.append(drop)
      layer?.addSublayer(drop)
    }
    ControlStyle.round(surfaceLayer, corner: ShellRadius.bar)
    ControlStyle.round(keyLayer, corner: ShellRadius.small)
    keyLayer.masksToBounds = true
    keyFill.anchorPoint = CGPoint(x: 0, y: 0.5)
    keyFill.isHidden = hint != .keepHolding
    keyLayer.addSublayer(keyFill)
    keyLayer.addSublayer(keyLabel)
    for part in [surfaceLayer, icon, before, keyLayer, after] { layer?.addSublayer(part) }
    hideFromAccessibility()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  // MARK: Layout

  private static let textFont = ShellType.body.font
  private static let siteFont = ShellType.bodyEmphasis.font
  private static let keyFont = KeyCapLayer.font

  private static func width(_ text: String, _ font: NSFont) -> CGFloat {
    ceil((text as NSString).size(withAttributes: [.font: font]).width)
  }

  /// Everything but the site's name.
  private func fixedWidth(_ words: FullScreenHintText) -> CGFloat {
    Self.leading + (words.symbol == nil ? 0 : Self.iconSize + Self.gap) + Self.width(words.before, Self.textFont)
      + Self.gap + keyWidth + (words.after.isEmpty ? 0 : Self.gap + Self.width(words.after, Self.textFont))
      + Self.trailing
  }

  private func siteWidth(_ words: FullScreenHintText) -> CGFloat {
    words.site.map { Self.width($0, Self.siteFont) } ?? 0
  }

  /// The full words, or the short ones where a bar `width` wide has no room for the site.
  func words(in width: CGFloat) -> FullScreenHintText {
    let room = width - fixedWidth(words)
    guard let short = words.short, room < min(siteWidth(words), Self.minSiteWidth) - 1 else { return words }
    return short
  }

  private var keyWidth: CGFloat { KeyCapLayer.size(of: "esc").width }

  func preferredSize(in available: CGFloat) -> CGSize {
    let limit = max(0, min(Self.maxWidth, available - 2 * Self.sideMargin))
    let shown = words(in: limit)
    return CGSize(width: min(limit, fixedWidth(shown) + siteWidth(shown)), height: ControlStyle.barHeight)
  }

  override func layout() {
    super.layout()
    draw()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    needsLayout = true
  }

  private func draw() {
    let flavor = archiveFlavor, scale = shellBackingScale, height = bounds.height
    let color = ShellTokens.primaryText.resolve(flavor), words = words(in: bounds.width)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }

    surfaceLayer.frame = bounds
    surfaceLayer.backgroundColor = BrandTokens.surfaceBrand.resolve(flavor).cgColor
    let increased = ControlStyle.increaseContrast()
    surfaceLayer.borderWidth = increased ? ShellTokens.increasedContrastEdgeWidth : 0.5
    surfaceLayer.borderColor =
      (increased ? ShellTokens.increasedContrastEdge : ShellTokens.toastEdge).resolve(flavor).cgColor
    for (drop, shadow) in zip(dropLayers, ShellTokens.toastShadow.drops(flavor)) {
      drop.frame = bounds
      drop.shadowPath = ControlStyle.path(in: bounds, corner: ShellRadius.bar)
      drop.shadowColor = shadow.color
      drop.shadowOpacity = shadow.opacity
      drop.shadowRadius = shadow.radius
      drop.shadowOffset = CGSize(width: 0, height: shadow.offsetY)
    }

    var x = Self.leading
    if let symbol = words.symbol {
      icon.frame = CGRect(x: x, y: (height - Self.iconSize) / 2, width: Self.iconSize, height: Self.iconSize)
      icon.contentsGravity = .resizeAspect
      icon.contentsScale = scale
      icon.contents = SymbolImageCache.shared.symbol(symbol, box: Self.iconSize, color: color, scale: scale)
        .cgImage(forProposedRect: nil, context: nil, hints: nil)
      x += Self.iconSize + Self.gap
    }
    let text = NSMutableAttributedString()
    if let site = words.site {
      let room = max(0, bounds.width - fixedWidth(words))
      let shown = FullScreenHintText.fit(site, in: room) { Self.width($0, Self.siteFont) }
      text.append(NSAttributedString(string: shown, attributes: [.font: Self.siteFont,
                                                                 .foregroundColor: color.nsColor()]))
    }
    let plain: [NSAttributedString.Key: Any] = [.font: Self.textFont, .foregroundColor: color.nsColor()]
    text.append(NSAttributedString(string: words.before, attributes: plain))
    let beforeWidth = ceil(text.size().width)
    show(before, text, x: x, width: beforeWidth, height: height, font: Self.textFont, scale: scale)
    x += beforeWidth + Self.gap

    keyLayer.frame = CGRect(x: x, y: (height - Self.keyHeight) / 2, width: keyWidth, height: Self.keyHeight)
    keyLayer.backgroundColor = ShellTokens.controlFill1.resolve(flavor).cgColor
    keyLayer.borderColor = ShellTokens.increasedContrastEdge.resolve(flavor).cgColor
    keyLayer.borderWidth = increased ? ShellTokens.increasedContrastEdgeWidth : 0
    keyFill.bounds = CGRect(origin: .zero, size: keyLayer.bounds.size)
    keyFill.position = CGPoint(x: 0, y: Self.keyHeight / 2)
    keyFill.backgroundColor = ShellTokens.controlFill3.resolve(flavor).cgColor
    let key = NSAttributedString(string: "esc", attributes: [.font: Self.keyFont, .foregroundColor: color.nsColor()])
    keyLabel.show(key, in: keyLayer.bounds.size, x: nil, inset: 0,
                  baseline: ControlStyle.baseline(height: Self.keyHeight, capHeight: Self.keyFont.capHeight,
                                                  scale: scale), scale: scale)
    x += keyWidth + Self.gap

    let rest = NSAttributedString(string: words.after, attributes: plain)
    show(after, rest, x: x, width: ceil(rest.size().width), height: height, font: Self.textFont, scale: scale)
  }

  private func show(_ label: ControlLabelLayer, _ text: NSAttributedString, x: CGFloat, width: CGFloat,
                    height: CGFloat, font: NSFont, scale: CGFloat) {
    let size = CGSize(width: width + 1, height: height)
    label.show(text, in: size, x: 0, inset: 0,
               baseline: ControlStyle.baseline(height: height, capHeight: font.capHeight, scale: scale), scale: scale)
    label.frame = CGRect(origin: CGPoint(x: x, y: 0), size: label.bounds.size)
  }

  // MARK: Motion

  /// In: opacity and 8 pt from above. Reduce Motion: opacity only, and the key does not fill.
  func animateIn(reduceMotion: Bool) {
    guard let layer else { return }
    layer.add(Self.animation("opacity", from: 0, to: 1, duration: 0.18), forKey: Self.fadeKey)
    guard !reduceMotion else {
      keyFill.isHidden = true
      return
    }
    // This view is flipped, so its layer's y points down or up with the superview.
    let above = superview?.isFlipped == true ? -8.0 : 8.0
    layer.add(Self.animation("transform.translation.y", from: above, to: 0, duration: 0.18), forKey: Self.dropKey)
    guard hint == .keepHolding else { return }
    let fill = CABasicAnimation(keyPath: "transform.scale.x")
    fill.fromValue = 0
    fill.toValue = 1
    fill.duration = FullScreenModel.holdToLeave - FullScreenModel.holdHintDelay
    keyFill.add(fill, forKey: Self.fillKey)
  }

  /// The key was let go: it is not filling any more.
  func stopFilling() {
    keyFill.removeAnimation(forKey: Self.fillKey)
    keyFill.isHidden = true
  }

  func animateOut(then done: @escaping @MainActor () -> Void) {
    guard let layer else { return done() }
    let from = Double(layer.presentation()?.opacity ?? layer.opacity)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    CATransaction.setCompletionBlock { MainActor.assumeIsolated(done) }
    layer.opacity = 0
    layer.add(Self.animation("opacity", from: from, to: 0, duration: 0.1), forKey: Self.fadeKey)
    CATransaction.commit()
  }

  private static func animation(_ keyPath: String, from: Double, to: Double,
                                duration: CFTimeInterval) -> CABasicAnimation {
    let animation = CABasicAnimation(keyPath: keyPath)
    animation.fromValue = from
    animation.toValue = to
    animation.duration = duration
    animation.timingFunction = MotionCurve.strongEaseOut.timingFunction
    return animation
  }
}
