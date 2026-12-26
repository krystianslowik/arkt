import AppKit

extension NSPasteboard.PasteboardType {
  /// A row dragged on the Library's board (#635). A type of its own: the browser windows' drop targets do not take it.
  static let spacesBoardNode = NSPasteboard.PasteboardType("dev.arkt.library-spaces-node")
}

/// The rows of one Space. Up and Down (with Shift: a longer selection) are the table's own; Left and Right open and
/// close folders and change the column; Return shows the tab. Its rows reach accessibility through `axProxyRows`, as in
/// the Archive.
@MainActor
final class SpacesColumnTable: NSTableView {
  let axProxyRows: AXProxyRows
  weak var column: SpacesColumnView?
  /// The row the keyboard moved to last, which has the focus ring; -1 when the pointer chose.
  private(set) var keyboardRow = -1 { didSet { if keyboardRow != oldValue { updateKeyboardRing() } } }
  private(set) var hoveredRow = -1
  /// Where the pointer is in the table; nil while the window is not key, when hovering does nothing. Tests set it.
  lazy var pointer: @MainActor () -> NSPoint? = { [weak self] in
    guard let self, let window, window.isKeyWindow else { return nil }
    return convert(window.mouseLocationOutsideOfEventStream, from: nil)
  }
  private var hasFocus = false { didSet { if hasFocus != oldValue { updateKeyboardRing() } } }
  private var hoverArea: NSTrackingArea?

  override init(frame frameRect: NSRect) {
    axProxyRows = AXProxyRows(identifier: AXID.LibrarySpaces.table)
    super.init(frame: frameRect)
    axProxyRows.attach(to: self)
    addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("tab")))
    headerView = nil
    style = .plain
    backgroundColor = .clear
    selectionHighlightStyle = .none                  // the rows draw their own
    intercellSpacing = .zero
    focusRingType = .none
    allowsMultipleSelection = true
    allowsEmptySelection = true
    allowsTypeSelect = false
    columnAutoresizingStyle = .uniformColumnAutoresizingStyle
    setDraggingSourceOperationMask(.move, forLocal: true)
    setDraggingSourceOperationMask([], forLocal: false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override func selectRowIndexes(_ indexes: IndexSet, byExtendingSelection extend: Bool) {
    super.selectRowIndexes(indexes, byExtendingSelection: extend)
    axProxyRows.selectionDidChange()
  }

  // MARK: Keyboard

  override func keyDown(with event: NSEvent) {
    switch event.keyCode {
    case 36, 76: column?.open(row: selectedRow)                    // Return, keypad Enter
    case 123: column?.moveLeft()
    case 124: column?.moveRight()
    default:
      super.keyDown(with: event)
      if Self.navigationKeys.contains(event.keyCode) { keyboardRow = selectedRow }
    }
  }

  /// Home, Page Up, End, Page Down, Down, Up.
  private static let navigationKeys: Set<UInt16> = [115, 116, 119, 121, 125, 126]

  /// The keyboard goes to `row`.
  func moveKeyboard(to row: Int) {
    guard row >= 0, row < numberOfRows else { return }
    selectRowIndexes([row], byExtendingSelection: false)
    scrollRowToVisible(row)
    keyboardRow = row
  }

  /// After the rows changed: the one the keyboard was at is now `row`.
  func keepKeyboard(at row: Int) { keyboardRow = row }
  func forgetKeyboard() { keyboardRow = -1 }

  override func mouseDown(with event: NSEvent) {
    keyboardRow = -1
    super.mouseDown(with: event)
  }

  override func becomeFirstResponder() -> Bool {
    let became = super.becomeFirstResponder()
    if became {
      hasFocus = true
      column?.tableTookFocus()
    }
    return became
  }

  override func resignFirstResponder() -> Bool {
    let resigned = super.resignFirstResponder()
    if resigned { hasFocus = false }
    return resigned
  }

  private func updateKeyboardRing() {
    enumerateAvailableRowViews { view, row in
      (view as? SpacesRowView)?.hasKeyboardRing = self.hasKeyboardRing(row)
    }
  }

  func hasKeyboardRing(_ row: Int) -> Bool { hasFocus && row == keyboardRow }

  // MARK: Hover

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let hoverArea { removeTrackingArea(hoverArea) }
    let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow,
                                                     .inVisibleRect], owner: self)
    addTrackingArea(area)
    hoverArea = area
  }

  override func mouseMoved(with event: NSEvent) {
    super.mouseMoved(with: event)
    hover(row(at: convert(event.locationInWindow, from: nil)))
  }

  override func mouseExited(with event: NSEvent) {
    super.mouseExited(with: event)
    hover(-1)
  }

  /// The rows moved under a pointer that may stand still. Not during a drag, which scrolls them too and has
  /// its own marks.
  func hoverUnderPointer() {
    guard column?.owner?.drag == nil, let point = pointer() else { return }
    hover(visibleRect.contains(point) ? row(at: point) : -1)
  }

  func hover(_ row: Int) {
    guard row != hoveredRow else { return }
    hoveredRow = row
    enumerateAvailableRowViews { view, index in (view as? SpacesRowView)?.isHovered = index == row }
  }

  // MARK: Menu

  override func menu(for event: NSEvent) -> NSMenu? {
    column?.menu(forRow: row(at: convert(event.locationInWindow, from: nil)))
  }
}

