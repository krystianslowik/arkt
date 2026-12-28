import AppKit
import Motion

/// The card of a site preview (#650, design/previews/README.md): the site's header, its items or a picture of its
/// page, and a line that says what a click does. Everyday chrome: no accent, frames set directly.
///
/// Motion: it fades in from 4 points nearer the sidebar at 0.98; the next row's card moves there; it fades out.
/// Reduce Motion keeps the fades only.
@MainActor
final class SitePreviewView: NSView {
  static let width: CGFloat = 340
  static let cornerRadius = ShellRadius.popover
  static let headerHeight: CGFloat = 36
  static let mailRowHeight: CGFloat = 64
  static let eventRowHeight: CGFloat = 48
  static let emptyHeight: CGFloat = 76
  static let pictureHeight: CGFloat = 200
  static let footerHeight: CGFloat = 31
  /// Where text and icons start and end (design/look-2027/README.md, "One edge").
  static let inset: CGFloat = 16
  /// Where the line above the footer and the picture start and end.
  static let edge: CGFloat = 10
  static let enterOpacityKey = "sitePreview.enter.opacity"
  static let enterSlideKey = "sitePreview.enter.slide"
  static let enterScaleKey = "sitePreview.enter.scale"
  static let moveKey = "sitePreview.move"
  static let exitKey = "sitePreview.exit"

  static func height(of content: SitePreviewController.Content, kind: SitePreviewKind) -> CGFloat {
    let body: CGFloat = switch content {
    case .picture: pictureHeight + 8
    case .items(let items) where items.items.isEmpty: emptyHeight
    case .items(let items): CGFloat(items.items.count) * rowHeight(kind)
    }
    return headerHeight + body + footerHeight
  }

  static func rowHeight(_ kind: SitePreviewKind) -> CGFloat { kind == .mail ? mailRowHeight : eventRowHeight }

  /// A row by its index, or nil for the header and the picture.
  var onChoose: (@MainActor (Int?) -> Void)?
  var onPointerInside: (@MainActor (Bool) -> Void)?
  var onEscape: (@MainActor () -> Void)?
  var onFocusLost: (@MainActor () -> Void)?
  var reduceTransparency: @MainActor () -> Bool = {
    NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
  }

