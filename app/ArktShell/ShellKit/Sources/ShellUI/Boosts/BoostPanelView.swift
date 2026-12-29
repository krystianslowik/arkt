import AppKit

/// What the panel shows.
struct BoostPanelModel: Equatable {
  var site: String
  /// Nil: the site has none yet; the first change makes one.
  var boost: SiteBoost?
  /// The page still runs another script than the Boost has now.
  var needsReload: Bool
  /// False while docked tools hide the page: there is nothing to pick on it.
  var canHideElement = true
}

/// The Boost panel's content (#645, design/boosts/README.md, "The panel"): the site and its switch, page color, font,
/// hidden elements, the ways to hide one and to write code, and the footer. Every change applies at once. In a low
/// window the middle scrolls under a faded edge; header and footer stay. Frames are set in `layout()`.
@MainActor
final class BoostPanelView: NSView {
  private(set) var model: BoostPanelModel?

  private let tile = BoostTile()
  private let titleLabel = TokenLabel(labelWithString: "Boost")
  let siteLabel = TokenLabel(labelWithString: "")
  let onSwitch = SettingsSwitch(frame: .zero)
  let scrollView = NSScrollView()
  private let list = FlippedView()
  private let colorTitle = TokenLabel(labelWithString: "Page color")
  let colors = BoostChoiceGroup(label: "Page color",
                                choices: ([nil] + BoostPageColor.allCases).map { BoostSwatch(color: $0) },
                                gap: BoostMetrics.swatchGap, choiceWidth: BoostMetrics.swatch)
  private let fontTitle = TokenLabel(labelWithString: "Font")
  let fonts = BoostChoiceGroup(label: "Font", choices: ([nil] + BoostFont.allCases).map { BoostFontCell(font: $0) },
                               gap: ControlStyle.gap)
  private let hiddenTitle = TokenLabel(labelWithString: "Hidden")
  private(set) var rows: [BoostHiddenRow] = []
  let hideButton = ArchivePillButton(style: .neutral, title: "Hide an Element...")
  let codeButton = ArchivePillButton(style: .quiet, title: "Code...")
  let reloadLabel = TokenLabel(labelWithString: "JavaScript changes after a reload.")
  let reloadButton = ArchivePillButton(style: .neutral, title: "Reload", metrics: .small)
  private let hairline = NSView()
  let deleteButton = ArchivePillButton(style: .quietDestructive, title: "Delete Boost...")
  let doneButton = ArchivePillButton(style: .primary, title: "Done")
  private let fadeMask = CAGradientLayer()
  private var scrollObserver: (any NSObjectProtocol)?

  var onSwitched: (@MainActor (Bool) -> Void)?
  var onColor: (@MainActor (BoostPageColor?) -> Void)?
  var onFont: (@MainActor (BoostFont?) -> Void)?
  var onShow: (@MainActor (String) -> Void)?
  var onHideElement: (@MainActor () -> Void)?
  var onCode: (@MainActor () -> Void)?
  var onReload: (@MainActor () -> Void)?
  var onDelete: (@MainActor () -> Void)?
  var onDone: (@MainActor () -> Void)?

  override var isFlipped: Bool { true }

