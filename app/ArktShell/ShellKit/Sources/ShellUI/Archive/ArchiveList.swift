import AppKit

/// One line of the Archive table: a day's heading, an archived item, a tab shown under an item that matched through it,
/// or the auto-load row at the end.
enum ArchiveListEntry: Equatable {
  case day(ArchiveDay)
  case item(Int)
  case child(item: Int, child: Int)
  case loading

  var itemIndex: Int? {
    if case .item(let index) = self { return index }
    return nil
  }
}

// MARK: - Table

/// The Archive list, and the History list (#631). Its rows reach accessibility clients through `axProxyRows` (one
/// `AXProxyRow` per table row): `NSTableView` publishes neither its row views nor overridden children out of process,
/// so XCUITest's `tableRows` query on `archive.table` and VoiceOver row navigation would see no rows otherwise.
/// `ArchiveSectionView` lists the proxy table element in place of the scroll view; the controller supplies each row's
/// label and value from its rows, so no row view is created for accessibility.
///
/// Up and Down move between archived items only (headings, tabs shown under an opened folder and the auto-load row are
/// not selectable), with Shift they extend the selection; Return restores what is selected.
@MainActor
final class ArchiveTableView: NSTableView {
  let axProxyRows: AXProxyRows
  /// Whether a table row can be selected (an archived item).
  var isSelectableRow: (Int) -> Bool = { _ in true }
  /// Whether a row reacts to the pointer; nil: the ones that can be selected.
  var isHoverableRow: ((Int) -> Bool)?
  /// Return or keypad Enter on the table.
  var onReturn: (@MainActor () -> Void)?
  /// Delete or Forward Delete on the table; nil: the keys do nothing.
  var onDelete: (@MainActor () -> Void)?
  /// The context menu of a row (-1: none).
  var menuForRow: (@MainActor (Int) -> NSMenu?)?
  /// After an arrow, Page Up, Page Down, Home or End was handled, whether or not anything moved. AppKit posts no live
  /// scroll for these.
  var onNavigationKey: (@MainActor () -> Void)?
  /// The row under the pointer, for the hover fill and its Restore; -1 when none.
  private(set) var hoveredRow = -1
  var onHoverChange: (@MainActor () -> Void)?
  /// A click that is not the second of a double-click, with its row (-1: none), before the table acts on it.
  var onFirstClick: (@MainActor (Int) -> Void)?
  /// Where the pointer is in the table; nil while the window is not key, when hovering does nothing. Tests set it.
  lazy var pointer: @MainActor () -> NSPoint? = { [weak self] in
    guard let self, let window, window.isKeyWindow else { return nil }
    return convert(window.mouseLocationOutsideOfEventStream, from: nil)
  }
  /// The row the keyboard moved to last, which has the focus ring; -1 when the pointer chose, or nothing is chosen.
  private(set) var keyboardRow = -1 { didSet { if keyboardRow != oldValue { updateKeyboardRing() } } }
  /// Where a Shift-arrow selection started, and what it selected: another selection since starts a new one.
  private var extent: (anchor: Int, rows: IndexSet)?
  private var hasFocus = false { didSet { if hasFocus != oldValue { updateKeyboardRing() } } }
  private var hoverArea: NSTrackingArea?

