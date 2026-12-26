import AppKit
import Motion

/// The skipped setup steps on the first page (#1050, design/first-page/README.md): one row each, on a fill a step away
/// from the text. It draws what `FirstPageState` says and reports presses; it decides nothing.
@MainActor
final class FirstPageListView: NSView {
  static let rowHeight: CGFloat = 52
  static let padding: CGFloat = 12
  static let gap: CGFloat = 12
  static let iconSize: CGFloat = 18
  static let checkSize: CGFloat = 16
  static let checkGap: CGFloat = 6
  /// Title and second line, one under the other.
  static let titleHeight: CGFloat = 17
  static let detailHeight: CGFloat = 15

  private(set) var rowViews: [FirstPageRowView] = []
  var onPress: (@MainActor (FirstPageState.Step) -> Void)?
  var tone = ThemeFlavor.light { didSet { if tone != oldValue { restyle() } } }
  var increaseContrast = false { didSet { if increaseContrast != oldValue { restyle() } } }
  /// The step whose button had the keyboard when it was pressed: the focus comes back to it, or goes on once it is
  /// done.
  private var pressedByKeyboard: FirstPageState.Step?

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer.map { ControlStyle.round($0, corner: ShellRadius.field) }
    restyle()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }

  static func height(rows: Int) -> CGFloat { CGFloat(rows) * rowHeight }

  /// Shows `state`. Rows that are there already change in place, with a fade when `animated`.
  func show(_ state: FirstPageState, canImport: Bool, animated: Bool) {
    let old = rowViews
    rowViews = state.rows.map { row in
      if let view = old.first(where: { $0.step == row.step }) { return view }
      let view = FirstPageRowView(row.step)
      view.tone = tone
      view.button.target = self
      view.button.action = #selector(pressed(_:))
      return view
    }
    for (index, view) in rowViews.enumerated() where view.superview == nil {
      // In the order of the rows: Tab follows it.
      if index == 0, let first = old.first {
        addSubview(view, positioned: .below, relativeTo: first)
      } else {
        addSubview(view)
      }
      if animated, let layer = view.layer {
        ArchiveMotion.set { layer.opacity = 0 }
        ArchiveMotion.animate(layer, "opacity", to: Float(1), duration: FadeDuration.slow)
      }
    }
    for (row, view) in zip(state.rows, rowViews) {
      view.show(row.phase, isEnabled: row.step != .importData || canImport, animated: animated)
    }
    needsLayout = true
    moveFocus()
  }

  private func restyle() {
    ArchiveMotion.set {
      layer?.backgroundColor = ShellTokens.pageListFill.resolve(tone).cgColor
      layer?.borderColor = ShellTokens.increasedContrastEdge.resolve(tone).cgColor
      layer?.borderWidth = increaseContrast ? ShellTokens.increasedContrastEdgeWidth : 0
    }
    for view in rowViews { view.tone = tone }
  }

  override func layout() {
    super.layout()
    // One second line that does not fit takes them all away, so the rows stay alike.
    let showsDetails = rowViews.allSatisfy { $0.fitsDetail(width: bounds.width) }
    for (index, view) in rowViews.enumerated() {
      view.showsDetail = showsDetails
      view.frame = NSRect(x: 0, y: CGFloat(index) * Self.rowHeight, width: bounds.width, height: Self.rowHeight)
    }
  }

  // MARK: Presses and the keyboard

  @objc private func pressed(_ sender: NSButton) {
    guard let row = rowViews.first(where: { $0.button === sender }) else { return }
    pressedByKeyboard = window?.firstResponder === sender ? row.step : nil
    onPress?(row.step)
  }

  /// The pressed step has its answer: back to its button, or on to the next one that is left, or to the page. A focus
  /// the user moved somewhere else stays there.
  private func moveFocus() {
    guard let step = pressedByKeyboard, let index = rowViews.firstIndex(where: { $0.step == step }),
          let window else { return }
    let row = rowViews[index]
    guard row.phase == .done || (row.phase == .offered && row.button.isEnabled) else { return }
    pressedByKeyboard = nil
    let focused = window.firstResponder
    guard focused == nil || focused === window || (focused as? NSView)?.isDescendant(of: self) == true else { return }
    let next = row.phase == .offered ? row
      : (rowViews[(index + 1)...] + rowViews[..<index]).first { $0.phase == .offered && $0.button.isEnabled }
    window.makeFirstResponder(next?.button)
  }
}

/// One step: its symbol, its name over what it does, and its button, or a check once it is done.
@MainActor
final class FirstPageRowView: NSView {
  let step: FirstPageState.Step
  let icon = NSImageView()
  let titleLabel = TokenLabel(labelWithString: "")
  let detailLabel = TokenLabel(labelWithString: "")
  let button: FirstPageButton
  let check = NSImageView()
  let doneLabel = TokenLabel(labelWithString: FirstPageCopy.done)
  /// Holds the button and the check with "Done", which fade into each other.
  private let slot = NSView()
  private(set) var phase = FirstPageState.Phase.offered
  var tone = ThemeFlavor.light { didSet { if tone != oldValue { restyle() } } }
  var showsDetail = true {
    didSet {
      guard showsDetail != oldValue else { return }
      detailLabel.isHidden = !showsDetail
      needsLayout = true
    }
  }

