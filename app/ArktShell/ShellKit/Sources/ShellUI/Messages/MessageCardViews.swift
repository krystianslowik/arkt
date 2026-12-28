import AppKit
import EngineAPI

/// Sizes of the card and the status line (design/look-2027/README.md, group 4).
enum MessageMetrics {
  static let cardWidth: CGFloat = 320
  static let padding: CGFloat = 16
  /// From the page's top and leading edges.
  static let inset: CGFloat = 12
  static let titleGap: CGFloat = 3
  static let buttonGap: CGFloat = 14
  static let countGap: CGFloat = 10
  static let countHeight: CGFloat = 16
  static let iconGap: CGFloat = 10
  static let closeInset: CGFloat = 8
  static let textLineHeight: CGFloat = 17
  /// The edge of the next card shows this much below the card, this much in from each side.
  static let behindReach: CGFloat = 7
  static let behindInset: CGFloat = 10
  static let statusMaxWidth: CGFloat = 560
  static let statusIcon: CGFloat = 16
  /// With less room for its text than this, a status line puts its buttons on a second line.
  static let statusMinText: CGFloat = 160
  static let statusGap: CGFloat = 8
  static let openDuration: CFTimeInterval = 0.16
  static let nextDuration: CFTimeInterval = 0.12
  /// A page narrower than this has no room for the card beside the find bar.
  static let besideFindBar = inset + cardWidth + inset + FindBarLayout.preferredWidth + FindBarLayout.edgeInset

  /// How far the card and the status lines go down for the find bar over a page `width` wide.
  static func findBarInset(pageWidth width: CGFloat) -> CGFloat {
    width < besideFindBar ? FindBarLayout.height + statusGap : 0
  }

  /// The widest a status line may be over a page `width` wide.
  static func statusWidth(pageWidth width: CGFloat, findBar: Bool) -> CGFloat {
    let beside = findBar && width >= besideFindBar ? FindBarLayout.preferredWidth + FindBarLayout.edgeInset : 0
    return min(statusMaxWidth, width - beside - 2 * inset)
  }
}

/// A question, a message or a status line: the panel moves the keyboard through its controls.
@MainActor
protocol MessageItemView: NSView {
  /// In the order they stand; disabled ones are left out.
  var keyboardControls: [NSButton] { get }
  /// Where F6 starts.
  var keyboardStart: Int { get }
  func showKeyboardFocus(on control: NSButton?)
}

extension InfobarRowView: MessageItemView {}

/// The buttons and the count at the foot of a card.
@MainActor
struct CardFooter {
  let group: ButtonGroup
  let count: TokenLabel

  static func makeCount() -> TokenLabel {
    let label = TokenLabel(labelWithString: "")
    label.font = .monospacedDigitSystemFont(ofSize: ShellType.caption.size, weight: .regular)
    label.hideFromAccessibility()                     // the card's value says it
    label.isHidden = true
    return label
  }

  private var countWidth: CGFloat { count.isHidden ? 0 : ceil(count.intrinsicContentSize.width) + ControlStyle.gap }

  /// Lays the footer out from `top` and returns where it ends. `stacks`: one above the other whatever their width.
  func place(x: CGFloat, top: CGFloat, width: CGFloat, stacks: Bool = false, mirrored: Bool) -> CGFloat {
    func placeCount(y: CGFloat) {
      let size = NSSize(width: min(width, ceil(count.intrinsicContentSize.width)), height: MessageMetrics.countHeight)
      count.frame = NSRect(x: mirrored ? x + width - size.width : x, y: y, width: size.width, height: size.height)
    }
    guard !group.row.isEmpty else {
      guard !count.isHidden else { return top }
      placeCount(y: top + MessageMetrics.buttonGap)
      return count.frame.maxY
    }
    let y = top + MessageMetrics.buttonGap
    if stacks || group.rowWidth + countWidth > width {
      group.placeStack(in: NSRect(x: x, y: y, width: width, height: group.stackHeight))
      let end = y + group.stackHeight
      guard !count.isHidden else { return end }
      placeCount(y: end + MessageMetrics.countGap)
      return count.frame.maxY
    }
    let line = NSRect(x: x, y: y, width: width, height: ControlStyle.normal.height)
    group.placeRow(in: line, at: .trailing)
    placeCount(y: line.midY - MessageMetrics.countHeight / 2)
    return line.maxY
  }

