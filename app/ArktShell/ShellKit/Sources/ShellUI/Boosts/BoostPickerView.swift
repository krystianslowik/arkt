import AppKit
import EngineAPI

/// Over the page while the user picks what to hide (#645, design/boosts/README.md, "Hiding an element"): the bar at the
/// top with the count, Undo and Done, and a blue outline around the element under the pointer with its name. The
/// pointer belongs to the page everywhere else: the engine reports what it is on.
@MainActor
final class BoostPickerView: NSView {
  static let barHeight = ControlStyle.barHeight
  static let barTop: CGFloat = 12
  static let labelHeight: CGFloat = 36
  static let outlineGap: CGFloat = 2
  static let outlineWidth: CGFloat = 2
  /// The system's blue in light and dark: it has to stand out from any page.
  static let blue = NSColor.systemBlue

  let bar = PanelView(frame: .zero)
  private let glyph = NSImageView()
  let promptLabel = TokenLabel(labelWithString: "Click what you want to hide")
  let countLabel = TokenLabel(labelWithString: "")
  let undoButton = ArchivePillButton(style: .quiet, title: "Undo")
  let doneButton = ArchivePillButton(style: .primary, title: "Done")

  let outline = CAShapeLayer()
  let details = PanelView(frame: .zero)
  let nameLabel = TokenLabel(labelWithString: "")
  let selectorLabel = TokenLabel(labelWithString: "")
  let hideButton = ArchivePillButton(style: .neutral, title: "Hide", metrics: .small)

  private(set) var element: BoostElement?
  /// Whether the pointer is on the element's details: what it covers of the page is not meant then. Tests replace it.
  lazy var isPointerOnLabel: @MainActor () -> Bool = { [weak self] in
    guard let self, !details.isHidden, let window else { return false }
    return details.bounds.contains(details.convert(window.mouseLocationOutsideOfEventStream, from: nil))
  }

