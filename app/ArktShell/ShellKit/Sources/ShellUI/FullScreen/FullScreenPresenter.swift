import AppKit
import Carbon.HIToolbox
import EngineAPI

/// Full screen for one browser window (#613, #626): shows `FullScreenModel`'s hint over the window and gives the model
/// the window's Esc keys. It only watches keys, so the page and the shell's own controls still get every one. Without
/// `EngineClient.fullScreen` it does nothing: a hint would promise what the engine does not do yet.
@MainActor
final class FullScreenPresenter {
  /// Runs `fire` after `delay` seconds on the main actor; the returned closure cancels it.
  typealias Schedule = @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> @MainActor () -> Void

  private weak var window: NSWindow?
  private let engine: any EngineClient
  var engineWindow: @MainActor () -> EngineWindowID? = { nil }
  /// The view that shows the page of `tab` in this window; nil when it is not on screen.
  var page: @MainActor (TabID) -> NSView? = { _ in nil }
  /// The infobar strips on screen, in the content view: they lie over the hint, so it goes below them. The window calls
  /// `place()` when one changes.
  var strips: @MainActor (NSView) -> [CGRect] = { _ in [] }
  /// Whether Esc ends something else first: a Peek, the find bar, a dialog, a field being edited.
  var isEscapeTaken: @MainActor () -> Bool = { false }

