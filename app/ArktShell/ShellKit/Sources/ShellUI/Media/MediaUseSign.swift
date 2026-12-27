import AppKit
import EngineAPI

extension TabMediaUse {
  /// Each used device with its symbol, in the order they are drawn and read.
  private static let devices: [(TabMediaUse, symbol: String, spoken: String)] = [
    (.camera, "video", "camera in use"),
    (.microphone, "mic", "microphone in use"),
    (.screen, "rectangle.inset.filled.and.person.filled", "screen shared"),
  ]

  var symbolNames: [String] { Self.devices.filter { contains($0.0) }.map(\.symbol) }

  /// What VoiceOver reads, "camera in use, microphone in use"; nil for none.
  var spoken: String? {
    let parts = Self.devices.filter { contains($0.0) }.map(\.spoken)
    return parts.isEmpty ? nil : parts.joined(separator: ", ")
  }
}

/// The one sign for a page that uses the camera, the microphone or a shared screen (#117, BH-189): a green dot, then a
/// glyph for each. Rows, the address bars, the Tab Switcher and the media tray all draw this view; the owner sets its
/// frame (`width(of:)` by `height`), and says the use itself to VoiceOver. It takes no clicks and never moves.
@MainActor
final class MediaUseSign: NSView {
  static let height: CGFloat = 12
  static let dotSize: CGFloat = 7
  static let glyphSize: CGFloat = 12
  static let gap: CGFloat = 5
  /// The green of the system's own camera sign.
  static let dotColor = TokenPair(light: RGBA(red: 0x28 / 255, green: 0xA7 / 255, blue: 0x45 / 255, alpha: 1),
                                  dark: RGBA(red: 0x30 / 255, green: 0xD1 / 255, blue: 0x58 / 255, alpha: 1))

  /// The dot, which the owner places and colors.
  static func makeDot() -> CAShapeLayer {
    let dot = CAShapeLayer()
    dot.path = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: dotSize, height: dotSize), transform: nil)
    return dot
  }

  /// 0 for a page that uses nothing.
  static func width(of use: TabMediaUse) -> CGFloat {
    use.isEmpty ? 0 : dotSize + CGFloat(use.symbolNames.count) * (gap + glyphSize)
  }

  var use: TabMediaUse = [] {
    didSet {
      guard use != oldValue else { return }
      isHidden = use.isEmpty
      draw()
    }
  }
  var flavor: ThemeFlavor = .light { didSet { if flavor != oldValue { draw() } } }
  private let dot = MediaUseSign.makeDot()
  private var glyphs: [CALayer] = []

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    isHidden = true
    autoresizingMask = []
    layer?.addSublayer(dot)
    hideFromAccessibility()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override var mouseDownCanMoveWindow: Bool { false }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    draw()
  }

  /// Puts the sign's trailing edge at `maxX`, centered on `midY`, and returns its leading edge.
  @discardableResult
  func place(maxX: CGFloat, midY: CGFloat) -> CGFloat {
    let width = Self.width(of: use)
    frame = NSRect(x: maxX - width, y: (midY - Self.height / 2).rounded(), width: width, height: Self.height)
    return frame.minX
  }

  private func draw() {
    guard !use.isEmpty else { return }
    let names = use.symbolNames
    let scale = shellBackingScale
    let color = ShellTokens.primaryText.resolve(flavor)
    ArchiveMotion.set {
      dot.fillColor = Self.dotColor.resolve(flavor).cgColor
      dot.frame = CGRect(x: 0, y: (Self.height - Self.dotSize) / 2, width: Self.dotSize, height: Self.dotSize)
      while glyphs.count < names.count {
        let glyph = CALayer()
        layer?.addSublayer(glyph)
        glyphs.append(glyph)
      }
      for (index, glyph) in glyphs.enumerated() {
        glyph.isHidden = index >= names.count
        guard index < names.count else { continue }
        glyph.contentsScale = scale
        glyph.contents = SymbolImageCache.shared
          .symbol(names[index], box: Self.glyphSize, weight: .medium, color: color, scale: scale)
          .cgImage(forProposedRect: nil, context: nil, hints: nil)
        glyph.frame = CGRect(x: Self.dotSize + Self.gap + CGFloat(index) * (Self.glyphSize + Self.gap), y: 0,
                             width: Self.glyphSize, height: Self.glyphSize)
      }
    }
  }
}
