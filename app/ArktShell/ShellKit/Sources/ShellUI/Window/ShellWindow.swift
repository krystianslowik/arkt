import AppKit
import EngineAPI

/// Visually borderless shell window. A real `.borderless` window would lose the traffic lights, key-window
/// behavior and resizing, so this is a titled, full-size-content window with a hidden, transparent titlebar
/// whose standard buttons are moved into the sidebar.
@MainActor
public final class ShellWindow: NSWindow, PageKeyboardWindow {
  public var metrics = ShellMetrics.standard

  public init(contentRect: NSRect) {
    super.init(contentRect: contentRect,
               styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
               backing: .buffered, defer: false)
    titleVisibility = .hidden
    titlebarAppearsTransparent = true
    isMovableByWindowBackground = false   // window drags come from WindowDragView (sidebar, theme gaps)
    tabbingMode = .disallowed
    isReleasedWhenClosed = false
    minSize = NSSize(width: 640, height: 420)
    collectionBehavior.insert(.fullScreenPrimary)
    setAccessibilityIdentifier(AXID.Shell.window)
  }

  public override func removeChildWindow(_ child: NSWindow) {
    super.removeChildWindow(child)
    child.tellClicksEnd()                           // ordering a child out ends here too, and AppKit tells nobody else
  }

  /// Where the traffic lights sit (#102): in the docked sidebar's top strip, in the hover-revealed overlay's, or nowhere
  /// while the sidebar is hidden, so no buttons float over the page.
  /// PARITY(NEEDS-RUNTIME-CHECK RT-10): that Arc hides them with the sidebar.
  ///
  /// The overlay case carries what the overlay presents on its current frame (#807): `origin` is its resting place,
  /// `slide` its layer translation along x and `alpha` its opacity, so the buttons are drawn on the overlay as it moves
  /// or fades.
  public enum TrafficLightPlacement: Equatable, Sendable {
    case sidebar
    case overlay(origin: CGPoint, slide: CGFloat, alpha: CGFloat)
    case hidden
  }

  /// Set by the root view; applied by `layoutTrafficLights(sidebarWidth:)`.
  public var trafficLightPlacement = TrafficLightPlacement.sidebar

  /// Moves close/minimize/zoom so the close button's top-left sits at `metrics.trafficLightOrigin` from the top-left
  /// of the sidebar (window coordinates; the overlay's origin when it is revealed). AppKit resets these frames on
  /// several events; ShellRootView.layout() and the window controller call this again each time.
  ///
  /// The buttons' host (`NSTitlebarView`) is narrowed to the sidebar so it never sits over (and steals clicks from)
  /// the content card; it is never narrower than the three buttons, so they stay hit-testable. With the sidebar hidden
  /// and no overlay out it is zero wide and the buttons are hidden. Its container keeps the window's width. While the
  /// overlay slides, the host keeps the overlay's resting extent and only the buttons move with it.
  ///
  /// Showing, hiding or fading a standard button makes AppKit lay its titlebar out again at once: the host goes back
  /// to the window's full width and the buttons to AppKit's own places (#807). So visibility and opacity are set
  /// first and the geometry last, every call.
  ///
  /// A new title does the same, and the engine titles the window on every tab switch (#989): the title places them
  /// again at once. Any other relayout of AppKit's own (a subtitle, a represented URL, the edited state) asks for a
  /// layout pass, which places them before the next draw.
  public func layoutTrafficLights(sidebarWidth: CGFloat) {
    guard !styleMask.contains(.fullScreen) else { return }
    trafficLightSidebarWidth = sidebarWidth
    titlebarRelayout.placing(in: self) { placeTrafficLights(sidebarWidth: sidebarWidth) }
  }

  public override var title: String {
    didSet {
      if let trafficLightSidebarWidth { layoutTrafficLights(sidebarWidth: trafficLightSidebarWidth) }
    }
  }

  /// The sidebar width the buttons were last placed for; nil until they are first placed.
  private var trafficLightSidebarWidth: CGFloat?
  private lazy var titlebarRelayout = TitlebarRelayoutObserver { [weak self] in
    guard let self, !self.styleMask.contains(.fullScreen) else { return }
    self.contentView?.needsLayout = true   // ShellRootView.layout() places them
  }