  /// Whether the buttons stand one above the other in `width`.
  func stacks(in width: CGFloat) -> Bool { group.rowWidth + countWidth > width }
}

/// What a card shows inside its panel.
@MainActor
protocol MessageCardContent: MessageItemView {
  var countText: String? { get set }
  /// Lays the card out for `width` and returns the height it needs.
  func layoutContent(width: CGFloat) -> CGFloat
  /// The buttons that answer: when one of them moves, the card is protected again.
  var answerButtons: [NSButton] { get }
}

extension MessageCardContent {
  var answerButtons: [NSButton] { keyboardControls }
}

// MARK: - Question

/// A site's permission question: the engine's title, what it wants, and its answers. The answers carry equal weight and
/// none is Return's, so the question does not steer toward Allow.
@MainActor
final class QuestionCardView: NSView, MessageCardContent {
  let request: PermissionRequest
  var onChoice: ((PermissionChoice) -> Void)?
  let titleField = TokenLabel(wrappingLabelWithString: "")
  let wantFields: [TokenLabel]
  let countField = CardFooter.makeCount()
  let allowButton: ArchivePillButton
  let allowThisTimeButton: ArchivePillButton?
  let blockButton: ArchivePillButton

  init(request: PermissionRequest) {
    self.request = request
    wantFields = request.items.map { TokenLabel(wrappingLabelWithString: $0) }
    allowButton = ArchivePillButton(style: .neutral, title: request.allowTitle, metrics: .normal)
    allowThisTimeButton = request.allowThisTimeTitle.map {
      ArchivePillButton(style: .neutral, title: $0, metrics: .normal)
    }
    blockButton = ArchivePillButton(style: .neutral, title: request.blockTitle, metrics: .normal)
    super.init(frame: NSRect(x: 0, y: 0, width: MessageMetrics.cardWidth, height: 160))
    wantsLayer = true
    titleField.stringValue = request.title
    titleField.font = ShellType.chip.font
    titleField.maximumNumberOfLines = 2
    titleField.cell?.truncatesLastVisibleLine = true
    titleField.toolTip = request.title
    for field in wantFields { field.font = ShellType.dialogTitle.font }
    for field in [titleField] + wantFields {
      field.isSelectable = false
      field.hideFromAccessibility()                   // the card's label and help say it
      addSubview(field)
    }
    addSubview(countField)
    for (button, action, id) in [(allowButton, #selector(allowPressed(_:)), AXID.Dialog.primary),
                                 (allowThisTimeButton, #selector(allowThisTimePressed(_:)), AXID.Dialog.secondary),
                                 (blockButton, #selector(blockPressed(_:)), AXID.Dialog.cancel)] {
      guard let button else { continue }
      button.target = self
      button.action = action
      button.setAccessibilityLabelWithCell(button.title)
      button.setAccessibilityIdentifierWithCell(id)
      addSubview(button)
    }
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel(request.title)
    setAccessibilityHelp(request.items.joined(separator: ", "))
    setAccessibilityIdentifier(AXID.Dialog.root)
    restyle()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }

  /// "example.com wants to: Use your camera, Use your microphone".
  static func spoken(_ request: PermissionRequest) -> String {
    request.items.isEmpty ? request.title : "\(request.title): \(request.items.joined(separator: ", "))"
  }

  var countText: String? {
    didSet {
      countField.stringValue = countText ?? ""
      countField.isHidden = countText == nil
      setAccessibilityValue(countText)
    }
  }

  private var footer: CardFooter {
    CardFooter(group: ButtonGroup(extra: [allowThisTimeButton], cancel: blockButton, action: allowButton),
               count: countField)
  }
  private var stacks: Bool {
    allowThisTimeButton != nil || footer.stacks(in: bounds.width - 2 * MessageMetrics.padding)
  }

  var keyboardControls: [NSButton] { stacks ? footer.group.stack : footer.group.row }
  /// The answer that grants nothing, so F6 and then Return never allow by habit. The softer answer, not now, is Escape.
  var keyboardStart: Int { keyboardControls.firstIndex { $0 === blockButton } ?? 0 }

  func showKeyboardFocus(on control: NSButton?) {
    for button in [allowButton, allowThisTimeButton, blockButton].compactMap({ $0 }) {
      button.keyboardFocusRing.setFocused(button === control)
    }
  }

  /// Shortens the asking site inside the engine's title by the shell's rule for site names (`SiteText`), so its domain
  /// and the words after it stay on the title's two lines. The tooltip and VoiceOver keep the whole title.
  private func fitTitle(width: CGFloat) {
    titleField.stringValue = request.title
    guard !request.origin.isEmpty, let range = request.title.range(of: request.origin) else { return }
    let bounds = NSRect(x: 0, y: 0, width: width, height: 10_000)
    func title(_ site: String) -> String { request.title.replacingCharacters(in: range, with: site) }
    // With its line limit the cell never asks for more than two lines, so the limit is off for the comparison.
    func height(lines: Int) -> CGFloat {
      titleField.maximumNumberOfLines = lines
      return titleField.cell?.cellSize(forBounds: bounds).height ?? 0
    }
    let limit = titleField.maximumNumberOfLines
    let site = SiteText(hostOrAddress: request.origin).fitted {
      titleField.stringValue = title($0)
      return height(lines: 0) <= height(lines: limit)
    }
    titleField.maximumNumberOfLines = limit
    titleField.stringValue = title(site)
  }

  func layoutContent(width: CGFloat) -> CGFloat {
    setFrameSize(NSSize(width: width, height: frame.height))
    let pad = MessageMetrics.padding, room = max(0, width - 2 * pad)
    var y = pad
    func place(_ field: NSTextField) {
      // The text, not the label around it, starts at the padding.
      let inset = DialogSheetView.labelTextInset, width = room + 2 * inset
      let height = ceil(field.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 10_000)).height ?? 0)
      field.frame = NSRect(x: pad - inset, y: y, width: width, height: height)
      y += height
    }
    let line = ceil(titleField.font?.boundingRectForFont.height ?? 16)
    fitTitle(width: room + 2 * DialogSheetView.labelTextInset)
    place(titleField)
    if titleField.frame.height > 2 * line + 2 {
      titleField.frame.size.height = 2 * line
      y = titleField.frame.maxY
    }
    for (index, field) in wantFields.enumerated() {
      y += index == 0 ? MessageMetrics.titleGap : 2
      place(field)
    }
    let end = footer.place(x: pad, top: y, width: room, stacks: allowThisTimeButton != nil,
                           mirrored: userInterfaceLayoutDirection == .rightToLeft)
    setAccessibilityChildren(keyboardControls.flatMap(\.listedAccessibilityElements))
    return end + pad
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    restyle()
  }

  private func restyle() {
    let flavor = archiveFlavor
    for field in [titleField] + wantFields { field.textColor = ShellTokens.primaryText.resolve(flavor).nsColor() }
    countField.textColor = ShellTokens.secondaryText.resolve(flavor).nsColor()
  }

  @objc private func allowPressed(_ sender: Any?) { onChoice?(.allow) }
  @objc private func allowThisTimePressed(_ sender: Any?) { onChoice?(.allowThisTime) }
  @objc private func blockPressed(_ sender: Any?) { onChoice?(.block) }
}

// MARK: - Message

/// An infobar as a card: its icon beside the whole text, its buttons below, the close button in the corner.
@MainActor
final class MessageCardView: InfobarRowView, MessageCardContent {
  let countField = CardFooter.makeCount()

