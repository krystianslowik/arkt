import AppKit
import EngineAPI

/// The page info panel's content (#582), the Site Control Center (#651): the header (host, connection line), then for a
/// site Auto Picture in Picture where the engine has it and the Cookies and site data row, the Permissions section with
/// a pop-up per permission, and the footer (Site Settings..., Reset Site...); for a local file the header and one note.
/// Everyday chrome: no primary pill, changes apply at once.
///
/// The rows sit in a scroll view, so a long list scrolls under a fixed header and footer with a faded bottom edge.
/// Frames are set directly in `layout()`. Reset Site asks first (`PageInfoResetQuestion`), over everything else here.
@MainActor
final class PageInfoPanelView: NSView {
  private(set) var model: PageInfoModel?

  let hostLabel = NSTextField(labelWithString: "")
  /// The host the label shows, shortened by the shell's rule for site names; nil for a local file's name.
  private var site: SiteText?
  let connectionLabel = NSTextField(wrappingLabelWithString: "")
  let noteLabel = NSTextField(wrappingLabelWithString: "")
  let scrollView = NSScrollView()
  private let list = FlippedView()
  let autoPictureInPictureRow = PageInfoSwitchRow(title: "Auto Picture in Picture", symbol: "pip")
  let siteDataRow = PageInfoDataRow()
  private let permissionsTitle = NSTextField(labelWithString: "Permissions")
  let readOnlyLabel = NSTextField(labelWithString: "")
  private(set) var rows: [PageInfoPermissionRow] = []
  private var dividers: [NSView] = []
  private let footerDivider = NSView()
  let resetButton = ArchivePillButton(style: .neutral, title: "Reset Site...", metrics: .small)
  let siteSettingsButton = ArchivePillButton(style: .neutral, title: "Site Settings...", metrics: .small)
  private let fadeMask = CAGradientLayer()
  /// Reset Site's question while it is up.
  private(set) var resetQuestion: PageInfoResetQuestion?

  /// A pop-up's choice; the switch; the site data row; the footer's buttons, Reset Site after its question.
  var onSetPermission: (@MainActor (SitePermissionKind, PermissionSetting) -> Void)?
  var onSetAutoPictureInPicture: (@MainActor (Bool) -> Void)?
  var onShowSiteData: (@MainActor () -> Void)?
  var onResetSite: (@MainActor () -> Void)?
  var onSiteSettings: (@MainActor () -> Void)?
  /// Reset Site's question came, with its fade, or went (nil).
  var onQuestion: (@MainActor (CABasicAnimation?) -> Void)?

  override var isFlipped: Bool { true }