  init(frame frameRect: NSRect, identifier: String = AXID.Archive.table) {
    axProxyRows = AXProxyRows(identifier: identifier)
    super.init(frame: frameRect)
    axProxyRows.attach(to: self)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  /// Rows may be other items afterwards, so the owner selects again what is still there.
  override func reloadData() {
    super.reloadData()
    axProxyRows.invalidate()
    keyboardRow = -1
    extent = nil
    setHoveredRow(-1)
  }

  override func selectRowIndexes(_ indexes: IndexSet, byExtendingSelection extend: Bool) {
    super.selectRowIndexes(indexes, byExtendingSelection: extend)
    axProxyRows.selectionDidChange()
  }

  /// Command-A: every item loaded so far, without the lines between them.
  override func selectAll(_ sender: Any?) {
    selectRowIndexes(IndexSet((0..<numberOfRows).filter(isSelectableRow)), byExtendingSelection: false)
  }

  override func keyDown(with event: NSEvent) {
    let extends = event.modifierFlags.contains(.shift)
    switch event.keyCode {
    case 36, 76:                                    // Return, keypad Enter
      onReturn?()
    case 51 where onDelete != nil, 117 where onDelete != nil:           // Delete, Forward Delete
      if !event.isARepeat { onDelete?() }           // a held key does not clear the list row by row
    case 125: moveSelection(by: 1, extending: extends)                  // Down
    case 126: moveSelection(by: -1, extending: extends)                 // Up
    default: super.keyDown(with: event)
    }
    if Self.navigationKeys.contains(event.keyCode) { onNavigationKey?() }
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    guard let menuForRow else { return super.menu(for: event) }
    return menuForRow(row(at: convert(event.locationInWindow, from: nil)))
  }

  /// Home, Page Up, End, Page Down, Down, Up.
  private static let navigationKeys: Set<UInt16> = [115, 116, 119, 121, 125, 126]

  private func nextSelectableRow(from start: Int, by step: Int) -> Int? {
    var row = start + step
    while row >= 0, row < numberOfRows, !isSelectableRow(row) { row += step }
    return row >= 0 && row < numberOfRows ? row : nil
  }

  /// Selects the next (or previous) selectable row and scrolls it into view; at the ends nothing changes. `extending`:
  /// the selection reaches from where it started to that row.
  func moveSelection(by step: Int, extending: Bool = false) {
    let selected = selectedRowIndexes
    guard let last = selected.last, let first = selected.first else {
      if let row = nextSelectableRow(from: step > 0 ? -1 : numberOfRows, by: step) { choose([row], lead: row) }
      return
    }
    guard extending else {
      guard let row = nextSelectableRow(from: step > 0 ? last : first, by: step) else { return keyboardRow = last }
      return choose([row], lead: row)
    }
    // Chosen with the pointer: it grows at the end the arrow points to.
    let anchor = extent?.rows == selected ? extent?.anchor ?? first : (step > 0 ? first : last)
    let lead = anchor == first ? last : first
    guard let row = nextSelectableRow(from: lead, by: step) else { return keyboardRow = lead }
    let rows = IndexSet((min(anchor, row)...max(anchor, row)).filter(isSelectableRow))
    choose(rows, lead: row)
    extent = (anchor, rows)
  }

  private func choose(_ rows: IndexSet, lead: Int) {
    selectRowIndexes(rows, byExtendingSelection: false)
    keyboardRow = lead
    scrollRowToVisible(lead)
  }

  // MARK: Focus ring

  override func mouseDown(with event: NSEvent) {
    keyboardRow = -1
    if event.clickCount < 2 { onFirstClick?(row(at: convert(event.locationInWindow, from: nil))) }
    super.mouseDown(with: event)
  }

  override func becomeFirstResponder() -> Bool {
    let became = super.becomeFirstResponder()
    if became { hasFocus = true }
    return became
  }

  override func resignFirstResponder() -> Bool {
    let resigned = super.resignFirstResponder()
    if resigned { hasFocus = false }
    return resigned
  }

  /// The ring on the row the keyboard is at, among the row views there are; a new row view asks `hasKeyboardRing`.
  private func updateKeyboardRing() {
    enumerateAvailableRowViews { view, row in
      (view as? ArchiveRowView)?.hasKeyboardRing = self.hasKeyboardRing(row)
    }
  }

  /// After a reload: the row the keyboard was at is now `row`.
  func keepKeyboard(at row: Int) { keyboardRow = row }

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
    setHoveredRow(-1)
  }

  /// The pointer is over `row` without having moved: the row under it went away and the next one took its place.
  func hover(_ row: Int) {
    let isRow = row >= 0 && row < numberOfRows
    setHoveredRow(isRow && (isHoverableRow ?? isSelectableRow)(row) ? row : -1)
  }

  /// The list moved under a pointer that may stand still.
  func hoverUnderPointer() {
    guard let point = pointer() else { return }
    hover(visibleRect.contains(point) ? row(at: point) : -1)
  }

