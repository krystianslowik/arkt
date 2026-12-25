import AppKit

/// An announcement's popover (design/sidebar-banner): a 280 pt popover beside the banner row with the whole title (14
/// semibold), the body (12.5 pt secondary), one neutral action and a quiet Dismiss. A dialog named "What's new"; a
/// failed save's (#1069) has another name and no buttons. A click on the row opens it and gives it the keyboard; Esc,
/// a click elsewhere, either button, or the notice going away closes it.
@MainActor
final class SidebarBannerPopover: NSObject {
  private(set) var shell: PopoverPanel?
  var panel: DialogWindow? { shell?.panel }
  private(set) var contentView: SidebarBannerPopoverView?
  private var monitor: Any?
  /// Reduce Motion, read when it opens.
  var reduceMotion: @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
  var onAction: (@MainActor () -> Void)?
  var onDismiss: (@MainActor () -> Void)?
  var isShown: Bool { shell != nil }
  private(set) var notice: SidebarNotice?

  isolated deinit {
    if let monitor { NSEvent.removeMonitor(monitor) }
    panel?.parent?.removeChildWindow(panel!)
    panel?.orderOut(nil)
  }

  /// Opens beside `row` (the banner's row view) for `notice`.
  func show(_ notice: SidebarNotice, beside row: NSView, flavor: ThemeFlavor, takesKey: Bool = true) {
    hide()
    guard let parent = row.window else { return }
    self.notice = notice
    let view = SidebarBannerPopoverView(notice: notice, flavor: flavor)
    view.onAction = { [weak self] in self?.hide(); self?.onAction?() }
    view.onDismiss = { [weak self] in self?.hide(); self?.onDismiss?() }
    contentView = view
    view.frame = NSRect(x: 0, y: 0, width: SidebarBannerMetrics.popoverWidth, height: view.preferredHeight)
    let shell = PopoverPanel(content: view, label: notice.popoverName, identifier: AXID.SidebarBanner.popover)
    shell.panel.appearance = SidebarBannerPopoverView.appearance(for: flavor)
    shell.panel.onEscape = { [weak self] in self?.hide(keyboard: true); return true }
    OpenPopover.willOpen(self, in: parent) { [weak self] in self?.hide() }
    self.shell = shell
    let size = view.frame.size
    let place: @MainActor () -> Void = { [weak shell, weak row] in
      guard let shell, let row, let parent = row.window else { return }
      parent.contentView?.layoutSubtreeIfNeeded()
      shell.place(size, at: row.convert(row.bounds, to: nil), in: parent, sides: [.trailing, .above])
    }
    place()
    shell.follow(parent, place: place)
    shell.show(over: parent, takesKey: takesKey, reduceMotion: reduceMotion())
    OpenPopover.didOpen(self, view: shell.body)
    if takesKey { shell.panel.makeFirstResponder(nil) }        // no button shows a ring until Tab moves to it
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
      MainActor.assumeIsolated { self?.mouseDown(in: event.window, at: event.locationInWindow, row: row) }
      return event
    }
  }

  func hide(keyboard: Bool = false) {
    if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
    guard let shell else { return }
    self.shell = nil
    contentView = nil
    notice = nil
    OpenPopover.didClose(self)
    let parent = shell.panel.parent, wasKey = shell.panel.isKeyWindow
    shell.leave(atOnce: keyboard)
    if wasKey { parent?.makeKey() }
  }

  /// A mouse down outside the panel and the row closes it (the row toggles it itself).
  func mouseDown(in window: NSWindow?, at point: NSPoint, row: NSView) {
    guard isShown, window !== panel else { return }
    if window === row.window, row.bounds.contains(row.convert(point, from: nil)) { return }
    hide()
  }
}

/// The popover's content: title, body, a quiet Dismiss and the action.
@MainActor
final class SidebarBannerPopoverView: NSView {
  var onAction: (@MainActor () -> Void)?
  var onDismiss: (@MainActor () -> Void)?
  let titleLabel: NSTextField
  let bodyLabel: NSTextField
  let actionButton: ArchivePillButton?
  let dismissButton = ArchiveLinkButton(style: .secondary, title: "Dismiss")