  override init(frame: NSRect) {
    super.init(frame: frame)
    hostLabel.font = ShellType.dialogTitle.font
    hostLabel.maximumNumberOfLines = 1
    hostLabel.cell?.usesSingleLineMode = true
    connectionLabel.font = ShellType.caption.font
    connectionLabel.maximumNumberOfLines = 2
    noteLabel.font = ShellType.caption.font
    for view in [hostLabel, connectionLabel, noteLabel] as [NSView] { addSubview(view) }

    scrollView.drawsBackground = false
    scrollView.hasVerticalScroller = true
    scrollView.autohidesScrollers = true
    scrollView.scrollerStyle = .overlay
    scrollView.documentView = list
    scrollView.wantsLayer = true
    scrollView.contentView.postsBoundsChangedNotifications = true
    NotificationCenter.default.addObserver(self, selector: #selector(listMoved(_:)),
                                           name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
    addSubview(scrollView)
    autoPictureInPictureRow.toggle.onChange = { [weak self] isOn in self?.onSetAutoPictureInPicture?(isOn) }
    autoPictureInPictureRow.toggle.setAccessibilityIdentifierWithCell(AXID.PageInfo.autoPictureInPicture)
    list.addSubview(autoPictureInPictureRow)
    siteDataRow.button.target = self
    siteDataRow.button.action = #selector(showSiteData(_:))
    list.addSubview(siteDataRow)
    permissionsTitle.font = ShellType.sectionHeader.font
    list.addSubview(permissionsTitle)
    readOnlyLabel.font = ShellType.footnote.font
    readOnlyLabel.lineBreakMode = .byTruncatingTail
    list.addSubview(readOnlyLabel)

    footerDivider.wantsLayer = true
    addSubview(footerDivider)
    for (button, action) in [(resetButton, #selector(askToReset(_:))),
                             (siteSettingsButton, #selector(openSiteSettings(_:)))] {
      button.target = self
      button.action = action
      addSubview(button)
    }
    resetButton.setAccessibilityIdentifierWithCell(AXID.PageInfo.reset)
    siteSettingsButton.setAccessibilityIdentifierWithCell(AXID.PageInfo.siteSettings)
    siteDataRow.button.setAccessibilityIdentifierWithCell(AXID.PageInfo.siteData)
    fadeMask.colors = [NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  // MARK: Content

  /// Shows `model`, keeping the list's scroll position when the same page is shown again (a change read back).
  func reload(_ model: PageInfoModel) {
    let samePage = self.model?.tab == model.tab && self.model?.origin == model.origin
    let offset = scrollView.contentView.bounds.origin
    let focused = window?.firstResponder as? NSView
    let focusedKind = rows.first { $0.popUp === focused }?.kind
    self.model = model
    site = model.state == .site ? SiteText(hostOrAddress: model.host) : nil
    hostLabel.stringValue = model.host
    hostLabel.lineBreakMode = site == nil ? .byTruncatingMiddle : .byTruncatingTail
    hostLabel.baseWritingDirection = site == nil ? .natural : .leftToRight
    hostLabel.toolTip = model.host
    hostLabel.setAccessibilityValueWithCell(model.host)
    connectionLabel.stringValue = model.connectionText
    noteLabel.stringValue = model.note ?? ""
    let isSite = model.state == .site
    noteLabel.isHidden = isSite
    for view in [scrollView, footerDivider, resetButton, siteSettingsButton] as [NSView] { view.isHidden = !isSite }
    siteDataRow.summary.stringValue = model.siteDataText
    siteDataRow.button.setAccessibilityValueWithCell(model.siteDataText)
    autoPictureInPictureRow.isHidden = model.autoPictureInPicture == nil
    autoPictureInPictureRow.show(isOn: model.autoPictureInPicture ?? false, isEnabled: !model.isReadOnly,
                                 animated: samePage)
    resetButton.isEnabled = model.canResetSite
    permissionsTitle.isHidden = model.rows.isEmpty
    readOnlyLabel.stringValue = model.readOnlyNote ?? ""
    readOnlyLabel.isHidden = model.readOnlyNote == nil || model.rows.isEmpty
    rebuildRows(model.rows)
    for (row, value) in zip(rows, model.rows) { row.popUp.isEnabled = !model.isReadOnly && !value.isManaged }
    if !model.canResetSite { endResetQuestion() }               // reset elsewhere: nothing left to ask about
    // The focused control went off or away with the change: the same permission's new pop-up, else the first control.
    if let focused, focused.window == nil || (focused as? NSControl)?.isEnabled == false {
      window?.makeFirstResponder(rows.first { $0.kind == focusedKind && $0.popUp.isEnabled }?.popUp ?? firstControl)
    }
    restyle()
    needsLayout = true
    layoutSubtreeIfNeeded()
    if samePage { scrollView.contentView.scroll(to: offset) }
  }

  private func rebuildRows(_ models: [PageInfoModel.Row]) {
    if rows.map(\.kind) == models.map(\.kind) {
      for (row, model) in zip(rows, models) { row.configure(model) }
      return
    }
    rows.forEach { $0.removeFromSuperview() }
    rows = models.map { model in
      let row = PageInfoPermissionRow(model)
      row.onChoose = { [weak self] kind, setting in self?.onSetPermission?(kind, setting) }
      list.addSubview(row)
      return row
    }
    dividers.forEach { $0.removeFromSuperview() }
    dividers = (0..<(models.isEmpty ? 1 : 2)).map { _ in
      let divider = NSView()
      divider.wantsLayer = true
      list.addSubview(divider)
      return divider
    }
  }

  /// The pop-ups in order.
  var popUps: [NSPopUpButton] { rows.map(\.popUp) }

  /// The first control that can be used, from the top, for the focus when the panel opens.
  var firstControl: NSView? {
    guard model?.state == .site else { return nil }
    let toggle = autoPictureInPictureRow.toggle
    if !autoPictureInPictureRow.isHidden, toggle.isEnabled { return toggle }
    return ([siteDataRow.button] + popUps).first { $0.isEnabled }
  }

  // MARK: Layout

  /// The header's height at `width`: a not-secure line wraps to two.
  private func headerHeight(width: CGFloat) -> CGFloat {
    let m = PageInfoMetrics.self
    let textWidth = max(0, width - 2 * PopoverMetrics.labelInset)
    let line = connectionLabel.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: textWidth, height: 100)).height ?? 16
    return m.headerTop + PopoverMetrics.titleHeight + max(16, ceil(line)) + m.headerBottom
  }

  private func noteHeight(width: CGFloat) -> CGFloat {
    ceil(noteLabel.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: max(0, width - 2 * PopoverMetrics.labelInset),
                                                    height: 400)).height ?? 32)
  }

  /// The list's content height (between the header and the footer).
  private var listHeight: CGFloat {
    let m = PageInfoMetrics.self
    let list = rows.reduce(0) { $0 + $1.height }
    let readOnly = readOnlyLabel.isHidden ? 0 : m.readOnlyNoteHeight
    let permissions = rows.isEmpty ? 0 : m.hairlineBlock + m.sectionTitleHeight + readOnly + list
    let siteRows: CGFloat = autoPictureInPictureRow.isHidden ? 1 : 2
    return m.hairlineBlock + siteRows * m.rowHeight + permissions
  }

  /// The whole content's height at `width`, before any cap.
  func preferredHeight(width: CGFloat) -> CGFloat {
    let m = PageInfoMetrics.self
    let header = headerHeight(width: width)
    guard let model else { return header }
    switch model.state {
    case .localFile: return header + noteHeight(width: width) + m.noteBottom
    case .site: return header + listHeight + m.hairlineBlock + m.footerHeight
    }
  }

  override func layout() {
    super.layout()
    let m = PageInfoMetrics.self
    let width = bounds.width
    let header = headerHeight(width: width)
    let labelX = PopoverMetrics.labelInset
    let textWidth = max(0, width - 2 * PopoverMetrics.labelInset)
    hostLabel.frame = NSRect(x: labelX, y: m.headerTop, width: textWidth, height: PopoverMetrics.titleHeight)
    if let site, textWidth > 0 {
      let shown = site.fitted(width: textWidth, font: ShellType.dialogTitle.font)
      if hostLabel.stringValue != shown { hostLabel.stringValue = shown }
    }
    connectionLabel.frame = NSRect(x: labelX, y: hostLabel.frame.maxY, width: textWidth,
                                   height: header - m.headerBottom - hostLabel.frame.maxY)
    noteLabel.frame = NSRect(x: labelX, y: header, width: textWidth, height: noteHeight(width: width))

    // The one that leads elsewhere at the leading end, the one that does something at the trailing one.
    let parts = PopoverLayout(size: bounds.size)
    footerDivider.frame = parts.hairline
    ButtonGroup(extra: [siteSettingsButton]).placeRow(in: parts.footer, at: .leading)
    ButtonGroup(action: resetButton).placeRow(in: parts.footer, at: .trailing)

    scrollView.frame = NSRect(x: 0, y: header, width: width, height: max(0, parts.list.maxY - header))
    list.frame = NSRect(x: 0, y: 0, width: width, height: listHeight)
    var y: CGFloat = 0
    /// A hairline with its space above and below.
    func line(_ divider: NSView) {
      divider.frame = NSRect(x: PopoverMetrics.lineInset, y: y + PopoverMetrics.hairlineTop,
                             width: max(0, width - 2 * PopoverMetrics.lineInset), height: 1)
      y += m.hairlineBlock
    }
    if let first = dividers.first { line(first) }
    if !autoPictureInPictureRow.isHidden {
      autoPictureInPictureRow.frame = NSRect(x: 0, y: y, width: width, height: m.rowHeight)
      y += m.rowHeight
    }
    siteDataRow.frame = NSRect(x: 0, y: y, width: width, height: m.rowHeight)
    y += m.rowHeight
    if dividers.count > 1 {
      line(dividers[1])
      permissionsTitle.frame = NSRect(x: labelX, y: y + 1, width: textWidth, height: 14)
      y += m.sectionTitleHeight
      if !readOnlyLabel.isHidden {
        readOnlyLabel.frame = NSRect(x: labelX, y: y, width: textWidth, height: 15)
        y += m.readOnlyNoteHeight
      }
      for row in rows {
        row.frame = NSRect(x: 0, y: y, width: width, height: row.height)
        y += row.height
      }
    }
    updateFade()
    resetQuestion?.frame = bounds
  }

  /// Whether the list scrolls: then its bottom 12 pt fade out, until its end shows.
  var listScrolls: Bool { list.frame.height > scrollView.frame.height + 0.5 }

  @objc private func listMoved(_ note: Notification) { updateFade() }

  private func updateFade() {
    guard let layer = scrollView.layer else { return }
    guard listScrolls, list.frame.height - scrollView.contentView.bounds.maxY > 0.5, layer.bounds.height > 0 else {
      layer.mask = nil
      return
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    fadeMask.frame = layer.bounds
    fadeMask.locations = [0, NSNumber(value: max(0, 1 - Double(PageInfoMetrics.fade / layer.bounds.height))), 1]
    // From the list's top to its bottom, in the layer's own y direction.
    let flipped = layer.contentsAreFlipped()
    fadeMask.startPoint = CGPoint(x: 0.5, y: flipped ? 0 : 1)
    fadeMask.endPoint = CGPoint(x: 0.5, y: flipped ? 1 : 0)
    layer.mask = fadeMask
    CATransaction.commit()
  }

  // MARK: Style

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    restyle()
  }

  func restyle() {
    let flavor = archiveFlavor
    let primary = ShellTokens.primaryText.resolve(flavor).nsColor()
    let secondary = ShellTokens.secondaryText.resolve(flavor).nsColor()
    hostLabel.textColor = primary
    let warning = model?.connectionIsWarning == true
    connectionLabel.textColor = warning ? primary : secondary          // never red
    noteLabel.textColor = secondary
    permissionsTitle.textColor = secondary
    readOnlyLabel.textColor = secondary
    let divider = ShellTokens.sidebarDivider.resolve(flavor).cgColor
    for view in dividers + [footerDivider] { view.layer?.backgroundColor = divider }
    autoPictureInPictureRow.restyle(flavor: flavor)
    siteDataRow.restyle(flavor: flavor)
    for row in rows { row.restyle(flavor: flavor) }
  }

  // MARK: Actions

  @objc private func showSiteData(_ sender: Any?) { onShowSiteData?() }
  @objc private func openSiteSettings(_ sender: Any?) { onSiteSettings?() }

  // MARK: Reset Site

  @objc private func askToReset(_ sender: Any?) {
    guard resetQuestion == nil, let model, model.canResetSite else { return }
    let question = PageInfoResetQuestion(content: model.resetQuestion)
    question.onAnswer = { [weak self] answer in
      guard let self else { return }
      self.endResetQuestion()
      if answer == .primary { self.onResetSite?() }          // `reload` moves the focus on when the button goes off
    }
    resetQuestion = question
    // Tab stays in the question, whose buttons link to each other.
    window?.autorecalculatesKeyViewLoop = false
    for row in [autoPictureInPictureRow, siteDataRow] + rows as [PageInfoRow] { row.setHovered(false) }
    question.frame = bounds
    addSubview(question)
    question.appear()
    onQuestion?(PageInfoResetQuestion.fade())
    window?.makeFirstResponder(question.sheet.initialFocus)
  }

  /// Escape: takes the question away without a reset. False without a question.
  func cancelReset() -> Bool {
    guard resetQuestion != nil else { return false }
    endResetQuestion()
    return true
  }

  /// The focus goes back to Reset Site, or to the first control when there is nothing left to reset.
  private func endResetQuestion() {
    guard let question = resetQuestion else { return }
    resetQuestion = nil
    question.removeFromSuperview()
    onQuestion?(nil)
    window?.autorecalculatesKeyViewLoop = true
    window?.recalculateKeyViewLoop()
    window?.makeFirstResponder(resetButton.isEnabled ? resetButton : firstControl)
  }

  /// While the question is up, VoiceOver finds only the question.
  override func accessibilityChildren() -> [Any]? {
    resetQuestion.map { [$0] } ?? super.accessibilityChildren()
  }
}

/// A row of the panel: the hover fill, 6 in from the panel's edge.
@MainActor
class PageInfoRow: NSView {
  private let hoverFill = CALayer()
  private var tracking: NSTrackingArea?
  private(set) var isHovered = false