  override init(frame: NSRect) {
    super.init(frame: frame)
    titleLabel.font = ShellType.bodyEmphasis.font
    siteLabel.font = ShellType.caption.font
    siteLabel.lineBreakMode = .byTruncatingMiddle
    siteLabel.baseWritingDirection = .leftToRight
    onSwitch.setAccessibilityLabelWithCell("Boost")
    onSwitch.setAccessibilityIdentifierWithCell(AXID.Boosts.onSwitch)
    onSwitch.onChange = { [weak self] in self?.onSwitched?($0) }
    for view in [tile, titleLabel, siteLabel, onSwitch] as [NSView] { addSubview(view) }

    scrollView.drawsBackground = false
    scrollView.hasVerticalScroller = true
    scrollView.autohidesScrollers = true
    scrollView.scrollerStyle = .overlay
    scrollView.verticalScrollElasticity = .none
    scrollView.documentView = list
    scrollView.wantsLayer = true
    addSubview(scrollView)
    for title in [colorTitle, fontTitle, hiddenTitle] {
      title.font = ShellType.sectionHeader.font
      list.addSubview(title)
    }
    colorTitle.hideFromAccessibility()                      // the groups say it
    fontTitle.hideFromAccessibility()
    colors.onChoose = { [weak self] index in self.map { $0.onColor?($0.colors.choices[index].color) } }
    fonts.onChoose = { [weak self] index in self.map { $0.onFont?($0.fonts.choices[index].pageFont) } }
    reloadLabel.font = ShellType.caption.font
    reloadLabel.lineBreakMode = .byTruncatingTail
    for view in [colors, fonts, hideButton, codeButton, reloadLabel, reloadButton] as [NSView] { list.addSubview(view) }
    hairline.wantsLayer = true
    for view in [hairline, deleteButton, doneButton] as [NSView] { addSubview(view) }
    for (button, action, id) in [
      (hideButton, #selector(hidePressed(_:)), AXID.Boosts.hideElement),
      (codeButton, #selector(codePressed(_:)), AXID.Boosts.code),
      (reloadButton, #selector(reloadPressed(_:)), AXID.Boosts.reload),
      (deleteButton, #selector(deletePressed(_:)), AXID.Boosts.delete),
      (doneButton, #selector(donePressed(_:)), AXID.Boosts.done),
    ] {
      button.target = self
      button.action = action
      button.setAccessibilityIdentifierWithCell(id)
    }
    doneButton.keyEquivalent = "\r"
    fadeMask.colors = [NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
    scrollView.contentView.postsBoundsChangedNotifications = true
    scrollObserver = NotificationCenter.default.addObserver(
      forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: nil
    ) { [weak self] _ in MainActor.assumeIsolated { self?.layoutFade() } }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  isolated deinit {
    if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
  }

  @objc private func hidePressed(_ sender: Any?) { onHideElement?() }
  @objc private func codePressed(_ sender: Any?) { onCode?() }
  @objc private func reloadPressed(_ sender: Any?) { onReload?() }
  @objc private func deletePressed(_ sender: Any?) { onDelete?() }
  @objc private func donePressed(_ sender: Any?) { onDone?() }

  // MARK: Content

  func reload(_ model: BoostPanelModel) {
    guard model != self.model else { return }
    self.model = model
    let boost = model.boost
    siteLabel.stringValue = SiteBoost.shown(model.site)          // `layout` shortens it by `SiteText`
    siteLabel.toolTip = siteLabel.stringValue
    siteLabel.setAccessibilityValueWithCell(siteLabel.stringValue)        // whole for VoiceOver
    onSwitch.setOn(boost?.isOn ?? true, animated: window != nil)
    onSwitch.isEnabled = boost != nil
    hideButton.isEnabled = model.canHideElement
    // A name of a newer build has no swatch: none is chosen then.
    colors.show(colors.choices.firstIndex { $0.color?.rawValue == boost?.pageColorName })
    fonts.show(fonts.choices.firstIndex { $0.pageFont?.rawValue == boost?.fontName })
    let hidden = boost?.hidden ?? []
    if hidden != rows.map(\.item) { showRows(hidden) }
    hiddenTitle.isHidden = hidden.isEmpty
    reloadLabel.isHidden = !model.needsReload
    reloadButton.isHidden = !model.needsReload
    deleteButton.isEnabled = boost != nil
    needsLayout = true
  }

  private func showRows(_ hidden: [SiteBoost.Hidden]) {
    let focused = rows.firstIndex { window?.firstResponder === $0.showButton }
    for row in rows { row.removeFromSuperview() }
    rows = hidden.map { item in
      let row = BoostHiddenRow(item)
      row.onShow = { [weak self] in self?.onShow?($0) }
      list.addSubview(row, positioned: .below, relativeTo: hideButton)
      return row
    }
    // Show took its own row away: the keyboard goes to the next one.
    if let focused {
      window?.makeFirstResponder(rows.isEmpty ? hideButton : rows[min(focused, rows.count - 1)].showButton)
    }
  }

  var firstControl: NSView? { colors.choices.first(where: \.isTabStop) }

  // MARK: Layout

  /// The whole panel without scrolling.
  var preferredHeight: CGFloat { BoostMetrics.headerHeight + layoutList(place: false) + BoostMetrics.footerHeight }

  override func layout() {
    super.layout()
    typealias M = BoostMetrics
    let flavor = archiveFlavor
    for label in [titleLabel, colorTitle, fontTitle, hiddenTitle] {
      label.textColor = ShellTokens.primaryText.resolve(flavor).nsColor()
    }
    for label in [siteLabel, reloadLabel] { label.textColor = ShellTokens.secondaryText.resolve(flavor).nsColor() }
    ArchiveMotion.set { hairline.layer?.backgroundColor = ShellTokens.sidebarDivider.resolve(flavor).cgColor }

    tile.frame.origin = NSPoint(x: M.inset, y: (M.headerHeight - M.tile) / 2)
    let size = SettingsMetrics.switchSize
    onSwitch.frame = NSRect(x: bounds.width - M.inset - size.width, y: (M.headerHeight - size.height) / 2,
                            width: size.width, height: size.height)
    let x = tile.frame.maxX + 10, width = max(0, onSwitch.frame.minX - 12 - x)
    titleLabel.frame = NSRect(x: x, y: 11, width: width, height: 17)
    siteLabel.frame = NSRect(x: x, y: 28, width: width, height: 16)
    if let site = siteLabel.toolTip, let font = siteLabel.font {
      siteLabel.stringValue = SiteText(hostOrAddress: site).fitted(width: width, font: font)
    }

    let footerTop = max(M.headerHeight, bounds.height - M.footerHeight)
    scrollView.frame = NSRect(x: 0, y: M.headerHeight, width: bounds.width, height: footerTop - M.headerHeight)
    list.frame = NSRect(x: 0, y: 0, width: bounds.width, height: layoutList(place: true))
    layoutFade()
    hairline.frame = NSRect(x: PopoverMetrics.lineInset, y: footerTop,
                            width: bounds.width - 2 * PopoverMetrics.lineInset, height: 1)
    let footer = NSRect(x: M.inset, y: footerTop + 13, width: bounds.width - 2 * M.inset,
                        height: ControlStyle.normal.height)
    ButtonGroup(extra: [deleteButton]).placeRow(in: footer.offsetBy(dx: -deleteButton.metrics.padding, dy: 0),
                                                at: .leading)
    ButtonGroup(action: doneButton).placeRow(in: footer, at: .trailing)
  }

  /// The middle's height.
  @discardableResult
  private func layoutList(place: Bool) -> CGFloat {
    typealias M = BoostMetrics
    let width = M.panelWidth - 2 * M.inset
    var y: CGFloat = 4
    /// A label's text starts at the margin, not its frame.
    func put(_ view: NSView, height: CGFloat, gap: CGFloat = 0) {
      let x = view is NSTextField ? M.inset - M.labelInset : M.inset
      if place { view.frame = NSRect(x: x, y: y, width: width, height: height) }
      y += height + gap
    }
    put(colorTitle, height: M.label, gap: 10)
    put(colors, height: M.swatch, gap: M.sectionGap + 4)
    put(fontTitle, height: M.label, gap: 8)
    put(fonts, height: M.cellHeight, gap: M.sectionGap)
    if !rows.isEmpty {
      put(hiddenTitle, height: M.label, gap: 4)
      for row in rows { put(row, height: M.hiddenRow) }
      y += 8
    }
    let line = NSRect(x: M.inset, y: y, width: width, height: ControlStyle.normal.height)
    if place {
      ButtonGroup(extra: [hideButton]).placeRow(in: line, at: .leading)
      // Its title ends where Show does.
      ButtonGroup(extra: [codeButton]).placeRow(in: line.offsetBy(dx: codeButton.metrics.padding, dy: 0), at: .trailing)
    }
    y = line.maxY + 12
    if !reloadButton.isHidden {
      let line = NSRect(x: M.inset, y: y, width: width, height: ControlStyle.small.height)
      if place {
        ButtonGroup(extra: [reloadButton]).placeRow(in: line, at: .trailing)
        let x = line.minX - M.labelInset
        reloadLabel.frame = NSRect(x: x, y: line.minY + 4, width: reloadButton.frame.minX - x - 8, height: 16)
      }
      y = line.maxY + 12
    }
    return y
  }

  /// The last `BoostMetrics.fade` points fade out while there is more below.
  private func layoutFade() {
    let visible = scrollView.contentView.bounds
    let hasMore = visible.maxY < list.frame.height - 1
    guard hasMore, visible.height > BoostMetrics.fade else {
      scrollView.layer?.mask = nil
      return
    }
    ArchiveMotion.set {
      let isFlipped = scrollView.layer?.contentsAreFlipped() == true
      fadeMask.frame = scrollView.bounds
      fadeMask.startPoint = CGPoint(x: 0.5, y: isFlipped ? 0 : 1)
      fadeMask.endPoint = CGPoint(x: 0.5, y: isFlipped ? 1 : 0)
      fadeMask.locations = [0, NSNumber(value: Double(1 - BoostMetrics.fade / visible.height)), 1]
      scrollView.layer?.mask = fadeMask
    }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }
}