  private func setHoveredRow(_ row: Int) {
    guard row != hoveredRow else { return }
    defer { onHoverChange?() }
    if hoveredRow >= 0, hoveredRow < numberOfRows {
      (rowView(atRow: hoveredRow, makeIfNecessary: false) as? ArchiveRowView)?.isHovered = false
    }
    hoveredRow = row
    if row >= 0 { (rowView(atRow: row, makeIfNecessary: false) as? ArchiveRowView)?.isHovered = true }
  }
}

/// The Archive's or the History's part of the Library window, right of the rail and below the title bar. For
/// accessibility it lists the proxy table (`AXProxyRows.element`, identifier `archive.table` or `history.table`) in
/// place of the scroll view that holds the real one. Flipped: the layout runs top down.
@MainActor
final class ArchiveSectionView: NSView {
  let table: ArchiveTableView
  private let scrollView: NSScrollView
  /// Lays out the subviews; the controller sets it.
  var onLayout: (@MainActor () -> Void)?
  /// Restyles after an appearance change; the controller sets it.
  var onAppearanceChange: (@MainActor () -> Void)?

  init(table: ArchiveTableView, scrollView: NSScrollView, label: String = "Archive") {
    self.table = table
    self.scrollView = scrollView
    super.init(frame: .zero)
    wantsLayer = true
    // A group of its own, so the listed children are this view's answer rather than an ignored view's expansion.
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel(label)
    table.axProxyRows.setParent(self)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }

  override func layout() {
    super.layout()
    onLayout?()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    onAppearanceChange?()
  }

  override func accessibilityChildren() -> [Any]? {
    let children = (super.accessibilityChildren() ?? []).filter { child in
      let view = (child as? NSView) ?? (child as? NSCell)?.controlView
      return !(view.map { $0 === scrollView || $0.isDescendant(of: scrollView) } ?? false)
    }
    return children + [table.axProxyRows.element]
  }
}

/// The empty area of the title bar and the window's margins drag the window, like a title bar.
@MainActor
final class ArchiveDragView: WindowDragView {}

// MARK: - Rows

/// A row's cell that leaves room for the button its row view holds, before the time.
@MainActor
protocol LibraryRowCell: NSView {
  var buttonWidth: CGFloat { get set }
  /// Where the time starts.
  var timeX: CGFloat { get }
}

/// A row's fill, 44 high with corner 12: `controlFill1` when selected, `controlFill0` under the pointer, nothing
/// otherwise. It also holds the row's Restore, which stands before the time, and the ring of the keyboard focus.
@MainActor
final class ArchiveRowView: NSTableRowView {
  static let identifier = NSUserInterfaceItemIdentifier("ArchiveRow")

  var isHovered = false { didSet { if isHovered != oldValue { needsDisplay = true } } }
  /// Headings, tabs under a folder and the loading row never draw a fill.
  var isInteractive = true { didSet { if isInteractive != oldValue { needsDisplay = true } } }
  var hasKeyboardRing = false {
    didSet { if hasKeyboardRing != oldValue { keyboardFocusRing.setFocused(hasKeyboardRing); needsLayout = true } }
  }
  /// Restore on the selected row or the one under the pointer; the controller moves it from row to row.
  private(set) var button: NSButton?
  private let fillLayer = CALayer()
  private(set) lazy var keyboardFocusRing = KeyboardFocusRingView.attach(inside: self, radius: ArchiveMetrics.rowRadius)

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    identifier = Self.identifier
    wantsLayer = true
    ControlStyle.round(fillLayer, corner: ArchiveMetrics.rowRadius)
    setAccessibilityElement(true)
    setAccessibilityRole(.row)
    setAccessibilityIdentifier(AXID.Archive.row)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isSelected: Bool {
    didSet {
      setAccessibilitySelected(isSelected)
      if isSelected != oldValue { needsDisplay = true }
    }
  }

  private var cell: (any LibraryRowCell)? { subviews.lazy.compactMap { $0 as? any LibraryRowCell }.first }

  /// Puts `new` before the time, or takes the button away (nil). The titles end before it.
  func setButton(_ new: NSButton?) {
    if button !== new {
      if button?.superview === self { button?.removeFromSuperview() }
      button = new
      if let new { addSubview(new) }
    }
    cell?.buttonWidth = new.map { $0.intrinsicContentSize.width } ?? 0
    needsLayout = true
  }