  private func placeTrafficLights(sidebarWidth: CGFloat) {
    let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
    guard let close = standardWindowButton(.closeButton),
          let titlebar = close.superview,                    // NSTitlebarView
          let container = titlebar.superview else { return } // NSTitlebarContainerView
    let (offset, slide, shown, alpha): (CGPoint, CGFloat, Bool, CGFloat) = switch trafficLightPlacement {
    case .sidebar: (.zero, 0, true, 1)
    case .overlay(let origin, let slide, let alpha): (origin, slide, true, alpha)
    case .hidden: (.zero, 0, false, 0)
    }
    let buttons = kinds.compactMap { standardWindowButton($0) }
    var unhid = false
    for button in buttons {
      if button.isHidden == shown {
        button.isHidden = !shown
        unhid = unhid || shown
      }
      if button.alphaValue != alpha, shown { button.alphaValue = alpha }
    }
    let origin = metrics.trafficLightOrigin
    // As tall as the sidebar's traffic-light strip, so the sidebar URL bar below it keeps its clicks, and never
    // shorter than the buttons' bottom edge, so they stay hit-testable.
    let height = max(metrics.sidebarTopBarHeight, origin.y + close.frame.height) + offset.y
    let buttonsExtent = origin.x * 2 + CGFloat(kinds.count - 1) * metrics.trafficLightSpacing + close.frame.width
    let width = shown ? min(frame.width, offset.x + max(sidebarWidth, buttonsExtent)) : 0
    // The container spans the window, as in a stock window: it also hosts AppKit's titlebar decoration, which draws the
    // window's top rim (a bright edge with rounded corners). Narrowed, that rim ended in a corner at the sidebar's edge
    // and the docked sidebar looked like a separate card (#808). Only the buttons' host is narrowed.
    let containerFrame = NSRect(x: 0, y: frame.height - height, width: frame.width, height: height)
    if container.frame != containerFrame { container.frame = containerFrame }
    let titlebarFrame = NSRect(x: 0, y: 0, width: width, height: height)
    if titlebar.frame != titlebarFrame { titlebar.frame = titlebarFrame }
    for (index, button) in buttons.enumerated() {
      let x = offset.x + slide + origin.x + CGFloat(index) * metrics.trafficLightSpacing
      let y = titlebar.bounds.height - offset.y - origin.y - button.frame.height   // titlebar view is not flipped
      let target = NSPoint(x: x, y: y)
      if button.frame.origin != target { button.setFrameOrigin(target) }
    }
    // Showing the buttons again makes AppKit put them back at its own titlebar positions in a later pass of a key
    // window; place them once more after it.
    if unhid {
      DispatchQueue.main.async { [weak self] in self?.layoutTrafficLights(sidebarWidth: sidebarWidth) }
    }
  }

  /// Sees key-down, flags-changed and mouse-down events before anything else in the window and returns true for the
  /// ones that must go no further: the Ctrl-Tab switcher (#103), which a page must never take.
  public var eventInterceptor: (@MainActor (NSEvent) -> Bool)?

  /// Asked first when the key view loop moves on from `view` (#930): Tab past a page's last element or Shift-Tab before
  /// its first ends here (Chromium's `TakeFocus` on this window, with the page's view as the sender). True when the
  /// handler took the keyboard (into the page's infobar strip); false lets the window's key view loop run as usual.
  public var keyViewHandoff: (@MainActor (_ view: NSView, _ reverse: Bool) -> Bool)?

  public override func selectNextKeyView(_ sender: Any?) {
    if let view = sender as? NSView, keyViewHandoff?(view, false) == true { return }
    super.selectNextKeyView(sender)
  }

  public override func selectPreviousKeyView(_ sender: Any?) {
    if let view = sender as? NSView, keyViewHandoff?(view, true) == true { return }
    super.selectPreviousKeyView(sender)
  }

  /// Asked before `view` gets the keyboard; true when another view took it instead (#996).
  var takesKeyboardInstead: (@MainActor (_ view: NSView) -> Bool)?
  /// Told after `view` got the keyboard.
  var keyboardDidMove: (@MainActor (_ view: NSView) -> Void)?

