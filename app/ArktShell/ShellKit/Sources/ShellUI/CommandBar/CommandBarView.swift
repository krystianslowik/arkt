import AppKit

/// The results table. Its rows reach accessibility clients through `axProxyRows`: `NSTableView` publishes neither
/// its row views nor overridden children out of process, so XCUITest's `tableRows` query on `commandBar.results` and
/// VoiceOver row navigation would see no rows otherwise. `CommandBarView` lists the proxy table element in place of
/// the scroll view; the controller supplies each row's label and value from its results.
@MainActor
final class CommandBarTableView: NSTableView {
  let axProxyRows: AXProxyRows
  /// The row under a mouse-down: it takes the full fill while the button is down (README, Motion: feedback on
  /// pointer-down, action on release).
  var onMouseDownRow: ((Int) -> Void)?

  init(results: String) {
    axProxyRows = AXProxyRows(identifier: results)
    super.init(frame: .zero)
    axProxyRows.attach(to: self)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  #if DEBUG
  /// How many times the rows were reloaded, for tests: a typed keystroke refreshes the rows in place instead (#606,
  /// #839). Debug builds only.
  private(set) var reloadDataCount = 0
  #endif

  override func reloadData() {
    #if DEBUG
    reloadDataCount += 1
    #endif
    super.reloadData()
    rowsDidChange()
  }

  /// The rows' contents changed, by a reload or in place: accessibility follows.
  func rowsDidChange() {
    axProxyRows.invalidate()
  }

  override func mouseDown(with event: NSEvent) {
    let row = row(at: convert(event.locationInWindow, from: nil))
    if row >= 0 { onMouseDownRow?(row) }
    super.mouseDown(with: event)
  }

  override func selectRowIndexes(_ indexes: IndexSet, byExtendingSelection extend: Bool) {
    super.selectRowIndexes(indexes, byExtendingSelection: extend)
    axProxyRows.selectionDidChange()
  }
}

/// Root view of the command bar (design/command-bar/README.md): the field row (magnifier and field), a hairline and
/// the results list, on a glass surface. Little Arkt's lookup is the same panel with its tag in the magnifier's place
/// (`LittleArktLookupView`). Sizes are in `CommandBarGeometry`; frames are set in `layout()`.
@MainActor
class CommandBarView: NSView {
  /// What tells the two panels apart in words and for accessibility.
  struct Identity {
    var root: String
    var label: String?
    var field: String
    var fieldLabel: String
    var placeholder: String
    var results: String

    static let commandBar = Identity(root: AXID.CommandBar.root, label: "Command bar", field: AXID.CommandBar.field,
                                     fieldLabel: CommandBarView.placeholder, placeholder: CommandBarView.placeholder,
                                     results: AXID.CommandBar.results)
  }

  let identity: Identity
  let field = NSTextField()
  let magnifier = NSImageView()
  let divider = NSView()
  let scrollView = NSScrollView()
  let table: CommandBarTableView
  let scroller = CommandBarScrollerView(frame: .zero)
  /// The list starts with a group header, which brings its own space above.
  var startsWithHeader = false { didSet { if startsWithHeader != oldValue { needsLayout = true } } }
  /// Layouts so far.
  private(set) var layoutCount = 0
  let effectView = NSVisualEffectView()
  let surfaceTint = NSView()
  private let innerEdge = CALayer()