  init(_ step: FirstPageState.Step) {
    self.step = step
    button = FirstPageButton(style: .plate, title: step.buttonTitle)
    super.init(frame: .zero)
    wantsLayer = true
    slot.wantsLayer = true
    titleLabel.stringValue = step.title
    titleLabel.font = ShellType.rowTitle.font
    detailLabel.font = ShellType.caption.font
    doneLabel.font = ShellType.body.font
    for view in [icon, titleLabel, detailLabel, check, doneLabel] as [NSView] { view.hideFromAccessibility() }
    for view in [icon, titleLabel, detailLabel, slot] as [NSView] { addSubview(view) }
    for view in [button, check, doneLabel] as [NSView] { slot.addSubview(view) }
    button.setAccessibilityLabelWithCell(step.buttonTitle)
    button.setAccessibilityIdentifierWithCell(step.buttonIdentifier)
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityIdentifier(step.rowIdentifier)
    applyPhase()
    restyle()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }

  func show(_ phase: FirstPageState.Phase, isEnabled: Bool, animated: Bool) {
    button.isEnabled = isEnabled && phase == .offered
    guard phase != self.phase else { return }
    if animated, (phase == .done) != (self.phase == .done) {
      let fade = CATransition()
      fade.type = .fade
      fade.duration = FadeDuration.slow
      fade.timingFunction = ArchiveMotion.easeOut
      slot.layer?.add(fade, forKey: nil)
    }
    self.phase = phase
    applyPhase()
  }

  private func applyPhase() {
    let isDone = phase == .done
    detailLabel.stringValue = phase == .asking ? FirstPageCopy.asking : step.detail
    button.isHidden = isDone
    check.isHidden = !isDone
    doneLabel.isHidden = !isDone
    setAccessibilityLabel(isDone ? FirstPageCopy.doneAnnouncement(step) : "\(step.title), \(detailLabel.stringValue)")
    needsLayout = true
  }

  private func restyle() {
    let color = ShellTokens.primaryText.resolve(tone)
    for label in [titleLabel, detailLabel, doneLabel] { label.textColor = color.nsColor() }
    let scale = shellBackingScale, cache = SymbolImageCache.shared
    icon.image = cache.symbol(step.symbol, box: FirstPageListView.iconSize, color: color, scale: scale)
    check.image = cache.symbol("checkmark", box: FirstPageListView.checkSize, weight: .medium, color: color,
                               scale: scale)
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    restyle()
  }

  // MARK: Layout

  private typealias List = FirstPageListView

  /// The room for text beside the button. A done row keeps it, so its text does not change.
  private func textWidth(width: CGFloat) -> CGFloat {
    width - 2 * List.padding - List.iconSize - 2 * List.gap - ceil(button.intrinsicContentSize.width)
  }

  /// Either second line of this row fits on one line.
  func fitsDetail(width: CGFloat) -> Bool {
    let texts = [step.detail] + (step == .defaultBrowser ? [FirstPageCopy.asking] : [])
    return texts.allSatisfy { Self.width(of: $0, ShellType.caption.font) <= textWidth(width: width) }
  }

  private static func width(of text: String, _ font: NSFont) -> CGFloat {
    ceil((text as NSString).size(withAttributes: [.font: font]).width)
  }

  /// `NSTextField` starts its text this far inside its frame.
  private static let labelInset: CGFloat = 2

  override func layout() {
    super.layout()
    let mirrored = userInterfaceLayoutDirection == .rightToLeft
    func place(_ view: NSView, _ frame: NSRect, in width: CGFloat) {
      view.frame = mirrored ? frame.offsetBy(dx: width - frame.minX - frame.maxX, dy: 0) : frame
    }
    // The texts are English in any layout, so natural alignment would keep them at the left.
    for label in [titleLabel, detailLabel] { label.alignment = mirrored ? .right : .left }
    let middle = bounds.midY, width = bounds.width
    place(icon, NSRect(x: List.padding, y: middle - List.iconSize / 2, width: List.iconSize, height: List.iconSize),
          in: width)
    let textX = List.padding + List.iconSize + List.gap - Self.labelInset
    let textWidth = max(0, textWidth(width: width)) + 2 * Self.labelInset
    let height = List.titleHeight + (showsDetail ? List.detailHeight : 0)
    let top = (middle - height / 2).rounded()
    place(titleLabel, NSRect(x: textX, y: top, width: textWidth, height: List.titleHeight), in: width)
    place(detailLabel, NSRect(x: textX, y: top + List.titleHeight, width: textWidth, height: List.detailHeight),
          in: width)

    let size = button.intrinsicContentSize, slotWidth = ceil(size.width)
    place(slot, NSRect(x: width - List.padding - slotWidth, y: 0, width: slotWidth, height: bounds.height), in: width)
    // The slot is as high as the row, and not flipped: the middle is the same either way.
    button.frame = NSRect(x: 0, y: (middle - size.height / 2).rounded(), width: slotWidth, height: size.height)
    // The text's own width: the label's intrinsic one is too narrow and cuts the last letter.
    let doneWidth = Self.width(of: FirstPageCopy.done, ShellType.body.font)
    let doneHeight = ceil(doneLabel.intrinsicContentSize.height), doneX = slotWidth - doneWidth
    place(doneLabel, NSRect(x: doneX - Self.labelInset, y: (middle - doneHeight / 2).rounded(),
                            width: doneWidth + 2 * Self.labelInset, height: doneHeight), in: slotWidth)
    place(check, NSRect(x: doneX - List.checkGap - List.checkSize, y: middle - List.checkSize / 2,
                        width: List.checkSize, height: List.checkSize), in: slotWidth)
  }
}

/// A row's button. The command bar over the page has the keyboard, in a panel of its own, so the first click must
/// count. Return presses it too: this page has no main button.
@MainActor
final class FirstPageButton: ArchivePillButton {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func keyDown(with event: NSEvent) {
    if event.charactersIgnoringModifiers == "\r" || event.charactersIgnoringModifiers == "\u{3}" {
      performClick(nil)
      return
    }
    super.keyDown(with: event)
  }
}
