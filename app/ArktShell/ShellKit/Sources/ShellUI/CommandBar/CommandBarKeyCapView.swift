import AppKit

/// The Return key cap on the selected row (design/look-2027/README.md, group 7): the look of the shared cap
/// (`KeyCapLayer`) with the symbol instead of a letter, 22 wide. Decorative: the row's verb says what it does.
@MainActor
final class CommandBarKeyCapView: NSView {
  private var flavor: ThemeFlavor = .dark
  private let glyph = CALayer()
  private var increasedContrast = false

  override var isFlipped: Bool { true }

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    ControlStyle.round(layer, corner: ControlStyle.smallCorner)
    layer?.addSublayer(glyph)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func configure(flavor: ThemeFlavor) {
    let increased = ControlStyle.increaseContrast()
    guard flavor != self.flavor || increased != increasedContrast || glyph.contents == nil else { return }
    self.flavor = flavor
    increasedContrast = increased
    draw()
  }

  override func isAccessibilityElement() -> Bool { false }

  private func draw() {
    let size = CommandBarGeometry.returnKeyCap
    let box = CommandBarGeometry.returnGlyphSize
    let image = SymbolImageCache.shared.symbol("return", box: box, weight: .medium,
                                               color: ShellTokens.primaryText.resolve(flavor), scale: shellBackingScale)
    ArchiveMotion.set {
      layer?.backgroundColor = ShellTokens.controlFill1.resolve(flavor).cgColor
      layer?.borderColor = AlertTokens.increasedContrastEdge.resolve(flavor).cgColor
      layer?.borderWidth = increasedContrast ? 1 : 0
      glyph.contents = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
      glyph.frame = CGRect(x: (size.width - box) / 2, y: (size.height - box) / 2, width: box, height: box)
    }
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    draw()
  }

  override var intrinsicContentSize: NSSize { CommandBarGeometry.returnKeyCap }
}