  override var wantsUpdateLayer: Bool { true }

  /// The fill drawn now (nil = none), for tests.
  var displayedFill: RGBA? {
    guard isInteractive else { return nil }
    if isSelected { return ShellTokens.controlFill1.resolve(archiveFlavor) }
    return isHovered ? ShellTokens.controlFill0.resolve(archiveFlavor) : nil
  }

  override func updateLayer() {
    if fillLayer.superlayer !== layer { layer?.insertSublayer(fillLayer, at: 0) }
    ArchiveMotion.set {
      fillLayer.frame = fillRect
      fillLayer.backgroundColor = displayedFill?.cgColor
      // Increase Contrast: the selected row gets the 1 pt edge.
      let edged = isInteractive && isSelected && ControlStyle.increaseContrast()
      fillLayer.borderWidth = edged ? 1 : 0
      fillLayer.borderColor = ArchiveTokens.increasedContrastEdge.resolve(archiveFlavor).cgColor
    }
  }

  /// A row is one 45 pt pitch; the last point of it separates two fills.
  private var fillRect: CGRect {
    CGRect(x: 0, y: 0, width: bounds.width, height: min(bounds.height, ArchiveMetrics.rowHeight))
  }

  override func layout() {
    super.layout()
    needsDisplay = true
    if hasKeyboardRing {
      keyboardFocusRing.place(around: fillRect, radius: ArchiveMetrics.rowRadius, gap: -KeyboardFocusRingView.lineWidth)
    }
    if let button, let cell {
      let size = button.intrinsicContentSize
      button.frame = NSRect(x: cell.timeX - ArchiveMetrics.rowGap - size.width,
                            y: ((fillRect.height - size.height) / 2).rounded(), width: size.width, height: size.height)
    }
  }

  override func drawSelection(in dirtyRect: NSRect) {}
  override func drawBackground(in dirtyRect: NSRect) {}

  override func isAccessibilitySelected() -> Bool { isSelected }

  override func accessibilityParent() -> Any? {
    superview.flatMap(NSAccessibility.unignoredAncestor(of:))
  }

  override func accessibilityChildren() -> [Any]? {
    NSAccessibility.unignoredChildren(from: subviews)
  }
}

/// The title with the search match highlighted: `ArchiveTokens.matchHighlight` behind each match and a 1 pt line under
/// it in `accentText`, so the mark does not rest on a pale tint alone. Never colored text. One line, tail truncation.
@MainActor
final class ArchiveTitleView: NSView {
  private(set) var text = ""
  private(set) var highlights: [Range<String.Index>] = []
  private var font = ShellType.rowTitle.font
  private var color = RGBA.black(1)
  private var highlight = RGBA.black(0)
  private var underline = RGBA.black(0)

  override var isFlipped: Bool { true }

