import AppKit
import Carbon.HIToolbox

/// Holding Command or Control alone opens the command bar (#561, BH-114, KB-038; design/command-bar/README.md, "Holding
/// a key"). Both are off by default, and nothing listens to the keyboard until one is on.
///
/// Only the key alone counts: another key, a second modifier, a click or scrolling before the 300 ms are over cancels,
/// and nothing starts again until every key is up. A shortcut pressed slowly opens the bar first; until the held key is
/// let go for the first time, this decides what a key or click means (`slowControl`, `slowCommand`).
@MainActor
final class KeyHolds {
  enum Key: CaseIterable {
    case command, control

    var flag: NSEvent.ModifierFlags { self == .command ? .command : .control }
  }

  static let duration: Duration = .milliseconds(300)

  private enum State {
    case idle
    /// `since`: the event's time, on the system's uptime clock.
    case waiting(Key, since: TimeInterval, id: Int)
    /// The bar is open and the key has not been let go yet. `isSettled`: a slow New Tab or Open Command Bar was taken.
    case open(Key, isSettled: Bool)
    /// Something else happened; nothing starts until every key is up.
    case spent
  }

  /// The keys that open the bar. The event monitor exists only while there is one.
  var enabled: Set<Key> = [] {
    didSet {
      guard enabled != oldValue else { return }
      forgetKeys()
      enabled.isEmpty ? stopListening() : startListening()
    }
  }

