import AppKit
import EngineAPI

/// The list of a page prompt: a recessed box of rows to choose one from, five at most before it scrolls, or a line of
/// text while it has none.
@MainActor
final class PagePromptList: NSView {
  static let padding: CGFloat = 4
  static let shownRows = 5
  /// Around what stands in an empty list when it needs more than one line.
  private static let emptyPadding: CGFloat = 20
  private static let emptyGap: CGFloat = 2
  static let corner = ShellRadius.field
  private static let inset: CGFloat = 8

  private(set) var rows: [PagePromptRow] = []
  let emptyLabel = TokenLabel(wrappingLabelWithString: "")
  let emptyDetailLabel = TokenLabel(wrappingLabelWithString: "")
  private var emptyDetail = ""
  /// The empty list says why nothing can be chosen, not only that nothing is there yet.
  private var stops = false
  private let scroll = NSScrollView()
  private let document = FlippedView()
  var onChoose: (@MainActor (String) -> Void)?

  init() {
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = Self.corner
    layer?.cornerCurve = .continuous
    scroll.documentView = document
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.scrollerStyle = .overlay
    scroll.borderType = .noBorder
    addSubview(scroll)
    for label in [emptyLabel, emptyDetailLabel] {
      label.alignment = .center
      label.isSelectable = false
      addSubview(label)
    }
    setAccessibilityElement(true)
    setAccessibilityRole(.list)
    setAccessibilityIdentifier(AXID.PagePrompt.list)
    IncreasedContrast.observe(self, selector: #selector(displayOptionsChanged(_:)))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }
  override var wantsUpdateLayer: Bool { true }

  override func updateLayer() {
    guard let layer else { return }
    layer.backgroundColor = ArchiveTokens.listField.resolve(archiveFlavor).cgColor
    IncreasedContrast.setEdge(on: layer, increased: ControlStyle.increaseContrast(), flavor: archiveFlavor)
    styleEmpty()
  }

  private func styleEmpty() {
    let secondary = ShellTokens.secondaryText.resolve(archiveFlavor).nsColor()
    emptyLabel.font = (stops ? ShellType.rowTitle : ShellType.body).font
    emptyLabel.textColor = stops ? ShellTokens.primaryText.resolve(archiveFlavor).nsColor() : secondary
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = .center
    paragraph.minimumLineHeight = PagePromptMetrics.secondaryLineHeight
    paragraph.maximumLineHeight = PagePromptMetrics.secondaryLineHeight
    emptyDetailLabel.attributedStringValue = NSAttributedString(string: emptyDetail, attributes: [
      .font: ShellType.caption.font, .foregroundColor: secondary, .paragraphStyle: paragraph,
    ])
  }

  @objc private func displayOptionsChanged(_ note: Notification) { needsDisplay = true }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }

  /// Shows `items`; a row that stays keeps its view, and with it the pointer and the keyboard.
  func show(_ items: [PagePromptContent.Row], chosen: String?, symbol: String, empty: String?,
            detail: String?, stops: Bool) {
    let kept = rows
    rows = items.map { item in kept.first { $0.item.id == item.id } ?? makeRow(item, symbol: symbol) }
    for row in kept where !rows.contains(where: { $0 === row }) { row.removeFromSuperview() }
    for (index, (row, item)) in zip(rows, items).enumerated() {
      row.item = item
      row.isChosen = item.id == chosen
      row.setAccessibilityIdentifierWithCell(AXID.PagePrompt.row(index))
      if row.superview == nil { document.addSubview(row) }
    }
    emptyLabel.stringValue = empty ?? ""
    emptyDetail = detail ?? ""
    self.stops = stops
    styleEmpty()
    emptyLabel.isHidden = !items.isEmpty
    emptyDetailLabel.isHidden = !items.isEmpty || emptyDetail.isEmpty
    scroll.isHidden = items.isEmpty
    setAccessibilityChildren(items.isEmpty
      ? [emptyLabel, emptyDetailLabel].filter { !$0.isHidden }.flatMap(\.listedAccessibilityElements)
      : rows.flatMap(\.listedAccessibilityElements))
    needsLayout = true
  }

  private func makeRow(_ item: PagePromptContent.Row, symbol: String) -> PagePromptRow {
    let row = PagePromptRow(item: item, symbol: symbol)
    row.target = self
    row.action = #selector(rowPressed(_:))
    row.onMove = { [weak self, weak row] step in
      guard let self, let row, let at = rows.firstIndex(where: { $0 === row }),
            rows.indices.contains(at + step) else { return }
      window?.makeFirstResponder(rows[at + step])
    }
    return row
  }

  @objc private func rowPressed(_ sender: PagePromptRow) { onChoose?(sender.item.id) }

  /// The height for every row up to five of them, or for what the empty list says.
  func fittingHeight(width: CGFloat) -> CGFloat {
    if rows.isEmpty, !emptyDetail.isEmpty { return emptyHeight(width: width) + 2 * Self.emptyPadding }
    let heights = rows.isEmpty ? [PagePromptRow.plainHeight] : rows.prefix(Self.shownRows).map(\.fittingHeight)
    return heights.reduce(2 * Self.padding, +)
  }

  private func height(of label: TokenLabel, width: CGFloat) -> CGFloat {
    let width = max(0, width - 2 * (Self.padding + Self.inset))
    return ceil(label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 1000)).height ?? 18)
  }

  private func emptyHeight(width: CGFloat) -> CGFloat {
    let title = height(of: emptyLabel, width: width)
    return emptyDetail.isEmpty ? title : title + Self.emptyGap + height(of: emptyDetailLabel, width: width)
  }

  override func layout() {
    super.layout()
    let area = bounds.insetBy(dx: Self.padding, dy: Self.padding)
    scroll.frame = area
    var y: CGFloat = 0
    for row in rows {
      row.frame = NSRect(x: 0, y: y, width: area.width, height: row.fittingHeight)
      y += row.fittingHeight
    }
    document.frame = NSRect(x: 0, y: 0, width: area.width, height: max(y, area.height))
    var top = ((bounds.height - emptyHeight(width: bounds.width)) / 2).rounded()
    for label in [emptyLabel, emptyDetailLabel] {
      label.frame = NSRect(x: area.minX + Self.inset, y: top, width: max(0, area.width - 2 * Self.inset),
                           height: height(of: label, width: bounds.width))
      top = label.frame.maxY + Self.emptyGap
    }
  }
}