  /// The matches of `query` in `text`, folded like the store's search (case, diacritics, width).
  static func matches(of query: String, in text: String) -> [Range<String.Index>] {
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !needle.isEmpty else { return [] }
    var found: [Range<String.Index>] = []
    var start = text.startIndex
    while start < text.endIndex,
          let range = text.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                                 range: start..<text.endIndex) {
      found.append(range)
      start = range.upperBound
    }
    return found
  }

  func show(_ text: String, query: String, font: NSFont, color: RGBA, flavor: ThemeFlavor) {
    show(text, marks: Self.matches(of: query, in: text), font: font, color: color, flavor: flavor)
  }

  /// `marks`: ranges of `text`, for a search with a rule of its own.
  func show(_ text: String, marks: [Range<String.Index>], font: NSFont, color: RGBA, flavor: ThemeFlavor) {
    self.text = text
    self.font = font
    self.color = color
    highlight = ArchiveTokens.matchHighlight.resolve(flavor)
    underline = BrandTokens.accentText.resolve(flavor)
    highlights = marks
    needsDisplay = true
  }

  var naturalWidth: CGFloat { ceil((text as NSString).size(withAttributes: [.font: font]).width) }

  /// How much of the width shows the title's own letters: all of it, or up to the "..." of a cut title.
  private var shownWidth: CGFloat {
    guard naturalWidth > bounds.width else { return bounds.width }
    let attributes: [NSAttributedString.Key: Any] = [.font: font]
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
    let dots = CTLineCreateWithAttributedString(NSAttributedString(string: "\u{2026}", attributes: attributes))
    guard let cut = CTLineCreateTruncatedLine(line, bounds.width, .end, dots) else { return 0 }
    return max(0, CTLineGetTypographicBounds(cut, nil, nil, nil) - CTLineGetTypographicBounds(dots, nil, nil, nil))
  }

  private var lineHeight: CGFloat { ceil(font.ascender - font.descender) }

  /// The marks behind the matches. One on letters that a cut title does not show is left out, not put on the "...".
  var marks: [NSRect] {
    guard !highlights.isEmpty else { return [] }
    let attributes: [NSAttributedString.Key: Any] = [.font: font], end = shownWidth
    let y = ((bounds.height - lineHeight) / 2).rounded()
    return highlights.compactMap { range in
      let x = (String(text[..<range.lowerBound]) as NSString).size(withAttributes: attributes).width
      let width = (String(text[range]) as NSString).size(withAttributes: attributes).width
      // Less than a point is rounding, not a letter.
      guard end - x >= 1 else { return nil }
      return NSRect(x: x, y: y, width: min(width, end - x), height: lineHeight + 1)
    }
  }

  override func draw(_ dirtyRect: NSRect) {
    let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color.nsColor()]
    let y = ((bounds.height - lineHeight) / 2).rounded()
    for match in marks {
      highlight.nsColor().setFill()
      match.fill(using: .sourceOver)
      underline.nsColor().setFill()
      NSRect(x: match.minX, y: match.maxY - 1, width: match.width, height: 1).fill(using: .sourceOver)
    }
    let style = NSMutableParagraphStyle()
    style.lineBreakMode = .byTruncatingTail
    var drawn = attributes
    drawn[.paragraphStyle] = style
    (text as NSString).draw(with: NSRect(x: 0, y: y, width: bounds.width, height: lineHeight),
                            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: drawn)
  }
}

/// A day's heading: "Today" in the row title's color, then the date.
@MainActor
final class ArchiveDayCellView: NSTableCellView {
  static let identifier = NSUserInterfaceItemIdentifier("ArchiveDayCell")
  let titleField = TokenLabel(labelWithString: "")
  let dateField = TokenLabel(labelWithString: "")

  init() {
    super.init(frame: NSRect(x: 0, y: 0, width: 400, height: ArchiveMetrics.dayHeight))
    identifier = Self.identifier
    titleField.font = ShellType.captionEmphasis.font
    dateField.font = ShellType.caption.font
    for field in [titleField, dateField] {
      field.hideFromAccessibility()
      addSubview(field)
    }
    setAccessibilityElement(true)
    setAccessibilityRole(AXProxyRowContent.headingRole)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }

  func show(_ day: ArchiveDay, flavor: ThemeFlavor) {
    titleField.stringValue = day.title
    titleField.textColor = ShellTokens.primaryText.resolve(flavor).nsColor()
    dateField.stringValue = day.date
    dateField.textColor = ShellTokens.secondaryText.resolve(flavor).nsColor()
    setAccessibilityLabel(day.label)
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let height = ceil(titleField.intrinsicContentSize.height)
    let y = bounds.height - ArchiveMetrics.dayToRow - height
    let width = ceil(titleField.intrinsicContentSize.width)
    let titleX = ArchiveMetrics.rowPadding - 2
    // 4 pt more than it asks for: the field's layer cuts the last letter off otherwise.
    titleField.frame = NSRect(x: titleX, y: y, width: width + 4, height: height)
    let dateX = titleX + width + ArchiveMetrics.dayToDate - 4
    dateField.frame = NSRect(x: dateX, y: y, width: max(0, bounds.width - ArchiveMetrics.rowPadding - dateX),
                             height: height)
  }
}

