import AppKit

/// A file's tile: its extension in white on a fixed mid-tone fill (the same in light and dark), or, for a blocked file, a
/// neutral fill with a warning glyph. Decoration: VoiceOver reads the row.
@MainActor
final class DownloadTileView: NSView {
  private(set) var kind = DownloadsFormat.kind(of: "")
  private(set) var isBlocked = false

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    setAccessibilityElement(false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }

  func configure(filename: String, blocked: Bool) {
    let next = DownloadsFormat.kind(of: filename)
    guard next != kind || blocked != isBlocked else { return }
    kind = next
    isBlocked = blocked
    needsDisplay = true
  }

  /// The fill drawn now, for tests.
  var displayedFill: RGBA {
    isBlocked ? DownloadsTokens.warnTileFill.resolve(archiveFlavor) : .srgb(hex: UInt32(kind.fillHex))
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    let radius = ControlStyle.corner(height: bounds.height)
    displayedFill.nsColor().setFill()
    ControlStyle.bezier(in: bounds, corner: radius).fill()
    if isBlocked {
      let color = ShellTokens.primaryText.resolve(archiveFlavor)
      let glyph = SymbolImageCache.shared.symbol("exclamationmark.circle", box: bounds.width * 0.5, color: color,
                                                 scale: shellBackingScale)
      let side = bounds.width * 0.5
      glyph.draw(in: NSRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side))
      return
    }
    let font = NSFont.systemFont(ofSize: max(7, (bounds.width * 0.29).rounded()), weight: .bold)
    let text = NSAttributedString(string: kind.label, attributes: [
      .font: font, .foregroundColor: DownloadsTokens.tileText.nsColor(), .kern: 0.2,
    ])
    let size = text.size()
    text.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
  }
}

/// A row's icon button (Cancel x, Show in Finder, Remove from list).
@MainActor
final class DownloadIconButton: ShellIconButton {
  convenience init(symbol: String, label: String) {
    self.init(symbol: symbol, label: label, size: ControlStyle.small)
  }
}