  let header = SitePreviewHeaderView(frame: .zero)
  private(set) var rowViews: [SitePreviewRowView] = []
  private(set) var highlightedRow: Int?
  let pictureLayer = CALayer()
  let emptyTitle = NSTextField(labelWithString: "")
  let emptyText = NSTextField(labelWithString: "")
  let footer = NSTextField(labelWithString: "")
  private let surface = CALayer()
  private let dropLayers = [CALayer(), CALayer()]
  let highlightLayer = CALayer()
  let separator = CALayer()
  private var trackingArea: NSTrackingArea?

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layer?.masksToBounds = false
    for drop in dropLayers { layer?.addSublayer(drop) }
    surface.cornerRadius = Self.cornerRadius
    surface.cornerCurve = .continuous
    surface.borderWidth = 0.5
    layer?.addSublayer(surface)
    highlightLayer.cornerRadius = ShellRadius.panelRow
    highlightLayer.cornerCurve = .continuous
    layer?.addSublayer(highlightLayer)
    layer?.addSublayer(separator)
    pictureLayer.cornerRadius = ShellRadius.control
    pictureLayer.cornerCurve = .continuous
    pictureLayer.borderWidth = 1
    pictureLayer.masksToBounds = true
    layer?.addSublayer(pictureLayer)
    header.onClick = { [weak self] in self?.onChoose?(nil) }
    emptyTitle.font = ShellType.bodyEmphasis.font
    emptyText.font = ShellType.caption.font
    footer.font = ShellType.caption.font
    for label in [emptyTitle, emptyText] { label.alignment = .center }
    for view in [header, emptyTitle, emptyText, footer] as [NSView] {
      view.autoresizingMask = []
      addSubview(view)
    }
    setAccessibilityElement(true)
    setAccessibilityRole(.popover)
    setAccessibilityIdentifier(AXID.SitePreview.card)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }

  override func accessibilityChildren() -> [Any]? {
    let empty = emptyTitle.isHidden ? [] : [emptyTitle, emptyText]
    return [header] + rowViews + empty.flatMap(\.listedAccessibilityElements)
  }

  // MARK: Content

  func show(_ content: SitePreviewController.Content, kind: SitePreviewKind, icon: NSImage?, flavor: ThemeFlavor,
            frame: NSRect) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    self.frame = frame
    applyColors(flavor)
    var items = SitePreviewItems?.none
    var isLive = false
    switch content {
    case .items(let read): items = read
    case .picture(_, let live): isLive = live
    }
    header.show(title: kind.title, icon: icon, unread: items?.unread,
                summary: items?.summary ?? (isLive ? "Updated just now" : "Picture of the tab"), flavor: flavor)
    if case .picture(let picture, _) = content { show(picture) } else { pictureLayer.contents = nil }
    pictureLayer.isHidden = pictureLayer.contents == nil
    fillRows(items?.items ?? [], kind: kind, flavor: flavor)
    let isEmpty = items?.items.isEmpty ?? false
    emptyTitle.isHidden = !isEmpty
    emptyText.isHidden = !isEmpty
    emptyTitle.stringValue = kind == .mail ? "Inbox zero" : "Nothing planned"
    emptyText.stringValue = kind == .mail ? "No unread mail" : "No events coming up"
    footer.stringValue = items?.items.isEmpty == false ? "Click a row to open it in the tab" : "Click to open the tab"
    let picture = isLive ? ", picture of the tab, updated just now" : ", picture of the tab"
    setAccessibilityLabel("\(kind.title) preview" + (items == nil ? picture : ""))
    layoutParts()
    CATransaction.commit()
  }

  /// Forgets what the card showed, once it is gone.
  func clear() {
    pictureLayer.contents = nil
    fillRows([], kind: .mail, flavor: .light)
    header.show(title: "", icon: nil, unread: nil, summary: "", flavor: .light)
    emptyTitle.stringValue = ""
    emptyText.stringValue = ""
  }

  /// The page's top edge, as wide as the frame: never stretched, the rest is cut off below.
  private func show(_ picture: LittleArktSnapshot) {
    let shape = (Self.width - 2 * Self.edge) / Self.pictureHeight
    let width = min(CGFloat(picture.image.width), CGFloat(picture.image.height) * shape)
    pictureLayer.contents = picture.image.cropping(to: CGRect(x: 0, y: 0, width: width, height: width / shape))
  }

  private func fillRows(_ items: [SitePreviewItems.Item], kind: SitePreviewKind, flavor: ThemeFlavor) {
    for row in rowViews { row.removeFromSuperview() }
    rowViews = items.enumerated().map { index, item in
      let row = SitePreviewRowView(item, kind: kind, flavor: flavor)
      row.onClick = { [weak self] in self?.onChoose?(index) }
      row.onHover = { [weak self] in self?.highlight(index) }
      row.frame = NSRect(x: 0, y: Self.headerHeight + CGFloat(index) * Self.rowHeight(kind), width: Self.width,
                         height: Self.rowHeight(kind))
      addSubview(row)
      return row
    }
    highlight(items.isEmpty ? nil : 0)
  }

  func highlight(_ index: Int?) {
    highlightedRow = index
    for (offset, row) in rowViews.enumerated() { row.setAccessibilitySelected(offset == index) }
    CATransaction.begin()
    CATransaction.setDisableActions(true)                // a hover or an arrow key: no motion
    highlightLayer.isHidden = index == nil
    if let index { highlightLayer.frame = rowViews[index].frame.insetBy(dx: PopoverMetrics.padding, dy: 1) }
    CATransaction.commit()
  }

  private func layoutParts() {
    surface.frame = bounds
    let shape = ControlStyle.path(in: bounds, corner: Self.cornerRadius)
    for drop in dropLayers {
      drop.frame = bounds
      drop.shadowPath = shape
    }
    header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: Self.headerHeight)
    pictureLayer.frame = NSRect(x: Self.edge, y: Self.headerHeight, width: bounds.width - 2 * Self.edge,
                                height: Self.pictureHeight)
    let footerTop = bounds.height - Self.footerHeight
    separator.frame = NSRect(x: Self.edge, y: footerTop, width: bounds.width - 2 * Self.edge, height: 1)
    let line = bounds.width - 2 * Self.inset
    footer.frame = NSRect(x: Self.inset - 2, y: footerTop + 8, width: line + 4, height: 16)
    emptyTitle.frame = NSRect(x: Self.inset, y: Self.headerHeight + 18, width: line, height: 17)
    emptyText.frame = NSRect(x: Self.inset, y: Self.headerHeight + 39, width: line, height: 16)
  }

  private func applyColors(_ flavor: ThemeFlavor) {
    surface.backgroundColor = BrandTokens.surfaceBrand.resolve(flavor).cgColor
    surface.borderColor = ShellTokens.overlayEdge.resolve(flavor).cgColor
    for (drop, shadow) in zip(dropLayers, ShellTokens.overlayShadow.drops(flavor)) {
      drop.shadowColor = shadow.color
      drop.shadowOpacity = shadow.opacity
      drop.shadowRadius = shadow.radius
      drop.shadowOffset = CGSize(width: 0, height: shadow.offsetY)        // the layer is flipped: y points down
    }
    highlightLayer.backgroundColor = ShellTokens.sidebarItemBackground.resolve(flavor).cgColor
    separator.backgroundColor = ShellTokens.sidebarDivider.resolve(flavor).cgColor
    pictureLayer.borderColor = ShellTokens.cardBorder.resolve(flavor).cgColor
    emptyTitle.textColor = ShellTokens.primaryText.resolve(flavor).nsColor()
    let secondary = ShellTokens.secondaryText.resolve(flavor).nsColor()
    emptyText.textColor = secondary
    footer.textColor = secondary
  }

  // MARK: Motion

  func animateIn(reduceMotion: Bool) {
    guard let layer else { return }
    let from = layer.animation(forKey: Self.exitKey) == nil ? 0 : layer.presentation()?.opacity ?? 0
    layer.removeAnimation(forKey: Self.exitKey)
    layer.opacity = 1
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = from                                // a card on its way out turns around from where it is
    fade.toValue = Float(1)
    fade.duration = reduceMotion ? 0.15 : 0.18
    fade.timingFunction = MotionCurve.strongEaseOut.timingFunction
    layer.add(fade, forKey: Self.enterOpacityKey)
    guard !reduceMotion, from == 0 else { return }
    let spring = SpringPreset.firmFast.parameters
    layer.add(SpringAnimationFactory.make(keyPath: "transform.translation.x", from: -4, to: 0, parameters: spring),
              forKey: Self.enterSlideKey)
    layer.add(SpringAnimationFactory.make(keyPath: "transform.scale", from: 0.98, to: 1, parameters: spring),
              forKey: Self.enterScaleKey)
  }

  /// The card is at its new row already; a layer offset brings it there from `old`. Additive, so a second move on the
  /// way goes on from where the card is.
  func animateMove(from old: NSRect, reduceMotion: Bool) {
    guard let layer, !reduceMotion, old.minY != frame.minY else { return }
    let move = CABasicAnimation(keyPath: "transform.translation.y")
    move.fromValue = old.minY - frame.minY
    move.toValue = 0
    move.isAdditive = true
    move.duration = 0.15
    move.timingFunction = MotionCurve.strongEaseOut.timingFunction
    layer.add(move, forKey: Self.moveKey + ".\(frame.minY)")
  }

  func animateOut(animated: Bool, completion: @escaping @MainActor () -> Void) {
    guard let layer, animated else { return completion() }
    CATransaction.begin()
    CATransaction.setCompletionBlock { MainActor.assumeIsolated { completion() } }
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = layer.presentation()?.opacity ?? 1
    fade.toValue = Float(0)
    fade.duration = 0.1
    fade.timingFunction = MotionCurve.strongEaseOut.timingFunction
    layer.opacity = 0
    layer.add(fade, forKey: Self.exitKey)
    CATransaction.commit()
  }

  // MARK: Pointer and keyboard

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let trackingArea { removeTrackingArea(trackingArea) }
    let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                              owner: self, userInfo: nil)
    addTrackingArea(area)
    trackingArea = area
  }

  override func mouseEntered(with event: NSEvent) { onPointerInside?(true) }
  override func mouseExited(with event: NSEvent) { onPointerInside?(false) }
  /// The picture and the empty card open the tab; rows and the header take their own clicks.
  override func mouseDown(with event: NSEvent) {}
  override func mouseUp(with event: NSEvent) {
    if rowViews.isEmpty, bounds.contains(convert(event.locationInWindow, from: nil)) { onChoose?(nil) }
  }

  override var acceptsFirstResponder: Bool { true }

  override func resignFirstResponder() -> Bool {
    let resigned = super.resignFirstResponder()
    if resigned { onFocusLost?() }
    return resigned
  }

  override func keyDown(with event: NSEvent) { interpretKeyEvents([event]) }

  override func doCommand(by selector: Selector) {
    switch selector {
    case #selector(NSResponder.moveDown(_:)): move(by: 1)
    case #selector(NSResponder.moveUp(_:)): move(by: -1)
    case #selector(NSResponder.insertNewline(_:)): onChoose?(highlightedRow)
    case #selector(NSResponder.cancelOperation(_:)): onEscape?()
    default: super.doCommand(by: selector)
    }
  }

  private func move(by step: Int) {
    guard let highlightedRow else { return }
    let next = min(max(highlightedRow + step, 0), rowViews.count - 1)
    guard next != highlightedRow else { return }
    highlight(next)
    NSAccessibility.post(element: rowViews[next], notification: .focusedUIElementChanged)
  }
}

