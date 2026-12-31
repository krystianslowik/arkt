import AppKit

/// A table row that draws its own selection: a neutral `commandBarSelectedRow` fill with the panel row's corner over
/// the row's content (not its group header). No tick, no stroke, no slide. It tells its cell whether it is selected
/// (the trailing group changes) and speaks for the row to accessibility.
@MainActor
final class CommandBarRowView: NSTableRowView {
  static let identifier = NSUserInterfaceItemIdentifier("commandBar.row")

  /// The height of the group header at the top of the row, 0 for a row without one.
  var headerHeight: CGFloat = 0 {
    didSet { if headerHeight != oldValue { needsDisplay = true } }
  }
  var flavor: ThemeFlavor = .dark {
    didSet { if flavor != oldValue { needsDisplay = true } }
  }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    setAccessibilityElement(true)
    setAccessibilityRole(.row)
    setAccessibilityIdentifier(AXID.CommandBar.row)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }

  override var isSelected: Bool {
    didSet {
      guard isSelected != oldValue else { return }
      resultCell?.isRowSelected = isSelected
      needsDisplay = true
      setAccessibilitySelected(isSelected)
    }
  }

  override func didAddSubview(_ subview: NSView) {
    super.didAddSubview(subview)
    (subview as? CommandBarCellView)?.isRowSelected = isSelected
  }

  /// The selected fill's rectangle: the row below its header.
  var fillRect: NSRect {
    NSRect(x: 0, y: headerHeight, width: bounds.width, height: max(0, bounds.height - headerHeight))
  }

  override func drawBackground(in dirtyRect: NSRect) {
    guard isSelected else { return }
    ShellTokens.commandBarSelectedRow.resolve(flavor).nsColor().setFill()
    let radius = CommandBarGeometry.rowRadius
    ControlStyle.bezier(in: fillRect, corner: radius).fill()
  }

  override func drawSelection(in dirtyRect: NSRect) {}

  override func isAccessibilitySelected() -> Bool { isSelected }

  override func accessibilityParent() -> Any? {
    superview.flatMap(NSAccessibility.unignoredAncestor(of:))
  }

  override func accessibilityChildren() -> [Any]? {
    NSAccessibility.unignoredChildren(from: subviews)
  }

  private var resultCell: CommandBarCellView? {
    numberOfColumns > 0 ? view(atColumn: 0) as? CommandBarCellView : nil
  }

  override func accessibilityLabel() -> String? {
    resultCell?.accessibilityLabel() ?? super.accessibilityLabel()
  }

  override func accessibilityValue() -> Any? {
    resultCell?.accessibilityValue() ?? super.accessibilityValue()
  }
}

/// One result, by the README's row anatomy: an icon of 16 (favicon, letter tile, extension icon or symbol), the title
/// with the query match in semibold, the secondary text that truncates first and is dropped under 48 pt, and the
/// trailing group: the selected row's verb and Return key cap, or an unselected history row's time or bookmark row's
/// folders. A row that starts a
/// group carries the group header above its content. Little Arkt's lookup shows the same rows in its own words
/// (`Wording.lookup`).
@MainActor
final class CommandBarCellView: NSTableCellView {
  /// Whose words the row shows.
  enum Wording {
    case commandBar
    /// The query as the search row's title with "Search ..." after it, no matches in semibold, and "Switch to Tab" on
    /// an open tab that is not selected too.
    case lookup
  }

  static let titleFont = ShellType.body.font
  static let matchFont = ShellType.bodyEmphasis.font
  static let headerFont = ShellType.sectionHeader.font
  static let identifier = NSUserInterfaceItemIdentifier("commandBar.cell")
  static let iconSize: CGFloat = CommandBarGeometry.iconSize

