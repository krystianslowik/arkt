import AppKit
import EngineAPI

/// One window's downloads popover (design/downloads, direction B): a panel over the page, above the Library button.
/// It behaves like a standard popover (#987): a click on the button toggles it, hovering opens nothing, and once shown it
/// stays wherever the pointer goes. Esc, a click elsewhere, a second click on the button, Show Library or Review closes
/// it and gives focus back to the button. The panel never takes focus unless it is clicked, so a download that starts
/// never steals the keyboard.
///
/// The state is one `Phase` (#877, #878). Everything one show creates (the panel, its view, the click monitor and the
/// model observation) is a `Session` that lives only while open, and closing tears it down, so no show leaves anything
/// behind for the next one. Every event goes through `send(_:)`.
@MainActor
final class DownloadsPopoverController: NSObject {
  /// What one show owns. Dropped as a whole when the popover closes.
  @MainActor
  final class Session {
    let shell: PopoverPanel
    let view: DownloadsPopoverView
    let monitor: Any?
    let observation: DownloadsObservation

    init(shell: PopoverPanel, view: DownloadsPopoverView, monitor: Any?, observation: DownloadsObservation) {
      self.shell = shell
      self.view = view
      self.monitor = monitor
      self.observation = observation
    }
  }

  enum Phase {
    case closed
    case open(Session)
  }

  enum Event: Equatable {
    case buttonPressed
    case show(takesKey: Bool)
    case hide(keyboard: Bool)
  }

  /// The phase without its payload, for tests and the transition log.
  enum PhaseName: Equatable {
    case closed, open
  }

  struct Transition: Equatable {
    let from: PhaseName
    let event: Event
    let to: PhaseName
  }

  let model: DownloadsModel
  private(set) var phase: Phase = .closed
  private weak var button: LibraryButton?
  /// Reduce Motion, read when the popover opens (tests set it).
  var reduceMotion: @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
  var onShowLibrary: (@MainActor () -> Void)?
  var onReview: (@MainActor (DownloadID) -> Void)?

  #if DEBUG
  /// Every event `send` handled, oldest first, for tests (#877). Debug builds only; keeps the last 64.
  private(set) var transitionLog: [Transition] = []
  #endif

  init(model: DownloadsModel, button: LibraryButton) {
    self.model = model
    self.button = button
    super.init()
    button.target = self
    button.action = #selector(buttonPressed(_:))
  }

  isolated deinit {
    switch phase {
    case .closed: break
    case .open(let session): detach(session)
    }
  }

  // MARK: Reading the phase

  /// The current show's session, if open. Read-only: tests and the controller read it; only `send` changes it.
  var session: Session? {
    switch phase {
    case .open(let session): session
    case .closed: nil
    }
  }

  var phaseName: PhaseName {
    switch phase {
    case .closed: .closed
    case .open: .open
    }
  }

  var shell: PopoverPanel? { session?.shell }
  var panel: DialogWindow? { session?.shell.panel }
  var contentView: DownloadsPopoverView? { session?.view }
  var isShown: Bool { session?.shell.panel.isVisible == true }

  // MARK: Events

  @objc private func buttonPressed(_ sender: Any?) { send(.buttonPressed) }

  /// Shows the popover with the recent downloads. `takesKey`: a click, so the keyboard goes in with it.
  func show(takesKey: Bool) { send(.show(takesKey: takesKey)) }

  func hide(keyboard: Bool) { send(.hide(keyboard: keyboard)) }

  /// A mouse down at `point` in `window`: closes the popover unless it is in the panel or on the button.
  func handleMouseDown(in window: NSWindow?, at point: NSPoint) {
    guard isShown, let button else { return }
    if window === panel { return }
    if window === button.window, button.convert(point, from: nil).x.isFinite,
       button.bounds.contains(button.convert(point, from: nil)) { return }
    send(.hide(keyboard: false))
  }

  /// The one place the phase changes. Pairs not listed change nothing.
  func send(_ event: Event) {
    #if DEBUG
    let from = phaseName
    #endif
    switch (phase, event) {
    case (.closed, .buttonPressed):
      open(takesKey: true)
    case (.closed, .show(let takesKey)):
      open(takesKey: takesKey)

    case (.open(let session), .buttonPressed):
      close(session, keyboard: false)
    case (.open(let session), .hide(let keyboard)):
      close(session, keyboard: keyboard)

    default:
      return
    }
    #if DEBUG
    transitionLog.append(Transition(from: from, event: event, to: phaseName))
    if transitionLog.count > 64 { transitionLog.removeFirst(transitionLog.count - 64) }
    #endif
  }