/// A part of the card that is one button: a click on release inside it, and VoiceOver's press.
@MainActor
class SitePreviewPartView: NSView {
  var onClick: (@MainActor () -> Void)?
  var onHover: (@MainActor () -> Void)?
  private var trackingArea: NSTrackingArea?

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }

  /// One line of text; the part itself says it to VoiceOver.
  func label(_ style: ShellTypeStyle, _ alignment: NSTextAlignment = .left) -> NSTextField {
    let field = NSTextField(labelWithString: "")
    field.font = style.font
    field.alignment = alignment
    field.lineBreakMode = .byTruncatingTail
    field.maximumNumberOfLines = 1
    field.autoresizingMask = []
    field.hideFromAccessibility()
    addSubview(field)
    return field
  }

  /// `x` and `width` are the text's own: a label draws 2 inside its frame.
  func place(_ field: NSTextField, x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat = 17) {
    field.frame = NSRect(x: x - 2, y: y, width: max(width, 0) + 4, height: height)
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let trackingArea { removeTrackingArea(trackingArea) }
    let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                              owner: self, userInfo: nil)
    addTrackingArea(area)
    trackingArea = area
  }

  override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
  override func mouseEntered(with event: NSEvent) { onHover?() }
  override func mouseDown(with event: NSEvent) {}
  override func mouseUp(with event: NSEvent) {
    if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
  }

  override func accessibilityPerformPress() -> Bool {
    guard let onClick else { return false }
    onClick()
    return true
  }
}