  /// The browser window with the keyboard, when its command bar can be opened.
  private let frontWindow: @MainActor () -> ShellWindowController?
  // The clock and the keyboard; tests replace them.
  var schedule: @MainActor (Duration, @escaping @MainActor () -> Void) -> Void = { delay, work in
    Task { try? await Task.sleep(for: delay); work() }
  }
  var isKeyDown: @MainActor (UInt16) -> Bool = { CGEventSource.keyState(.combinedSessionState, key: $0) }
  var isMouseButtonDown: @MainActor () -> Bool = { NSEvent.pressedMouseButtons != 0 }
  /// The modifiers down now, whatever events are still waiting.
  var currentModifiers: @MainActor () -> NSEvent.ModifierFlags = { NSEvent.modifierFlags }
  /// The system's uptime clock, which events carry the time of.
  var uptime: @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
  /// How long ago the keyboard or the mouse last did this, in any app.
  var secondsSinceLast: @MainActor (CGEventType) -> TimeInterval = {
    CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0)
  }

  private var state = State.idle
  private var modifiers: NSEvent.ModifierFlags = []
  private var keysDown: Set<UInt16> = []
  private var openMenus = 0
  private var waits = 0
  /// The window whose bar the hold opened.
  private weak var window: ShellWindowController?
  private var monitor: Any?
  private var observers: [any NSObjectProtocol] = []

  init(frontWindow: @escaping @MainActor () -> ShellWindowController?) { self.frontWindow = frontWindow }

  var isListening: Bool { monitor != nil }

  isolated deinit { stopListening() }

  private func startListening() {
    guard monitor == nil else { return }
    monitor = NSEvent.addLocalMonitorForEvents(matching: [
      .flagsChanged, .keyDown, .keyUp, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel,
    ]) { [weak self] event in
      guard let self else { return event }
      return handle(event)
    }
    observe(NSMenu.didBeginTrackingNotification) { $0.openMenus += 1; $0.cancelWait() }
    observe(NSMenu.didEndTrackingNotification) { $0.openMenus = max(0, $0.openMenus - 1) }
    observe(NSApplication.didResignActiveNotification) { $0.forgetKeys() }
    observe(NSApplication.didBecomeActiveNotification) { $0.forgetKeys() }      // keys went up or down elsewhere
  }

  private func observe(_ name: Notification.Name, _ body: @escaping @MainActor (KeyHolds) -> Void) {
    observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
      MainActor.assumeIsolated { if let self { body(self) } }
    })
  }

  func stopListening() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    observers.forEach(NotificationCenter.default.removeObserver)
    observers = []
    openMenus = 0
  }

  private func forgetKeys() {
    modifiers = Self.tracked(currentModifiers())
    keysDown = []
    state = modifiers.isEmpty ? .idle : .spent
  }

  private func cancelWait() {
    if case .waiting = state { state = .spent }
  }

  // MARK: Events

  /// Every key, click and scroll of the app comes through here first. Returns what the app gets instead, nil for
  /// nothing.
  func handle(_ event: NSEvent) -> NSEvent? {
    if event.type != .flagsChanged {
      modifiers.formIntersection(event.modifierFlags)   // macOS can keep a modifier's release to itself
    }
    switch event.type {
    case .flagsChanged:
      modifiersChanged(event)
      return event
    case .keyUp:
      keysDown.remove(event.keyCode)
      settleIfAllUp()
      return event
    case .keyDown:
      keysDown.insert(event.keyCode)
      cancelWait()
      guard let (key, isSettled, window) = heldBar() else { return event }
      if isSettled { return event.isARepeat && opensBar(event, window) ? nil : event }
      return key == .command ? slowCommand(event, window) : slowControl(event, window)
    case .leftMouseDown, .rightMouseDown, .otherMouseDown:
      cancelWait()
      guard let (_, isSettled, window) = heldBar(), !isSettled else { return event }
      let isOnBar = event.window === window.commandBar.panel
      closeBar(window)
      return isOnBar ? nil : event
    default:
      cancelWait()
      return event
    }
  }

  private func modifiersChanged(_ event: NSEvent) {
    let previous = modifiers
    modifiers = Self.tracked(event.modifierFlags)
    keysDown = keysDown.filter(isKeyDown)               // a key's release is not always reported while Command is down
    switch state {
    case .idle:
      guard !modifiers.isEmpty else { break }
      if previous.isEmpty, keysDown.isEmpty, !isMouseButtonDown(),
         let key = enabled.first(where: { $0.flag == modifiers }), canOpen() != nil {
        wait(for: key, since: event.timestamp)
      } else {
        state = .spent
      }
    case .waiting:
      state = .spent
    case .open(let key, _):
      if !modifiers.contains(key.flag) { state = .spent }
    case .spent:
      break
    }
    settleIfAllUp()
  }

  private func settleIfAllUp() {
    if case .spent = state, modifiers.isEmpty, keysDown.isEmpty { state = .idle }
  }

  private func canOpen() -> ShellWindowController? {
    guard openMenus == 0, let window = frontWindow(), !window.commandBar.isVisible else { return nil }
    return window
  }

  private func wait(for key: Key, since: TimeInterval) {
    waits += 1
    let id = waits
    state = .waiting(key, since: since, id: id)
    schedule(Self.duration) { [weak self] in
      guard let self, case .waiting(let key, let since, id) = self.state else { return }
      guard Self.tracked(self.currentModifiers()) == key.flag, !self.hadInput(after: since),
            let window = self.canOpen() else { self.state = .spent; return }
      self.state = .open(key, isSettled: false)
      self.window = window
      key == .command ? window.newTab(nil) : window.searchMenus(nil)
    }
  }

  /// Whether a modifier changed, a key was pressed, a button clicked or something scrolled after `press`. By the times
  /// of the events themselves: the timer can run late, before events that wait, so a quick tap is no hold. Asked of
  /// the system, since macOS keeps the Tab of Command-Tab and the keys of Spotlight and Mission Control to itself.
  private func hadInput(after press: TimeInterval) -> Bool {
    let elapsed = uptime() - press
    let sameMoment = 0.02                    // the press is a change of modifiers too; its two times can differ
    if secondsSinceLast(.flagsChanged) < elapsed - sameMoment { return true }
    let types: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
    return types.contains { secondsSinceLast($0) < elapsed }
  }

  // MARK: Until the held key is let go

  /// The held key and the bar it opened, while the key is down and that bar is still open.
  private func heldBar() -> (Key, isSettled: Bool, ShellWindowController)? {
    guard case .open(let key, let isSettled) = state else { return nil }
    guard modifiers.contains(key.flag), let window, window.commandBar.isVisible else {
      state = .spent
      settleIfAllUp()
      return nil
    }
    return (key, isSettled, window)
  }

  /// A letter, digit, Space or punctuation mark is text, and Return, Esc, Delete and the arrows work as without
  /// Control. Any other key is a shortcut: the bar closes and the window gets it.
  private func slowControl(_ event: NSEvent, _ window: ShellWindowController) -> NSEvent? {
    if Self.significant(event) == .control, Self.isTextOrEditing(event) {
      let flags = event.modifierFlags.subtracting(.control)
      return Self.copy(event, flags: flags, characters: event.characters(byApplyingModifiers: flags),
                       to: window.commandBar.panel)
    }
    closeBar(window)
    return Self.copy(event, flags: event.modifierFlags, characters: event.characters, to: window.window)
  }

  /// A slow New Tab or Open Command Bar leaves the bar open in its own mode, once. From then on it is an ordinary
  /// bar: only the repeats of these two do nothing, and Command-V pastes into it. Any other shortcut closes the
  /// bar, and the window gets it.
  private func slowCommand(_ event: NSEvent, _ window: ShellWindowController) -> NSEvent? {
    if opensBar(event, window) {
      state = .open(.command, isSettled: true)
      if window.isShortcut(event, for: ShortcutCommands.openLocation) {
        window.commandBar.hide()
        window.openLocation(nil)
      }
      return nil
    }
    closeBar(window)
    return Self.copy(event, flags: event.modifierFlags, characters: event.characters, to: window.window)
  }

  private func opensBar(_ event: NSEvent, _ window: ShellWindowController) -> Bool {
    window.isShortcut(event, for: ShortcutCommands.newTab)
      || window.isShortcut(event, for: ShortcutCommands.openLocation)
  }

  private func closeBar(_ window: ShellWindowController) {
    state = .spent
    window.commandBar.hide()
  }

  private static func tracked(_ flags: NSEvent.ModifierFlags) -> NSEvent.ModifierFlags {
    flags.intersection([.command, .control, .option, .shift, .function])
  }

  private static func significant(_ event: NSEvent) -> NSEvent.ModifierFlags {
    event.modifierFlags.intersection([.command, .control, .option, .shift])
  }

  private static let editingKeys: Set<Int> = [
    kVK_Return, kVK_ANSI_KeypadEnter, kVK_Escape, kVK_Delete, kVK_ForwardDelete, kVK_LeftArrow, kVK_RightArrow,
    kVK_UpArrow, kVK_DownArrow,
  ]

  private static func isTextOrEditing(_ event: NSEvent) -> Bool {
    if editingKeys.contains(Int(event.keyCode)) { return true }
    if event.keyCode == UInt16(kVK_Tab) { return false }
    guard let scalar = event.charactersIgnoringModifiers?.unicodeScalars.first else { return true }     // a dead key
    // AppKit's function keys (F1, Home, Page Down) have characters from 0xF700 to 0xF8FF.
    return scalar.value >= 0x20 && scalar.value != 0x7F && !(0xF700...0xF8FF).contains(scalar.value)
  }

  private static func copy(_ event: NSEvent, flags: NSEvent.ModifierFlags, characters: String?, to window: NSWindow?)
    -> NSEvent? {
    NSEvent.keyEvent(with: event.type, location: event.locationInWindow, modifierFlags: flags,
                     timestamp: event.timestamp, windowNumber: window?.windowNumber ?? event.windowNumber, context: nil,
                     characters: characters ?? "", charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
                     isARepeat: event.isARepeat, keyCode: event.keyCode)
  }
}