  init(infobar: Infobar) {
    super.init(infobar: infobar, look: .card)
    addSubview(countField)
    restyleCount()
  }

  var countText: String? {
    didSet {
      countField.stringValue = countText ?? ""
      countField.isHidden = countText == nil
      setAccessibilityValue(countText)
    }
  }

  func layoutContent(width: CGFloat) -> CGFloat {
    setFrameSize(NSSize(width: width, height: frame.height))
    let pad = MessageMetrics.padding
    let mirrored = userInterfaceLayoutDirection == .rightToLeft
    func place(_ view: NSView, x: CGFloat, y: CGFloat, size: NSSize) {
      view.frame = NSRect(x: mirrored ? width - x - size.width : x, y: y, width: size.width, height: size.height)
    }
    var textX = pad, y = pad
    if hasIcon {
      place(iconView, x: pad, y: pad, size: NSSize(width: look.iconSize, height: look.iconSize))
      textX += look.iconSize + MessageMetrics.iconGap
      y = iconView.frame.maxY
    }
    var trailing = pad
    if let closeButton {
      let side = closeButton.size.height
      place(closeButton, x: width - MessageMetrics.closeInset - side, y: MessageMetrics.closeInset,
            size: NSSize(width: side, height: side))
      trailing = MessageMetrics.closeInset + side + ControlStyle.gap
    }
    let textWidth = max(0, width - textX - trailing)
    let textHeight = message.height(width: textWidth)
    // One line stands on the icon's middle.
    let textY = pad + (hasIcon ? max(0, ((look.iconSize - MessageMetrics.textLineHeight) / 2).rounded(.down)) : 0)
    place(message, x: textX, y: textY, size: NSSize(width: textWidth, height: textHeight))
    y = max(y, message.frame.maxY)
    return CardFooter(group: buttonGroup, count: countField)
      .place(x: pad, top: y, width: max(0, width - 2 * pad), mirrored: mirrored) + pad
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    restyleCount()
  }