  override var isFlipped: Bool { true }

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    ControlStyle.round(hoverFill, corner: ControlStyle.rowCorner)
    layer?.insertSublayer(hoverFill, at: 0)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override func layout() {
    super.layout()
    ArchiveMotion.set { hoverFill.frame = bounds.insetBy(dx: PopoverMetrics.padding, dy: 0) }
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                              owner: self)
    addTrackingArea(area)
    tracking = area
  }

  override func mouseEntered(with event: NSEvent) {
    // Tracking areas also work under Reset Site's question.
    if (enclosingScrollView?.superview as? PageInfoPanelView)?.resetQuestion == nil { setHovered(true) }
  }
  override func mouseExited(with event: NSEvent) { setHovered(false) }

  /// The pointer is over the row (tests set it directly).
  func setHovered(_ hovered: Bool) {
    isHovered = hovered
    restyleFill()
  }

  func restyleFill() {
    ArchiveMotion.set {
      hoverFill.backgroundColor = isHovered ? ShellTokens.controlFill0.resolve(archiveFlavor).cgColor : nil
    }
  }
}

/// A setting of the site that is on or off: glyph, title and a switch, read by VoiceOver as "Auto Picture in Picture,
/// on, switch" (#651).
@MainActor
final class PageInfoSwitchRow: PageInfoRow {
  let toggle = SettingsSwitch(frame: .zero)
  private let glyph = NSImageView()
  private let title: NSTextField