/// One archived item, or a tab shown under an opened folder: the site's icon on a tile (or the folder or split glyph),
/// the title with the match marked over the site and Space, and the time it closed at. A tab under a folder is one line
/// with its icon. Accessibility reads the row as one element: the title, then the details.
@MainActor
final class ArchiveRowCellView: NSTableCellView, LibraryRowCell {
  static let identifier = NSUserInterfaceItemIdentifier("ArchiveRowCell")

  let icon = NSImageView()
  let titleView = ArchiveTitleView()
  let lineField = TokenLabel(labelWithString: "")
  let timeField = TokenLabel(labelWithString: "")
  private let tile = CALayer()
  private var isChild = false
  private var iconSize = ArchiveMetrics.tile
  /// The same for every row, so the times and buttons stand in one column.
  private var timeWidth = ArchiveMetrics.timeWidth
  /// The room the row's Restore takes; the row view sets it.
  var buttonWidth: CGFloat = 0 { didSet { if buttonWidth != oldValue { needsLayout = true } } }

  init() {
    super.init(frame: NSRect(x: 0, y: 0, width: 400, height: ArchiveMetrics.rowHeight))
    identifier = Self.identifier
    wantsLayer = true
    ControlStyle.round(tile, corner: ArchiveMetrics.tileRadius)
    layer?.addSublayer(tile)
    icon.imageScaling = .scaleProportionallyUpOrDown
    lineField.font = ShellType.caption.font
    lineField.lineBreakMode = .byTruncatingTail
    timeField.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    timeField.alignment = .right
    timeField.lineBreakMode = .byClipping
    for view in [icon, titleView, lineField, timeField] as [NSView] {
      addSubview(view)
      view.hideFromAccessibility()
    }
    setAccessibilityElement(true)
    setAccessibilityRole(.cell)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }

  var title: String { titleView.text }
  var timeX: CGFloat { bounds.width - ArchiveMetrics.rowPadding - timeWidth }

  /// An archived item. `clock`: how its time is written.
  func show(_ row: ArchiveRow, query: String, favicon: NSImage?, clock: ArchiveClock, flavor: ThemeFlavor,
            scale: CGFloat) {
    isChild = false
    timeWidth = clock.width
    titleView.show(row.title, query: query, font: ShellType.rowTitle.font,
                   color: ShellTokens.primaryText.resolve(flavor), flavor: flavor)
    switch row.kind {
    case .tab(let url):
      showIcon(favicon, title: row.title, url: url, tile: ArchiveMetrics.tile, flavor: flavor, scale: scale)
    case .folder: showGlyph("folder", flavor: flavor, scale: scale)
    case .split: showGlyph("rectangle.split.2x1", flavor: flavor, scale: scale)
    }
    let secondary = ShellTokens.secondaryText.resolve(flavor).nsColor()
    lineField.stringValue = row.line
    lineField.textColor = secondary
    lineField.isHidden = false
    timeField.stringValue = clock.time(row.archivedAt)
    timeField.textColor = secondary
    timeField.isHidden = false
    var label = "\(row.title), \(row.detail), \(row.reason)"
    if case .folder(let count) = row.kind { label += ", \(count) \(count == 1 ? "tab" : "tabs")" }
    setAccessibilityLabel(label)
    toolTip = "\(row.origin)\n\(row.reason) \(clock.dateAndTime(row.archivedAt))"
    needsLayout = true
  }

  /// A tab under an opened folder: indented, one line, no time.
  func showChild(_ child: ArchiveChildRow, parentTitle: String, query: String, favicon: NSImage?, flavor: ThemeFlavor,
                 scale: CGFloat) {
    isChild = true
    buttonWidth = 0
    titleView.show(child.title, query: query, font: ShellType.body.font,
                   color: ShellTokens.primaryText.resolve(flavor), flavor: flavor)
    showIcon(favicon, title: child.title, url: child.url, tile: ArchiveMetrics.childIcon, flavor: flavor, scale: scale)
    lineField.isHidden = true
    timeField.isHidden = true
    setAccessibilityLabel("\(child.title), in \(parentTitle)")
    toolTip = nil
    needsLayout = true
  }

