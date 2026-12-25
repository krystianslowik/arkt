import AppKit

/// The Return key cap on the selected row: the shared one (`KeyCapLayer`) in the command bar's flavor. Decorative: the
/// row's verb says what it does.
@MainActor
final class CommandBarKeyCapView: NSView {
  private(set) var text = ""
  private var flavor: ThemeFlavor = .dark
  private let cap = KeyCapLayer()

  override var isFlipped: Bool { true }

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.addSublayer(cap)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func configure(_ text: String, flavor: ThemeFlavor) {
    guard text != self.text || flavor != self.flavor else { return }
    self.text = text
    self.flavor = flavor
    draw()
    invalidateIntrinsicContentSize()
  }

  override func isAccessibilityElement() -> Bool { false }

  private func draw() {
    cap.show(text, at: .zero, fill: ShellTokens.controlFill1.resolve(flavor),
             text: ShellTokens.primaryText.resolve(flavor),
             edge: ControlStyle.increaseContrast() ? AlertTokens.increasedContrastEdge.resolve(flavor) : nil,
             scale: shellBackingScale)
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    draw()
  }

  override var intrinsicContentSize: NSSize { size }
  /// Square for one glyph; wider for a word.
  var size: NSSize { KeyCapLayer.size(of: text) }
}