/// The site's icon and name, the unread count, and the account or "Today, 3 events". Opens the tab.
@MainActor
final class SitePreviewHeaderView: SitePreviewPartView {
  private let iconView = NSImageView()
  private(set) lazy var title = label(ShellType.bodyEmphasis)
  private(set) lazy var count = label(ShellType.sectionHeader, .center)
  private(set) lazy var summary = label(ShellType.caption, .right)
  private let badge = CALayer()

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    badge.cornerRadius = ShellRadius.small
    badge.cornerCurve = .continuous
    layer?.addSublayer(badge)
    iconView.imageScaling = .scaleProportionallyUpOrDown
    iconView.hideFromAccessibility()
    addSubview(iconView)
    setAccessibilityIdentifier(AXID.SitePreview.header)
  }

  /// No count for 0: the empty card says so itself.
  func show(title text: String, icon: NSImage?, unread number: Int?, summary note: String, flavor: ThemeFlavor) {
    let unread = number == 0 ? nil : number
    iconView.image = icon
    title.stringValue = text
    count.stringValue = unread.map(SitePreviewItems.count) ?? ""
    count.isHidden = unread == nil
    badge.isHidden = unread == nil
    summary.stringValue = note
    title.textColor = ShellTokens.primaryText.resolve(flavor).nsColor()
    summary.textColor = ShellTokens.secondaryText.resolve(flavor).nsColor()
    // Graphite with porcelain text, the other way around in dark (as the extensions' count).
    let other: ThemeFlavor = flavor == .dark ? .light : .dark
    badge.backgroundColor = BrandTokens.surfaceBrand.resolve(other).cgColor
    count.textColor = BrandTokens.surfaceBrand.resolve(flavor).nsColor()
    let spoken = [unread.map { "\(SitePreviewItems.count($0)) unread" }, note.isEmpty ? nil : note].compactMap { $0 }
    setAccessibilityLabel((["Open \(text)"] + spoken).joined(separator: ", "))
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let inset = SitePreviewView.inset
    iconView.frame = NSRect(x: inset, y: 10, width: 16, height: 16)
    let titleX = inset + 16 + 8
    let titleWidth = ceil(title.attributedStringValue.size().width)
    place(title, x: titleX, y: 9, width: titleWidth)
    var end = titleX + titleWidth
    if !count.isHidden {
      let width = ceil(count.intrinsicContentSize.width) + 8
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      badge.frame = NSRect(x: end + 8, y: 10, width: width, height: 16)
      CATransaction.commit()
      place(count, x: badge.frame.minX, y: 11, width: width, height: 14)
      end = badge.frame.maxX
    }
    place(summary, x: end + 12, y: 10, width: bounds.width - inset - end - 12, height: 16)
  }
}