  init(title: String, symbol: String) {
    self.title = NSTextField(labelWithString: title)
    super.init(frame: .zero)
    glyph.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    glyph.symbolConfiguration = .init(pointSize: 13, weight: .regular)
    self.title.font = ShellType.body.font
    self.title.lineBreakMode = .byTruncatingTail
    toggle.setAccessibilityLabelWithCell(title)
    for view in [glyph, self.title] as [NSView] {
      view.hideFromAccessibility()              // the switch says the title
      addSubview(view)
    }
    addSubview(toggle)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  /// `isOn` as the engine has it: a switch the engine did not follow goes back.
  func show(isOn: Bool, isEnabled: Bool, animated: Bool) {
    toggle.setOn(isOn, animated: animated)
    toggle.isEnabled = isEnabled
    toggle.alphaValue = isEnabled ? 1 : CGFloat(ControlStyle.offOpacity)
  }

  override func layout() {
    super.layout()
    let m = PageInfoMetrics.self
    glyph.frame = NSRect(x: m.sideInset, y: (bounds.height - m.glyph) / 2, width: m.glyph, height: m.glyph)
    let size = toggle.intrinsicContentSize
    toggle.frame = NSRect(x: bounds.width - PopoverMetrics.lineInset - size.width, y: (bounds.height - size.height) / 2,
                          width: size.width, height: size.height)
    let textX = glyph.frame.maxX + m.glyphGap
    title.frame = NSRect(x: textX, y: (bounds.height - 17) / 2, width: max(0, toggle.frame.minX - 8 - textX),
                         height: 17)
  }

  func restyle(flavor: ThemeFlavor) {
    restyleFill()
    glyph.contentTintColor = ShellTokens.sidebarForeground.resolve(flavor).nsColor()
    title.textColor = ShellTokens.primaryText.resolve(flavor).nsColor()
  }
}

/// Cookies and site data: a row-wide button with the summary and a chevron.
@MainActor
final class PageInfoDataRow: PageInfoRow {
  let button = ExtensionsRowButton()
  private let glyph = NSImageView()
  private let title = NSTextField(labelWithString: "Cookies and site data")
  let summary = NSTextField(labelWithString: "")
  private let chevron = NSImageView()