  public override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
    let view = responder as? NSView
    if let view, takesKeyboardInstead?(view) == true { return true }
    guard super.makeFirstResponder(responder) else { return false }
    if let view { keyboardDidMove?(view) }
    return true
  }

  /// True while one Esc must not leave full screen (#613): AppKit leaves on the first one that no view took.
  public var keepsFullScreenOnEscape: (@MainActor () -> Bool)?

  public override func cancelOperation(_ sender: Any?) {
    if keepsFullScreenOnEscape?() == true { return }
    super.cancelOperation(sender)
  }

  public override func keyDown(with event: NSEvent) {
    if event.keyCode == 53, keepsFullScreenOnEscape?() == true { return }
    super.keyDown(with: event)
  }

  /// Test seam: real full screen takes over the display.
  var toggleFullScreenByKey: @MainActor (NSWindow) -> Void = { $0.toggleFullScreen(nil) }

  private func takesFullScreenKey(_ event: NSEvent) -> Bool {
    guard FullScreenKey.matches(event) else { return false }
    if !event.isARepeat { toggleFullScreenByKey(self) }
    return true
  }

  /// Mouse buttons 3 and 4 switch to the previous / next Space anywhere in the window (GS-002, BH-035, #98).
  public override func sendEvent(_ event: NSEvent) {
    switch event.type {
    case .keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown:
      if eventInterceptor?(event) == true || takesFullScreenKey(event) { return }
    default:
      break
    }
    if event.type == .otherMouseDown, event.buttonNumber == 3 || event.buttonNumber == 4 {
      otherMouseDown(with: event)
      return
    }
    super.sendEvent(event)
  }

  // MARK: Reserved keys (W3-8 step 3)

  /// The keys Arkt handles before the focused view. A web page takes every key equivalent first
  /// (`RenderWidgetHostViewCocoa`), so without this a page could swallow Cmd-W or Cmd-Q.
  public var reservedKeys = ReservedKeys.arkt
  /// The user's choice per command comes before them (#441).
  private var shortcutRouter = ShortcutRouter()
  /// Set by `ShellWindowController`.
  var pageHasKeyboard: @MainActor () -> Bool = { false }

  /// Asked before the reserved keys and the focused view: true when the controller took the key. Keys reserved only in
  /// some states go here, because a main-menu item, even disabled, would swallow its key in the others: Cmd-E while
  /// an extension is pinned (KB-047, #599).
  public var keyEquivalentHandler: (@MainActor (NSEvent) -> Bool)?

  /// A reserved key goes to the main menu first, before the view hierarchy; when the menu has no item for it, it goes
  /// the usual way. This is where Chromium reserves its own keys on macOS (the window's command dispatcher runs before
  /// the first responder), and it covers the FakeEngine build too.
  public override func performKeyEquivalent(with event: NSEvent) -> Bool {
    // Docked Developer Tools with the keyboard get their keys before any command of Arkt's (#996), except the few no
    // page may ever hold. A key they leave goes to the menu.
    if DockedToolsView.contains(firstResponder), !ShortcutCatalog.isAlwaysArktFirst(event, in: NSApp.mainMenu) {
      return super.performKeyEquivalent(with: event) || keyEquivalentHandler?(event) == true
    }
    if keyEquivalentHandler?(event) == true || takesFullScreenKey(event) { return true }
    let turn = shortcutRouter.turn(for: event, in: NSApp.mainMenu, reserved: reservedKeys,
                                   pageHasKeyboard: pageHasKeyboard)
    if turn.takes(event, in: NSApp.mainMenu) { return true }
    return super.performKeyEquivalent(with: event)
  }

  // MARK: Engine commands (Decision 9)

  /// Where the engine's command selectors go: the window's host. Set by `ShellWindowController`.
  weak var commandHost: ShellEngineHost?

  /// Chromium's menu items and Arkt's page-command items: the sender's tag is the `EngineCommand` id.
  @objc public func commandDispatch(_ sender: Any?) {
    guard let command = Self.command(of: sender) else { return }
    commandHost?.dispatch(command, disposition: .currentTab)
  }

  /// As `commandDispatch(_:)`, with the disposition the current event's modifiers ask for (Back with Cmd opens a
  /// background tab, as in Chrome).
  @objc public func commandDispatchUsingKeyModifiers(_ sender: Any?) {
    guard let command = Self.command(of: sender) else { return }
    commandHost?.dispatch(command, disposition: Self.disposition(for: NSApp.currentEvent?.modifierFlags ?? []))
  }

  public override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
    switch item.action {
    case #selector(commandDispatch(_:)), #selector(commandDispatchUsingKeyModifiers(_:)):
      guard attachedSheet == nil, let host = commandHost else { return false }    // as `validateMenuItem`
      return host.validate(EngineCommand(rawValue: item.tag))
    default:
      return super.validateUserInterfaceItem(item)
    }
  }

  private static func command(of sender: Any?) -> EngineCommand? {
    guard let tag = (sender as? NSValidatedUserInterfaceItem)?.tag else { return nil }
    return EngineCommand(rawValue: tag)
  }

  /// Chromium's `ui::DispositionFromEventFlags` for the flags a menu or key event can carry: Cmd opens a background
  /// tab, Cmd-Shift a foreground tab, Shift a new window; anything else stays in the current tab.
  static func disposition(for flags: NSEvent.ModifierFlags) -> EngineDisposition {
    let flags = flags.intersection([.command, .shift])
    switch flags {
    case [.command, .shift]: return .newForegroundTab
    case [.command]: return .newBackgroundTab
    case [.shift]: return .newWindow
    default: return .currentTab
    }
  }
}
