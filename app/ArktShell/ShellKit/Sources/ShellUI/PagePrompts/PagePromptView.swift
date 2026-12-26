import AppKit
import EngineAPI

/// Sizes of a page prompt (design/page-prompts). A sheet and a card differ only in their padding and the room above
/// their buttons.
@MainActor
struct PagePromptMetrics {
  var padding: CGFloat
  var buttonGap: CGFloat
  var isCard = false

  static let sheet = PagePromptMetrics(padding: DialogSheetView.inset, buttonGap: DialogSheetView.footerGap)
  static let card = PagePromptMetrics(padding: MessageMetrics.padding, buttonGap: MessageMetrics.buttonGap,
                                     isCard: true)

  static let titleGap: CGFloat = 3
  static let sentenceGap: CGFloat = 6
  static let fieldGap: CGFloat = 12
  static let fieldLabelGap: CGFloat = 4
  static let listGap: CGFloat = 12
  static let checkboxGap: CGFloat = 14
  static let secondaryLineHeight: CGFloat = 16
  /// The least that shows between the title and the buttons when the page is too low for all of it.
  static let leastMiddle: CGFloat = 60
  /// The bottom of the scrolling part that fades out while there is more below.
  static let fade: CGFloat = PageInfoMetrics.fade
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
    case openBluetoothPrivacySettings
    /// A page the site names, in a new tab.
    case openLink(URL)
    /// The card about what macOS blocks.
    case openSystemSettings
  }

  let metrics: PagePromptMetrics
  /// Nil for a card of Arkt's own: macOS blocks what the user allowed.
  private(set) var draft: PagePromptDraft?
  private(set) var content: PagePromptContent
  var onAnswer: (@MainActor (PagePromptAnswer) -> Void)?
  var onAction: (@MainActor (Action) -> Void)?
  /// While this is true only what dismisses the prompt works: something changed, or what covered it went away.
  var isProtected: @MainActor () -> Bool = { false }
  /// Nothing at all works while this is true: the prompt has only just come into sight.
  var isAppearing: @MainActor () -> Bool = { false }

  let topLabel = TokenLabel(wrappingLabelWithString: "")
  let titleLabel = TokenLabel(wrappingLabelWithString: "")
  private(set) var sentenceLabels: [TokenLabel] = []
  let userNameField: PagePromptField?
  let passwordField: PagePromptField?
  private let userNameLabel = TokenLabel(labelWithString: "User name")
  private let passwordLabel = TokenLabel(labelWithString: "Password")
  let countField = CardFooter.makeCount()
  /// The corner's close button of a card without a Cancel.
  let closeButton = ShellIconButton(symbol: "xmark", label: "Close", size: ControlStyle.small)
  let list: PagePromptList?
  /// The sentence with links; hidden without one.
  let linkText = PagePromptLinkText()
  let checkbox: ImportCheckbox?
  let checkboxLabel = TokenLabel(wrappingLabelWithString: "")
  let leadingButton = ArchiveLinkButton(style: .secondary, title: "", fontSize: ControlStyle.normal.fontSize)
  let cancelButton = ArchivePillButton(style: .neutral, title: "")
  let confirmButton: ArchivePillButton
  let scroll = NSScrollView()
  private let fadeMask = CAGradientLayer()
  private let middle = FlippedView()

  init(draft: PagePromptDraft?, content: PagePromptContent, metrics: PagePromptMetrics) {
    self.draft = draft
    self.content = content
    self.metrics = metrics
    switch draft?.prompt.request {
    case .signIn:
      userNameField = PagePromptField(.userName, label: "User name")
      passwordField = PagePromptField(.password, label: "Password")
    case .savePassword:
      userNameField = PagePromptField(.userName, label: "User name", placeholder: "No user name")
      passwordField = PagePromptField(.password, label: "Password", isFixed: true)
    default: (userNameField, passwordField) = (nil, nil)
    }
    list = switch draft?.prompt.request {
    case .certificate, .account, .device: PagePromptList()
    case .signIn, .openApp, .unresponsive, .savePassword, .lowDisk, nil: nil
    }
    checkbox = if case .openApp = draft?.prompt.request { ImportCheckbox(style: .sheet(flavor: .light)) } else { nil }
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
    scroll.wantsLayer = true
    fadeMask.colors = [NSColor.clear.cgColor, NSColor.black.cgColor, NSColor.black.cgColor]
    // From the bottom edge up: a scroll view is flipped, and so is its layer once it is in a window.
    fadeMask.startPoint = CGPoint(x: 0.5, y: 1)
    fadeMask.endPoint = CGPoint(x: 0.5, y: 0)
    scroll.contentView.postsBoundsChangedNotifications = true
    NotificationCenter.default.addObserver(self, selector: #selector(didScroll(_:)),
                                           name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    addSubview(scroll)
    if let userNameField, let passwordField {
      for label in [userNameLabel, passwordLabel] {
        label.font = ShellType.caption.font
        middle.addSubview(label)
      }
      if metrics.isCard {
        userNameField.editButton.isHidden = false
        userNameField.onLeave = { [weak self] step in self?.leaveUserName(step) }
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
    linkText.onOpen = { [weak self] url in
      guard let self, !isProtected() else { return }
      onAction?(.openLink(url))
    }
    middle.addSubview(linkText)
    if let checkbox {
      checkbox.onToggle = { [weak self] isOn in self?.edit { $0.remembers = isOn } }
      checkbox.setAccessibilityIdentifier(AXID.Dialog.checkbox)
      middle.addSubview(checkbox)
      middle.addSubview(checkboxLabel)
    }
    for (button, action, id) in [(leadingButton, #selector(leadingPressed(_:)), AXID.PagePrompt.leading),
                                 (cancelButton, #selector(cancelPressed(_:)), AXID.Dialog.cancel),
                                 (confirmButton, #selector(confirmPressed(_:)), AXID.Dialog.primary),
                                 (closeButton, #selector(cancelPressed(_:)), AXID.PagePrompt.close)]
      as [(NSButton, Selector, String)] {
      button.target = self
      button.action = action
      button.setAccessibilityIdentifierWithCell(id)
      addSubview(button)
    }
    addSubview(countField)
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityIdentifier(AXID.PagePrompt.root)
  }

  // MARK: Content

  /// The prompt's values changed, or it got other words.
  func update(_ prompt: PagePrompt, content: PagePromptContent) {
    draft?.update(prompt)
    self.content = content
    show()
  }

  private var plainSentences: [PagePromptContent.Sentence] { content.sentences.filter(\.links.isEmpty) }
  /// Only what an account shares has links, and it is the only sentence there.
  private var linkedSentence: PagePromptContent.Sentence? { content.sentences.first { !$0.links.isEmpty } }

  private func edit(_ change: (inout PagePromptDraft) -> Void) {
    guard var changed = draft else { return }
    change(&changed)
    draft = changed
    showDraft()
  }

  private func show() {
    topLabel.stringValue = content.topLine
    titleLabel.stringValue = content.title
    for label in sentenceLabels { label.removeFromSuperview() }
    sentenceLabels = plainSentences.map { _ in
      let label = TokenLabel(wrappingLabelWithString: "")
      label.isSelectable = false
      middle.addSubview(label)
      return label
    }
    linkText.isHidden = linkedSentence == nil
    checkboxLabel.stringValue = content.checkbox ?? ""
    checkboxLabel.isHidden = content.checkbox == nil
    checkbox?.isHidden = content.checkbox == nil
    checkbox?.setAccessibilityLabel(content.checkbox)
    closeButton.isHidden = !metrics.isCard || content.cancel != nil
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
    if let signIn = draft?.signIn {
      userNameField?.show(signIn.userName)
      passwordField?.showsSavedDots = signIn.showsSavedPassword
      if case .typed(let text) = signIn.password { passwordField?.show(text) } else { passwordField?.show("") }
    }
    if let draft, case .savePassword(let password) = draft.prompt.request {
      userNameField?.show(draft.savedUserName)
      userNameField?.names = password.userNames
      passwordField?.showsSavedDots = true
      passwordLabel.stringValue = password.isUpdate ? "New password" : "Password"
    }
    checkbox?.set(isOn: draft?.remembers ?? false, isEnabled: true, animated: false)
    list?.show(content.rows, chosen: draft?.chosen, symbol: symbol, empty: content.emptyList,
               detail: content.emptyDetail, stops: content.needsSettings)
    confirmButton.isEnabled = settings != nil || draft?.confirmation != nil
    if case .certificate = draft?.prompt.request { leadingButton.isEnabled = draft?.chosen != nil }
    linkKeyViews()
  }

  private var symbol: String {
    switch draft?.prompt.request {
    case .certificate: "checkmark.seal"
    case .account: "person"
    case .device(let device):
      switch device.kind {
      case .usb, .serial: "cable.connector"
      case .hid: "keyboard"
      case .bluetooth: "dot.radiowaves.left.and.right"
      }
    case .signIn, .openApp, .unresponsive, .savePassword, .lowDisk, nil: "questionmark"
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
    func attributes(_ sentence: PagePromptContent.Sentence) -> [NSAttributedString.Key: Any] {
      let paragraph = NSMutableParagraphStyle()
      let line = sentence.style == .secondary ? PagePromptMetrics.secondaryLineHeight : DialogSheetView.bodyLineHeight
      paragraph.minimumLineHeight = line
      paragraph.maximumLineHeight = line
      let color = switch sentence.style {
      case .normal: primary
      case .secondary: secondary
      case .alert: AlertTokens.destructiveText.resolve(flavor).nsColor()
      }
      return [.font: (sentence.style == .secondary ? ShellType.caption : ShellType.body).font,
              .paragraphStyle: paragraph, .foregroundColor: color]
    }
    for (label, sentence) in zip(sentenceLabels, plainSentences) {
      label.attributedStringValue = NSAttributedString(string: sentence.text, attributes: attributes(sentence))
    }
    if let linkedSentence { linkText.show(linkedSentence, attributes: attributes(linkedSentence)) }
    checkbox?.apply(style: .sheet(flavor: flavor))
    countField.textColor = secondary
  }

  /// Takes the password out of the sheet: it closes, or its page moves away.
  func clearPassword() {
    draft?.clearPassword()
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
    let mirrored = userInterfaceLayoutDirection == .rightToLeft
    var head = room, headX = side
    if !closeButton.isHidden {
      let box = closeButton.size.height, inset = MessageMetrics.closeInset
      closeButton.frame = NSRect(x: mirrored ? inset : width - inset - box, y: inset, width: box, height: box)
      let taken = max(0, inset + box + ControlStyle.gap - side)
      head -= taken
      if mirrored { headX += taken }
    }
    var y = place(topLabel, x: headX, y: side, width: head)
    y = place(titleLabel, x: headX, y: y + PagePromptMetrics.titleGap, width: head)

    let content = layoutMiddle(width: width, side: side, room: room)
    let isStacked = stacks(in: room)
    let hasButtons = !stack.row.isEmpty
    // The count stands before the buttons, or below them where they need the room.
    let countSize = NSSize(width: ceil(countField.intrinsicContentSize.width), height: MessageMetrics.countHeight)
    let countIsBelow = !countField.isHidden && hasButtons
      && (isStacked || !leadingButton.isHidden || buttons.rowWidth + ControlStyle.gap + countSize.width > room)
    let countRoom = countIsBelow ? MessageMetrics.countGap + countSize.height : 0
    let line = isStacked ? stack.stackHeight : hasButtons ? ControlStyle.normal.height : countSize.height
    let hasFooter = hasButtons || !countField.isHidden
    let footer = hasFooter ? line + countRoom : 0
    let buttonGap = hasFooter ? metrics.buttonGap : 0
    // The room below the middle belongs to it as far as a focus ring reaches, so no ring is cut.
    let reach = content > 0 && hasFooter ? ControlStyle.ringGap + ControlStyle.ringWidth : 0
    let below = buttonGap - reach + footer + side
    let shown = min(content + reach, max(PagePromptMetrics.leastMiddle, maxHeight - y - below))
    let shrinks = shown < scroll.frame.height
    middle.frame = NSRect(x: 0, y: 0, width: width, height: content + reach)
    scroll.frame = NSRect(x: 0, y: y, width: width, height: content > 0 ? shown : 0)
    updateFade()
    if shrinks { keyboardView?.scrollAboveFade() }
    y += content > 0 ? shown : 0
    y += buttonGap - reach
    countField.frame = NSRect(x: mirrored ? side + room - countSize.width : side,
                              y: countIsBelow ? y + footer - countSize.height : y + (line - countSize.height) / 2,
                              width: countSize.width, height: countSize.height)
    if isStacked {
      stack.placeStack(in: NSRect(x: side, y: y, width: room, height: line))
    } else {
      let line = NSRect(x: side, y: y, width: room, height: line)
      buttons.placeRow(in: line, at: .trailing)
      // A quiet button: its text stands at the margin, not its edge.
      ButtonGroup(extra: [leadingButton]).placeRow(in: line.insetBy(dx: -leadingButton.textInset, dy: 0), at: .leading)
    }
    linkKeyViews()
    return y + footer + side
  }

  /// What has the keyboard in the scrolling part; for a field that is edited, its box and not its editor.
  private var keyboardView: NSView? {
    guard let view = window?.firstResponder as? NSView, view.isDescendant(of: middle) else { return nil }
    return [userNameField, passwordField].compactMap { $0 }.first { view.isDescendant(of: $0) } ?? view
  }

  @objc private func didScroll(_ note: Notification) { updateFade() }

  /// Fades the bottom of the scrolling part out while there is more below, so no line looks cut in half.
  private func updateFade() {
    let height = scroll.bounds.height
    guard height > 0, middle.frame.maxY > scroll.documentVisibleRect.maxY + 0.5 else {
      scroll.layer?.mask = nil
      return
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    fadeMask.frame = scroll.bounds
    fadeMask.locations = [0, NSNumber(value: Double(PagePromptMetrics.fade / height)), 1]
    scroll.layer?.mask = fadeMask
    CATransaction.commit()
  }

  /// What stands between the title and the buttons, from the top of its own view; returns its height, 0 for none.
  private func layoutMiddle(width: CGFloat, side: CGFloat, room: CGFloat) -> CGFloat {
    var y: CGFloat = 0
    let labels = sentenceLabels
    // With a list, what is said about the choice stands after it, directly before the buttons.
    let after = list != nil
    if !after {
      for label in labels { y = place(label, x: side, y: y + PagePromptMetrics.sentenceGap, width: room) }
    }
    for (label, field) in [(userNameLabel, userNameField), (passwordLabel, passwordField)] {
      guard let field else { continue }
      y = place(label, x: side, y: y + PagePromptMetrics.fieldGap, width: room) + PagePromptMetrics.fieldLabelGap
      field.frame = NSRect(x: side, y: y, width: room, height: PagePromptField.height)
      y = field.frame.maxY
    }
    if let list {
      list.frame = NSRect(x: side, y: y + PagePromptMetrics.listGap, width: room,
                          height: list.fittingHeight(width: room))
      y = list.frame.maxY
    }
    if after {
      for label in labels { y = place(label, x: side, y: y + PagePromptMetrics.listGap, width: room) }
    }
    if !linkText.isHidden {
      linkText.frame = NSRect(x: side, y: y + PagePromptMetrics.listGap, width: room,
                              height: linkText.layoutText(width: room))
      y = linkText.frame.maxY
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

  /// While the prompt is protected a click on it goes nowhere, not even to a row or the checkbox; only Cancel and the
  /// close button take one. The checkbox's title belongs to the checkbox.
  override func hitTest(_ point: NSPoint) -> NSView? {
    guard let hit = super.hitTest(point) else { return nil }
    if isProtected() {
      let dismisses = !isAppearing() && [cancelButton, closeButton].contains { hit.isDescendant(of: $0) }
      return dismisses ? hit : self
    }
    if let checkbox, !checkbox.isHidden, scroll.frame.contains(convert(point, from: superview)),
       checkbox.takesClick(at: checkbox.convert(point, from: superview)) { return checkbox }
    return hit
  }

  override func mouseDown(with event: NSEvent) {}

  /// Tab goes through what one sees, top to bottom, then through the buttons in their order.
  private func linkKeyViews() {
    // A card's controls are never first responders: its panel moves the keyboard through `keyboardControls`.
    guard !metrics.isCard else { return }
    var loop: [NSView] = [userNameField?.field, passwordField?.field].compactMap { $0 } + (list?.rows ?? [])
    loop += links
    if let checkbox, !checkbox.isHidden { loop.append(checkbox) }
    loop += isStacked ? stack.stack : stack.row
    for (index, view) in loop.enumerated() { view.nextKeyView = loop[(index + 1) % loop.count] }
  }

  private var links: [PagePromptLinkButton] { linkText.isHidden ? [] : linkText.links }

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
    guard !isProtected() else { return }
    if let settings {
      onAction?(settings)
    } else if let answer = draft?.confirmation {
      onAnswer?(answer)
    }
  }

  /// What the confirming button opens where it does not answer.
  private var settings: Action? {
    guard let draft else { return .openSystemSettings }
    guard case .device(let device) = draft.prompt.request else { return nil }
    return switch device.state {
    case .bluetoothOff: .openBluetoothSettings
    case .bluetoothBlocked: .openBluetoothPrivacySettings
    case .searching, .finished: nil
    }
  }

  @objc private func cancelPressed(_ sender: Any?) {
    if !isAppearing() { onAnswer?(.dismiss) }
  }

  @objc private func leadingPressed(_ sender: Any?) {
    guard !isProtected() else { return }
    switch draft?.prompt.request {
    case .certificate: if let chosen = draft?.chosen { onAction?(.showCertificate(chosen)) }
    case .savePassword: onAnswer?(.neverSavePassword)
    case .device: onAction?(.searchAgain)
    case .signIn, .openApp, .unresponsive, .account, .lowDisk, nil: break
    }
  }

  // MARK: As a card

  /// The keyboard goes to `control`, out of the user name's field.
  var onLeaveField: (@MainActor (NSButton) -> Void)?

  var countText: String? {
    didSet {
      countField.stringValue = countText ?? ""
      countField.isHidden = countText == nil
      setAccessibilityValue(countText)
    }
  }

  private func leaveUserName(_ step: Int) {
    guard let userNameField else { return }
    let controls = keyboardControls
    let at = controls.firstIndex { $0 === userNameField.editButton } ?? 0
    onLeaveField?(controls.indices.contains(at + step) ? controls[at + step] : userNameField.editButton)
  }
}

extension PagePromptView: MessageCardContent {
  func layoutContent(width: CGFloat) -> CGFloat { layoutContent(width: width, maxHeight: .infinity) }

  var keyboardControls: [NSButton] {
    let fields: [NSButton] = [userNameField?.editButton, userNameField?.menuButton].compactMap { $0 }
    let all = fields + (list?.rows ?? []) + links + (isStacked ? stack.stack : stack.row) + [closeButton]
    return all.filter { !$0.isHidden && $0.isEnabled }
  }

  /// Also those that are off: one that goes on where it stands has not moved. What stands in the list is
  /// `PagePromptContent.changesButtons`' matter.
  var answerButtons: [NSButton] {
    [leadingButton, cancelButton, confirmButton, closeButton].filter { !$0.isHidden }
  }

  /// Where one fills in or chooses, else what changes nothing.
  var keyboardStart: Int {
    guard userNameField == nil, list?.rows.isEmpty != false else { return 0 }
    return keyboardControls.firstIndex { $0 === cancelButton || $0 === closeButton } ?? 0
  }

  func showKeyboardFocus(on control: NSButton?) {
    userNameField?.showKeyboardFocus(control != nil && control === userNameField?.editButton)
    for row in list?.rows ?? [] {
      row.keyboardFocusRing.setFocused(row === control)
      if row === control { row.scrollAboveFade() }
    }
    for button in [leadingButton, cancelButton, confirmButton] {
      button.keyboardFocusRing.setFocused(button === control)
    }
    for link in links {
      link.keyboardFocusRing.setFocused(link === control)
      if link === control { link.scrollAboveFade() }
    }
    for button in [closeButton, userNameField?.menuButton].compactMap({ $0 }) {
      button.keyboardFocusRing.setFocused(button === control)
    }
  }
}

extension NSView {
  /// Scrolls what the keyboard reached into sight, clear of the fade below it. AppKit moves only the nearest scroll
  /// view, and a long list scrolls inside the part that scrolls.
  func scrollAboveFade() {
    scrollToVisible(bounds)
    var outer = enclosingScrollView
    while let next = outer?.enclosingScrollView { outer = next }
    guard let document = outer?.documentView else { return }
    var place = convert(bounds, to: document)
    place.size.height += PagePromptMetrics.fade
    document.scrollToVisible(place)
  }
}
