import AppKit
import EngineAPI

/// Holds the status lines and the card, top to bottom, and takes the keys while the keyboard is in them.
@MainActor
final class MessageRootView: MessageKeyView {
  override var isFlipped: Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }
}

/// The messages over one page (#1197, design/look-2027/README.md, group 4) in a clear child window at the page's top
/// leading corner: the status lines, and below them one card with the edge of the next behind it. It takes no focus
/// from the page unless F6 or Tab put the keyboard in it. A card's buttons are off for half a second whenever it takes
/// the place of another, comes into sight, moves them or was covered, so that no click meant for something else answers
/// it. Unless the card is new in sight, what only dismisses it goes on working.
@MainActor
final class MessagePanel: AnchoredPanel {
  /// Chrome's input protection: a key or click meant for the page must not grant a permission.
  static let inputProtection: TimeInterval = 0.5

  let panel: NSPanel
  let root = MessageRootView()
  private(set) var queue: MessageQueue
  private(set) var statusLines: [StatusLineView] = []
  private(set) var card: (any MessageCardContent)?
  /// The card's layer cross-fades to the next card.
  private let cardHost = NSView()
  private var statusBodies: [PopoverBodyView] = []
  private var cardBody: PopoverBodyView?
  private let behind = PopoverBodyView(content: NSView())
  private var width: CGFloat
  /// The widest a status line may be; the find bar can take some of the page.
  var statusWidth: CGFloat {
    didSet {
      guard statusWidth != oldValue else { return }
      layoutContent()
      keepKeyboardFocus()                                // the width can hide or show a line's button
    }
  }

  var onChoice: (@MainActor (PermissionRequest, PermissionChoice) -> Void)?
  var onAction: (@MainActor (Infobar, InfobarAction) -> Void)?
  var onPromptAnswer: (@MainActor (MessageQueue.Card.ID, PagePromptAnswer) -> Void)?
  var onPromptAction: (@MainActor (MessageQueue.Card.ID, PagePromptView.Action) -> Void)?
  /// A press on an infobar's Captured Surface Control button (#931).
  var onSiteControls: (@MainActor (Infobar) -> Void)?
  /// The keyboard left: Tab went past an end, or the page gets its own focus back (nil).
  var onKeyboardExit: (@MainActor (PageFocusEdge?) -> Void)?
  var reduceMotion: @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
  var clock: @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
  /// Whether the panel is really visible: shown, not occluded, its parent visible. Tests inject it.
  var isOnScreen: (@MainActor () -> Bool)?
  /// Tells VoiceOver the keyboard moved to `control`. Tests replace it.
  var postFocusChange: @MainActor (NSButton) -> Void = { control in
    NSAccessibility.post(element: control.listedAccessibilityElements.first ?? control,
                         notification: .focusedUIElementChanged)
  }