  /// A stored favicon, on a tile in a row of its own; else the letter as large as the tile.
  private func showIcon(_ favicon: NSImage?, title: String, url: URL?, tile size: CGFloat, flavor: ThemeFlavor,
                        scale: CGFloat) {
    icon.image = favicon ?? SidebarGlyphs.letter(for: title, url: url, flavor: flavor, size: size, scale: scale,
                                                 fill: ShellTokens.controlFill1)
    iconSize = favicon == nil ? size : ArchiveMetrics.favicon
    ArchiveMotion.set {
      tile.isHidden = favicon == nil || isChild
      tile.backgroundColor = ShellTokens.controlFill1.resolve(flavor).cgColor
    }
  }

  private func showGlyph(_ symbol: String, flavor: ThemeFlavor, scale: CGFloat) {
    icon.image = SymbolImageCache.shared.symbol(symbol, box: ArchiveMetrics.tileGlyph,
                                                color: ShellTokens.controlIcon.resolve(flavor), scale: scale)
    iconSize = ArchiveMetrics.tileGlyph
    ArchiveMotion.set { tile.isHidden = true }
  }

  override func layout() {
    super.layout()
    let slot = isChild ? ArchiveMetrics.childIcon : ArchiveMetrics.tile
    let height = isChild ? ArchiveMetrics.childHeight : ArchiveMetrics.rowHeight
    let slotFrame = NSRect(x: isChild ? ArchiveMetrics.childIndent : ArchiveMetrics.rowPadding,
                           y: (height - slot) / 2, width: slot, height: slot)
    ArchiveMotion.set { tile.frame = slotFrame }
    let inset = (slot - iconSize) / 2
    icon.frame = slotFrame.insetBy(dx: inset, dy: inset)
    let titleX = slotFrame.maxX + (isChild ? ArchiveMetrics.childIconToTitle : ArchiveMetrics.rowGap)
    guard !isChild else {
      titleView.frame = NSRect(x: titleX, y: 0, width: max(0, bounds.width - ArchiveMetrics.rowPadding - titleX),
                               height: height)
      return
    }
    let timeHeight = ceil(timeField.intrinsicContentSize.height)
    timeField.frame = NSRect(x: timeX, y: ((height - timeHeight) / 2).rounded(), width: timeWidth, height: timeHeight)
    let end = timeX - ArchiveMetrics.rowGap - (buttonWidth > 0 ? buttonWidth + ArchiveMetrics.rowGap : 0)
    let width = max(0, end - titleX)
    titleView.frame = NSRect(x: titleX, y: 5, width: width, height: 19)
    let lineHeight = ceil(lineField.intrinsicContentSize.height)
    // A label draws its text 2 pt inside its frame.
    lineField.frame = NSRect(x: titleX - 2, y: 31 - (lineHeight / 2).rounded(), width: width + 2, height: lineHeight)
  }
}

/// How the Archive writes times: the clock of the calendar's locale and time zone, and the width of its longest one.
@MainActor
struct ArchiveClock {
  let width: CGFloat
  private let clock: Date.FormatStyle
  private let full: Date.FormatStyle

  init(calendar: Calendar) {
    let locale = calendar.locale ?? .current
    let clock = Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar,
                                 timeZone: calendar.timeZone)
    self.clock = clock
    full = Date.FormatStyle(date: .long, time: .shortened, locale: locale, calendar: calendar,
                            timeZone: calendar.timeZone)
    let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    let morning = calendar.startOfDay(for: Date(timeIntervalSinceReferenceDate: 0))
    // 10:58 and 22:58: two digits, before and after noon. The label needs 4 pt more than its text.
    let widest = [10, 22].map { hour in
      let text = morning.addingTimeInterval(Double(hour) * 3600 + 3480).formatted(clock) as NSString
      return ceil(text.size(withAttributes: [.font: font]).width) + 4
    }.max() ?? 0
    width = max(ArchiveMetrics.timeWidth, widest)
  }

  func time(_ date: Date) -> String { date.formatted(clock) }
  func dateAndTime(_ date: Date) -> String { date.formatted(full) }
}

/// The auto-load row: a small spinner and "Loading more", shown while the next page loads.
@MainActor
final class ArchiveLoadingCellView: NSTableCellView {
  static let identifier = NSUserInterfaceItemIdentifier("ArchiveLoadingCell")
  let spinner = NSProgressIndicator()
  let label = TokenLabel(labelWithString: "Loading more")

