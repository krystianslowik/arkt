import AppKit
import EngineAPI

/// The window of a page prompt's sheet. While the prompt has only just come up or changed it drops keys, so nothing
/// typed for another field lands in it; shortcuts with Command stay the app's.
@MainActor
final class PagePromptWindow: NSPanel {
  var onEscape: (@MainActor () -> Void)?
  var dropsKey: @MainActor (UInt16) -> Bool = { _ in false }

  override var canBecomeKey: Bool { true }

  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown, !event.modifierFlags.contains(.command), dropsKey(event.keyCode) { return }
    super.sendEvent(event)
  }

  override func cancelOperation(_ sender: Any?) { onEscape?() }
}

/// A page prompt the page waits for (design/page-prompts), hung from the page's top edge like the page's own dialogs
/// (`DialogPanel`), 12 from its leading edge, over the dimmed page. A page that does not respond is not dimmed, so that
/// one sees it come back; a page that itself asks to sign in is empty meanwhile, since what is still loaded may belong
/// to another site. The answer ends it. Every way down first takes the password out.
@MainActor
final class PagePromptSheet: AnchoredPanel {
  static let maxWidth: CGFloat = 420
  static let inputProtection: TimeInterval = 0.5

  let panel: NSPanel
  let view: PagePromptView
  private let frameView: DialogFrameView
  private var width: CGFloat
  /// The page's height: a taller sheet scrolls inside.
  private var maxHeight = CGFloat.infinity

  /// The answer, and whether the sheet had the keyboard.
  var onAnswer: (@MainActor (PagePromptAnswer, Bool) -> Void)?
  var onAction: (@MainActor (PagePromptView.Action) -> Void)? {
    get { view.onAction }
    set { view.onAction = newValue }
  }
  /// The sheet goes without an answer and may come back: what the user did, without the password.
  var onSetAside: (@MainActor (PagePromptDraft) -> Void)?
  var reduceMotion: @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
  var clock: @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
  /// Whether the sheet is really visible: shown, not occluded, its parent visible. Tests inject it.
  var isOnScreen: (@MainActor () -> Bool)?
  var dimExitDuration: CFTimeInterval = PageDimView.exitDuration
  private(set) var pageDim: PageDimView?

  private(set) var prompt: PagePrompt

  init(draft: PagePromptDraft, content: PagePromptContent, width: CGFloat) {
    view = PagePromptView(draft: draft, content: content, metrics: .sheet)
    self.width = width
    prompt = draft.prompt
    let size = NSSize(width: width, height: view.layoutContent(width: width))
    view.setFrameSize(size)
    frameView = DialogFrameView(content: view, size: size, hangs: true)
    let window = PagePromptWindow(contentRect: frameView.frame, styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: false)
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = true
    window.contentView = frameView
    window.becomesKeyOnlyIfNeeded = true
    // Else AppKit starts editing the first field as the sheet comes up, though the keyboard is elsewhere.
    window.initialFirstResponder = frameView
    window.setAccessibilitySubrole(.dialog)
    window.setAccessibilityLabel(content.spokenName)
    panel = window
    window.dropsKey = { [weak self] key in self?.dropsKey(key) ?? false }
    window.onEscape = { [weak self] in
      guard let self, !isAppearing else { return }       // Command-period comes here too
      finish(.dismiss, keyboard: true)
    }
    view.isProtected = { [weak self] in self?.isProtected ?? false }
    view.isAppearing = { [weak self] in self?.isAppearing ?? false }
    view.onAnswer = { [weak self] answer in
      self?.finish(answer, keyboard: NSApp.currentEvent?.type == .keyDown)
    }
  }

  /// The prompt's values changed. What moved under the pointer is protected again, but not a sign-in that stays as the
  /// user filled it in: the protection would swallow keys in the middle of a password.
  func update(_ prompt: PagePrompt, content: PagePromptContent) {
    guard prompt != self.prompt || content != view.content else { return }
    self.prompt = prompt
    let (form, words) = (view.draft?.signIn, view.content)
    view.update(prompt, content: content)
    panel.setAccessibilityLabel(content.spokenName)
    layoutContent()
    if form == nil || form != view.draft?.signIn || words != content {
      changedUntil = clock() + Self.inputProtection
    }
  }

  // MARK: Place

  private func layoutContent() {
    let height = view.layoutContent(width: width, maxHeight: maxHeight)
    guard panel.frame.size != NSSize(width: width, height: height) else { return }
    let top = panel.frame.maxY
    panel.setFrame(NSRect(x: panel.frame.minX, y: top - height, width: width, height: height), display: panel.isVisible)
    frameView.frame = NSRect(x: 0, y: 0, width: width, height: height)
    panel.invalidateShadow()
  }

  func frame(anchoredTo anchor: NSRect) -> NSRect {
    let size = panel.frame.size
    return NSRect(x: anchor.minX + DialogPanel.anchorInset, y: anchor.maxY - size.height, width: size.width,
                  height: size.height)
  }

  func resize(width: CGFloat) {
    guard width != self.width else { return }
    self.width = width
    layoutContent()
  }

  func reposition(anchoredTo anchor: NSRect) {
    anchorIsUsable = !anchor.isEmpty
    if anchorIsUsable {
      if anchor.height != maxHeight {
        maxHeight = anchor.height
        layoutContent()
      }
      panel.setFrame(frame(anchoredTo: anchor), display: true)
      pageDim?.place(screenFrame: anchor)
    }
    updateVisibility()
  }

  // MARK: Input protection