  // The clock, the keyboard and the screen; tests replace them.
  var now: @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
  var schedule: Schedule = { delay, fire in
    let task = Task { @MainActor in
      try? await Task.sleep(for: .seconds(delay))
      guard !Task.isCancelled else { return }
      fire()
    }
    return { task.cancel() }
  }
  var isEscapeDown: @MainActor () -> Bool = {
    CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(kVK_Escape))
  }
  /// The pointer at the screen's top edge brings the menu bar down over the hint. Sampled while a hint is up in full
  /// screen, as a page keeps the pointer's moves to itself.
  static let pointerInterval: TimeInterval = 0.1
  lazy var isPointerAtTopEdge: @MainActor () -> Bool = { [weak window] in
    guard let screen = window?.screen else { return false }
    return FullScreenPresenter.isTopEdge(NSEvent.mouseLocation, of: screen.frame)
  }
  /// The pointer may be on another display, beside this one or above it.
  static func isTopEdge(_ pointer: CGPoint, of screen: CGRect) -> Bool {
    (screen.minX..<screen.maxX).contains(pointer.x) && (screen.maxY - 1...screen.maxY).contains(pointer.y)
  }
  /// Leaves by AppKit. Never while the window is out already: that would enter full screen again.
  var leaveWithoutEngine: @MainActor (NSWindow) -> Void = { window in
    if window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
  }
  /// How long the engine gets to start leaving before the shell does it.
  static let engineGrace: TimeInterval = 0.5
  /// How long after an Esc the page may still hand it back.
  static let pageAnswer: TimeInterval = 0.5
  var reduceMotion: @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
  var announce: @MainActor (String) -> Void = { text in
    NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
      .announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue,
    ])
  }

  /// A hint came, went or changed: the page's cards ask `namesSite` again.
  var hintChanged: @MainActor () -> Void = {}

  private(set) var model = FullScreenModel()
  private(set) var view: FullScreenHintView?
  private var cancelTimer: (@MainActor () -> Void)?
  private var cancelLeaving: (@MainActor () -> Void)?
  private var monitor: Any?
  /// Esc went down and its release has not come.
  private var isEscapeHeld = false
  /// When the last Esc went down, repeated or came up.
  private var escapeSeen: TimeInterval?
  private var observers: [any NSObjectProtocol] = []

  init(window: NSWindow?, engine: any EngineClient) {
    self.window = window
    self.engine = engine
    guard window != nil else { return }
    observe(NSWindow.didEnterFullScreenNotification) { $0.windowEntered() }
    observe(NSWindow.willExitFullScreenNotification) { $0.windowLeft() }
    observe(NSWindow.didResizeNotification) { $0.place() }
    observe(NSWindow.didResignKeyNotification) { $0.change { $0.forgetKeys() } }
  }

  isolated deinit {
    cancelTimer?()
    cancelLeaving?()
    stopWatching()
    observers.forEach(NotificationCenter.default.removeObserver)
  }

  private func observe(_ name: Notification.Name, _ body: @escaping @MainActor (FullScreenPresenter) -> Void) {
    let center = NotificationCenter.default
    observers.append(center.addObserver(forName: name, object: window, queue: nil) { [weak self] _ in
      MainActor.assumeIsolated { if let self { body(self) } }
    })
  }

  /// Esc is full screen's in this window: it does not stop a loading page, and AppKit must not leave on one press. The
  /// Esc that left stays full screen's until it is let go and the page has answered: a page hands it back later.
  var ownsEscape: Bool {
    model.isFullScreen || (isEscapeHeld && isEscapeDown())
      || escapeSeen.map { now() - $0 <= Self.pageAnswer } ?? false
  }

  // MARK: What happens

  private func windowEntered() {
    guard engine.fullScreen != nil else { return }
    let time = now()
    change { $0.windowEntered(at: time) }
    guard monitor == nil else { return }
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
      self?.watch(event)
      return event
    }
  }

  private func stopWatching() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
  }

  private func windowLeft() {
    if !isEscapeHeld { stopWatching() }                // else its release does
    cancelLeaving?()
    cancelLeaving = nil
    change { $0.windowLeft() }
  }

  func accessChanged(_ access: ExclusiveAccess?) {
    guard engine.fullScreen != nil else { return }
    let time = now()
    change { $0.accessChanged(access, at: time) }
  }

  /// The window goes away.
  func close() {
    windowLeft()
    stopWatching()
    change { $0.accessChanged(nil, at: 0) }
    view?.removeFromSuperview()
    view = nil
  }

  /// A key of the app, before anything else gets it.
  func watch(_ event: NSEvent) {
    guard let window, event.window === window else { return }
    if Int(event.keyCode) == kVK_Escape {
      isEscapeHeld = event.type == .keyDown
      escapeSeen = now()
    }
    guard model.isFullScreen else {
      if !isEscapeHeld { stopWatching() }
      return
    }
    // When it was pressed, not when a busy main thread got to it.
    let time = event.timestamp
    let isEscape = Int(event.keyCode) == kVK_Escape
      && event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift])
    switch (event.type, isEscape) {
    case (.keyDown, true):
      let isTaken = isEscapeTaken(), inPage = isPageFocused
      change { $0.escapePressed(isRepeat: event.isARepeat, isTaken: isTaken, leavesWhenHeld: !inPage, at: time) }
    case (.keyDown, false):
      change { $0.forgetKeys() }
    case (.keyUp, _) where Int(event.keyCode) == kVK_Escape:
      release(at: time)
    default:
      break
    }
  }

  /// A field, or a page's text while an input method composes in it: Esc ends that first.
  static func isEditing(_ focused: NSResponder?) -> Bool {
    focused is NSText || (focused as? any NSTextInputClient)?.hasMarkedText() == true
  }

  private var isPageFocused: Bool {
    guard let window, let focused = window.firstResponder as? NSView, let id = engineWindow() else { return false }
    return engine.tabIDs.contains { tab in
      engine.snapshot(of: tab)?.window == id && page(tab).map(focused.isDescendant(of:)) == true
    }
  }

  private func release(at time: TimeInterval) {
    change { $0.escapeReleased(at: time) }
    view?.stopFilling()
  }

  // MARK: Applying the model

  private func change(_ body: (inout FullScreenModel) -> Void) {
    change { model -> Bool in body(&model); return false }
  }

  private func change(_ body: (inout FullScreenModel) -> Bool) {
    let shown = model.hint
    let leaves = body(&model)
    if model.hint != shown { showHint() }
    arm()
    if leaves { leave() }
  }

  /// Through the engine, which keeps its own state right; a window that has shown no page yet has none. An engine that
  /// does not start leaving in time must not keep the user in.
  private func leave() {
    guard let window else { return }
    guard cancelLeaving == nil else { return }         // asked already: more presses must not put the shell's turn off
    guard let id = engineWindow() else { return leaveWithoutEngine(window) }
    engine.fullScreen?.exitFullScreen(in: id)
    guard model.isFullScreen else { return }           // left at once
    cancelLeaving = schedule(Self.engineGrace) { [weak self] in
      guard let self, model.isFullScreen, let window = self.window else { return }
      cancelLeaving = nil
      leaveWithoutEngine(window)
    }
  }

  private func arm() {
    cancelTimer?()
    cancelTimer = nil
    guard let deadline = model.deadline else { return }
    let isWatchingPointer = model.isFullScreen && model.hint != nil
    let wait = max(0, deadline - now()), delay = isWatchingPointer ? min(wait, Self.pointerInterval) : wait
    cancelTimer = schedule(delay) { [weak self] in self?.timePassed() }
  }

  private func timePassed() {
    let time = now()
    // A key's release can get lost, for example when the focus moved; nothing may count as held then.
    if model.isWaitingForRelease, !isEscapeDown() { release(at: time) }
    if isPointerAtTopEdge() { change { $0.menuBarShown() } }
    change { $0.advance(to: time) }
  }

  // MARK: The hint

  /// The hint on screen says which site took the screen or the pointer. Nothing may cover that.
  var namesSite: Bool {
    guard let view else { return false }
    return switch view.hint {
    case .page, .pointer: true
    case .window, .keepHolding: false
    }
  }

  private func showHint() {
    defer { hintChanged() }
    if let old = view {
      view = nil
      old.animateOut { [weak old] in old?.removeFromSuperview() }
    }
    guard let hint = model.hint, let host = window?.contentView, anchor(for: hint) != nil else { return }
    let new = FullScreenHintView(hint: hint)
    view = new
    host.addSubview(new)
    place()
    new.animateIn(reduceMotion: reduceMotion())
    announce(FullScreenHintText(hint).spoken)
  }

  /// What the hint is centered on, in the content view: the screen, or in a normal window the page that asked.
  private func anchor(for hint: FullScreenModel.Hint) -> CGRect? {
    guard let window, let host = window.contentView else { return nil }
    if case .pointer = hint, !model.isFullScreen {
      guard let tab = model.access?.tab, let page = page(tab) else { return nil }
      return page.convert(page.bounds, to: host)
    }
    guard let screen = window.screen else { return host.bounds }
    // Below the camera housing, when the window reaches up beside it.
    let covered = max(0, window.frame.maxY - (screen.frame.maxY - screen.safeAreaInsets.top))
    var area = host.bounds
    area.size.height -= covered
    if host.isFlipped { area.origin.y += covered }
    return area
  }

  func place() {
    guard let view, let host = window?.contentView, let area = anchor(for: view.hint) else { return }
    // Over a narrow pane the hint may be wider than the page, never than the window.
    let size = view.preferredSize(in: host.bounds.width), margin = FullScreenHintView.sideMargin
    let top = FullScreenHintView.topInset
    let y = host.isFlipped ? area.minY + top : area.maxY - top - size.height
    let x = max(host.bounds.minX + margin, min(area.midX - size.width / 2, host.bounds.maxX - margin - size.width))
    var frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
    let strips = strips(host).sorted { host.isFlipped ? $0.minY < $1.minY : $0.maxY > $1.maxY }
    for strip in strips where strip.intersects(frame) {
      frame.origin.y = host.isFlipped ? strip.maxY + top : strip.minY - top - size.height
    }
    view.frame = host.backingAlignedRect(frame, options: .alignAllEdgesNearest)
    view.needsLayout = true
    view.layoutSubtreeIfNeeded()
  }
}