  /// The appearance the bar draws in, taken from the window behind it when it shows (the panel itself has no
  /// theme). Setting it recolors every part.
  private(set) var flavor: ThemeFlavor = .dark
  /// Reduce Transparency: an opaque surface instead of the blur. Injected so tests can run both.
  var reduceTransparency: @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency }
  /// Increase Contrast: a 1 pt edge, and tertiary text in the secondary color. Injected so tests can run both.
  var increaseContrast: @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }
  /// Whether the last `apply(flavor:)` drew the Increase Contrast variant.
  private(set) var drawsIncreasedContrast = false

  override var isFlipped: Bool { true }

  override convenience init(frame: NSRect) { self.init(frame: frame, identity: .commandBar) }

  init(frame: NSRect, identity: Identity) {
    self.identity = identity
    table = CommandBarTableView(results: identity.results)
    super.init(frame: frame)
    wantsLayer = true
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    if let label = identity.label {
      setAccessibilitySubrole(.dialog)
      setAccessibilityLabel(label)
    }
    setAccessibilityIdentifier(identity.root)
    layer?.cornerRadius = CommandBarGeometry.cornerRadius
    layer?.cornerCurve = .continuous
    layer?.masksToBounds = true

    effectView.material = .popover
    effectView.blendingMode = .behindWindow
    effectView.state = .active
    effectView.hideFromAccessibility()
    addSubview(effectView)
    surfaceTint.wantsLayer = true
    surfaceTint.hideFromAccessibility()
    addSubview(surfaceTint)
    innerEdge.borderWidth = 1
    innerEdge.cornerRadius = CommandBarGeometry.cornerRadius
    innerEdge.cornerCurve = .continuous
    layer?.addSublayer(innerEdge)

    magnifier.imageScaling = .scaleProportionallyUpOrDown
    magnifier.hideFromAccessibility()
    addSubview(magnifier)

    field.isBordered = false
    field.isBezeled = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.font = ShellType.commandInput.font
    field.cell?.isScrollable = true
    field.cell?.wraps = false
    field.cell?.usesSingleLineMode = true
    field.cell?.lineBreakMode = .byClipping
    field.setAccessibilityLabelWithCell(identity.fieldLabel)
    field.setAccessibilityIdentifierWithCell(identity.field)
    addSubview(field)

    divider.wantsLayer = true
    addSubview(divider)

    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("result"))
    table.addTableColumn(column)
    table.headerView = nil
    table.style = .plain
    table.rowHeight = CommandBarGeometry.rowHeight
    table.intercellSpacing = .zero
    table.selectionHighlightStyle = .none
    table.backgroundColor = .clear
    table.refusesFirstResponder = true            // the field keeps focus; arrows are routed by the controller
    table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
    table.axProxyRows.setParent(self)        // the results reach accessibility through the proxy

    // One tracking area for the life of the view (never per show): pointer moves select the row under them.
    table.addTrackingArea(NSTrackingArea(rect: .zero,
                                         options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow,
                                                   .inVisibleRect],
                                         owner: self, userInfo: nil))

    scrollView.documentView = table
    scrollView.drawsBackground = false
    scrollView.borderType = .noBorder
    scrollView.automaticallyAdjustsContentInsets = false
    addSubview(scrollView)
    addSubview(scroller)
    scrollView.contentView.postsBoundsChangedNotifications = true
    NotificationCenter.default.addObserver(self, selector: #selector(listDidScroll(_:)),
                                           name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
    applyDirection()
    apply(flavor: .dark)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  nonisolated static let placeholder = "Search or enter address"
  nonisolated static let menuSearchPlaceholder = "Search menus or enter address"

  /// The bar searches the menus (#561): it says so in the field and to VoiceOver.
  var searchesMenus = false {
    didSet {
      guard searchesMenus != oldValue else { return }
      setAccessibilityLabel(searchesMenus ? "Command bar, menu commands first" : identity.label)
      field.setAccessibilityLabelWithCell(searchesMenus ? Self.menuSearchPlaceholder : identity.fieldLabel)
      refreshPlaceholder()
    }
  }

  /// Called with the result row under the pointer when it moves over one. Only moves select, so a pointer that
  /// already rests where the bar appears does not change the selection.
  /// Returns the row the pointer is over afterwards, which moves up one when the hover took the Reload row away.
  var onHoverRow: ((Int) -> Int)?

  // MARK: Appearance

  /// Recolors the bar for `flavor` and applies Reduce Transparency and Increase Contrast. Called on every show.
  func apply(flavor: ThemeFlavor) {
    self.flavor = flavor
    appearance = NSAppearance(named: flavor == .dark ? .darkAqua : .aqua)
    let opaque = reduceTransparency()
    drawsIncreasedContrast = increaseContrast()
    effectView.isHidden = opaque
    surfaceTint.layer?.backgroundColor = (opaque ? ShellTokens.commandBarSurfaceOpaque
                                                 : ShellTokens.commandBarSurface).resolve(flavor).cgColor
    // The 0.5 pt outer edge; Increase Contrast draws the 1 pt `increasedContrastEdge` as a layer border instead, so
    // nothing changes size.
    layer?.borderWidth = drawsIncreasedContrast ? 1 : 0.5
    layer?.borderColor = (drawsIncreasedContrast ? ShellTokens.increasedContrastEdge : ShellTokens.commandBarBorder)
      .resolve(flavor).cgColor
    innerEdge.borderColor = ShellTokens.commandBarInnerEdge.resolve(flavor).cgColor
    divider.layer?.backgroundColor = ShellTokens.commandBarDivider.resolve(flavor).cgColor
    field.textColor = ShellTokens.commandBarText.resolve(flavor).nsColor()
    scroller.apply((drawsIncreasedContrast ? ShellTokens.commandBarSecondaryText : ShellTokens.commandBarTertiaryText)
      .resolve(flavor))
    refreshPlaceholder()
    refreshMagnifier()
  }

  private var shownPlaceholder: (text: String, flavor: ThemeFlavor, increasedContrast: Bool)?

  private func refreshPlaceholder() {
    // A show repeats the previous placeholder: setting it again would redraw the field in the first frame's commit.
    let text = searchesMenus ? Self.menuSearchPlaceholder : identity.placeholder
    if let shown = shownPlaceholder, shown == (text, flavor, drawsIncreasedContrast) { return }
    shownPlaceholder = (text, flavor, drawsIncreasedContrast)
    let color = drawsIncreasedContrast ? ShellTokens.commandBarSecondaryText : ShellTokens.commandBarTertiaryText
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = field.alignment
    paragraph.lineBreakMode = .byClipping
    field.placeholderAttributedString = NSAttributedString(string: text, attributes: [
      .font: ShellType.commandInput.font,
      .foregroundColor: color.resolve(flavor).nsColor(),
      .paragraphStyle: paragraph,
    ])
  }

  private func refreshMagnifier() {
    magnifier.image = SymbolImageCache.shared.symbol("magnifyingglass", box: CommandBarGeometry.iconSize,
                                                     color: ShellTokens.commandBarSecondaryText.resolve(flavor),
                                                     scale: shellBackingScale)
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    refreshMagnifier()
  }

  /// The input field and, while results show, the proxy results table in place of the scroll view that holds the
  /// real table (`AXProxyRows`).
  override func accessibilityChildren() -> [Any]? {
    let children = (super.accessibilityChildren() ?? []).filter { child in
      let view = (child as? NSView) ?? (child as? NSCell)?.controlView
      return !(view?.isDescendant(of: scrollView) ?? false)
    }
    return scrollView.isHidden ? children : children + [table.axProxyRows.element]
  }

  override func mouseMoved(with event: NSEvent) {
    let point = table.convert(event.locationInWindow, from: nil)
    guard table.visibleRect.contains(point) else { return }   // a row scrolled out of view is not under the pointer
    let row = table.row(at: point)
    var target = row >= 0 && row < table.numberOfRows ? row : nil
    if let hovered = target { target = onHoverRow?(hovered) ?? hovered }
    setHoveredRow(target)
  }

  override func mouseExited(with event: NSEvent) { setHoveredRow(nil) }

  /// The row under the pointer; a removable (history) row shows its remove button while it is.
  private(set) var hoveredRow: Int?

  func setHoveredRow(_ row: Int?) {
    guard row != hoveredRow else { return }
    let old = hoveredRow
    hoveredRow = row
    for index in [old, row].compactMap({ $0 }) where index < table.numberOfRows {
      (table.view(atColumn: 0, row: index, makeIfNecessary: false) as? CommandBarCellView)?.setHovered(index == row)
    }
  }

  // MARK: Layout

  override func layout() {
    layoutCount += 1
    super.layout()
    let g = CommandBarGeometry.self
    let scale = window?.backingScaleFactor ?? 2
    effectView.frame = bounds
    surfaceTint.frame = bounds
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    innerEdge.frame = bounds
    CATransaction.commit()

    magnifier.frame = placed(NSRect(x: g.edgeInset, y: (g.inputHeight - g.iconSize) / 2, width: g.iconSize,
                                    height: g.iconSize))
    let fieldX = fieldTextStart - g.labelInset
    let baseline = ControlStyle.baseline(height: g.inputHeight, capHeight: ShellType.commandInput.font.capHeight,
                                         scale: scale)
    field.frame = placed(NSRect(x: fieldX, y: baseline - field.firstBaselineOffsetFromTop,
                                width: max(0, bounds.width - g.edgeInset + g.labelInset - fieldX),
                                height: ceil(field.intrinsicContentSize.height)))

    let hasResults = bounds.height > g.inputHeight
    divider.isHidden = !hasResults
    scrollView.isHidden = !hasResults
    divider.frame = NSRect(x: 0, y: g.inputHeight, width: bounds.width, height: g.dividerHeight)
    let listTop = g.listTop(startsWithHeader: startsWithHeader)
    scrollView.frame = NSRect(x: g.listInset, y: listTop, width: max(0, bounds.width - 2 * g.listInset),
                              height: max(0, bounds.height - listTop - g.listInset))
    table.tableColumns.first?.width = scrollView.contentSize.width
    placeScroller()
  }

  /// A right-to-left interface mirrors the bar (#1001): the field starts at the right, after the magnifier, and the
  /// scroller goes to the left. The rows take the bar's direction when they are filled.
  override var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
    didSet { if userInterfaceLayoutDirection != oldValue { applyDirection() } }
  }

  /// The field starts at the side the bar starts on; what is typed keeps its own direction.
  private func applyDirection() {
    field.alignment = userInterfaceLayoutDirection == .rightToLeft ? .right : .left
    field.baseWritingDirection = .natural
    shownPlaceholder = nil
    refreshPlaceholder()
    needsLayout = true
  }

  /// `rect`, measured from the left edge of the panel, or its mirror image in a right-to-left interface.
  func placed(_ rect: CGRect) -> CGRect {
    CommandBarGeometry.placed(rect, in: bounds.width, direction: userInterfaceLayoutDirection)
  }

  /// Where the field's text starts from the panel's edge.
  var fieldTextStart: CGFloat { CommandBarGeometry.textStart }

  @objc private func listDidScroll(_ notification: Notification) { placeScroller() }

  /// Also called when the rows change without a new height for the panel.
  func placeScroller() {
    let clip = scrollView.contentView.bounds
    scroller.place(scrollView.isHidden ? nil : CommandBarGeometry.scroller(
      panel: bounds.size, contentHeight: table.frame.height, visibleHeight: clip.height, offset: clip.minY)
      .map(placed))
  }
}
