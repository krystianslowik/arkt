import AppKit

/// One key cap (#1196, design/look-2027/README.md), the same in Settings, the command bar and the Shortcuts pane: 20
/// high, at least 20 wide, corner 6, 11 medium on the first step, no edge.
@MainActor
final class KeyCapLayer: CALayer {
  private let label = ControlLabelLayer()

  nonisolated override init() {
    super.init()
    MainActor.assumeIsolated {
      cornerRadius = ControlStyle.smallCorner
      cornerCurve = .continuous
      addSublayer(label)
    }
  }

  nonisolated override init(layer: Any) { super.init(layer: layer) }

  @available(*, unavailable)
  nonisolated required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  static var font: NSFont { .systemFont(ofSize: ControlStyle.keyCapFontSize, weight: .medium) }

  static func size(of key: String) -> CGSize {
    let text = ceil((key as NSString).size(withAttributes: [.font: font]).width)
    let height = ControlStyle.keyCapHeight
    return CGSize(width: key.count > 1 ? max(height, text + 2 * ControlStyle.keyCapPadding) : max(height, text),
                  height: height)
  }

  /// The key drawn now.
  var key: String { label.text?.string ?? "" }

  func show(_ key: String, at origin: CGPoint, fill: RGBA, text: RGBA, edge: RGBA?, scale: CGFloat) {
    let size = Self.size(of: key)
    ArchiveMotion.set {
      frame = CGRect(origin: origin, size: size)
      backgroundColor = fill.cgColor
      borderColor = edge?.cgColor
      borderWidth = edge == nil ? 0 : 1
      label.show(NSAttributedString(string: key, attributes: [.font: Self.font, .foregroundColor: text.nsColor()]),
                 in: size, x: nil, inset: 0,
                 baseline: ControlStyle.baseline(height: size.height, capHeight: Self.font.capHeight, scale: scale),
                 scale: scale)
    }
  }
}