  private func restyleCount() {
    countField.textColor = ShellTokens.secondaryText.resolve(archiveFlavor).nsColor()
  }
}

// MARK: - Status line

/// An infobar that must stay in sight, as a bar above the card.
@MainActor
final class StatusLineView: InfobarRowView {
  init(infobar: Infobar) {
    super.init(infobar: infobar, look: .statusLine)
  }

  /// Lays the line out in at most `maxWidth` and returns its size: as wide as it needs, its buttons on a second line
  /// when they would leave the text too little.
  func layoutContent(maxWidth: CGFloat) -> NSSize {
    let bar = ControlStyle.barHeight, gap = ControlStyle.gap
    let leading = ControlStyle.barPadding + (hasIcon ? look.iconSize + gap : 0)
    fitButtons(in: maxWidth - ControlStyle.barPadding - ControlStyle.barButtonPadding)
    let group = buttonGroup
    let close = closeButton.map { $0.size.height } ?? 0
    let buttons = group.row.isEmpty ? 0 : group.rowWidth
    let end = close > 0 || buttons > 0 ? ControlStyle.barButtonPadding : ControlStyle.barPadding
    let text = message.naturalWidth
    func trailing(_ parts: CGFloat...) -> CGFloat {
      let shown = parts.filter { $0 > 0 }
      return end + shown.reduce(0, +) + (shown.isEmpty ? 0 : 2 * gap)
        + CGFloat(max(0, shown.count - 1)) * ControlStyle.iconGap
    }
    let room = maxWidth - leading - trailing(buttons, close)
    let twoLines = buttons > 0 && text > room && room < MessageMetrics.statusMinText
    let first = twoLines ? (close > 0 ? trailing(close) : ControlStyle.barPadding) : trailing(buttons, close)
    let second = twoLines ? ControlStyle.barPadding + buttons + ControlStyle.barButtonPadding : 0
    let width = min(maxWidth, max(leading + text + first, second))
    let size = NSSize(width: ceil(width),
                      height: twoLines ? bar + ControlStyle.normal.height + ControlStyle.barButtonPadding : bar)
    setFrameSize(size)

    let mirrored = userInterfaceLayoutDirection == .rightToLeft
    func place(_ view: NSView, x: CGFloat, size item: NSSize) {
      view.frame = NSRect(x: mirrored ? size.width - x - item.width : x, y: ((bar - item.height) / 2).rounded(),
                          width: item.width, height: item.height)
    }
    if hasIcon {
      place(iconView, x: ControlStyle.barPadding, size: NSSize(width: look.iconSize, height: look.iconSize))
    }
    if let closeButton {
      place(closeButton, x: size.width - ControlStyle.barButtonPadding - close,
            size: NSSize(width: close, height: close))
    }
    place(message, x: leading, size: NSSize(width: max(0, size.width - leading - first),
                                            height: MessageMetrics.textLineHeight))
    if buttons > 0 {
      let edge = ControlStyle.barButtonPadding + (twoLines || close == 0 ? 0 : close + ControlStyle.iconGap)
      group.placeRow(in: NSRect(x: mirrored ? edge : 0, y: twoLines ? bar : 0, width: size.width - edge,
                                height: twoLines ? ControlStyle.normal.height : bar), at: .trailing)
    }
    return size
  }
}