/// Scrolls a column up and down, and hands sideways scrolling to the board. Which of the two a gesture is, its first
/// movement decides, so a slightly slanted one does not do both.
@MainActor
final class SpacesColumnScrollView: NSScrollView {
  weak var board: NSScrollView?
  private var isSideways = false

  override func scrollWheel(with event: NSEvent) {
    let starts = event.phase == .began || event.phase == .mayBegin
      || (event.phase.isEmpty && event.momentumPhase.isEmpty)
    if starts { isSideways = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) }
    if isSideways, let board { board.scrollWheel(with: event) } else { super.scrollWheel(with: event) }
  }
}

// MARK: - Rows

/// A row's fill: selected, under the pointer, or the folder a drop goes into. Also the ring of the keyboard focus.
@MainActor
final class SpacesRowView: NSTableRowView {
  static let identifier = NSUserInterfaceItemIdentifier("SpacesRow")

  var isHovered = false { didSet { if isHovered != oldValue { needsDisplay = true } } }
  var isDropTarget = false { didSet { if isDropTarget != oldValue { needsDisplay = true } } }
  /// A heading has no fill.
  var isInteractive = true { didSet { if isInteractive != oldValue { needsDisplay = true } } }
  /// The row is being dragged: it stays where it is, faint.
  var isDragged = false {
    didSet { if isDragged != oldValue { alphaValue = isDragged ? SpacesMetrics.draggedOpacity : 1 } }
  }
  var hasKeyboardRing = false {
    didSet { if hasKeyboardRing != oldValue { ring.setFocused(hasKeyboardRing); needsLayout = true } }
  }
  private let fillLayer = CALayer()
  private(set) lazy var ring = KeyboardFocusRingView.attach(inside: self, radius: ControlStyle.rowCorner)

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    identifier = Self.identifier
    wantsLayer = true
    ControlStyle.round(fillLayer, corner: ControlStyle.rowCorner)
    hideFromAccessibility()                          // the table's proxy rows stand for the rows
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isSelected: Bool { didSet { if isSelected != oldValue { needsDisplay = true } } }
  override var wantsUpdateLayer: Bool { true }
  override func drawSelection(in dirtyRect: NSRect) {}
  override func drawBackground(in dirtyRect: NSRect) {}

  /// The fill drawn now (nil: none), for tests.
  var displayedFill: RGBA? {
    guard isInteractive else { return nil }
    if isSelected || isDropTarget { return SpacesTokens.selectedRow.resolve(archiveFlavor) }
    return isHovered ? SpacesTokens.hoveredRow.resolve(archiveFlavor) : nil
  }

  private var fillRect: CGRect {
    CGRect(x: 0, y: 0, width: bounds.width, height: min(bounds.height, SpacesMetrics.rowHeight))
  }

  override func updateLayer() {
    if fillLayer.superlayer !== layer { layer?.insertSublayer(fillLayer, at: 0) }
    ArchiveMotion.set {
      fillLayer.frame = fillRect
      fillLayer.backgroundColor = displayedFill?.cgColor
      IncreasedContrast.setEdge(on: fillLayer, increased: isInteractive && (isSelected || isDropTarget)
        && ControlStyle.increaseContrast(), flavor: archiveFlavor)
    }
  }

  override func layout() {
    super.layout()
    needsDisplay = true
    if hasKeyboardRing {
      ring.place(around: fillRect, radius: ControlStyle.rowCorner, gap: -KeyboardFocusRingView.lineWidth)
    }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }
}

/// A tab, a folder or a Split View: its icon and its title on one line, the match of the search marked.
@MainActor
final class SpacesRowCell: NSTableCellView {
  static let identifier = NSUserInterfaceItemIdentifier("SpacesRowCell")

  let icon = NSImageView()
  let titleView = ArchiveTitleView()
  private var level = 0

  init() {
    super.init(frame: NSRect(x: 0, y: 0, width: 134, height: SpacesMetrics.rowHeight))
    identifier = Self.identifier
    icon.imageScaling = .scaleProportionallyUpOrDown
    for view in [icon, titleView] as [NSView] {
      view.hideFromAccessibility()
      addSubview(view)
    }
    hideFromAccessibility()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }
  var title: String { titleView.text }

