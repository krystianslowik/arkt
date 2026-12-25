import AppKit

/// The large outline that fades into the card of a page without a page (design/look-2027/README.md, "The large
/// symbol"). Decoration: no clicks, no accessibility, no motion.
@MainActor
final class PageSymbolView: NSView {
  struct Symbol: Hashable {
    var name: String
    var weight: NSFont.Weight
  }

  static let strength: Float = 0.24
  static let onLight = RGBA.srgb(hex: 0x0E0F10)
  static let onDark = RGBA.white(1)

  var symbol: Symbol? { didSet { if symbol != oldValue { redraw() } } }
  /// The card's text tone.
  var tone = ThemeFlavor.light { didSet { if tone != oldValue { redraw() } } }
  /// The box stands at the leading edge: the fade mirrors, the symbol does not.
  var isMirrored = false { didSet { if isMirrored != oldValue { placeFade() } } }
  private let picture = CALayer()
  private let fade = CAGradientLayer()

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    picture.contentsGravity = .resize
    picture.minificationFilter = .trilinear
    picture.opacity = Self.strength
    fade.colors = [CGColor(gray: 0, alpha: 1), CGColor(gray: 0, alpha: 0.12)]
    fade.locations = [0.25, 0.85]
    picture.mask = fade
    layer?.addSublayer(picture)
    placeFade()
    hideFromAccessibility()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  /// CSS `linear-gradient(215deg)` over the square, in unit coordinates with y up: from the top trailing corner to
  /// the bottom leading one.
  private func placeFade() {
    let angle = 215 * Double.pi / 180
    let half = (abs(sin(angle)) + abs(cos(angle))) / 2
    let x = sin(angle) * half * (isMirrored ? -1 : 1), y = cos(angle) * half
    ArchiveMotion.set {
      fade.startPoint = CGPoint(x: 0.5 - x, y: 0.5 - y)
      fade.endPoint = CGPoint(x: 0.5 + x, y: 0.5 + y)
    }
  }

  override func layout() {
    super.layout()
    ArchiveMotion.set {
      picture.frame = bounds
      fade.frame = bounds
    }
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    redraw()
  }

  private func redraw() {
    let color = tone == .dark ? Self.onDark : Self.onLight
    let side = PageNoticeLayout.maxSymbol * shellBackingScale
    ArchiveMotion.set { picture.contents = symbol.flatMap { Self.image($0, color: color, pixels: Int(side)) } }
  }

  // MARK: The drawn outline

  /// A square picture whose edges the drawn outline touches on its longer side, centered on the other.
  static func image(_ symbol: Symbol, color: RGBA, pixels: Int) -> CGImage? {
    guard let outline = outline(of: symbol), let context = bitmap(pixels, pixels) else { return nil }
    let scale = CGFloat(pixels) / max(outline.width, outline.height)
    guard let image = configured(symbol, pointSize: measuredSize * scale) else { return nil }
    // The symbol drawn at the final size, so its edges are sharp, with its outline's middle on the square's.
    let size = image.size
    let measured = configured(symbol, pointSize: measuredSize)?.size ?? size
    let grown = CGSize(width: size.width / measured.width, height: size.height / measured.height)
    let origin = CGPoint(x: CGFloat(pixels) / 2 - outline.midX * grown.width,
                         y: CGFloat(pixels) / 2 - outline.midY * grown.height)
    draw(image, in: CGRect(origin: origin, size: size), context)
    context.setBlendMode(.sourceIn)
    context.setFillColor(color.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: pixels, height: pixels))
    return context.makeImage()
  }

  /// Where the symbol draws at `measuredSize`, in its image's points: `NSImage.size` has empty space around it.
  static func outline(of symbol: Symbol) -> CGRect? {
    if let known = outlines[symbol] { return known }
    guard let image = configured(symbol, pointSize: measuredSize) else { return nil }
    let width = Int(image.size.width.rounded(.up)), height = Int(image.size.height.rounded(.up))
    guard let context = bitmap(width, height) else { return nil }
    draw(image, in: CGRect(origin: .zero, size: image.size), context)
    guard let box = drawnBox(context) else { return nil }
    outlines[symbol] = box
    return box
  }

  /// The box of the pixels that are at least half covered, origin bottom-left.
  static func drawnBox(_ context: CGContext) -> CGRect? {
    guard let data = context.data else { return nil }
    let bytes = data.assumingMemoryBound(to: UInt8.self)
    var minX = Int.max, maxX = -1, minY = Int.max, maxY = -1
    for row in 0..<context.height {
      for column in 0..<context.width where bytes[row * context.bytesPerRow + column * 4 + 3] >= 128 {
        minX = min(minX, column); maxX = max(maxX, column)
        minY = min(minY, row); maxY = max(maxY, row)
      }
    }
    guard maxX >= 0 else { return nil }
    return CGRect(x: minX, y: context.height - 1 - maxY, width: maxX - minX + 1, height: maxY - minY + 1)
  }

  private static let measuredSize: CGFloat = 400
  private static var outlines: [Symbol: CGRect] = [:]

  private static func configured(_ symbol: Symbol, pointSize: CGFloat) -> NSImage? {
    NSImage(systemSymbolName: symbol.name, accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: pointSize, weight: symbol.weight))
  }

  static func bitmap(_ width: Int, _ height: Int) -> CGContext? {
    CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
  }

  private static func draw(_ image: NSImage, in rect: CGRect, _ context: CGContext) {
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    image.draw(in: rect)
    NSGraphicsContext.restoreGraphicsState()
  }
}