  var onHide: (@MainActor (BoostElement) -> Void)?
  var onUndo: (@MainActor () -> Void)?
  var onDone: (@MainActor () -> Void)?

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    outline.lineWidth = Self.outlineWidth
    outline.isHidden = true
    layer?.addSublayer(outline)
    glyph.imageScaling = .scaleNone
    glyph.hideFromAccessibility()
    promptLabel.font = ShellType.rowTitle.font
    countLabel.font = ShellType.caption.font
    nameLabel.font = ShellType.captionEmphasis.font
    selectorLabel.font = .monospacedSystemFont(ofSize: ShellType.footnote.size, weight: .regular)
    for text in [promptLabel, nameLabel, selectorLabel] { text.lineBreakMode = .byTruncatingTail }
    for view in [glyph, promptLabel, countLabel, undoButton, doneButton] as [NSView] { bar.addSubview(view) }
    for view in [nameLabel, selectorLabel, hideButton] as [NSView] { details.addSubview(view) }
    details.isHidden = true
    for (button, action) in [(undoButton, #selector(undoPressed(_:))), (doneButton, #selector(donePressed(_:))),
                             (hideButton, #selector(hidePressed(_:)))] {
      button.target = self
      button.action = action
    }
    for button in [undoButton, doneButton] { button.ringGap = ControlStyle.barRingGap }
    undoButton.setAccessibilityIdentifierWithCell(AXID.Boosts.pickerUndo)
    doneButton.setAccessibilityIdentifierWithCell(AXID.Boosts.pickerDone)
    bar.setAccessibilityElement(true)
    bar.setAccessibilityRole(.group)
    bar.setAccessibilityLabel("Hide an element")
    bar.setAccessibilityIdentifier(AXID.Boosts.pickerBar)
    details.setAccessibilityElement(true)
    details.setAccessibilityRole(.group)
    addSubview(details)
    addSubview(bar)
    showCount(0)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }

  /// Only the bar and the label take the pointer.
  override func hitTest(_ point: NSPoint) -> NSView? {
    let hit = super.hitTest(point)
    return hit === self ? nil : hit
  }

  override func cancelOperation(_ sender: Any?) { onDone?() }

  override func keyDown(with event: NSEvent) {
    if event.keyCode == 53 { onDone?() } else { super.keyDown(with: event) }
  }

  @objc private func undoPressed(_ sender: Any?) { onUndo?() }
  @objc private func donePressed(_ sender: Any?) { onDone?() }
  @objc private func hidePressed(_ sender: Any?) { if let element { onHide?(element) } }

  /// How many were hidden since picking began.
  func showCount(_ count: Int) {
    countLabel.stringValue = count == 0 ? "" : "\(count) hidden"
    undoButton.isEnabled = count > 0
    needsLayout = true
  }

  /// The element under the pointer, with no animation: it follows the pointer.
  func hover(_ next: BoostElement?) {
    if isPointerOnLabel() { return }
    show(next)
  }

  func show(_ next: BoostElement?) {
    guard next != element else { return }
    element = next
    nameLabel.stringValue = next?.name ?? ""
    selectorLabel.stringValue = next?.selector ?? ""
    details.setAccessibilityLabel(next?.name)
    hideButton.setAccessibilityLabelWithCell("Hide \(next?.name ?? "")")
    details.isHidden = next == nil
    layoutElement()
  }

  override func layout() {
    super.layout()
    let flavor = archiveFlavor
    for text in [promptLabel, nameLabel] { text.textColor = ShellTokens.primaryText.resolve(flavor).nsColor() }
    for text in [countLabel, selectorLabel] { text.textColor = ShellTokens.secondaryText.resolve(flavor).nsColor() }
    glyph.image = SymbolImageCache.shared.symbol("cursorarrow", box: 15, color: ShellTokens.controlIcon.resolve(flavor),
                                                 scale: shellBackingScale)
    layoutBar()
    layoutElement()
  }

  /// With the cell's own insets: a label as wide as its text alone cuts it.
  private static func width(of label: NSTextField) -> CGFloat { ceil(label.cell?.cellSize.width ?? 0) }

  private func layoutBar() {
    let padding = ControlStyle.barPadding
    let buttons = ButtonGroup(extra: [undoButton], action: doneButton)
    let end = (Self.barHeight - ControlStyle.normal.height) / 2       // the same above, below and beside Done
    countLabel.sizeToFit()
    let count = countLabel.stringValue.isEmpty ? 0 : countLabel.frame.width + 12
    let fixed = padding + 16 + 8 + count + 12 + buttons.rowWidth + end
    let prompt = Self.width(of: promptLabel)
    let width = min(max(0, bounds.width - 16), fixed + prompt)
    bar.frame = NSRect(x: ((bounds.width - width) / 2).rounded(), y: Self.barTop, width: width, height: Self.barHeight)
    glyph.frame = NSRect(x: padding, y: (Self.barHeight - 16) / 2, width: 16, height: 16)
    promptLabel.frame = NSRect(x: padding + 24, y: 9, width: max(0, min(prompt, width - fixed)), height: 17)
    countLabel.frame.origin = NSPoint(x: promptLabel.frame.maxX + 12, y: 10)
    buttons.placeRow(in: NSRect(x: 0, y: 0, width: width - end, height: Self.barHeight), at: .trailing)
  }

  private func layoutElement() {
    let shown = element.map { $0.frame.intersection(bounds) }.flatMap { $0.isEmpty ? nil : $0 }
    effectiveAppearance.performAsCurrentDrawingAppearance {
      ArchiveMotion.set {
        outline.isHidden = shown == nil
        outline.strokeColor = Self.blue.cgColor
        outline.fillColor = Self.blue.withAlphaComponent(0.1).cgColor
        guard let element, shown != nil else { return }
        let reach = Self.outlineGap + Self.outlineWidth / 2
        outline.path = ControlStyle.path(in: element.frame.insetBy(dx: -reach, dy: -reach),
                                         corner: ControlStyle.smallestCorner)
      }
    }
    details.isHidden = shown == nil
    guard let shown else { return }
    let button = ButtonGroup.width(of: hideButton), end = (Self.labelHeight - ControlStyle.small.height) / 2
    let name = Self.width(of: nameLabel), selector = Self.width(of: selectorLabel)
    let room = max(0, min(bounds.width - 16, 420) - 12 - 8 - 10 - button - end)
    let nameWidth = min(name, max(room * 0.5, room - selector)), selectorWidth = max(0, min(selector, room - nameWidth))
    let width = 12 + nameWidth + 8 + selectorWidth + 10 + button + end
    // On the outline, so the pointer gets there without leaving the element: above, else below, else inside.
    let above = shown.minY - Self.labelHeight, below = shown.maxY
    let y = above >= bar.frame.maxY + 4 ? above
      : below + Self.labelHeight <= bounds.height - 4 ? below : max(bar.frame.maxY + 4, shown.minY)
    details.frame = NSRect(x: min(max(8, shown.minX), max(8, bounds.width - 8 - width)).rounded(), y: y.rounded(),
                         width: width, height: Self.labelHeight)
    nameLabel.frame = NSRect(x: 12, y: 10, width: nameWidth, height: 16)
    selectorLabel.frame = NSRect(x: nameLabel.frame.maxX + 8, y: 11, width: selectorWidth, height: 15)
    hideButton.frame = NSRect(x: width - end - button, y: end, width: button, height: ControlStyle.small.height)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }
}