  /// `setAside`: what the user did in cards of these prompts that went away without an answer.
  init(queue: MessageQueue, width: CGFloat, statusWidth: CGFloat, setAside: [PagePromptID: PagePromptDraft] = [:]) {
    self.setAside = setAside
    self.queue = MessageQueue()
    self.width = width
    self.statusWidth = statusWidth
    let window = InfobarWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 100),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = true
    window.becomesKeyOnlyIfNeeded = true
    panel = window
    root.wantsLayer = true
    cardHost.wantsLayer = true
    window.contentView = root
    window.initialFirstResponder = root                  // else AppKit starts editing a card's field as it comes up
    behind.hideFromAccessibility()
    root.addSubview(behind)
    root.addSubview(cardHost)
    apply(queue)
    layoutContent()
    window.onResignKey = { [weak self] in self?.endKeyboard(returningToPage: false) }
    window.onEscape = { [weak self] in self?.dismissQuestion() ?? false }
  }

  var question: QuestionCardView? { card as? QuestionCardView }
  var message: MessageCardView? { card as? MessageCardView }
  var prompt: PagePromptView? { card as? PagePromptView }

  // MARK: Content

  /// Shows `queue` as it is now: views of what is still there stay, the next card fades in over the last.
  func update(_ queue: MessageQueue) {
    guard queue != self.queue else { return }
    let shown = card.map { _ in self.queue.cards.first?.id }
    if apply(queue), shown != nil, card != nil, isShown {
      let fade = CATransition()
      fade.type = .fade
      fade.duration = MessageMetrics.nextDuration
      fade.timingFunction = DialogMotion.easeOut
      cardHost.layer?.add(fade, forKey: Self.nextKey)
    }
    layoutContent()
    keepKeyboardFocus()
  }

  static let nextKey = "message.next"

  /// True when another card is up.
  @discardableResult
  private func apply(_ new: MessageQueue) -> Bool {
    let oldCard = queue.cards.first
    queue = new
    let lines = new.statusLines
    let kept = statusLines
    var bodies: [PopoverBodyView] = []
    statusLines = lines.map { infobar in
      if let index = kept.firstIndex(where: { $0.infobar.id == infobar.id }) {
        kept[index].update(infobar)
        bodies.append(statusBodies[index])
        return kept[index]
      }
      let line = StatusLineView(infobar: infobar)
      line.onAction = { [weak self, weak line] action in
        guard let self, let line else { return }
        onAction?(line.infobar, action)
      }
      line.onSiteControls = { [weak self, weak line] in
        guard let self, let line else { return }
        onSiteControls?(line.infobar)
      }
      let body = PopoverBodyView(content: line, corner: ShellRadius.bar)
      root.addSubview(body)
      bodies.append(body)
      return line
    }
    for body in statusBodies where !bodies.contains(where: { $0 === body }) { body.removeFromSuperview() }
    statusBodies = bodies

    let next = new.cards.first
    let isNew = next?.id != oldCard?.id
    if isNew {
      setPromptAside()
      cardBody?.removeFromSuperview()
      card = next.map(makeCard)
      cardBody = card.map { PopoverBodyView(content: $0) }
      if let cardBody { cardHost.addSubview(cardBody) }
      appear()
    } else if case .message(let infobar)? = next, let message {
      message.update(infobar)
    } else if case .prompt(let prompt)? = next, let view = self.prompt, view.draft?.prompt != prompt {
      let content = Self.content(prompt)
      let moves = content.changesButtons(from: view.content, rowsShown: PagePromptList.shownRows)
      view.update(prompt, content: content)
      if moves { restartProtection() }
    }
    let open = Set(new.prompts.map(\.id))
    setAside = setAside.filter { open.contains($0.key) }
    card?.countText = new.countText
    panel.setAccessibilitySubrole(new.question == nil && prompt == nil ? .unknown : .dialog)
    panel.setAccessibilityLabel(new.question?.title ?? next.map(Self.spoken) ?? lines.first?.message)
    return isNew
  }

  private func makeCard(_ card: MessageQueue.Card) -> any MessageCardContent {
    switch card {
    case .question(let request):
      let view = QuestionCardView(request: request)
      view.onChoice = { [weak self] choice in
        guard let self, !isProtected else { return }
        onChoice?(request, choice)
      }
      return view
    case .message(let infobar):
      let view = MessageCardView(infobar: infobar)
      view.onAction = { [weak self, weak view] action in
        guard let self, let view, action == .close ? !isAppearing : !isProtected else { return }
        onAction?(view.infobar, action)
      }
      view.onSiteControls = { [weak self, weak view] in
        guard let self, let view, !isProtected else { return }
        onSiteControls?(view.infobar)
      }
      return view
    case .prompt(let prompt):
      return makePrompt(PagePromptDraft(prompt, after: setAside[prompt.id]), Self.content(prompt), id: card.id)
    case .systemBlock(let block):
      return makePrompt(nil, Self.content(block), id: card.id)
    }
  }

  private(set) var setAside: [PagePromptID: PagePromptDraft]
  /// The card of a prompt goes without an answer and may come back.
  var onSetAside: (@MainActor (PagePromptDraft) -> Void)?

  private func setPromptAside() {
    guard let draft = prompt?.draft else { return }
    setAside[draft.prompt.id] = draft
    onSetAside?(draft)
  }

  private func makePrompt(_ draft: PagePromptDraft?, _ content: PagePromptContent,
                          id: MessageQueue.Card.ID) -> PagePromptView {
    let view = PagePromptView(draft: draft, content: content, metrics: .card)
    view.isProtected = { [weak self] in self?.isProtected ?? true }
    view.isAppearing = { [weak self] in self?.isAppearing ?? true }
    view.onAnswer = { [weak self] answer in self?.onPromptAnswer?(id, answer) }
    view.onAction = { [weak self] action in self?.onPromptAction?(id, action) }
    view.onLeaveField = { [weak self] control in self?.takeKeyboard(on: control) }
    return view
  }

  /// No card names another tab; only the sheet of a page that does not respond does.
  private static func content(_ prompt: PagePrompt) -> PagePromptContent {
    PagePromptContent(prompt, tabTitle: { _ in nil })
  }

  private static func content(_ block: MessageQueue.SystemBlock) -> PagePromptContent {
    guard let content = PagePromptContent(systemBlocks: block.kind, for: block.origin) else {
      preconditionFailure("the presenter queues only kinds that have words")
    }
    return content
  }

  /// What VoiceOver hears of a card as it comes up.
  static func spoken(_ card: MessageQueue.Card) -> String {
    switch card {
    case .question(let request): QuestionCardView.spoken(request)
    case .prompt(let prompt): content(prompt).spokenName
    case .systemBlock(let block): content(block).spokenName
    case .message(let infobar): infobar.message
    }
  }

  /// What VoiceOver hears as soon as nothing can be chosen in it.
  static func spokenStop(_ card: MessageQueue.Card?) -> String? {
    if case .prompt(let prompt)? = card { content(prompt).spokenStop } else { nil }
  }

  /// Escape: a question or what the page asks for goes without an answer, at once. A message stays: only the engine or
  /// its buttons end it.
  @discardableResult
  func dismissQuestion() -> Bool {
    if let prompt {
      prompt.onAnswer?(.dismiss)
      return true
    }
    guard let question else { return false }
    onChoice?(question.request, .dismiss)
    return true
  }

  // MARK: Layout

  private func layoutContent() {
    var y: CGFloat = 0, widest: CGFloat = 0
    let mirrored = root.userInterfaceLayoutDirection == .rightToLeft
    var frames: [(NSView, NSSize, CGFloat)] = []
    for (line, body) in zip(statusLines, statusBodies) {
      let size = line.layoutContent(maxWidth: max(0, statusWidth))
      frames.append((body, size, y))
      y += size.height + MessageMetrics.statusGap
      widest = max(widest, size.width)
    }
    let waits = queue.countText != nil
    behind.isHidden = !waits
    cardHost.isHidden = card == nil
    if let card {
      let cardWidth = min(MessageMetrics.cardWidth, width)
      let height = card.layoutContent(width: cardWidth)
      frames.append((cardHost, NSSize(width: cardWidth, height: height), y))
      cardBody?.frame = NSRect(x: 0, y: 0, width: cardWidth, height: height)
      let reach = MessageMetrics.behindReach, inset = MessageMetrics.behindInset
      let strip = min(height, 3 * PopoverMetrics.corner)
      behind.frame = NSRect(x: inset, y: y + height + reach - strip, width: cardWidth - 2 * inset, height: strip)
      y += height + (waits ? reach : 0)
      widest = max(widest, cardWidth)
    } else {
      y = max(0, y - MessageMetrics.statusGap)
    }
    for (view, size, top) in frames {
      view.frame = NSRect(x: mirrored ? widest - size.width : 0, y: top, width: size.width, height: size.height)
    }
    if mirrored { behind.frame.origin.x += widest - min(MessageMetrics.cardWidth, width) }
    for body in statusBodies + [cardBody, behind].compactMap({ $0 }) { body.layoutSubtreeIfNeeded() }
    let top = panel.frame.maxY
    panel.setFrame(NSRect(x: panel.frame.minX, y: top - y, width: widest, height: y), display: isShown)
    panel.invalidateShadow()
    updateVisibility()
    followAnswers()
  }

  /// The panel's frame for `anchor` (screen coordinates), the page without what covers its top.
  func frame(anchoredTo anchor: NSRect) -> NSRect {
    let size = panel.frame.size, inset = MessageMetrics.inset
    return NSRect(x: anchor.minX + inset, y: anchor.maxY - inset - size.height, width: size.width, height: size.height)
  }

  func resize(width: CGFloat) {
    guard width != self.width else { return }
    self.width = width
    layoutContent()
  }

  func reposition(anchoredTo anchor: NSRect) {
    anchorIsUsable = !anchor.isEmpty
    panel.appearance = panel.parent?.appearance
    if anchorIsUsable { panel.setFrame(frame(anchoredTo: anchor), display: true) }
    updateVisibility()
    followAnswers()
  }

  // MARK: Input protection

  /// A card came into sight: until then it takes nothing at all.
  private var appearsUntil = TimeInterval.infinity
  /// Until then nothing says yes or gives something away, but what only dismisses the card works, however often this
  /// starts again.
  private var protectedUntil = TimeInterval.infinity
  private var wasOnScreen = false
  private var anchorIsUsable = false
  private var isShown = false
  /// When the entrance ends on `clock`; the protection counts from the later of that and the panel coming into sight.
  private var entranceEnds: TimeInterval = 0

  var isProtected: Bool { clock() < protectedUntil }
  var isAppearing: Bool { clock() < appearsUntil }

  private func appear() {
    restartProtection()
    appearsUntil = protectedUntil
  }

  private func restartProtection() {
    protectedUntil = wasOnScreen ? max(clock(), entranceEnds) + Self.inputProtection : .infinity
  }

  private var panelIsOnScreen: Bool {
    panel.isVisible && panel.occlusionState.contains(.visible) && (panel.parent?.isVisible ?? true)
  }

  /// Every return into sight starts the protection again; out of sight or under a popover nothing answers.
  func updateVisibility() {
    updateCover()
    let visible = anchorIsUsable && !isCovered && (isOnScreen?() ?? panelIsOnScreen)
    guard visible != wasOnScreen else { return }
    wasOnScreen = visible
    appear()
  }

  // MARK: Under another window

  private var coverWatch: CoverWatch?

  /// The card on the screen.
  private var cardPlace: NSRect { panel.convertToScreen(cardHost.convert(cardHost.bounds, to: nil)) }

  /// The popover the user opened lies over the card.
  private(set) var isCovered = false

  /// The popover the user opened lies above the card, whichever came first. One with a window of its own does so by the
  /// order of the windows (`show`). Edit Pin and the theme creator are views of the window below this panel, so the
  /// panel leaves out what they cover: clicks there reach them.
  private func updateCover() {
    guard isShown, let parent = panel.parent, let popover = OpenPopover.shape(in: parent),
          let window = popover.view.window else { return cut(nil, covered: false) }
    let body = window.convertToScreen(popover.view.convert(popover.view.bounds, to: nil))
    var rest: CGPath?
    if window === parent {
      var toRoot = CGAffineTransform(translationX: body.minX - panel.frame.minX, y: panel.frame.maxY - body.maxY)
      let shape = PopoverSurface.path(size: body.size, tail: popover.tail)
      if let hole = shape.copy(using: &toRoot), hole.boundingBoxOfPath.intersects(root.bounds) {
        rest = CGPath(rect: root.bounds, transform: nil).subtracting(hole)
      }
    }
    cut(rest, covered: card != nil && body.intersects(cardPlace))
  }

  /// Shows only `rest` of the panel, all of it when nil.
  private func cut(_ rest: CGPath?, covered: Bool) {
    isCovered = covered
    let mask = root.layer?.mask as? CAShapeLayer
    guard rest != mask?.path else { return }
    if let rest {
      let shape = mask ?? CAShapeLayer()
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      shape.path = rest
      root.layer?.mask = shape
      CATransaction.commit()
    } else {
      root.layer?.mask = nil
    }
    panel.hasShadow = rest == nil                        // else the cut edge throws one on the popover
    panel.invalidateShadow()
  }

  /// Where the answers stood in the parent window, from its top left corner, when the protection last started for it.
  private var answersPlace: [NSRect] = []

  /// Answers that moved in the window (a strip or the find bar came or went, the count made them stack) are protected
  /// again: the pointer may now be on another one. A window that moves takes them along.
  private func followAnswers() {
    guard let parent = panel.parent, let card else { return }
    let place = card.answerButtons.map { control in
      panel.convertToScreen(control.convert(control.bounds, to: nil))
        .offsetBy(dx: -parent.frame.minX, dy: -parent.frame.maxY)
    }
    let stayed = place.count == answersPlace.count && zip(place, answersPlace).allSatisfy {
      abs($0.minX - $1.minX) < 0.5 && abs($0.minY - $1.minY) < 0.5 && abs($0.width - $1.width) < 0.5
    }
    guard !stayed else { return }
    answersPlace = place
    restartProtection()
  }

  // MARK: Showing

  /// Shows the panel over `parent`, below the page's dialog that is up and the open popover. It takes no focus.
  func show(over parent: NSWindow, anchoredTo anchor: NSRect, below dialog: NSWindow? = nil) {
    anchorIsUsable = !anchor.isEmpty
    panel.setFrame(frame(anchoredTo: anchor), display: false)
    panel.appearance = parent.appearance                 // a child window does not inherit it
    parent.addChildWindow(panel, ordered: .above)
    panel.orderFront(nil)
    // The last child added lies on top; ordering a child below another does not hold.
    let above = [dialog, OpenPopover.shape(in: parent)?.view.window]
    for child in parent.childWindows ?? [] where above.contains(where: { $0 === child }) {
      parent.removeChildWindow(child)
      parent.addChildWindow(child, ordered: .above)
    }
    isShown = true
    coverWatch = CoverWatch(over: panel, place: { [weak self] in self?.card == nil ? nil : self?.cardPlace },
                            onUncover: { [weak self] in self?.restartProtection() })
    let reduced = reduceMotion()
    entranceEnds = clock() + (reduced ? 0 : MessageMetrics.openDuration)
    updateVisibility()
    followAnswers()
    PopoverMotion.open(root, from: CGPoint(x: isMirrored ? root.bounds.maxX : 0, y: 0), reduceMotion: reduced,
                       duration: MessageMetrics.openDuration)
  }

  private var isMirrored: Bool { root.userInterfaceLayoutDirection == .rightToLeft }

  func detach() {
    setPromptAside()
    onSetAside = nil
    onChoice = nil
    onAction = nil
    onPromptAnswer = nil
    onPromptAction = nil
    onSiteControls = nil
  }

  /// Takes the panel down: a 0.10 s fade, or at once when `keyboard`. The page gets the keyboard
  /// back when the panel held it.
  func close(keyboard: Bool) {
    // A click into a card's field took the keyboard without F6.
    if keyboardFocusedControl == nil, panel.isKeyWindow {
      panel.parent?.makeKey()
      onKeyboardExit?(nil)
    }
    endKeyboard(returningToPage: true)
    onKeyboardExit = nil
    isShown = false
    coverWatch = nil
    protectedUntil = .infinity
    appearsUntil = .infinity
    // The window, not `self`: the owner lets go of this object, and the fade must still take the window down.
    let window = panel
    let remove: @MainActor () -> Void = {
      window.parent?.removeChildWindow(window)
      window.orderOut(nil)
    }
    if keyboard { remove() } else { PopoverMotion.close(root, done: remove) }
  }

  // MARK: Keyboard (#478, #930)

  private var items: [any MessageItemView] { statusLines + [card].compactMap { $0 } }
  private(set) var keyboardFocusedControl: NSButton?
  private var announced: (control: ObjectIdentifier, label: String?)?

  /// Puts the keyboard in the panel: F6 (no edge) at the card, where one reads first what is asked, else at the first
  /// status line; Tab from the page at the first control, Shift-Tab at the last. False when there is no control.
  @discardableResult
  func focusKeyboard(at edge: PageFocusEdge? = nil) -> Bool {
    let reachable = items.filter { !$0.keyboardControls.isEmpty }
    let control: NSButton? = switch edge {
    case .first: reachable.first?.keyboardControls.first
    case .last: reachable.last?.keyboardControls.last
    case nil: (reachable.last { $0 === card } ?? reachable.first).map { $0.keyboardControls[$0.keyboardStart] }
    }
    guard let control else { return false }
    takeKeyboard(on: control)
    return true
  }

  private func takeKeyboard(on control: NSButton) {
    keyboardFocusedControl = control
    root.keyHandler = { [weak self] event in self?.handleKey(event) ?? false }
    root.focusedControl = control
    panel.makeKey()
    panel.makeFirstResponder(root)
    showKeyboardFocus()
  }

  func endKeyboard(returningToPage: Bool, at edge: PageFocusEdge? = nil) {
    guard keyboardFocusedControl != nil else { return }
    keyboardFocusedControl = nil
    root.keyHandler = nil
    showKeyboardFocus()
    if panel.firstResponder === root { panel.makeFirstResponder(nil) }
    guard returningToPage else { return }
    if panel.isKeyWindow { panel.parent?.makeKey() }
    onKeyboardExit?(edge)
  }

  private func showKeyboardFocus() {
    let control = keyboardFocusedControl
    for item in items { item.showKeyboardFocus(on: control) }
    root.focusedControl = control
    guard let control else {
      announced = nil
      return
    }
    let label = control.accessibilityLabel()
    if let announced, announced.control == ObjectIdentifier(control), announced.label == label { return }
    announced = (ObjectIdentifier(control), label)
    postFocusChange(control)
  }

  /// After a change: the keyboard stays on its control, or goes to where its line starts when only the control went,
  /// else to where what is up now starts.
  private func keepKeyboardFocus() {
    guard let control = keyboardFocusedControl else { return }
    if control.isHidden, let item = items.first(where: { control.isDescendant(of: $0) }),
       !item.keyboardControls.isEmpty {
      keyboardFocusedControl = item.keyboardControls[item.keyboardStart]
    } else if !items.contains(where: { $0.keyboardControls.contains { $0 === control } }), !focusKeyboard() {
      endKeyboard(returningToPage: true)
      return
    }
    showKeyboardFocus()
  }

  /// Tab and Shift-Tab go through every control and past either end to the page; the arrows go along one card or line
  /// (around); Return, Enter and Space press; Escape ends the question or prompt the keyboard is in, else goes back to
  /// the page; F6 goes back.
  private func handleKey(_ event: NSEvent) -> Bool {
    guard let control = keyboardFocusedControl else { return false }
    let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
    guard modifiers.isEmpty || (modifiers == .shift && event.keyCode == KeyCode.tab) else { return false }
    let item = items.first { $0.keyboardControls.contains { $0 === control } }
    switch event.keyCode {
    case KeyCode.escape:
      if item == nil || item !== card || !dismissQuestion() { endKeyboard(returningToPage: true) }
      return true
    case KeyCode.f6:
      endKeyboard(returningToPage: true)
      return true
    case KeyCode.returnKey, KeyCode.enter, KeyCode.space:
      control.performClick(nil)
      return true
    case KeyCode.tab:
      let all = items.flatMap(\.keyboardControls)
      guard let at = all.firstIndex(where: { $0 === control }) else { return false }
      let target = at + (modifiers == .shift ? -1 : 1)
      guard all.indices.contains(target) else {
        endKeyboard(returningToPage: true, at: target < 0 ? .last : .first)
        return true
      }
      keyboardFocusedControl = all[target]
    case KeyCode.left, KeyCode.right, KeyCode.up, KeyCode.down:
      guard let controls = item?.keyboardControls, let at = controls.firstIndex(where: { $0 === control }) else {
        return false
      }
      let forward = switch event.keyCode {
      case KeyCode.down: true
      case KeyCode.up: false
      default: (event.keyCode == KeyCode.right) != isMirrored
      }
      keyboardFocusedControl = controls[(at + (forward ? 1 : controls.count - 1)) % controls.count]
    default:
      return false
    }
    showKeyboardFocus()
    return true
  }
}