  override init(frame: NSRect) {
    super.init(frame: frame)
    button.setAccessibilityLabelWithCell("Cookies and site data")
    glyph.image = NSImage(systemSymbolName: "cylinder.split.1x2", accessibilityDescription: nil)
    glyph.symbolConfiguration = .init(pointSize: 13, weight: .regular)
    chevron.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
    chevron.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
    title.font = ShellType.body.font
    title.lineBreakMode = .byTruncatingTail
    summary.font = ShellType.caption.font
    summary.alignment = .right
    summary.lineBreakMode = .byTruncatingTail
    for view in [glyph, title, summary, chevron] as [NSView] {
      view.hideFromAccessibility()              // the button says the title and the summary
      addSubview(view)
    }
    addSubview(button)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override func layout() {
    super.layout()
    let m = PageInfoMetrics.self
    button.frame = bounds.insetBy(dx: PopoverMetrics.padding, dy: 0)          // the hover fill, with the ring inside
    glyph.frame = NSRect(x: m.sideInset, y: (bounds.height - m.glyph) / 2, width: m.glyph, height: m.glyph)
    chevron.frame = NSRect(x: bounds.width - m.sideInset - 8, y: (bounds.height - 12) / 2, width: 8, height: 12)
    let textX = glyph.frame.maxX + m.glyphGap
    summary.sizeToFit()
    let summaryWidth = min(summary.frame.width, (bounds.width - textX - m.sideInset) / 2)
    summary.frame = NSRect(x: chevron.frame.minX - 8 - summaryWidth, y: (bounds.height - 16) / 2,
                           width: summaryWidth, height: 16)
    title.frame = NSRect(x: textX, y: (bounds.height - 17) / 2, width: max(0, summary.frame.minX - 8 - textX),
                         height: 17)
  }

  func restyle(flavor: ThemeFlavor) {
    restyleFill()
    glyph.contentTintColor = ShellTokens.sidebarForeground.resolve(flavor).nsColor()
    chevron.contentTintColor = ShellTokens.secondaryText.resolve(flavor).nsColor()
    title.textColor = ShellTokens.primaryText.resolve(flavor).nsColor()
    summary.textColor = ShellTokens.secondaryText.resolve(flavor).nsColor()
  }
}

/// One permission: glyph, the engine's title, and a pop-up of the settings it offers. VoiceOver reads the pop-up as
/// "Camera, Block, pop-up button". While macOS denies Arkt the permission, a secondary note sits under the title
/// ("Turned off in macOS", #786) and VoiceOver reads it with the title; so does one on a managed setting (#781).
@MainActor
final class PageInfoPermissionRow: PageInfoRow {
  let kind: SitePermissionKind
  private let glyph = NSImageView()
  let title = NSTextField(labelWithString: "")
  let note = NSTextField(labelWithString: "")
  private(set) var height = PageInfoMetrics.rowHeight
  let popUp = ShellPopUpButton(size: .small)
  var onChoose: (@MainActor (SitePermissionKind, PermissionSetting) -> Void)?