  let icon = NSImageView()
  let title = NSTextField(labelWithString: "")
  let subtitle = CommandBarCellView.label(ShellType.body)
  /// The verb (selected), the time (an unselected history row), the folders (an unselected bookmark row, #639) or a
  /// menu command's shortcut (always, #561).
  let trailingText = CommandBarCellView.label(ShellType.caption)
  let returnKey = CommandBarKeyCapView(frame: .zero)
  /// A history row's remove button, shown while the pointer is over the row (BH-109): removes it from history.
  let removeButton = ShellIconButton(frame: .zero)
  /// A cross of 10 in a click area of 20: `glyphBox` draws a cross at 0.68 of the icon size.
  static let removeSize = ControlStyle.Size(
    height: CommandBarGeometry.removeClickArea, fontSize: ControlStyle.small.fontSize,
    icon: (CommandBarGeometry.removeGlyphSize / 0.68).rounded(), iconToText: ControlStyle.small.iconToText,
    minWidth: CommandBarGeometry.removeClickArea)
  static let removeLabel = "Remove from History"
  /// Removes the row; nil for a row that is not removable.
  var onRemove: (() -> Void)?
  private var isHovered = false
  /// The group header over the first row of a group: 11 pt semibold, tertiary text.
  let header = CommandBarGroupHeaderLabel(labelWithString: "")
  private(set) var headerHeight: CGFloat = 0
  private(set) var result: CommandBarResults.Result?
  private var query = ""
  private var wording = Wording.commandBar
  private var flavor: ThemeFlavor = .dark
  private var scale: CGFloat = 2
  private var increasedContrast = false
  private var favicon: NSImage?
  /// Whether this row is the selected one: the trailing group shows the verb and the Return key cap.
  var isRowSelected = false {
    didSet { if isRowSelected != oldValue { applyTrailing() } }
  }