  init() {
    super.init(frame: NSRect(x: 0, y: 0, width: 400, height: ArchiveMetrics.loadingRowHeight))
    identifier = Self.identifier
    spinner.style = .spinning
    spinner.controlSize = .small
    spinner.isDisplayedWhenStopped = false
    label.font = ShellType.caption.font
    addSubview(spinner)
    addSubview(label)
    label.hideFromAccessibility()
    setAccessibilityElement(true)
    setAccessibilityRole(.cell)
    setAccessibilityLabel("Loading more")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func start(flavor: ThemeFlavor) {
    label.textColor = ShellTokens.secondaryText.resolve(flavor).nsColor()
    spinner.startAnimation(nil)
  }

  override func layout() {
    super.layout()
    let labelSize = label.intrinsicContentSize
    let total = 12 + 8 + ceil(labelSize.width)
    let x = ((bounds.width - total) / 2).rounded()
    spinner.frame = NSRect(x: x, y: ((bounds.height - 12) / 2).rounded(), width: 12, height: 12)
    label.frame = NSRect(x: x + 20, y: ((bounds.height - ceil(labelSize.height)) / 2).rounded(),
                         width: ceil(labelSize.width), height: ceil(labelSize.height))
  }
}

// MARK: - Empty state

/// Centered where the list is: a 44 pt tile with a 22 pt glyph, the title (15 semibold) and a detail line.
@MainActor
final class ArchiveEmptyStateView: NSView {
  let titleField = TokenLabel(labelWithString: "")
  let detailField = TokenLabel(wrappingLabelWithString: "")
  private let tile = CALayer()
  private let glyph = NSImageView()
  private var symbol = "archivebox"

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    tile.cornerRadius = ShellRadius.tile
    tile.cornerCurve = .continuous
    layer?.addSublayer(tile)
    glyph.imageScaling = .scaleNone
    titleField.font = ShellType.dialogTitle.font
    titleField.alignment = .center
    detailField.font = ShellType.caption.font
    detailField.alignment = .center
    detailField.isSelectable = false
    [glyph, titleField, detailField].forEach(addSubview)
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    for field in [titleField, detailField] {
      field.hideFromAccessibility()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }
  override var wantsUpdateLayer: Bool { true }
  override func updateLayer() { restyle() }

  func show(title: String, detail: String, symbol: String) {
    titleField.stringValue = title
    detailField.stringValue = detail
    self.symbol = symbol
    setAccessibilityLabel("\(title). \(detail)")
    restyle()
    needsLayout = true
  }

  private func restyle() {
    let flavor = archiveFlavor
    ArchiveMotion.set { tile.backgroundColor = ShellTokens.sidebarItemBackground.resolve(flavor).cgColor }
    titleField.textColor = ShellTokens.primaryText.resolve(flavor).nsColor()
    detailField.textColor = ShellTokens.secondaryText.resolve(flavor).nsColor()
    glyph.image = SymbolImageCache.shared.symbol(symbol, box: 22, color: ShellTokens.sidebarForeground.resolve(flavor),
                                                 scale: window?.backingScaleFactor ?? 2)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    restyle()
  }

  override func layout() {
    super.layout()
    let width = min(300, bounds.width - 24)
    let titleHeight = ceil(titleField.intrinsicContentSize.height)
    let detailHeight = ceil(detailField.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 200))
      .height ?? 16)
    let total = 44 + 8 + titleHeight + 4 + detailHeight
    var y = ((bounds.height - total) / 2).rounded()
    let tileRect = NSRect(x: ((bounds.width - 44) / 2).rounded(), y: y, width: 44, height: 44)
    ArchiveMotion.set { tile.frame = tileRect }
    glyph.frame = tileRect
    y += 44 + 8
    titleField.frame = NSRect(x: ((bounds.width - width) / 2).rounded(), y: y, width: width, height: titleHeight)
    y += titleHeight + 4
    detailField.frame = NSRect(x: ((bounds.width - width) / 2).rounded(), y: y, width: width, height: detailHeight)
  }
}