  /// The sheet came into sight: until then it takes nothing at all.
  private var appearsUntil = TimeInterval.infinity
  /// Its values changed: until then it can only be dismissed. That stays possible however often they change.
  private var changedUntil: TimeInterval = 0
  private var wasOnScreen = false
  private var anchorIsUsable = false
  private var entranceEnds: TimeInterval = 0
  /// What covered the sheet went away: until then it can only be dismissed, but keys still reach a field. One may have
  /// pasted from its menu and types on.
  private var uncoveredUntil: TimeInterval = 0
  private var coverWatch: CoverWatch?

  var isAppearing: Bool { clock() < appearsUntil }
  /// Nothing says yes or gives something away.
  var isProtected: Bool { clock() < max(appearsUntil, changedUntil, uncoveredUntil) }

  private func dropsKey(_ keyCode: UInt16) -> Bool {
    isAppearing || (clock() < changedUntil && keyCode != 53)                  // Escape still dismisses
  }

  private var panelIsOnScreen: Bool {
    panel.isVisible && panel.occlusionState.contains(.visible) && (panel.parent?.isVisible ?? true)
  }

  /// Every return into sight starts the protection again; out of sight nothing answers.
  func updateVisibility() {
    let visible = anchorIsUsable && (isOnScreen?() ?? panelIsOnScreen)
    guard visible != wasOnScreen else { return }
    wasOnScreen = visible
    appearsUntil = visible ? max(clock(), entranceEnds) + Self.inputProtection : .infinity
  }

  // MARK: Showing

  /// Shows the sheet over `parent`. `page` is the view under it, `anchor` its place on the screen.
  func show(over parent: NSWindow, page: NSView, anchoredTo anchor: NSRect, takesKeyboard: Bool) {
    anchorIsUsable = !anchor.isEmpty
    maxHeight = anchor.height
    layoutContent()
    panel.appearance = parent.appearance                 // a child window does not inherit it
    panel.setFrame(frame(anchoredTo: anchor), display: false)
    parent.addChildWindow(panel, ordered: .above)
    panel.orderFront(nil)
    let step = DialogMotion.panelIn(reduceMotion: reduceMotion())
    entranceEnds = clock() + (reduceMotion() ? 0 : step.fadeDuration)
    coverWatch = CoverWatch(over: panel, place: { [weak self] in self?.panel.frame }, onUncover: { [weak self] in
      guard let self else { return }
      uncoveredUntil = clock() + Self.inputProtection
    })
    if prompt.dimsPage, anchorIsUsable {
      let dim = PageDimView.existing(over: page) ?? PageDimView(page: page)
      dim.place(screenFrame: anchor)
      dim.enter(duration: step.fadeDuration, hidesPage: prompt.hidesPage, blocksPage: true)
      pageDim = dim
    }
    updateVisibility()
    if takesKeyboard { focus() }
    enter(step)
    NSAccessibility.post(element: panel, notification: .announcementRequested, userInfo: [
      .announcement: view.content.spokenName, .priority: NSAccessibilityPriorityLevel.high.rawValue,
    ])
  }

  /// Puts the keyboard in the sheet.
  func focus() {
    panel.makeKey()
    panel.makeFirstResponder(view.initialFocus)
  }

  private func enter(_ step: DialogMotion.Step) {
    guard let layer = frameView.layer else { return }
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = 0
    fade.toValue = 1
    fade.duration = step.fadeDuration
    fade.timingFunction = DialogMotion.easeOut
    layer.add(fade, forKey: "dialogFade")
    guard let spring = step.spring else { return }
    let bounds = frameView.bounds
    let start = DialogMotion.transform(scale: step.scale, offsetY: -step.offsetY, about: CGPoint(x: 0, y: bounds.maxY),
                                       bounds: bounds, layerAnchor: layer.anchorPoint)
    layer.add(DialogAlert.spring(spring, from: start), forKey: "dialogTransform")
  }

  // MARK: Going down

  /// The host takes the sheet down without an answer.
  func detach() {
    view.clearPassword()
    if let draft = view.draft { onSetAside?(draft) }
    onSetAside = nil
    onAnswer = nil
    onAction = nil
  }

  func close(keyboard: Bool) {
    // The window outlives its owner while it fades, and nothing may be pasted into it meanwhile.
    panel.makeFirstResponder(nil)
    for field in [view.userNameField, view.passwordField] { field?.field.isEditable = false }
    view.clearPassword()
    coverWatch = nil
    appearsUntil = .infinity
    pageDim?.leave(duration: dimExitDuration)
    pageDim = nil
    let window = panel
    let remove: @MainActor () -> Void = {
      window.parent?.removeChildWindow(window)
      window.orderOut(nil)
    }
    let duration = DialogMotion.panelOut(keyboard: keyboard, reduceMotion: reduceMotion())
    guard duration > 0, let layer = frameView.layer else { return remove() }
    CATransaction.begin()
    CATransaction.setCompletionBlock { MainActor.assumeIsolated { remove() } }
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = layer.presentation()?.opacity ?? 1
    fade.toValue = 0
    fade.duration = duration
    fade.timingFunction = DialogMotion.easeOut
    layer.opacity = 0
    layer.add(fade, forKey: "dialogFade")
    CATransaction.commit()
  }

  private func finish(_ answer: PagePromptAnswer, keyboard: Bool) {
    guard let callback = onAnswer else { return }
    onAnswer = nil
    onSetAside = nil
    let hadKeyboard = panel.isKeyWindow
    close(keyboard: keyboard)
    callback(answer, hadKeyboard)
  }
}