  // MARK: Opening and closing

  /// Builds a session and moves to `open`. Only called from `send` while closed.
  private func open(takesKey: Bool) {
    guard let button, let parent = button.window else { return }
    let view = DownloadsPopoverView(frame: .zero)
    view.reduceMotion = reduceMotion
    view.onAction = { [weak self] action, id in self?.perform(action, id) }
    view.onShowLibrary = { [weak self] in self?.hide(keyboard: true); self?.onShowLibrary?() }
    view.onClear = { [weak self] in self?.model.clearList() }
    view.showKey(ShortcutCatalog.keyText(for: ShortcutCommands.downloads))
    view.reload(model.recent(limit: DownloadsMetrics.recentLimit), canClear: canClear)
    view.frame = NSRect(x: 0, y: 0, width: DownloadsMetrics.popoverWidth, height: view.preferredHeight)
    let shell = PopoverPanel(content: view, label: "Downloads")
    shell.panel.onEscape = { [weak self] in self?.hide(keyboard: true); return true }
    OpenPopover.willOpen(self, in: parent) { [weak self] in self?.hide(keyboard: false) }
    place(shell, height: view.preferredHeight, at: button)
    shell.follow(parent) { [weak self] in
      guard let self, let session, let button = self.button else { return }
      button.window?.contentView?.layoutSubtreeIfNeeded()
      place(session.shell, height: session.view.preferredHeight, at: button)
    }
    shell.show(over: parent, takesKey: takesKey, reduceMotion: reduceMotion())
    OpenPopover.didOpen(self, view: shell.body)
    button.isOpen = true
    phase = .open(Session(shell: shell, view: view, monitor: installMonitor(),
                          observation: model.addObserver { [weak self] _ in self?.modelChanged() }))
  }

  /// Leaves `session` and moves to `closed`: the panel fades out, at once for the keyboard.
  private func close(_ session: Session, keyboard: Bool) {
    phase = .closed
    let wasKey = session.shell.panel.isKeyWindow
    detach(session)
    OpenPopover.didClose(self)
    session.shell.leave(atOnce: keyboard)
    button?.isOpen = false
    if wasKey || keyboard { button?.window?.makeFirstResponder(button) }
  }

  /// Stops everything in `session` that reacts to the user or the model: the click monitor and the observation.
  private func detach(_ session: Session) {
    if let monitor = session.monitor { NSEvent.removeMonitor(monitor) }
    session.observation.cancel()
  }

  /// Above the button, the panel's left edge on the sidebar rows', as far in as they are.
  private func place(_ shell: PopoverPanel, height: CGFloat, at button: LibraryButton) {
    guard let parent = button.window else { return }
    button.superview?.layoutSubtreeIfNeeded()         // the first download brings the button in
    let control = button.convert(button.bounds, to: nil)
    shell.place(NSSize(width: DownloadsMetrics.popoverWidth, height: height), at: control, in: parent,
                sides: [.above, .below], lead: control.midX - SidebarMetrics.horizontalPadding)
  }

  private var canClear: Bool { model.items.contains { $0.state.isFinished && !$0.dangerType.needsSheet } }

  // MARK: Updating

  private func modelChanged() {
    guard let session, let button else { return }
    let changed = session.view.reload(model.recent(limit: DownloadsMetrics.recentLimit), canClear: canClear)
    guard changed else { return }
    place(session.shell, height: session.view.preferredHeight, at: button)
  }

  private func perform(_ action: DownloadRowAction, _ id: DownloadID) {
    switch action {
    case .cancel: model.cancel(id)
    case .open: model.open(id)
    case .showInFinder: model.showInFinder(id)
    case .retry: model.retry(id)
    case .remove: model.remove(id)
    case .keep: model.keep(id)
    case .discard: model.discard(id)
    case .review:
      hide(keyboard: true)
      onReview?(id)
    }
  }

  /// A click anywhere outside the panel and the button closes it.
  private func installMonitor() -> Any? {
    NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
      MainActor.assumeIsolated { self?.handleMouseDown(in: event.window, at: event.locationInWindow) }
      return event
    }
  }

  /// The entrance animations on the open panel's layer, for tests.
  var entranceAnimations: [String: CABasicAnimation] { shell?.entranceAnimations ?? [:] }
}