  func show(title: String, icon image: NSImage?, level: Int, query: String, flavor: ThemeFlavor) {
    self.level = level
    if icon.image !== image { icon.image = image }
    titleView.show(title, query: query, font: ShellType.body.font, color: ShellTokens.primaryText.resolve(flavor),
                   flavor: flavor)
    toolTip = title
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let height = SpacesMetrics.rowHeight, side = SpacesMetrics.icon
    let x = SpacesMetrics.rowPadding + CGFloat(level) * SpacesMetrics.levelIndent
    icon.frame = NSRect(x: x, y: ((height - side) / 2).rounded(), width: side, height: side)
    let titleX = x + side + SpacesMetrics.iconToTitle
    titleView.frame = NSRect(x: titleX, y: 0, width: max(0, bounds.width - SpacesMetrics.rowPadding - titleX),
                             height: height)
  }
}

/// "Pinned" or "Today".
@MainActor
final class SpacesHeadingCell: NSTableCellView {
  static let identifier = NSUserInterfaceItemIdentifier("SpacesHeadingCell")
  let field = NSTextField(labelWithString: "")

  init() {
    super.init(frame: NSRect(x: 0, y: 0, width: 134, height: SpacesMetrics.headingHeight))
    identifier = Self.identifier
    field.font = ShellType.sectionHeader.font
    field.hideFromAccessibility()
    addSubview(field)
    hideFromAccessibility()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }

  func show(_ group: SpacesGroup, flavor: ThemeFlavor) {
    field.stringValue = group.title
    field.textColor = ShellTokens.secondaryText.resolve(flavor).nsColor()
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let height = ceil(field.intrinsicContentSize.height)
    field.frame = NSRect(x: SpacesMetrics.rowPadding - 2, y: bounds.height - SpacesMetrics.headingToRow - height,
                         width: bounds.width - 2 * SpacesMetrics.rowPadding + 4, height: height)
  }
}

/// What an empty Space shows: "No tabs", and under a drag "Drop to move here", or "Drop to pin here" for pinned rows,
/// which stay pinned.
@MainActor
final class SpacesWellView: NSView {
  private let plate = ShadowPathLayer()
  let field = NSTextField(labelWithString: "No tabs")
  /// What it says at rest: "No tabs", or "No matches" with a search.
  var restingText = "No tabs" { didSet { restyle(animated: false) } }
  private(set) var isTarget = false
  private var pins = false

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    ControlStyle.round(plate, corner: ControlStyle.rowCorner)
    plate.shadowRadius = ShellTokens.rowLiftShadow.radius
    plate.shadowOffset = ShellTokens.rowLiftShadow.flippedOffset
    layer?.addSublayer(plate)
    field.alignment = .center
    field.lineBreakMode = .byTruncatingTail
    addSubview(field)
    restyle(animated: false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }

  func setTarget(_ target: Bool, pins: Bool) {
    guard target != isTarget else { return }
    isTarget = target
    self.pins = pins
    restyle(animated: true)
  }

  private func restyle(animated: Bool) {
    let flavor = archiveFlavor
    field.stringValue = isTarget ? (pins ? "Drop to pin here" : "Drop to move here") : restingText
    field.font = isTarget ? ShellType.captionEmphasis.font : ShellType.caption.font
    field.textColor = (isTarget ? ShellTokens.primaryText : ShellTokens.secondaryText).resolve(flavor).nsColor()
    let fill = (isTarget ? SpacesTokens.wellTarget : SpacesTokens.well).resolve(flavor).cgColor
    let shadow = ShellTokens.rowLiftShadow.color.resolve(flavor)
    let opacity: Float = isTarget && shadow.alpha > 0 ? 1 : 0
    if animated {
      ArchiveMotion.animate(plate, "backgroundColor", to: fill, duration: SpacesMotion.highlight)
      ArchiveMotion.animate(plate, "shadowOpacity", to: opacity, duration: SpacesMotion.highlight)
    }
    ArchiveMotion.set {
      plate.backgroundColor = fill
      plate.shadowColor = shadow.cgColor
      plate.shadowOpacity = opacity
      IncreasedContrast.setEdge(on: plate, increased: isTarget && ControlStyle.increaseContrast(), flavor: flavor)
    }
    needsLayout = true
  }

  override func layout() {
    super.layout()
    ArchiveMotion.set { plate.frame = bounds }
    let height = ceil(field.intrinsicContentSize.height)
    field.frame = NSRect(x: 4, y: ((bounds.height - height) / 2).rounded(), width: max(0, bounds.width - 8),
                         height: height)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    restyle(animated: false)
  }
}
