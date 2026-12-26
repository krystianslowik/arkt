import AppKit
import EngineAPI

/// Sizes of a page prompt (design/page-prompts). A sheet and a card differ only in their padding and the room above
/// their buttons.
@MainActor
struct PagePromptMetrics {
  var padding: CGFloat
  var buttonGap: CGFloat

  static let sheet = PagePromptMetrics(padding: DialogSheetView.inset, buttonGap: DialogSheetView.footerGap)
  static let card = PagePromptMetrics(padding: MessageMetrics.padding, buttonGap: MessageMetrics.buttonGap)

  static let titleGap: CGFloat = 3
  static let sentenceGap: CGFloat = 6
  static let fieldGap: CGFloat = 12
  static let fieldLabelGap: CGFloat = 4
  static let listGap: CGFloat = 12
  static let checkboxGap: CGFloat = 14
  static let secondaryLineHeight: CGFloat = 16
  /// The least that shows between the title and the buttons when the page is too low for all of it.
  static let leastMiddle: CGFloat = 60
}

/// Draws one page prompt: who asks, the title, then sentences, fields, a list and a checkbox, and the buttons. The
/// words are `PagePromptContent`'s and what the user does goes into a `PagePromptDraft`; the host sizes its window from
/// `layoutContent` and passes the answer on. What stands between the title and the buttons scrolls in a low page.
@MainActor
final class PagePromptView: NSView {
  /// What a button does besides answering.
  enum Action: Equatable {
    case showCertificate(ClientCertificate.ID)
    case searchAgain
    case openBluetoothSettings
  }

  let metrics: PagePromptMetrics
  private(set) var draft: PagePromptDraft
  private(set) var content: PagePromptContent
  var onAnswer: (@MainActor (PagePromptAnswer) -> Void)?
  var onAction: (@MainActor (Action) -> Void)?
  /// Nothing answers while this is true: the prompt has only just come into sight.
  var isProtected: @MainActor () -> Bool = { false }

  let topLabel = TokenLabel(wrappingLabelWithString: "")
  let titleLabel = TokenLabel(wrappingLabelWithString: "")
  private(set) var sentenceLabels: [TokenLabel] = []
  let userNameField: PagePromptField?
  let passwordField: PagePromptField?
  private let userNameLabel = TokenLabel(labelWithString: "User name")
  private let passwordLabel = TokenLabel(labelWithString: "Password")
  let list: PagePromptList?
  let checkbox: ImportCheckbox?
  let checkboxLabel = TokenLabel(wrappingLabelWithString: "")
  let leadingButton = ArchiveLinkButton(style: .secondary, title: "", fontSize: ControlStyle.normal.fontSize)
  let cancelButton = ArchivePillButton(style: .neutral, title: "")
  let confirmButton: ArchivePillButton
  private let scroll = NSScrollView()
  private let middle = FlippedView()

  init(draft: PagePromptDraft, content: PagePromptContent, metrics: PagePromptMetrics) {
    self.draft = draft
    self.content = content
    self.metrics = metrics
    let signsIn = draft.signIn != nil
    userNameField = signsIn ? PagePromptField(.userName, label: "User name") : nil
    passwordField = signsIn ? PagePromptField(.password, label: "Password") : nil
    list = switch draft.prompt.request {
    case .certificate, .account, .device: PagePromptList()
    case .signIn, .openApp, .unresponsive, .savePassword, .lowDisk: nil
    }
    checkbox = if case .openApp = draft.prompt.request { ImportCheckbox(style: .sheet(flavor: .light)) } else { nil }
    let style: ArchivePillButton.Style = switch content.confirm?.style {
    case .main: .primary
    case .destructive: .destructive
    case .plain, nil: .neutral
    }
    confirmButton = ArchivePillButton(style: style, title: "")
    super.init(frame: .zero)
    wantsLayer = true
    build()
    show()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }

  private func build() {
    topLabel.font = ShellType.chip.font
    titleLabel.font = ShellType.dialogTitle.font
    checkboxLabel.font = ShellType.body.font
    for label in [topLabel, titleLabel, checkboxLabel, userNameLabel, passwordLabel] {
      label.isSelectable = false
      label.hideFromAccessibility()                   // the prompt's name, the fields and the checkbox say it
    }
    checkboxLabel.passesMouseThrough = true
    addSubview(topLabel)
    addSubview(titleLabel)

    scroll.documentView = middle
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.scrollerStyle = .overlay
    scroll.borderType = .noBorder
    addSubview(scroll)
    if let userNameField, let passwordField {
      for label in [userNameLabel, passwordLabel] {
        label.font = ShellType.caption.font
        middle.addSubview(label)
      }
      userNameField.onEdit = { [weak self] text in self?.edit { $0.setUserName(text) } }
      passwordField.onEdit = { [weak self] text in self?.edit { $0.setPassword(text) } }
      middle.addSubview(userNameField)
      middle.addSubview(passwordField)
    }
    if let list {
      list.onChoose = { [weak self] row in
        guard let self, !isProtected() else { return }
        edit { $0.choose(row) }
      }
      middle.addSubview(list)
    }
    if let checkbox {
      checkbox.set(isOn: draft.remembers, isEnabled: true, animated: false)
      checkbox.onToggle = { [weak self] isOn in self?.draft.remembers = isOn }
      checkbox.setAccessibilityIdentifier(AXID.Dialog.checkbox)
      middle.addSubview(checkbox)
      middle.addSubview(checkboxLabel)
    }
    for (button, action, id) in [(leadingButton, #selector(leadingPressed(_:)), AXID.PagePrompt.leading),
                                 (cancelButton, #selector(cancelPressed(_:)), AXID.Dialog.cancel),
                                 (confirmButton, #selector(confirmPressed(_:)), AXID.Dialog.primary)] {
      button.target = self
      button.action = action
      button.setAccessibilityIdentifierWithCell(id)
      addSubview(button)
    }
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityIdentifier(AXID.PagePrompt.root)
  }

  // MARK: Content

  /// The prompt's values changed, or it got other words.
  func update(_ prompt: PagePrompt, content: PagePromptContent) {
    draft.update(prompt)
    self.content = content
    show()
  }

  private func edit(_ change: (inout PagePromptDraft) -> Void) {
    change(&draft)
    showDraft()
  }

  private func show() {
    topLabel.stringValue = content.topLine
    titleLabel.stringValue = content.title
    for label in sentenceLabels { label.removeFromSuperview() }
    sentenceLabels = content.sentences.map { _ in
      let label = TokenLabel(wrappingLabelWithString: "")
      label.isSelectable = false
      middle.addSubview(label)
      return label
    }
    checkboxLabel.stringValue = content.checkbox ?? ""
    checkboxLabel.isHidden = content.checkbox == nil
    checkbox?.isHidden = content.checkbox == nil
    checkbox?.setAccessibilityLabel(content.checkbox)
    checkbox?.set(isOn: draft.remembers, isEnabled: true, animated: false)
    for (button, title) in [(leadingButton, content.leading), (cancelButton, content.cancel),
                            (confirmButton, content.confirm?.title)] {
      button.isHidden = title == nil
      button.title = title ?? ""
      button.setAccessibilityLabelWithCell(title)
    }
    confirmButton.hasDestructiveAction = content.confirm?.style == .destructive
    // Return belongs to a main button only: elsewhere a page could gain from a quick one.
    confirmButton.keyEquivalent = content.confirm?.style == .main ? "\r" : ""
    setAccessibilityLabel(content.spokenName)
    setAccessibilityHelp(content.sentences.map(\.text).joined(separator: " "))
    showDraft()
    restyle()
    needsLayout = true
  }

  /// The controls as the draft stands now.
  private func showDraft() {
    if let signIn = draft.signIn {
      userNameField?.show(signIn.userName)
      passwordField?.showsSavedDots = signIn.showsSavedPassword
      if case .typed(let text) = signIn.password { passwordField?.show(text) } else { passwordField?.show("") }
    }
    list?.show(content.rows, chosen: draft.chosen, symbol: symbol, empty: content.emptyList)
    confirmButton.isEnabled = draft.confirmation != nil
    if case .certificate = draft.prompt.request { leadingButton.isEnabled = draft.chosen != nil }
    linkKeyViews()
  }

  private var symbol: String {
    switch draft.prompt.request {
    case .certificate: "checkmark.seal"
    case .account: "person"
    case .device(let device):
      switch device.kind {
      case .usb, .serial: "cable.connector"
      case .hid: "keyboard"
      case .bluetooth: "dot.radiowaves.left.and.right"
      }
    case .signIn, .openApp, .unresponsive, .savePassword, .lowDisk: "questionmark"
    }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    restyle()
  }

  private func restyle() {
    let flavor = archiveFlavor
    let primary = ShellTokens.primaryText.resolve(flavor).nsColor()
    let secondary = ShellTokens.secondaryText.resolve(flavor).nsColor()
    for label in [topLabel, titleLabel, checkboxLabel] { label.textColor = primary }
    for label in [userNameLabel, passwordLabel] { label.textColor = secondary }
    for (label, sentence) in zip(sentenceLabels, content.sentences) {
      let paragraph = NSMutableParagraphStyle()
      let line = sentence.style == .secondary ? PagePromptMetrics.secondaryLineHeight : DialogSheetView.bodyLineHeight
      paragraph.minimumLineHeight = line
      paragraph.maximumLineHeight = line
      let color = switch sentence.style {
      case .normal: primary
      case .secondary: secondary
      case .alert: AlertTokens.destructiveText.resolve(flavor).nsColor()
      }
      label.attributedStringValue = NSAttributedString(string: sentence.text, attributes: [
        .font: (sentence.style == .secondary ? ShellType.caption : ShellType.body).font,
        .paragraphStyle: paragraph, .foregroundColor: color,
      ])
    }
    checkbox?.apply(style: .sheet(flavor: flavor))
  }

  /// Takes the password out of the sheet: it closes, or its page moves away.
  func clearPassword() {
    draft.clearPassword()
    passwordField?.clear()
  }

  // MARK: Layout

  private var buttons: ButtonGroup { ButtonGroup(cancel: cancelButton, action: confirmButton) }
  private var stack: ButtonGroup { ButtonGroup(extra: [leadingButton], cancel: cancelButton, action: confirmButton) }

  private func stacks(in room: CGFloat) -> Bool {
    let leading = leadingButton.isHidden ? 0
      : ButtonGroup.width(of: leadingButton) - leadingButton.textInset + ControlStyle.gap
    return buttons.rowWidth + leading > room
  }

  /// Lays the prompt out for `width` in at most `maxHeight` and returns the height it takes.
  func layoutContent(width: CGFloat, maxHeight: CGFloat = .infinity) -> CGFloat {
    let side = metrics.padding, room = max(0, width - 2 * side)
    var y = place(topLabel, x: side, y: side, width: room)
    y = place(titleLabel, x: side, y: y + PagePromptMetrics.titleGap, width: room)

    let content = layoutMiddle(width: width, side: side, room: room)
    let isStacked = stacks(in: room)
    let footer = isStacked ? stack.stackHeight : ControlStyle.normal.height
    // The room below the middle belongs to it as far as a focus ring reaches, so no ring is cut.
    let reach = content > 0 ? ControlStyle.ringGap + ControlStyle.ringWidth : 0
    let below = metrics.buttonGap - reach + footer + side
    let shown = min(content + reach, max(PagePromptMetrics.leastMiddle, maxHeight - y - below))
    middle.frame = NSRect(x: 0, y: 0, width: width, height: content + reach)
    scroll.frame = NSRect(x: 0, y: y, width: width, height: content > 0 ? shown : 0)
    y += content > 0 ? shown : 0
    y += metrics.buttonGap - reach
    if isStacked {
      stack.placeStack(in: NSRect(x: side, y: y, width: room, height: footer))
    } else {
      let line = NSRect(x: side, y: y, width: room, height: footer)
      buttons.placeRow(in: line, at: .trailing)
      // A quiet button: its text stands at the margin, not its edge.
      ButtonGroup(extra: [leadingButton]).placeRow(in: line.insetBy(dx: -leadingButton.textInset, dy: 0), at: .leading)
    }
    linkKeyViews()
    return y + footer + side
  }

  /// What stands between the title and the buttons, from the top of its own view; returns its height, 0 for none.
  private func layoutMiddle(width: CGFloat, side: CGFloat, room: CGFloat) -> CGFloat {
    var y: CGFloat = 0
    let pairs = zip(sentenceLabels, content.sentences)
    // With a list, what is said about the choice stands after it, directly before the buttons.
    let after = list != nil
    if !after {
      for (label, _) in pairs { y = place(label, x: side, y: y + PagePromptMetrics.sentenceGap, width: room) }
    }
    for (label, field) in [(userNameLabel, userNameField), (passwordLabel, passwordField)] {
      guard let field else { continue }
      y = place(label, x: side, y: y + PagePromptMetrics.fieldGap, width: room) + PagePromptMetrics.fieldLabelGap
      field.frame = NSRect(x: side, y: y, width: room, height: PagePromptField.height)
      y = field.frame.maxY
    }
    if let list {
      list.frame = NSRect(x: side, y: y + PagePromptMetrics.listGap, width: room, height: list.fittingHeight)
      y = list.frame.maxY
    }
    if after {
      for (label, _) in pairs { y = place(label, x: side, y: y + PagePromptMetrics.listGap, width: room) }
    }
    if let checkbox, !checkbox.isHidden { y = placeCheckbox(checkbox, x: side, y: y, width: room) }
    return y
  }

  private func placeCheckbox(_ checkbox: ImportCheckbox, x: CGFloat, y: CGFloat, width: CGFloat) -> CGFloat {
    let box = ImportCheckbox.side, lead = box + DialogSheetView.checkboxTitleGap
    let mirrored = userInterfaceLayoutDirection == .rightToLeft
    let top = y + PagePromptMetrics.checkboxGap
    let bottom = place(checkboxLabel, x: mirrored ? x : x + lead, y: top, width: max(0, width - lead))
    let line = min(checkboxLabel.frame.height, ceil(ShellType.body.font.boundingRectForFont.height))
    checkbox.frame = NSRect(x: mirrored ? x + width - box : x, y: top + max(0, ((line - box) / 2).rounded()),
                            width: box, height: box)
    checkbox.clickArea = middle.convert(checkbox.frame.union(checkboxLabel.frame), to: checkbox)
    return max(bottom, checkbox.frame.maxY)
  }

  /// The text, not the label around it, fills `x` to `x + width`.
  private func place(_ label: NSTextField, x: CGFloat, y: CGFloat, width: CGFloat) -> CGFloat {
    let inset = DialogSheetView.labelTextInset
    let width = width + 2 * inset
    let height = ceil(label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 10_000)).height ?? 0)
    label.frame = NSRect(x: x - inset, y: y, width: width, height: height)
    return y + height
  }

  // MARK: Pointer and keyboard

  /// While the prompt is protected a click on it goes nowhere, not even to a row or the checkbox. The checkbox's title
  /// belongs to the checkbox.
  override func hitTest(_ point: NSPoint) -> NSView? {
    guard let hit = super.hitTest(point) else { return nil }
    if isProtected() { return self }
    if let checkbox, !checkbox.isHidden, scroll.frame.contains(convert(point, from: superview)),
       checkbox.takesClick(at: checkbox.convert(point, from: superview)) { return checkbox }
    return hit
  }

  override func mouseDown(with event: NSEvent) {}

  /// Tab goes through what one sees, top to bottom, then through the buttons in their order.
  private func linkKeyViews() {
    var loop: [NSView] = [userNameField?.field, passwordField?.field].compactMap { $0 } + (list?.rows ?? [])
    if let checkbox, !checkbox.isHidden { loop.append(checkbox) }
    loop += isStacked ? stack.stack : ButtonGroup(extra: [leadingButton], cancel: cancelButton,
                                                  action: confirmButton).row
    for (index, view) in loop.enumerated() { view.nextKeyView = loop[(index + 1) % loop.count] }
  }

  private var isStacked: Bool { stacks(in: max(0, bounds.width - 2 * metrics.padding)) }

  /// The first empty field, else the first row, else the main button, else the one that changes nothing.
  var initialFocus: NSView {
    if let userNameField, let passwordField {
      return userNameField.field.stringValue.isEmpty ? userNameField.field : passwordField.field
    }
    if let row = list?.rows.first { return row }
    return content.confirm?.style == .main || cancelButton.isHidden ? confirmButton : cancelButton
  }

  // MARK: Answers

  @objc private func confirmPressed(_ sender: Any?) {
    guard !isProtected(), let answer = draft.confirmation else { return }
    onAnswer?(answer)
  }

  @objc private func cancelPressed(_ sender: Any?) {
    if !isProtected() { onAnswer?(.dismiss) }
  }

  @objc private func leadingPressed(_ sender: Any?) {
    guard !isProtected() else { return }
    switch draft.prompt.request {
    case .certificate: if let chosen = draft.chosen { onAction?(.showCertificate(chosen)) }
    case .savePassword: onAnswer?(.neverSavePassword)
    case .device(let device): onAction?(device.state == .bluetoothOff ? .openBluetoothSettings : .searchAgain)
    case .signIn, .openApp, .unresponsive, .account, .lowDisk: break
    }
  }
}