  override init(frame: NSRect) {
    super.init(frame: frame)
    identifier = Self.identifier
    icon.imageScaling = .scaleProportionallyUpOrDown
    icon.wantsLayer = true
    ControlStyle.round(icon.layer, corner: CommandBarGeometry.faviconRadius)
    icon.layer?.masksToBounds = true
    title.lineBreakMode = .byTruncatingTail
    title.cell?.usesSingleLineMode = true
    title.hideFromAccessibility()
    subtitle.hideFromAccessibility()
    trailingText.hideFromAccessibility()
    header.lineBreakMode = .byTruncatingTail
    header.cell?.usesSingleLineMode = true
    header.isHidden = true
    // Not an accessibility element: it has no published label. The controller publishes headers from its model.
    [icon, title, subtitle, trailingText, returnKey, header].forEach(addSubview)
    removeButton.size = Self.removeSize
    removeButton.symbolName = "xmark"
    removeButton.hoverScope = .activeAlways
    removeButton.refusesFirstResponder = true      // the field keeps the keyboard
    removeButton.setNameAndToolTip(Self.removeLabel)
    removeButton.setAccessibilityIdentifierWithCell(AXID.CommandBar.rowRemove)
    removeButton.isHidden = true
    removeButton.target = self
    removeButton.action = #selector(removeClicked(_:))
    addSubview(removeButton)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  /// Top-down, so a group header sits at the top of the cell.
  override var isFlipped: Bool { true }

  private static func label(_ style: ShellTypeStyle) -> NSTextField {
    let label = NSTextField(labelWithString: "")
    label.font = style.font
    label.lineBreakMode = .byTruncatingTail
    label.cell?.usesSingleLineMode = true
    return label
  }

  @objc private func removeClicked(_ sender: Any?) { onRemove?() }

  /// The pointer came onto the row or left it: a removable row shows its remove button meanwhile.
  func setHovered(_ hovered: Bool) {
    isHovered = hovered
    let shows = hovered && onRemove != nil
    guard shows == removeButton.isHidden else { return }
    removeButton.isHidden = !shows
    needsLayout = true
  }

  /// `scale`: pixels per point for symbol bitmaps (the bar's backing scale). `favicon`: the tab's cached favicon or the extension's icon.
  /// `increasedContrast`: tertiary text (URL, time, header) takes the secondary color.
  func configure(_ result: CommandBarResults.Result, query: String, position: Int, count: Int, flavor: ThemeFlavor,
                 scale: CGFloat, groupHeader: String?, favicon: NSImage?, increasedContrast: Bool,
                 wording: Wording = .commandBar) {
    self.result = result
    self.query = query
    self.flavor = flavor
    self.scale = scale
    self.favicon = favicon
    self.increasedContrast = increasedContrast
    self.wording = wording
    header.isHidden = groupHeader == nil
    headerHeight = groupHeader == nil ? 0 : CommandBarGeometry.groupHeaderHeight
    let headerStyle = NSMutableParagraphStyle()
    headerStyle.alignment = startAlignment
    headerStyle.lineBreakMode = .byTruncatingTail
    header.attributedStringValue = NSAttributedString(string: groupHeader ?? "", attributes: [
      .font: Self.headerFont, .kern: Self.headerFont.pointSize * 0.02,
      .foregroundColor: tertiaryColor, .paragraphStyle: headerStyle,
    ])
    subtitle.stringValue = wording == .lookup ? result.subtitle : result.secondaryText
    subtitle.textColor = tertiaryColor
    applyDirection()
    setAccessibilityLabel(wording == .lookup ? result.title : result.commandBarLabel(position: position, of: count))
    setAccessibilityValue(result.accessibilityCaption)
    removeButton.restColor = tertiaryToken
    removeButton.iconFlavor = flavor
    applyIcon()
    applyTitle()
    applyTrailing()
  }

  private var tertiaryToken: TokenPair {
    increasedContrast ? ShellTokens.commandBarSecondaryText : ShellTokens.commandBarTertiaryText
  }

  private var tertiaryColor: NSColor { tertiaryToken.resolve(flavor).nsColor() }

  private func applyIcon() {
    guard let result else { return }
    if let favicon {
      icon.image = favicon                            // a tab's favicon, or an extension's icon
    } else if case .switchTo = result.kind {
      icon.image = SidebarGlyphs.letter(for: result.title, url: URL(string: "https://" + result.subtitle),
                                        flavor: flavor, size: Self.iconSize, scale: scale)
    } else {
      icon.image = SymbolImageCache.shared.symbol(result.symbolName, box: Self.iconSize,
                                                  color: ShellTokens.commandBarSecondaryText.resolve(flavor),
                                                  scale: scale)
    }
  }

  /// The title in `commandBarText`; the part that matches the query in semibold. The Search for row bolds what it
  /// searches for; Go and Paste and Go rows are the user's own text and bold nothing.
  private func applyTitle() {
    guard let result else { return }
    let color = ShellTokens.commandBarText.resolve(flavor).nsColor()
    let bold = Self.matchFont
    let text = wording == .lookup ? result.title : result.displayTitle
    let attributed = NSMutableAttributedString(string: text, attributes: [.font: Self.titleFont,
                                                                          .foregroundColor: color])
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byTruncatingTail
    attributed.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: attributed.length))
    switch result.kind {
    case _ where wording == .lookup:
      break
    case .search:
      if let range = text.range(of: "\u{201C}" + result.title + "\u{201D}") {
        attributed.addAttribute(.font, value: bold, range: NSRange(range, in: text))
      }
    case .open, .pasteAndGo:
      break
    default:
      for range in CommandBarTitleMatch.wordStartRanges(of: query, in: text) {
        attributed.addAttribute(.font, value: bold, range: NSRange(range, in: text))
      }
    }
    title.attributedStringValue = attributed
    needsLayout = true
  }

  private func applyTrailing() {
    guard let result else { return }
    if isRowSelected {
      trailingText.stringValue = (wording == .lookup ? result.trailingHint : nil) ?? result.verb ?? result.shortcut
      trailingText.textColor = ShellTokens.commandBarSecondaryText.resolve(flavor).nsColor()
      returnKey.configure(flavor: flavor)
      returnKey.isHidden = false
    } else {
      let detail: String? = switch result.group {
      case .history: result.timeText
      case .bookmarks: result.folderPath
      default: nil
      }
      trailingText.stringValue = (wording == .lookup ? result.trailingHint : nil) ?? detail ?? result.shortcut
      trailingText.textColor = tertiaryColor
      returnKey.isHidden = true
    }
    // A key made of signs only keeps the menu bar's order in a right-to-left interface.
    let direction: NSWritingDirection = result.isCommand ? .leftToRight : .natural
    if trailingText.baseWritingDirection != direction { trailingText.baseWritingDirection = direction }
    // Of a path that is too long the inner folder stays.
    let truncation: NSLineBreakMode = result.group == .bookmarks ? .byTruncatingHead : .byTruncatingTail
    if trailingText.lineBreakMode != truncation { trailingText.lineBreakMode = truncation }
    trailingText.isHidden = trailingText.stringValue.isEmpty
    needsLayout = true
  }

  /// Every distance here is between what is drawn: a label's frame reaches `labelInset` past its text on each side.
  /// Written for left to right; `placed` turns it around for a right-to-left interface (#1001).
  override func layout() {
    super.layout()
    let g = CommandBarGeometry.self
    let middle = headerHeight + (bounds.height - headerHeight) / 2
    func center(_ view: NSView, x: CGFloat, _ size: CGSize) {
      view.frame = placed(NSRect(x: x, y: middle - size.height / 2, width: size.width, height: size.height))
    }
    if !header.isHidden {
      place(header, x: g.partGap, width: bounds.width - 2 * g.partGap, baseline: g.groupHeaderBaseline)
    }
    var end = bounds.width - g.partGap
    if !removeButton.isHidden {
      let size = CGSize(width: g.removeClickArea, height: g.removeClickArea)
      center(removeButton, x: end - (g.removeGlyphSize + size.width) / 2, size)
      end -= g.removeGlyphSize + g.partGap
    }
    if !returnKey.isHidden {
      end -= g.returnKeyCap.width
      center(returnKey, x: end, g.returnKeyCap)
      if !trailingText.isHidden { end -= g.partGap }
    }
    if !trailingText.isHidden {
      let isFolderPath = result?.group == .bookmarks && !isRowSelected
      let width = min(Self.textWidth(trailingText), isFolderPath ? g.maximumFolderPathWidth : .infinity)
      placeInRow(trailingText, x: end - width, width: width)
      end -= width
    }
    if !returnKey.isHidden || !trailingText.isHidden || !removeButton.isHidden { end -= g.trailingGap }
    center(icon, x: g.partGap, CGSize(width: g.iconSize, height: g.iconSize))
    let textX = g.partGap + g.iconSize + g.partGap
    // The title is protected: it takes what it needs; the secondary text gets the rest, or nothing under 48 pt.
    let titleWidth = min(Self.textWidth(title), max(0, end - textX))
    placeInRow(title, x: textX, width: titleWidth)
    let subtitleX = textX + titleWidth + g.partGap
    subtitle.isHidden = subtitle.stringValue.isEmpty || end - subtitleX < g.minimumURLWidth
    placeInRow(subtitle, x: subtitleX, width: max(0, end - subtitleX))
  }

  private static func textWidth(_ field: NSTextField) -> CGFloat {
    ceil(field.fittingSize.width) - 2 * CommandBarGeometry.labelInset
  }

  /// Capitals in the middle of the row, on the display's pixels.
  private func placeInRow(_ field: NSTextField, x: CGFloat, width: CGFloat) {
    let capHeight = (field.font ?? Self.titleFont).capHeight
    place(field, x: x, width: width, baseline: headerHeight + ControlStyle.baseline(
      height: bounds.height - headerHeight, capHeight: capHeight, scale: shellBackingScale))
  }

  /// The font a label's text is drawn in. The title and the header get theirs with the text, which leaves the label's
  /// own `font` at AppKit's default.
  func textFont(of field: NSTextField) -> NSFont {
    field === header ? Self.headerFont : field === title ? Self.titleFont : field.font ?? Self.titleFont
  }

  private func place(_ field: NSTextField, x: CGFloat, width: CGFloat, baseline: CGFloat) {
    let inset = CommandBarGeometry.labelInset
    let ascent = LabelBaseline.offset(of: field, font: textFont(of: field), scale: shellBackingScale)
    field.frame = placed(NSRect(x: x - inset, y: baseline - ascent,
                                width: max(0, width) + 2 * inset, height: ceil(field.intrinsicContentSize.height)))
  }

  /// `rect`, or its mirror image in the row of a right-to-left interface: the measures stay, left and right swap.
  private func placed(_ rect: NSRect) -> NSRect {
    CommandBarGeometry.placed(rect, in: bounds.width, direction: userInterfaceLayoutDirection)
  }

  private var startAlignment: NSTextAlignment { userInterfaceLayoutDirection == .rightToLeft ? .right : .left }
  private var endAlignment: NSTextAlignment { userInterfaceLayoutDirection == .rightToLeft ? .left : .right }

  /// The secondary text's box is wider than what it holds: the text stands next to the title, in both directions. An
  /// address always reads from left to right. What a folder path that was cut leaves of its box is on the inside: every
  /// row ends at the same edge.
  private func applyDirection() {
    if trailingText.alignment != endAlignment { trailingText.alignment = endAlignment }
    if subtitle.alignment != startAlignment { subtitle.alignment = startAlignment }
    let direction: NSWritingDirection = result?.secondaryTextIsAddress == true ? .leftToRight : .natural
    if subtitle.baseWritingDirection != direction { subtitle.baseWritingDirection = direction }
  }
}