  init(_ model: PageInfoModel.Row) {
    kind = model.kind
    super.init(frame: .zero)
    glyph.symbolConfiguration = .init(pointSize: 13, weight: .regular)
    glyph.hideFromAccessibility()
    title.font = ShellType.body.font
    title.lineBreakMode = .byTruncatingTail
    title.hideFromAccessibility()
    note.font = ShellType.footnote.font
    note.lineBreakMode = .byTruncatingTail
    note.hideFromAccessibility()
    popUp.target = self
    popUp.action = #selector(chose(_:))
    popUp.setAccessibilityIdentifierWithCell(AXID.PageInfo.permission(model.kind))
    for view in [glyph, title, note, popUp] as [NSView] { addSubview(view) }
    configure(model)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func configure(_ model: PageInfoModel.Row) {
    glyph.image = NSImage(systemSymbolName: model.symbol, accessibilityDescription: nil)
      ?? NSImage(systemSymbolName: "circle", accessibilityDescription: nil)
    title.stringValue = model.title
    note.stringValue = model.note ?? ""
    note.toolTip = model.noteHelp ?? model.note
    note.isHidden = model.note == nil
    toolTip = model.noteHelp
    height = model.height
    popUp.removeAllItems()
    for option in model.options {
      popUp.addItem(withTitle: option.title)
      popUp.lastItem?.representedObject = option.setting.rawValue
    }
    popUp.unselectedTitle = model.isPaused ? PageInfoModel.pausedTitle : ""
    popUp.selectItem(at: model.isPaused ? -1 : model.options.firstIndex { $0.setting == model.setting } ?? 0)
    popUp.setAccessibilityLabelWithCell(model.accessibilityLabel)
    needsLayout = true
  }

  var selectedSetting: PermissionSetting? {
    (popUp.selectedItem?.representedObject as? String).flatMap(PermissionSetting.init(rawValue:))
  }

  override func layout() {
    super.layout()
    let m = PageInfoMetrics.self
    glyph.frame = NSRect(x: m.sideInset, y: (bounds.height - m.glyph) / 2, width: m.glyph, height: m.glyph)
    // Compact, as drawn: the selected title and the arrows, trailing; it grows when the choice does.
    let size = popUp.intrinsicContentSize
    popUp.frame = NSRect(x: bounds.width - PopoverMetrics.lineInset - size.width, y: (bounds.height - size.height) / 2,
                         width: size.width, height: size.height)
    popUp.restyle()
    let textX = glyph.frame.maxX + m.glyphGap
    let textWidth = max(0, popUp.frame.minX - 8 - textX)
    if note.isHidden {
      title.frame = NSRect(x: textX, y: (bounds.height - 17) / 2, width: textWidth, height: 17)
    } else {
      // Title and note as one block, centered on the glyph and the pop-up.
      let top = ((bounds.height - 17 - 1 - 14) / 2).rounded()
      title.frame = NSRect(x: textX, y: top, width: textWidth, height: 17)
      note.frame = NSRect(x: textX, y: title.frame.maxY + 1, width: textWidth, height: 14)
    }
  }

  func restyle(flavor: ThemeFlavor) {
    restyleFill()
    glyph.contentTintColor = ShellTokens.sidebarForeground.resolve(flavor).nsColor()
    title.textColor = ShellTokens.primaryText.resolve(flavor).nsColor()
    note.textColor = ShellTokens.secondaryText.resolve(flavor).nsColor()
    popUp.restyle()
  }

  @objc private func chose(_ sender: Any?) {
    guard let setting = selectedSetting else { return }
    onChoose?(kind, setting)
  }
}
