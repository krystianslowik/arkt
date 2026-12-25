import AppKit

/// The large outline that fades into the card of a page without a page (design/look-2027/README.md, "The large
/// symbol"). Decoration: no clicks, no accessibility, no motion.
@MainActor
final class PageSymbolView: NSView {
  struct Symbol: Hashable, Sendable {
    var name: String
    var weight: NSFont.Weight
  }

  /// One drawing: a symbol in a tone, at the largest size it is shown at on a display.
  struct Drawing: Hashable, Sendable {
    var symbol: Symbol
    var tone: ThemeFlavor
    var pixels: Int
  }

  static let strength: Float = 0.24
  nonisolated static let onLight = RGBA.srgb(hex: 0x0E0F10)
  nonisolated static let onDark = RGBA.white(1)

  var symbol: Symbol? { didSet { if symbol != oldValue { refreshDrawing() } } }
  /// The card's text tone.
  var tone = ThemeFlavor.light { didSet { if tone != oldValue { refreshDrawing() } } }
  override var isHidden: Bool { didSet { if isHidden != oldValue { refreshDrawing() } } }
  /// The box stands at the leading edge: the fade mirrors, the symbol does not.
  var isMirrored = false { didSet { if isMirrored != oldValue { placeFade() } } }
  /// What the picture shows, or will show once it is drawn.
  private(set) var drawing: Drawing?
  /// The drawing under way (tests wait for it).
  private(set) var pendingDrawing: Task<Void, Never>?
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
    isHidden = true                                   // the page shows it when it has a place for it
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
    refreshDrawing()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    refreshDrawing()
  }

  /// Draws the symbol once it shows in a window, away from the main thread: 1080 pixels square take longer than a
  /// frame. A drawing made before is there at once.
  private func refreshDrawing() {
    guard !isHidden, window != nil else { return }
    let wanted = symbol.map {
      Drawing(symbol: $0, tone: tone, pixels: Int(PageNoticeLayout.maxSymbol * shellBackingScale))
    }
    guard wanted != drawing else { return }
    drawing = wanted
    pendingDrawing = nil
    let known = wanted.flatMap { wanted in Self.drawn.first { $0.drawing == wanted }?.image }
    ArchiveMotion.set { picture.contents = known }
    guard let wanted, known == nil else { return }
    pendingDrawing = Task { [weak self] in
      guard let image = await Self.render(wanted) else { return }
      if !Self.drawn.contains(where: { $0.drawing == wanted }) {
        Self.drawn = Array(Self.drawn.suffix(1)) + [(drawing: wanted, image: image)]
      }
      guard let self, self.drawing == wanted else { return }
      ArchiveMotion.set { self.picture.contents = image }
    }
  }

  /// The last two drawings, 4.7 MB each at 2x: an empty Space in a light and in a dark theme.
  private static var drawn: [(drawing: Drawing, image: CGImage)] = []

  /// The picture's image is there (tests).
  var hasPicture: Bool { picture.contents != nil }

  @concurrent
  private nonisolated static func render(_ drawing: Drawing) async -> CGImage? {
    image(drawing.symbol, color: drawing.tone == .dark ? onDark : onLight, pixels: drawing.pixels)
  }

  // MARK: The drawn outline

  /// A square picture whose edges the drawn outline touches on its longer side, centered on the other.
  nonisolated static func image(_ symbol: Symbol, color: RGBA, pixels: Int) -> CGImage? {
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
  private nonisolated static func outline(of symbol: Symbol) -> CGRect? {
    guard let image = configured(symbol, pointSize: measuredSize) else { return nil }
    let width = Int(image.size.width.rounded(.up)), height = Int(image.size.height.rounded(.up))
    guard let context = bitmap(width, height) else { return nil }
    draw(image, in: CGRect(origin: .zero, size: image.size), context)
    return drawnBox(context)
  }

  /// The box of the pixels that are at least half covered, origin bottom-left.
  nonisolated static func drawnBox(_ context: CGContext) -> CGRect? {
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

  private nonisolated static let measuredSize: CGFloat = 400

  private nonisolated static func configured(_ symbol: Symbol, pointSize: CGFloat) -> NSImage? {
    NSImage(systemSymbolName: symbol.name, accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: pointSize, weight: symbol.weight))
  }

  nonisolated static func bitmap(_ width: Int, _ height: Int) -> CGContext? {
    CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
  }

  private nonisolated static func draw(_ image: NSImage, in rect: CGRect, _ context: CGContext) {
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    image.draw(in: rect)
    NSGraphicsContext.restoreGraphicsState()
  }
}