/// One row: a glyph, the name, what tells it apart from others under it, and a check mark when it is chosen.
@MainActor
final class PagePromptRow: NSButton {
  static let plainHeight = ControlStyle.large.height
  static let detailHeight: CGFloat = 44
  /// Parallel to the list around it.
  static let corner = PagePromptList.corner - PagePromptList.padding
  private static let inset: CGFloat = 8
  private static let gap: CGFloat = 10
  private static let glyph = ControlStyle.large.icon
  private static let mark = ControlStyle.normal.icon

  var item: PagePromptContent.Row { didSet { if item != oldValue { describe() } } }
  var isChosen = false { didSet { if isChosen != oldValue { describe() } } }
  /// Up (-1) or Down (1) while the keyboard is on the row.
  var onMove: (@MainActor (Int) -> Void)?
  private let symbol: String
  private var isHovering = false { didSet { if isHovering != oldValue { needsDisplay = true } } }
  private var tracking: NSTrackingArea?
  private(set) lazy var keyboardFocusRing = KeyboardFocusRingView.attach(inside: self, radius: Self.corner)

  init(item: PagePromptContent.Row, symbol: String) {
    self.item = item
    self.symbol = symbol
    super.init(frame: .zero)
    let blank = PagePromptRowCell()
    cell = blank
    title = ""
    isBordered = false
    bezelStyle = .regularSquare
    setButtonType(.momentaryChange)
    focusRingType = .none
    wantsLayer = true
    layerContentsRedrawPolicy = .onSetNeedsDisplay
    setAccessibilityRole(.radioButton)
    blank.setAccessibilityRole(.radioButton)
    describe()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  private func describe() {
    setAccessibilityLabelWithCell([item.title, item.detail].compactMap { $0 }.joined(separator: ", "))
    setAccessibilityValueWithCell(isChosen ? 1 : 0)
    toolTip = [item.title, item.detail].compactMap { $0 }.joined(separator: "\n")
    needsDisplay = true
  }

  var fittingHeight: CGFloat { item.detail == nil ? Self.plainHeight : Self.detailHeight }
  override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: fittingHeight) }
  override var isFlipped: Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }

  override func draw(_ dirtyRect: NSRect) {
    let flavor = archiveFlavor
    let fill = isChosen || isHighlighted ? ShellTokens.controlFill2 : isHovering ? ShellTokens.controlFill1 : nil
    if let fill {
      fill.resolve(flavor).nsColor().setFill()
      ControlStyle.bezier(in: bounds, corner: Self.corner).fill()
    }
    let mirrored = userInterfaceLayoutDirection == .rightToLeft
    func rect(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) -> NSRect {
      NSRect(x: mirrored ? bounds.width - x - width : x, y: y, width: width, height: height)
    }
    func draw(_ name: String, side: CGFloat, x: CGFloat, color: TokenPair) {
      SymbolImageCache.shared.symbol(name, box: side, weight: .medium, color: color.resolve(flavor),
                                     scale: shellBackingScale)
        .draw(in: rect(x: x, y: ((bounds.height - side) / 2).rounded(), width: side, height: side), from: .zero,
              operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
    draw(symbol, side: Self.glyph, x: Self.inset, color: ShellTokens.controlIcon)
    if isChosen {
      draw("checkmark", side: Self.mark, x: bounds.width - Self.inset - Self.mark, color: ShellTokens.primaryText)
    }
    // The room for the mark is always kept, so choosing a row moves nothing.
    let textX = Self.inset + Self.glyph + Self.gap
    let width = max(0, bounds.width - textX - Self.inset - Self.mark - Self.gap)
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byTruncatingTail
    paragraph.alignment = mirrored ? .right : .left
    func text(_ string: String, _ style: ShellTypeStyle, _ color: TokenPair) -> NSAttributedString {
      NSAttributedString(string: string, attributes: [
        .font: style.font, .foregroundColor: color.resolve(flavor).nsColor(), .paragraphStyle: paragraph,
      ])
    }
    let name = text(item.title, ShellType.rowTitle, ShellTokens.primaryText)
    let detail = item.detail.map { text($0, ShellType.caption, ShellTokens.secondaryText) }
    let nameHeight = ceil(name.size().height), detailHeight = ceil(detail?.size().height ?? 0)
    let top = ((bounds.height - nameHeight - detailHeight) / 2).rounded()
    name.draw(in: rect(x: textX, y: top, width: width, height: nameHeight))
    detail?.draw(in: rect(x: textX, y: top + nameHeight, width: width, height: detailHeight))
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    needsDisplay = true
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    guard tracking == nil else { return }
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                              owner: self)
    addTrackingArea(area)
    tracking = area
  }

  override func mouseEntered(with event: NSEvent) { isHovering = true }
  override func mouseExited(with event: NSEvent) { isHovering = false }

  // MARK: Keyboard

  override var canBecomeKeyView: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }

  override func becomeFirstResponder() -> Bool {
    let became = super.becomeFirstResponder()
    if became {
      keyboardFocusRing.setFocused(true)
      scrollAboveFade()
    }
    return became
  }

  override func resignFirstResponder() -> Bool {
    let resigned = super.resignFirstResponder()
    if resigned { keyboardFocusRing.setFocused(false) }
    return resigned
  }

  override func keyDown(with event: NSEvent) {
    switch event.keyCode {
    case KeyCode.space: performClick(nil)
    case KeyCode.up: onMove?(-1)
    case KeyCode.down: onMove?(1)
    default: super.keyDown(with: event)
    }
  }
}

/// Draws nothing: the row does.
private final class PagePromptRowCell: NSButtonCell {
  override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {}
}