  init(notice: SidebarNotice, flavor: ThemeFlavor) {
    titleLabel = TokenLabel(wrappingLabelWithString: notice.title)
    bodyLabel = TokenLabel(wrappingLabelWithString: notice.body)
    actionButton = notice.actionTitle.map { ArchivePillButton(style: .neutral, title: $0, metrics: .small) }
    super.init(frame: .zero)
    // The flavor before any subview joins: the pill restyles for it as it is added, before the panel exists or draws,
    // never once in the app's appearance on screen and again in the panel's.
    appearance = Self.appearance(for: flavor)
    titleLabel.font = .systemFont(ofSize: SidebarBannerMetrics.popoverTitleSize, weight: .semibold)
    titleLabel.textColor = ShellTokens.primaryText.resolve(flavor).nsColor()
    bodyLabel.font = .systemFont(ofSize: SidebarBannerMetrics.popoverBodySize)
    bodyLabel.textColor = ShellTokens.secondaryText.resolve(flavor).nsColor()
    bodyLabel.isHidden = notice.body.isEmpty
    for label in [titleLabel, bodyLabel] {
      label.isSelectable = false
      addSubview(label)
    }
    if let actionButton {
      actionButton.setAccessibilityIdentifierWithCell(AXID.SidebarBanner.popoverAction)
      actionButton.target = self
      actionButton.action = #selector(actionPressed(_:))
      addSubview(actionButton)
    }
    dismissButton.setAccessibilityLabelWithCell("Dismiss notice")
    dismissButton.setAccessibilityIdentifierWithCell(AXID.SidebarBanner.popoverDismiss)
    dismissButton.target = self
    dismissButton.action = #selector(dismissPressed(_:))
    if notice.canDismiss { addSubview(dismissButton) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  static func appearance(for flavor: ThemeFlavor) -> NSAppearance? {
    NSAppearance(named: flavor == .dark ? .darkAqua : .aqua)
  }

  override var isFlipped: Bool { true }

  private var labelWidth: CGFloat { SidebarBannerMetrics.popoverWidth - 2 * PopoverMetrics.labelInset }

  private func height(of label: NSTextField) -> CGFloat {
    guard !label.isHidden else { return 0 }
    label.preferredMaxLayoutWidth = labelWidth
    return ceil(label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: labelWidth, height: 10_000)).height ?? 0)
  }

  private var buttonsHeight: CGFloat { actionButton?.intrinsicContentSize.height ?? 24 }
  private var hasButtons: Bool { actionButton != nil || dismissButton.superview != nil }

  /// Padding, title, 4 pt, body, 12 pt, the buttons (if any), padding.
  var preferredHeight: CGFloat {
    let padding = SidebarBannerMetrics.popoverPadding
    let body = height(of: bodyLabel)
    return padding + height(of: titleLabel) + (body > 0 ? 4 + body : 0)
      + (hasButtons ? 12 + buttonsHeight : 0) + padding
  }

  override func layout() {
    super.layout()
    let padding = SidebarBannerMetrics.popoverPadding
    var y = padding
    let titleHeight = height(of: titleLabel)
    titleLabel.frame = NSRect(x: PopoverMetrics.labelInset, y: y, width: labelWidth, height: titleHeight)
    y += titleHeight
    let bodyHeight = height(of: bodyLabel)
    if bodyHeight > 0 {
      y += 4
      bodyLabel.frame = NSRect(x: PopoverMetrics.labelInset, y: y, width: labelWidth, height: bodyHeight)
      y += bodyHeight
    }
    y += 12
    let group = ButtonGroup(cancel: dismissButton.superview == nil ? nil : dismissButton, action: actionButton)
    group.placeRow(in: NSRect(x: padding, y: y, width: bounds.width - 2 * padding, height: buttonsHeight),
                   at: .trailing)
  }

  @objc private func actionPressed(_ sender: Any?) { onAction?() }
  @objc private func dismissPressed(_ sender: Any?) { onDismiss?() }
}
