import AppKit
import EngineAPI

/// The panel over the page while an engine copies all of it (#646, design/capture `fullpage`): a drawn strip of the
/// page that fills, the part it is at, a progress bar and Stop.
@MainActor
final class FullPagePanelView: NSView {
  static let size = CGSize(width: 320, height: 200)
  /// Without the strip, for a page that is too small for it.
  private static let compactSize = CGSize(width: 220, height: 168)
  private static let padding: CGFloat = 16
  private static let strip = CGSize(width: 84, height: 168)
  private static let gap: CGFloat = 16
  private static let barHeight: CGFloat = 3
  /// The strip's drawn lines, in its own points: the page is not shown, only how far the copy is.
  private static let lines: [CGRect] = [
    CGRect(x: 8, y: 10, width: 44, height: 5), CGRect(x: 8, y: 21, width: 68, height: 3),
    CGRect(x: 8, y: 28, width: 60, height: 3), CGRect(x: 8, y: 38, width: 68, height: 30),
    CGRect(x: 8, y: 75, width: 68, height: 3), CGRect(x: 8, y: 82, width: 52, height: 3),
    CGRect(x: 8, y: 92, width: 32, height: 24), CGRect(x: 44, y: 92, width: 32, height: 24),
    CGRect(x: 8, y: 123, width: 68, height: 3), CGRect(x: 8, y: 130, width: 60, height: 3),
    CGRect(x: 8, y: 140, width: 68, height: 18),
  ]

  let titleField = NSTextField(labelWithString: "Capturing the full page")
  let detailField = NSTextField(wrappingLabelWithString: "")
  let progressBar = ProgressBarView(frame: .zero)
  let stopButton = ArchivePillButton(style: .neutral, title: "Stop")
  private let surface = ShadowPathLayer()
  private let contact = ShadowPathLayer()
  private let page = CALayer()
  private let blocks = FullPagePanelView.lines.map { _ in CALayer() }
  private(set) var progress: FullPageProgress?

  init() {
    super.init(frame: CGRect(origin: .zero, size: Self.size))
    wantsLayer = true
    layer?.masksToBounds = false
    for sublayer in [contact, surface] {
      ControlStyle.round(sublayer, corner: ShellRadius.sheet)
      layer?.addSublayer(sublayer)
    }
    ControlStyle.round(page, corner: ControlStyle.smallCorner)
    page.borderWidth = 0.5
    surface.addSublayer(page)
    for (block, frame) in zip(blocks, Self.lines) {
      block.frame = frame
      page.addSublayer(block)
    }
    titleField.font = ShellType.bodyEmphasis.font
    detailField.font = ShellType.caption.font
    detailField.isSelectable = false
    stopButton.setAccessibilityLabelWithCell("Stop")
    stopButton.setAccessibilityIdentifierWithCell(AXID.Capture.stop)
    progressBar.setAccessibilityLabel("Capturing the full page")
    progressBar.setAccessibilityIdentifier(AXID.Capture.progress)
    for view in [titleField, detailField, progressBar, stopButton] as [NSView] { addSubview(view) }
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel("Capture")
    setAccessibilityIdentifier(AXID.Capture.panel)
    show(nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }
  override var wantsUpdateLayer: Bool { true }

  /// The panel's size over a page of `page`: a small one, as in a narrow split pane, gets it without the strip.
  static func size(in page: CGSize) -> CGSize {
    let room = CGSize(width: page.width - 2 * CaptureGeometry.margin, height: page.height - 2 * CaptureGeometry.margin)
    if room.width >= size.width, room.height >= size.height { return size }
    return CGSize(width: min(compactSize.width, room.width), height: compactSize.height)
  }

  var showsStrip: Bool { bounds.width >= Self.size.width && bounds.height >= Self.size.height }

  /// The part being copied counts as not yet copied.
  func show(_ progress: FullPageProgress?) {
    self.progress = progress
    let start = progress.map { "Part \($0.part) of \($0.count). " } ?? ""
    detailField.stringValue = start + "Scroll stays where it is; the page is copied as it loads."
    needsLayout = true                                // the text can take a line more than before
    let done = progress.map { Double($0.part - 1) / Double(max(1, $0.count)) } ?? 0
    progressBar.setFraction(done)
    ArchiveMotion.set {
      for (block, frame) in zip(blocks, Self.lines) {
        block.opacity = frame.maxY / Self.strip.height <= done ? 1 : 0.35
      }
    }
  }

  override func layout() {
    super.layout()
    ArchiveMotion.set {
      surface.frame = bounds
      contact.frame = bounds
      page.isHidden = !showsStrip
      page.frame = CGRect(x: Self.padding, y: (bounds.height - Self.strip.height) / 2, width: Self.strip.width,
                          height: Self.strip.height)
    }
    let x = showsStrip ? Self.padding + Self.strip.width + Self.gap : Self.padding
    let width = bounds.width - x - Self.padding
    let titleHeight = ceil(titleField.intrinsicContentSize.height)
    titleField.frame = NSRect(x: x, y: Self.padding, width: width, height: titleHeight)
    let detail = detailField.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 400)).height ?? 0
    detailField.frame = NSRect(x: x, y: titleField.frame.maxY + 4, width: width, height: ceil(detail))
    progressBar.frame = NSRect(x: x, y: detailField.frame.maxY + 12, width: width, height: Self.barHeight)
    let stop = ButtonGroup.width(of: stopButton)
    stopButton.frame = NSRect(x: x, y: bounds.height - Self.padding - ControlStyle.normal.height, width: stop,
                              height: ControlStyle.normal.height)
  }

  override func updateLayer() {
    let flavor = archiveFlavor
    titleField.textColor = ShellTokens.primaryText.resolve(flavor).nsColor()
    detailField.textColor = ShellTokens.secondaryText.resolve(flavor).nsColor()
    ArchiveMotion.set {
      CaptureStyle.float(surface, contact, flavor)
      page.backgroundColor = CGColor(gray: 1, alpha: 1)                     // a page, in dark too
      page.borderColor = AlertTokens.overlayEdge.resolve(flavor).cgColor
      for block in blocks { block.backgroundColor = ShellTokens.controlFill3.resolve(.light).cgColor }
    }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }
}