/// A mail (sender, subject, first line, time) or an event (start and end, title, place).
@MainActor
final class SitePreviewRowView: SitePreviewPartView {
  let kind: SitePreviewKind
  private lazy var titleField = label(ShellType.bodyEmphasis)
  private lazy var subject = label(ShellType.body)
  private lazy var detail = label(ShellType.caption)
  private lazy var time = label(ShellType.hint, .right)
  private lazy var end = label(ShellType.hint)
  /// The unread dot, or the bar before an event.
  private let mark = CAShapeLayer()

  init(_ item: SitePreviewItems.Item, kind: SitePreviewKind, flavor: ThemeFlavor) {
    self.kind = kind
    super.init(frame: .zero)
    wantsLayer = true
    layer?.addSublayer(mark)
    titleField.stringValue = item.title
    detail.stringValue = item.detail
    time.stringValue = item.time
    let primary = ShellTokens.primaryText.resolve(flavor), secondary = ShellTokens.secondaryText.resolve(flavor)
    titleField.textColor = primary.nsColor()
    // The second line's label exists only for its kind.
    var times = [time]
    switch kind {
    case .mail:
      subject.stringValue = item.subject
      subject.textColor = primary.nsColor()
    case .calendar:
      time.alignment = .left
      end.stringValue = item.end
      times.append(end)
    }
    for field in times {
      field.font = .monospacedDigitSystemFont(ofSize: ShellType.hint.size, weight: .regular)
    }
    for field in times + [detail] { field.textColor = secondary.nsColor() }
    mark.isHidden = kind == .mail && !item.isUnread
    mark.fillColor = (kind == .mail ? primary : ShellTokens.sidebarForeground.resolve(flavor)).cgColor
    setAccessibilityIdentifier(AXID.SitePreview.row)
    setAccessibilityLabel(Self.spoken(item, kind: kind))
  }

  /// "Hut warden, Second hut water is back on, 9:41, unread"; "Trail crew stand-up, 9:30 to 10:00, Hut meeting room".
  static func spoken(_ item: SitePreviewItems.Item, kind: SitePreviewKind) -> String {
    let parts = switch kind {
    case .mail: [item.title, item.subject, item.time, item.isUnread ? "unread" : ""]
    case .calendar: [item.title, item.end.isEmpty ? item.time : "\(item.time) to \(item.end)", item.detail]
    }
    return parts.filter { !$0.isEmpty }.joined(separator: ", ")
  }

  override func layout() {
    super.layout()
    let inset = SitePreviewView.inset, right = bounds.width - inset
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    switch kind {
    case .mail:
      mark.path = CGPath(ellipseIn: CGRect(x: inset, y: 13, width: 6, height: 6), transform: nil)
      let x = inset + 6 + 10
      // The time stays whole and the sender gives way; only a text no time needs leaves the sender its 80.
      let timeWidth = min(ceil(time.intrinsicContentSize.width), right - x - 10 - 80)
      place(time, x: right - timeWidth, y: 8, width: timeWidth, height: 15)
      place(titleField, x: x, y: 7, width: right - timeWidth - 10 - x)
      place(subject, x: x, y: 24, width: right - x)
      place(detail, x: x, y: 41, width: right - x, height: 16)
    case .calendar:
      mark.path = CGPath(rect: CGRect(x: inset, y: 7, width: 3, height: bounds.height - 14), transform: nil)
      let timeX = inset + 3 + 10
      place(time, x: timeX, y: 8, width: 66, height: 15)
      place(end, x: timeX, y: 25, width: 66, height: 15)
      let x = timeX + 66 + 10
      place(titleField, x: x, y: 7, width: right - x)
      place(detail, x: x, y: 24, width: right - x, height: 16)
    }
    CATransaction.commit()
  }
}
