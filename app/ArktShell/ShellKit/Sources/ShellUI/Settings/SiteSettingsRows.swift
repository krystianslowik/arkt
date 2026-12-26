import AppKit
import EngineAPI

// The parts of a site's row in Settings (#629, `design/site-settings`): the arrow at its end, what it shows when it is
// open, and the line in place of the rows when there are none.

/// The arrow at the end of a site's row: down closed, up open. The row's button says the state; clicks go to it.
@MainActor
final class SiteDisclosureView: NSView {
  private static let box: CGFloat = 12
  private let symbol: String

  init(open: Bool) {
    symbol = open ? "chevron.up" : "chevron.down"
    super.init(frame: NSRect(x: 0, y: 0, width: Self.box, height: Self.box))
    setAccessibilityElement(false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var intrinsicContentSize: NSSize { NSSize(width: Self.box, height: Self.box) }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func draw(_ dirtyRect: NSRect) {
    SymbolImageCache.shared.symbol(symbol, box: Self.box, weight: .medium,
                                   color: ShellTokens.controlIcon.resolve(archiveFlavor),
                                   scale: window?.backingScaleFactor ?? 2)
      .draw(in: bounds)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }
}

/// An open site's permissions, each with its pop-up, and Reset Site...
@MainActor
final class SiteDetailsView: SettingsBlockView {
  let rows: [SitePermissionSettingRow]
  /// For what the site keeps and the list has no row for.
  let othersRow: SettingsRowView?
  /// Under the button: a page that is open may still work with the old settings.
  let reloadLabel = settingsLabel("Open pages may need a reload.", size: 12, wraps: false)
  let resetButton = ArchivePillButton(style: .neutral, title: "Reset Site...", metrics: ControlStyle.small)
  /// Beside the button when a reset left the site on the list.
  let keptLabel = settingsLabel(SiteDetailsView.keptText, size: 12, wraps: false)
  static let keptText = "A wider setting still applies, such as one for the whole domain."
  var onChoose: (@MainActor (SitePermissionKind, PermissionSetting) -> Void)?
  var onReset: (@MainActor () -> Void)?

  private static let resetAbove: CGFloat = 8
  private static let reloadAbove: CGFloat = 8
  private static let bottom: CGFloat = 12
  /// Under the site's name: the row's leading padding, its 20 pt tile and 12 to the text.
  static let textX: CGFloat = SettingsMetrics.rowPaddingLeading + 20 + 12

  init(site: SiteSettingsModel.Site) {
    rows = site.permissions.map { SitePermissionSettingRow($0, site: site.name) }
    othersRow = site.hasOtherPermissions
      ? SettingsRowView(label: "Other permissions",
                        caption: "This site has permissions that Arkt can't show here yet. Reset Site removes them.",
                        hoverable: false)
      : nil
    super.init(frame: .zero)
    rows.forEach(addSubview)
    if let othersRow { addSubview(othersRow) }
    for row in rows { row.onChoose = { [weak self] kind, setting in self?.onChoose?(kind, setting) } }
    resetButton.target = self
    resetButton.action = #selector(resetPressed(_:))
    resetButton.setAccessibilityLabelWithCell("Reset Site")
    resetButton.setAccessibilityHelpWithCell("Puts the settings of \(site.name) back to their defaults")
    resetButton.setAccessibilityIdentifierWithCell(SiteSettingsView.identifier("reset"))
    addSubview(resetButton)
    addSubview(keptLabel)
    addSubview(reloadLabel)
    restyle()
    show(site)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  /// The same permissions with other settings.
  func show(_ site: SiteSettingsModel.Site) {
    for (row, permission) in zip(rows, site.permissions) { row.show(permission.setting) }
    resetButton.isEnabled = site.canReset
    keptLabel.isHidden = !site.isKept
  }

  private func restyle() {
    for label in [keptLabel, reloadLabel] {
      label.textColor = ShellTokens.secondaryText.resolve(archiveFlavor).nsColor()
    }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    restyle()
  }

  @objc private func resetPressed(_ sender: Any?) { onReset?() }

  override func fittingHeight(width: CGFloat) -> CGFloat {
    CGFloat(rows.count) * SitePermissionSettingRow.lineHeight + othersHeight(width: width) + Self.resetAbove
      + resetButton.intrinsicContentSize.height + Self.reloadAbove + ceil(reloadLabel.intrinsicContentSize.height)
      + Self.bottom
  }

  /// The row pads its own text, so it starts that much before the permissions' symbols.
  private static let othersX = textX - SettingsMetrics.rowPaddingLeading

  private func othersHeight(width: CGFloat) -> CGFloat {
    othersRow?.fittingHeight(width: width - Self.othersX) ?? 0
  }

  override func layout() {
    super.layout()
    let line = SitePermissionSettingRow.lineHeight
    for (index, row) in rows.enumerated() {
      row.frame = NSRect(x: 0, y: CGFloat(index) * line, width: bounds.width, height: line)
    }
    let others = othersHeight(width: bounds.width), end = CGFloat(rows.count) * line
    othersRow?.frame = NSRect(x: Self.othersX, y: end, width: bounds.width - Self.othersX, height: others)
    let size = resetButton.intrinsicContentSize
    resetButton.frame = NSRect(x: Self.textX, y: end + others + Self.resetAbove, width: size.width,
                               height: size.height)
    let x = resetButton.frame.maxX + 12, height = ceil(keptLabel.intrinsicContentSize.height)
    keptLabel.frame = NSRect(x: x, y: resetButton.frame.midY - height / 2,
                             width: max(0, bounds.width - SettingsMetrics.rowPaddingTrailing - x), height: height)
    reloadLabel.frame = NSRect(x: Self.textX, y: resetButton.frame.maxY + Self.reloadAbove,
                               width: max(0, bounds.width - SettingsMetrics.rowPaddingTrailing - Self.textX),
                               height: ceil(reloadLabel.intrinsicContentSize.height))
  }
}

/// One permission of the open site: its symbol, the engine's name for it and what the site may do.
@MainActor
final class SitePermissionSettingRow: NSView {
  static let lineHeight: CGFloat = 34
  private static let glyphBox: CGFloat = 16
  private static let glyphGap: CGFloat = 10

  let kind: SitePermissionKind
  private let symbol: String
  private let title: NSTextField
  let popUp: SettingsPopUpButton
  var onChoose: (@MainActor (SitePermissionKind, PermissionSetting) -> Void)?

  init(_ permission: SitePermission, site: String) {
    kind = permission.kind
    symbol = PageInfoModel.symbol(for: permission.kind)
    title = settingsLabel(permission.title, size: 13, wraps: false)
    popUp = SettingsPopUpButton(items: permission.options.map(PageInfoModel.title(of:)),
                                selected: PageInfoModel.title(of: permission.setting), size: ControlStyle.small)
    super.init(frame: .zero)
    popUp.setAccessibilityLabelWithCell("\(permission.title) for \(site)")
    popUp.setAccessibilityIdentifierWithCell(SiteSettingsView.identifier("permission.\(permission.kind.rawValue)"))
    title.hideFromAccessibility()              // the pop-up says it
    addSubview(title)
    addSubview(popUp)
    let options = permission.options
    popUp.onChange = { [weak self] chosen in
      guard let self, let setting = options.first(where: { PageInfoModel.title(of: $0) == chosen }) else { return }
      self.needsLayout = true
      self.onChoose?(self.kind, setting)
    }
    restyle()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }

  func show(_ setting: PermissionSetting) {
    if popUp.show(PageInfoModel.title(of: setting)) { needsLayout = true }
  }

  override func layout() {
    super.layout()
    let size = popUp.intrinsicContentSize
    popUp.frame = NSRect(x: bounds.width - SettingsMetrics.rowPaddingTrailing - size.width,
                         y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
    let x = SiteDetailsView.textX + Self.glyphBox + Self.glyphGap
    let height = ceil(title.intrinsicContentSize.height)
    title.frame = NSRect(x: x, y: ((bounds.height - height) / 2).rounded(),
                         width: max(0, popUp.frame.minX - SettingsMetrics.rowGapToControl - x), height: height)
  }

  override func draw(_ dirtyRect: NSRect) {
    let box = Self.glyphBox
    SymbolImageCache.shared.symbol(symbol, box: box, color: ShellTokens.controlIcon.resolve(archiveFlavor),
                                   scale: window?.backingScaleFactor ?? 2)
      .draw(in: NSRect(x: SiteDetailsView.textX, y: ((bounds.height - box) / 2).rounded(), width: box, height: box),
            from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
  }

  private func restyle() {
    title.textColor = ShellTokens.primaryText.resolve(archiveFlavor).nsColor()
    needsDisplay = true
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    restyle()
  }
}

/// One centered line in place of the rows: no site has its own settings, or none matches.
@MainActor
final class SiteSettingsNoteView: SettingsBlockView {
  private static let above: CGFloat = 22
  private static let side: CGFloat = 12
  private let label: NSTextField

  init(_ text: String) {
    label = settingsLabel(text, size: 13)
    super.init(frame: .zero)
    label.alignment = .center
    addSubview(label)
    restyle()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override func fittingHeight(width: CGFloat) -> CGFloat {
    Self.above * 2 + settingsTextHeight(label, width: width - Self.side * 2)
  }

  override func layout() {
    super.layout()
    label.frame = bounds.insetBy(dx: Self.side, dy: Self.above)
  }

  private func restyle() { label.textColor = ShellTokens.secondaryText.resolve(archiveFlavor).nsColor() }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    restyle()
  }
}