/// How far below its top a row's label draws its first baseline. AppKit lays the text out again for each answer, and
/// every keystroke asks for each label of each row, so the answer is kept.
///
/// It depends only on the font and the display's scale, not on the text, its script or its bold parts. Those two are the
/// key, so a label with another font or size, or on another display, is measured anew and nothing has to be thrown away.
/// The height is not kept: a line break in a title changes it.
@MainActor
enum LabelBaseline {
  private struct Key: Hashable {
    var font: NSFont
    var scale: CGFloat
  }

  private static var offsets: [Key: CGFloat] = [:]
  #if DEBUG
  /// How many were measured so far (tests).
  private(set) static var measuredCount = 0
  #endif

  /// `font`: the one the label's text is drawn in, which is not always the label's `font`.
  static func offset(of label: NSTextField, font: NSFont, scale: CGFloat) -> CGFloat {
    let key = Key(font: font, scale: scale)
    if let known = offsets[key] { return known }
    #if DEBUG
    measuredCount += 1
    #endif
    let offset = label.firstBaselineOffsetFromTop
    offsets[key] = offset
    return offset
  }
}

/// A group header ("Tabs", "History"): an accessibility group with the header's text as its label.
@MainActor
final class CommandBarGroupHeaderLabel: NSTextField {
  /// The label the controller publishes. The header is an element only while it has one. It is kept here, not read
  /// back through `accessibilityLabel()`: without an explicit label AppKit derives one by asking
  /// `isAccessibilityElement()`, and the two recursed until the stack overflowed whenever an accessibility client
  /// looked at the window.
  private var publishedLabel: String?

  override func setAccessibilityLabel(_ label: String?) {
    publishedLabel = label
    super.setAccessibilityLabel(label)
  }

  override func accessibilityRole() -> NSAccessibility.Role? { .group }
  override func isAccessibilityElement() -> Bool { !(publishedLabel ?? "").isEmpty }
}
